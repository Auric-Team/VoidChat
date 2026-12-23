import type { ServerWebSocket } from "bun";
import { eq } from "drizzle-orm";
import { db } from "../db/client";
import { devices, users } from "../db/schema/index";
import {
  ChatServiceError,
  getBlockedSetForUsers,
  getConversationMemberIds,
  getPresenceRecipients,
  isConversationMember,
  persistMessage,
  recordReceipt,
} from "../modules/chat/service";
import { CallManager, type CallManagerOptions } from "./call_manager";
import { type WsData, type WsHub, wsHub } from "./hub";
import { clientFrameSchema } from "./protocol";

const MAX_WS_FRAME_BYTES = 128 * 1024;

function updateDeviceLastSeen(deviceId: string, now: number): void {
  try {
    db.update(devices).set({ lastSeenAt: now }).where(eq(devices.id, deviceId)).run();
  } catch {
    // Device may have been removed; ignore on socket teardown.
  }
}

function persistUserLastSeen(userId: string, now: number): void {
  try {
    db.update(users).set({ lastSeenAt: now }).where(eq(users.id, userId)).run();
  } catch {
    // User may have been removed; ignore on socket teardown.
  }
}

function getUserPresencePrivacy(userId: string): { lastSeenAt: number | null; hideLastSeen: boolean } {
  try {
    const row = db
      .select({ lastSeenAt: users.lastSeenAt, hideLastSeen: users.hideLastSeen })
      .from(users)
      .where(eq(users.id, userId))
      .get();
    return {
      lastSeenAt: row?.lastSeenAt ?? null,
      hideLastSeen: Boolean(row?.hideLastSeen),
    };
  } catch {
    return { lastSeenAt: null, hideLastSeen: false };
  }
}

export function createWsHandlers(
  hub: WsHub = wsHub,
  callOptions?: CallManagerOptions,
) {
  const callManager = new CallManager(hub, callOptions);

  function broadcastPresence(userId: string, online: boolean, lastSeenAt: number): void {
    const recipients = getPresenceRecipients(userId, hub);
    if (recipients.length === 0) return;
    const privacy = getUserPresencePrivacy(userId);
    if (privacy.hideLastSeen) {
      hub.broadcastToUsers(recipients, {
        type: "presence",
        userId,
        online: false,
        status: "offline",
        lastSeenAt: null,
      });
      return;
    }
    hub.broadcastToUsers(recipients, {
      type: "presence",
      userId,
      online,
      status: online ? "active" : "offline",
      lastSeenAt,
    });
  }

  return {
    callManager,
    broadcastPresence,
    persistUserLastSeen,

    open(ws: ServerWebSocket<WsData>): void {
      const becameOnline = hub.register(ws);
      const now = Date.now();
      updateDeviceLastSeen(ws.data.deviceId, now);
      if (becameOnline) {
        broadcastPresence(ws.data.userId, true, now);
      }
      // Replay any pending ringing call immediately on connect / reconnect.
      callManager.handleUserConnected(ws);
    },

    message(ws: ServerWebSocket<WsData>, raw: string | Buffer | Uint8Array): void {
      hub.markPong(ws);

      const byteLength = typeof raw === "string" ? Buffer.byteLength(raw, "utf8") : raw.byteLength;
      if (byteLength > MAX_WS_FRAME_BYTES) {
        hub.sendFrame(ws, {
          type: "error",
          code: "FRAME_TOO_LARGE",
          message: "WebSocket frame exceeds maximum size",
        });
        return;
      }

      let decoded: unknown;
      try {
        const text = typeof raw === "string" ? raw : Buffer.from(raw).toString("utf8");
        decoded = JSON.parse(text);
      } catch {
        hub.sendFrame(ws, {
          type: "error",
          code: "INVALID_JSON",
          message: "Frame must be valid JSON",
        });
        return;
      }

      const parsed = clientFrameSchema.safeParse(decoded);
      if (!parsed.success) {
        hub.sendFrame(ws, {
          type: "error",
          code: "INVALID_FRAME",
          message: "Frame validation failed",
        });
        return;
      }

      const frame = parsed.data;
      const { userId } = ws.data;

      try {
        switch (frame.type) {
          case "ping": {
            hub.sendFrame(ws, {
              type: "pong",
              ts: frame.ts ?? Date.now(),
            });
            break;
          }

          case "presence.subscribe": {
            const blocked = getBlockedSetForUsers(userId, frame.userIds);
            const allowed = frame.userIds.filter((id) => id !== userId && !blocked.has(id));
            hub.subscribePresence(ws, allowed);

            for (const targetId of allowed) {
              const privacy = getUserPresencePrivacy(targetId);
              if (privacy.hideLastSeen) {
                hub.sendFrame(ws, {
                  type: "presence",
                  userId: targetId,
                  online: false,
                  status: "offline",
                  lastSeenAt: null,
                });
                continue;
              }
              const online = hub.isOnline(targetId);
              hub.sendFrame(ws, {
                type: "presence",
                userId: targetId,
                online,
                status: online ? "active" : "offline",
                lastSeenAt: online ? null : privacy.lastSeenAt,
              });
            }
            break;
          }

          case "typing.start":
          case "typing.stop": {
            if (!isConversationMember(frame.conversationId, userId)) {
              hub.sendFrame(ws, {
                type: "error",
                code: "FORBIDDEN",
                message: "Not a member of this conversation",
                ref: frame.conversationId,
              });
              return;
            }
            const memberIds = getConversationMemberIds(frame.conversationId).filter(
              (id) => id !== userId,
            );
            if (memberIds.length > 0) {
              hub.broadcastToUsers(memberIds, {
                type: "typing",
                conversationId: frame.conversationId,
                userId,
                isTyping: frame.type === "typing.start",
                ts: Date.now(),
              });
            }
            break;
          }

          case "msg.send": {
            persistMessage(
              {
                conversationId: frame.conversationId,
                senderId: userId,
                clientTempId: frame.clientTempId,
                kind: frame.kind,
                ciphertext: frame.ciphertext,
                nonce: frame.nonce,
                ephemeralPubKey: frame.ephemeralPubKey,
                mediaId: frame.mediaId,
                replyToId: frame.replyToId,
                expiresAt: frame.expiresAt,
                viewOnce: frame.viewOnce,
                maxViews: frame.maxViews,
              },
              hub,
            );
            break;
          }

          case "msg.ack": {
            recordReceipt(userId, frame.messageId, frame.status, hub);
            break;
          }

          case "call.invite": {
            callManager.handleInvite(ws, {
              callId: frame.callId,
              targetUserId: frame.targetUserId,
              conversationId: frame.conversationId,
              mediaType: frame.mediaType,
            });
            break;
          }

          case "call.accept": {
            callManager.handleAccept(ws, frame.callId);
            break;
          }

          case "call.decline": {
            callManager.handleDecline(ws, frame.callId, frame.reason);
            break;
          }

          case "call.end": {
            callManager.handleEnd(ws, frame.callId, frame.reason);
            break;
          }

          case "call.offer": {
            callManager.handleOffer(ws, {
              callId: frame.callId,
              sdp: frame.sdp,
              sdpType: frame.sdpType,
            });
            break;
          }

          case "call.answer": {
            callManager.handleAnswer(ws, {
              callId: frame.callId,
              sdp: frame.sdp,
              sdpType: frame.sdpType,
            });
            break;
          }

          case "call.ice": {
            callManager.handleIce(ws, {
              callId: frame.callId,
              candidate: frame.candidate,
              sdpMid: frame.sdpMid,
              sdpMLineIndex: frame.sdpMLineIndex,
            });
            break;
          }

          case "call.video_upgrade_request": {
            callManager.handleVideoUpgradeRequest(ws, frame.callId);
            break;
          }

          case "call.video_upgrade_response": {
            callManager.handleVideoUpgradeResponse(ws, frame.callId, frame.accepted);
            break;
          }

          case "call.add_participant": {
            callManager.handleAddParticipant(ws, frame.callId, frame.targetUserId);
            break;
          }

          case "group_call.start": {
            callManager.handleGroupCallStart(ws, {
              conversationId: frame.conversationId,
              mediaType: frame.mediaType,
            });
            break;
          }

          case "group_call.join": {
            callManager.handleGroupCallJoin(ws, frame.callId);
            break;
          }

          case "group_call.leave": {
            callManager.handleGroupCallLeave(ws, frame.callId);
            break;
          }

          case "group_call.offer": {
            callManager.handleGroupCallOffer(ws, {
              callId: frame.callId,
              targetUserId: frame.targetUserId,
              sdp: frame.sdp,
              sdpType: frame.sdpType,
            });
            break;
          }

          case "group_call.answer": {
            callManager.handleGroupCallAnswer(ws, {
              callId: frame.callId,
              targetUserId: frame.targetUserId,
              sdp: frame.sdp,
              sdpType: frame.sdpType,
            });
            break;
          }

          case "group_call.ice": {
            callManager.handleGroupCallIce(ws, {
              callId: frame.callId,
              targetUserId: frame.targetUserId,
              candidate: frame.candidate,
              sdpMid: frame.sdpMid,
              sdpMLineIndex: frame.sdpMLineIndex,
            });
            break;
          }
        }
      } catch (err) {
        if (err instanceof ChatServiceError) {
          hub.sendFrame(ws, {
            type: "error",
            code: err.code,
            message: err.message,
            ref: frame.type === "msg.send" ? frame.clientTempId : undefined,
          });
          return;
        }
        console.error("[ws] handler error:", err);
        hub.sendFrame(ws, {
          type: "error",
          code: "INTERNAL_ERROR",
          message: "Internal server error",
        });
      }
    },

    pong(ws: ServerWebSocket<WsData>): void {
      hub.markPong(ws);
    },

    close(ws: ServerWebSocket<WsData>): void {
      const wentOffline = hub.unregister(ws);
      const lostAllConnections = !hub.hasAnyConnection(ws.data.userId);
      const now = Date.now();
      updateDeviceLastSeen(ws.data.deviceId, now);
      if (wentOffline) {
        persistUserLastSeen(ws.data.userId, now);
        broadcastPresence(ws.data.userId, false, now);
      }
      if (lostAllConnections) {
        callManager.handleUserOffline(ws.data.userId);
      }
    },
  };
}
