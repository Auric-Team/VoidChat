import type { ServerWebSocket } from "bun";
import { eq } from "drizzle-orm";
import { db } from "../db/client";
import { devices } from "../db/schema/index";
import {
  ChatServiceError,
  getBlockedSetForUsers,
  getConversationMemberIds,
  getPresenceRecipients,
  isConversationMember,
  persistMessage,
  recordReceipt,
} from "../modules/chat/service";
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

export function createWsHandlers(hub: WsHub = wsHub) {
  function broadcastPresence(userId: string, online: boolean, lastSeenAt: number): void {
    const recipients = getPresenceRecipients(userId, hub);
    if (recipients.length === 0) return;
    hub.broadcastToUsers(recipients, {
      type: "presence",
      userId,
      online,
      lastSeenAt,
    });
  }

  return {
    broadcastPresence,

    open(ws: ServerWebSocket<WsData>): void {
      const wasOffline = hub.register(ws);
      const now = Date.now();
      updateDeviceLastSeen(ws.data.deviceId, now);
      if (wasOffline) {
        broadcastPresence(ws.data.userId, true, now);
      }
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
              hub.sendFrame(ws, {
                type: "presence",
                userId: targetId,
                online: hub.isOnline(targetId),
                lastSeenAt: null,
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
      const now = Date.now();
      updateDeviceLastSeen(ws.data.deviceId, now);
      if (wentOffline) {
        broadcastPresence(ws.data.userId, false, now);
      }
    },
  };
}
