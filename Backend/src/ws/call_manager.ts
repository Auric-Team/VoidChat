import type { ServerWebSocket } from "bun";
import { eq } from "drizzle-orm";
import { ulid } from "ulid";
import { db } from "../db/client";
import { conversations, users } from "../db/schema/index";
import {
  type CallLogOutcome,
  type RecordCallLogInput,
  getConversationMemberIds,
  isBlockedBetween,
  isConversationMember,
  recordCallLogAndTimelineMessage,
} from "../modules/chat/service";
import type { WsData, WsHub } from "./hub";

export const DEFAULT_RING_TIMEOUT_MS = 45_000;

export interface CallCallerInfo {
  id: string;
  username: string;
  displayName: string;
  avatarUrl: string | null;
}

interface ActiveCall {
  callId: string;
  conversationId: string | null;
  mediaType: "audio" | "video";
  callerUserId: string;
  callerDeviceId: string;
  callerInfo: CallCallerInfo;
  calleeUserId: string;
  calleeDeviceId: string | null;
  state: "ringing" | "active";
  createdAt: number;
  answeredAt: number | null;
  ringTimer: ReturnType<typeof setTimeout> | null;
}

export interface GroupCallParticipant {
  userId: string;
  username: string;
  displayName: string;
  avatarUrl: string | null;
}

export interface ActiveGroupCallSummary {
  callId: string;
  mediaType: "audio" | "video";
  participantCount: number;
}

interface GroupCallPendingInvite {
  startedBy: CallCallerInfo;
  timer: ReturnType<typeof setTimeout>;
}

interface GroupCallRoom {
  callId: string;
  conversationId: string;
  groupTitle: string;
  mediaType: "audio" | "video";
  startedBy: CallCallerInfo;
  participants: Map<string, GroupCallParticipant>;
  invitedUserIds: Set<string>;
  pendingInvites: Map<string, GroupCallPendingInvite>;
  isConference: boolean;
  createdAt: number;
}

export interface CallManagerOptions {
  ringTimeoutMs?: number;
  isBlocked?: (userA: string, userB: string) => boolean;
  lookupUser?: (userId: string) => CallCallerInfo | null;
  isMember?: (conversationId: string, userId: string) => boolean;
  getMemberIds?: (conversationId: string) => string[];
  getGroupInfo?: (conversationId: string) => { type: "dm" | "group"; title: string } | null;
  onCallFinished?: (entry: RecordCallLogInput) => void;
}

function defaultLookupUser(userId: string): CallCallerInfo | null {
  const row = db
    .select({
      id: users.id,
      username: users.username,
      displayName: users.displayName,
      avatarUrl: users.avatarUrl,
    })
    .from(users)
    .where(eq(users.id, userId))
    .get();
  return row ?? null;
}

function defaultGetGroupInfo(conversationId: string): { type: "dm" | "group"; title: string } | null {
  const row = db
    .select({ type: conversations.type, title: conversations.title })
    .from(conversations)
    .where(eq(conversations.id, conversationId))
    .get();
  if (!row) return null;
  return { type: row.type, title: row.title ?? "Group" };
}

export class CallManager {
  private readonly calls = new Map<string, ActiveCall>();
  private readonly userActiveCall = new Map<string, string>();
  private readonly groupCallsById = new Map<string, GroupCallRoom>();
  private readonly groupCallByConv = new Map<string, string>();
  private readonly userActiveGroupCall = new Map<string, string>();
  private readonly ringTimeoutMs: number;
  private readonly isBlocked: (userA: string, userB: string) => boolean;
  private readonly lookupUser: (userId: string) => CallCallerInfo | null;
  private readonly isMember: (conversationId: string, userId: string) => boolean;
  private readonly getMemberIds: (conversationId: string) => string[];
  private readonly getGroupInfo: (conversationId: string) => { type: "dm" | "group"; title: string } | null;
  private readonly onCallFinished: (entry: RecordCallLogInput) => void;

  constructor(
    private readonly hub: WsHub,
    options: CallManagerOptions = {},
  ) {
    this.ringTimeoutMs = options.ringTimeoutMs ?? DEFAULT_RING_TIMEOUT_MS;
    this.isBlocked = options.isBlocked ?? isBlockedBetween;
    this.lookupUser = options.lookupUser ?? defaultLookupUser;
    this.isMember = options.isMember ?? isConversationMember;
    this.getMemberIds = options.getMemberIds ?? getConversationMemberIds;
    this.getGroupInfo = options.getGroupInfo ?? defaultGetGroupInfo;
    this.onCallFinished =
      options.onCallFinished ?? ((entry) => recordCallLogAndTimelineMessage(entry, this.hub));
  }

  private classifyOutcome(answeredAt: number | null, reason: string): CallLogOutcome {
    if (answeredAt !== null) return "completed";
    if (reason === "timeout") return "missed";
    if (reason === "busy") return "busy";
    if (reason === "declined") return "declined";
    return "cancelled";
  }

  private emitCallLog(entry: RecordCallLogInput): void {
    try {
      this.onCallFinished(entry);
    } catch (err) {
      console.error("[calls] failed to persist call log:", entry.callId, err);
    }
  }

  private finalizeOneToOneCall(call: ActiveCall, reason: string, endedAt = Date.now()): void {
    const outcome = this.classifyOutcome(call.answeredAt, reason);
    const durationSeconds =
      call.answeredAt !== null ? Math.max(1, Math.round((endedAt - call.answeredAt) / 1000)) : 0;
    this.emitCallLog({
      callId: call.callId,
      conversationId: call.conversationId,
      callerId: call.callerUserId,
      calleeId: call.calleeUserId,
      mediaType: call.mediaType,
      outcome,
      durationSeconds,
      startedAt: call.createdAt,
      answeredAt: call.answeredAt,
      endedAt,
    });
  }

  private removeCall(call: ActiveCall): void {
    if (call.ringTimer !== null) {
      clearTimeout(call.ringTimer);
      call.ringTimer = null;
    }
    this.calls.delete(call.callId);
    if (this.userActiveCall.get(call.callerUserId) === call.callId) {
      this.userActiveCall.delete(call.callerUserId);
    }
    if (this.userActiveCall.get(call.calleeUserId) === call.callId) {
      this.userActiveCall.delete(call.calleeUserId);
    }
  }

  private buildIncomingFrame(call: ActiveCall) {
    return {
      type: "call.incoming" as const,
      callId: call.callId,
      conversationId: call.conversationId,
      mediaType: call.mediaType,
      caller: call.callerInfo,
      createdAt: call.createdAt,
    };
  }

  handleInvite(
    ws: ServerWebSocket<WsData>,
    input: {
      callId: string;
      targetUserId: string;
      conversationId?: string;
      mediaType: "audio" | "video";
    },
  ): void {
    const callerUserId = ws.data.userId;
    const { callId, targetUserId, conversationId, mediaType } = input;

    if (targetUserId === callerUserId) {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "INVALID_CALL",
        message: "Cannot call yourself",
        ref: callId,
      });
      return;
    }

    if (this.calls.has(callId)) {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "CALL_EXISTS",
        message: "Call ID already active",
        ref: callId,
      });
      return;
    }

    const callerInfo = this.lookupUser(callerUserId);
    const calleeInfo = this.lookupUser(targetUserId);
    if (!callerInfo || !calleeInfo) {
      this.hub.sendFrame(ws, {
        type: "call.ended",
        callId,
        reason: "not_found",
        endedByUserId: targetUserId,
      });
      return;
    }

    if (this.isBlocked(callerUserId, targetUserId)) {
      this.hub.sendFrame(ws, {
        type: "call.ended",
        callId,
        reason: "blocked",
        endedByUserId: targetUserId,
      });
      return;
    }

    if (this.userActiveCall.has(callerUserId)) {
      this.hub.sendFrame(ws, {
        type: "call.ended",
        callId,
        reason: "busy",
        endedByUserId: callerUserId,
      });
      return;
    }

    if (this.userActiveCall.has(targetUserId)) {
      const now = Date.now();
      this.emitCallLog({
        callId,
        conversationId: conversationId ?? null,
        callerId: callerUserId,
        calleeId: targetUserId,
        mediaType,
        outcome: "busy",
        durationSeconds: 0,
        startedAt: now,
        answeredAt: null,
        endedAt: now,
      });
      this.hub.sendFrame(ws, {
        type: "call.declined",
        callId,
        reason: "busy",
      });
      return;
    }

    const call: ActiveCall = {
      callId,
      conversationId: conversationId ?? null,
      mediaType,
      callerUserId,
      callerDeviceId: ws.data.deviceId,
      callerInfo,
      calleeUserId: targetUserId,
      calleeDeviceId: null,
      state: "ringing",
      createdAt: Date.now(),
      answeredAt: null,
      ringTimer: null,
    };

    call.ringTimer = setTimeout(() => {
      const current = this.calls.get(callId);
      if (!current || current.state !== "ringing") return;
      this.removeCall(current);
      this.finalizeOneToOneCall(current, "timeout");
      this.hub.broadcastToUsers([current.callerUserId, current.calleeUserId], {
        type: "call.ended",
        callId: current.callId,
        reason: "timeout",
        endedByUserId: current.calleeUserId,
      });
    }, this.ringTimeoutMs);

    if (typeof call.ringTimer === "object" && "unref" in call.ringTimer) {
      call.ringTimer.unref();
    }

    this.calls.set(callId, call);
    this.userActiveCall.set(callerUserId, callId);
    this.userActiveCall.set(targetUserId, callId);

    // Deliver to BOTH foreground and background call-service sockets.
    const calleeReachable = this.hub.hasAnyConnection(targetUserId);
    if (calleeReachable) {
      this.hub.sendToUser(targetUserId, this.buildIncomingFrame(call));
    }

    this.hub.sendFrame(ws, {
      type: "call.ringing",
      callId,
      calleeOnline: calleeReachable,
    });
  }

  handleUserConnected(ws: ServerWebSocket<WsData>): void {
    const activeCallId = this.userActiveCall.get(ws.data.userId);
    if (activeCallId) {
      const call = this.calls.get(activeCallId);
      if (call && call.state === "ringing" && call.calleeUserId === ws.data.userId) {
        this.hub.sendFrame(ws, this.buildIncomingFrame(call));
      }
    }

    // Replay any pending conference / add-participant ring within 45s TTL.
    for (const room of this.groupCallsById.values()) {
      const invite = room.pendingInvites.get(ws.data.userId);
      if (!invite || room.participants.has(ws.data.userId)) continue;
      this.hub.sendFrame(ws, {
        type: "group_call.ring",
        callId: room.callId,
        conversationId: room.conversationId,
        groupTitle: room.groupTitle,
        mediaType: room.mediaType,
        startedBy: invite.startedBy,
        participants: Array.from(room.participants.values()),
      });
    }
  }

  handleAccept(ws: ServerWebSocket<WsData>, callId: string): void {
    const call = this.calls.get(callId);
    if (!call) {
      this.hub.sendFrame(ws, {
        type: "call.ended",
        callId,
        reason: "not_found",
        endedByUserId: ws.data.userId,
      });
      return;
    }

    if (call.calleeUserId !== ws.data.userId) {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "FORBIDDEN",
        message: "Only the callee can accept this call",
        ref: callId,
      });
      return;
    }

    if (call.state !== "ringing") {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "INVALID_STATE",
        message: "Call is no longer ringing",
        ref: callId,
      });
      return;
    }

    if (call.ringTimer !== null) {
      clearTimeout(call.ringTimer);
      call.ringTimer = null;
    }
    call.state = "active";
    call.answeredAt = Date.now();
    call.calleeDeviceId = ws.data.deviceId;

    this.hub.sendToUser(call.callerUserId, {
      type: "call.accepted",
      callId: call.callId,
      acceptedByUserId: ws.data.userId,
      acceptedByDeviceId: ws.data.deviceId,
    });

    // Notify callee's other connected devices so they dismiss the ring screen.
    this.hub.sendToUser(
      call.calleeUserId,
      {
        type: "call.ended",
        callId: call.callId,
        reason: "answered_elsewhere",
        endedByUserId: ws.data.userId,
      },
      ws,
    );
  }

  handleDecline(ws: ServerWebSocket<WsData>, callId: string, reason = "declined"): void {
    const call = this.calls.get(callId);
    if (!call) return;

    if (call.calleeUserId !== ws.data.userId) {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "FORBIDDEN",
        message: "Only the callee can decline this call",
        ref: callId,
      });
      return;
    }

    if (call.state !== "ringing") {
      this.handleEnd(ws, callId, reason);
      return;
    }

    this.removeCall(call);
    this.finalizeOneToOneCall(call, reason);
    this.hub.broadcastToUsers([call.callerUserId, call.calleeUserId], {
      type: "call.declined",
      callId: call.callId,
      reason,
    });
  }

  handleEnd(ws: ServerWebSocket<WsData>, callId: string, reason = "hangup"): void {
    const call = this.calls.get(callId);
    if (!call) return;

    if (call.callerUserId !== ws.data.userId && call.calleeUserId !== ws.data.userId) {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "FORBIDDEN",
        message: "Not a participant in this call",
        ref: callId,
      });
      return;
    }

    this.removeCall(call);
    this.finalizeOneToOneCall(call, reason);
    this.hub.broadcastToUsers([call.callerUserId, call.calleeUserId], {
      type: "call.ended",
      callId: call.callId,
      reason,
      endedByUserId: ws.data.userId,
    });
  }

  handleOffer(
    ws: ServerWebSocket<WsData>,
    input: { callId: string; sdp: string; sdpType: string },
  ): void {
    const call = this.calls.get(input.callId);
    if (!call || (call.callerUserId !== ws.data.userId && call.calleeUserId !== ws.data.userId)) {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "FORBIDDEN",
        message: "Not a participant in this call",
        ref: input.callId,
      });
      return;
    }
    if (call.state !== "active") {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "INVALID_STATE",
        message: "Call must be accepted before exchanging SDP offers",
        ref: input.callId,
      });
      return;
    }

    const peerUserId = call.callerUserId === ws.data.userId ? call.calleeUserId : call.callerUserId;
    this.hub.sendToUser(peerUserId, {
      type: "call.offer",
      callId: call.callId,
      fromUserId: ws.data.userId,
      sdp: input.sdp,
      sdpType: input.sdpType,
    });
  }

  handleAnswer(
    ws: ServerWebSocket<WsData>,
    input: { callId: string; sdp: string; sdpType: string },
  ): void {
    const call = this.calls.get(input.callId);
    if (!call || (call.callerUserId !== ws.data.userId && call.calleeUserId !== ws.data.userId)) {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "FORBIDDEN",
        message: "Not a participant in this call",
        ref: input.callId,
      });
      return;
    }
    if (call.state !== "active") {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "INVALID_STATE",
        message: "Call must be accepted before exchanging SDP answers",
        ref: input.callId,
      });
      return;
    }

    const peerUserId = call.callerUserId === ws.data.userId ? call.calleeUserId : call.callerUserId;
    this.hub.sendToUser(peerUserId, {
      type: "call.answer",
      callId: call.callId,
      fromUserId: ws.data.userId,
      sdp: input.sdp,
      sdpType: input.sdpType,
    });
  }

  handleIce(
    ws: ServerWebSocket<WsData>,
    input: {
      callId: string;
      candidate: string;
      sdpMid?: string | null;
      sdpMLineIndex?: number | null;
    },
  ): void {
    const call = this.calls.get(input.callId);
    if (!call || (call.callerUserId !== ws.data.userId && call.calleeUserId !== ws.data.userId)) {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "FORBIDDEN",
        message: "Not a participant in this call",
        ref: input.callId,
      });
      return;
    }
    if (call.state !== "active") {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "INVALID_STATE",
        message: "Call must be accepted before exchanging ICE candidates",
        ref: input.callId,
      });
      return;
    }

    const peerUserId = call.callerUserId === ws.data.userId ? call.calleeUserId : call.callerUserId;
    this.hub.sendToUser(peerUserId, {
      type: "call.ice",
      callId: call.callId,
      fromUserId: ws.data.userId,
      candidate: input.candidate,
      sdpMid: input.sdpMid ?? null,
      sdpMLineIndex: input.sdpMLineIndex ?? null,
    });
  }

  handleVideoUpgradeRequest(ws: ServerWebSocket<WsData>, callId: string): void {
    const call = this.calls.get(callId);
    if (!call || (call.callerUserId !== ws.data.userId && call.calleeUserId !== ws.data.userId)) {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "FORBIDDEN",
        message: "Not a participant in this call",
        ref: callId,
      });
      return;
    }
    if (call.state !== "active") {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "INVALID_STATE",
        message: "Call must be active to upgrade to video",
        ref: callId,
      });
      return;
    }

    const peerUserId = call.callerUserId === ws.data.userId ? call.calleeUserId : call.callerUserId;
    this.hub.sendToUser(peerUserId, {
      type: "call.video_upgrade_request",
      callId: call.callId,
      fromUserId: ws.data.userId,
    });
  }

  handleVideoUpgradeResponse(
    ws: ServerWebSocket<WsData>,
    callId: string,
    accepted: boolean,
  ): void {
    const call = this.calls.get(callId);
    if (!call || (call.callerUserId !== ws.data.userId && call.calleeUserId !== ws.data.userId)) {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "FORBIDDEN",
        message: "Not a participant in this call",
        ref: callId,
      });
      return;
    }
    if (call.state !== "active") {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "INVALID_STATE",
        message: "Call must be active to respond to video upgrade",
        ref: callId,
      });
      return;
    }

    if (accepted) {
      call.mediaType = "video";
    }

    const peerUserId = call.callerUserId === ws.data.userId ? call.calleeUserId : call.callerUserId;
    this.hub.sendToUser(peerUserId, {
      type: "call.video_upgrade_response",
      callId: call.callId,
      fromUserId: ws.data.userId,
      accepted,
    });
  }

  private scheduleConferenceInvite(
    room: GroupCallRoom,
    targetUserId: string,
    startedBy: CallCallerInfo,
  ): void {
    const existing = room.pendingInvites.get(targetUserId);
    if (existing) {
      clearTimeout(existing.timer);
    }
    room.invitedUserIds.add(targetUserId);
    const timer = setTimeout(() => {
      room.pendingInvites.delete(targetUserId);
    }, this.ringTimeoutMs);
    if (typeof timer === "object" && "unref" in timer) {
      timer.unref();
    }
    room.pendingInvites.set(targetUserId, { startedBy, timer });

    this.hub.sendToUser(targetUserId, {
      type: "group_call.ring",
      callId: room.callId,
      conversationId: room.conversationId,
      groupTitle: room.isConference ? "Conference Call" : room.groupTitle,
      mediaType: room.mediaType,
      startedBy,
      participants: Array.from(room.participants.values()),
    });
  }

  private clearPendingInvite(room: GroupCallRoom, userId: string): void {
    const pending = room.pendingInvites.get(userId);
    if (pending) {
      clearTimeout(pending.timer);
      room.pendingInvites.delete(userId);
    }
  }

  private clearAllPendingInvites(room: GroupCallRoom): void {
    for (const pending of room.pendingInvites.values()) {
      clearTimeout(pending.timer);
    }
    room.pendingInvites.clear();
  }

  private canAccessRoom(room: GroupCallRoom, userId: string): boolean {
    if (room.participants.has(userId) || room.invitedUserIds.has(userId)) {
      return true;
    }
    if (room.isConference) {
      return false;
    }
    return this.isMember(room.conversationId, userId);
  }

  private getRoomNotifyIds(room: GroupCallRoom, extraUserId?: string): string[] {
    const ids = new Set<string>(room.participants.keys());
    if (room.isConference) {
      for (const invitedId of room.invitedUserIds) {
        ids.add(invitedId);
      }
    } else {
      for (const memberId of this.getMemberIds(room.conversationId)) {
        ids.add(memberId);
      }
    }
    if (extraUserId) {
      ids.add(extraUserId);
    }
    return Array.from(ids);
  }

  handleAddParticipant(
    ws: ServerWebSocket<WsData>,
    callId: string,
    targetUserId: string,
  ): void {
    const actorUserId = ws.data.userId;
    if (targetUserId === actorUserId) {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "INVALID_CALL",
        message: "Cannot add yourself to the call",
        ref: callId,
      });
      return;
    }

    const actorInfo = this.lookupUser(actorUserId);
    const targetInfo = this.lookupUser(targetUserId);
    if (!actorInfo || !targetInfo) {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "USER_NOT_FOUND",
        message: "Target user not found",
        ref: callId,
      });
      return;
    }

    if (this.isBlocked(actorUserId, targetUserId)) {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "BLOCKED",
        message: "Cannot add a blocked user to the call",
        ref: callId,
      });
      return;
    }

    // Case 1: Promote an active 1:1 call into a multi-party conference room.
    const oneToOne = this.calls.get(callId);
    if (oneToOne) {
      if (oneToOne.callerUserId !== actorUserId && oneToOne.calleeUserId !== actorUserId) {
        this.hub.sendFrame(ws, {
          type: "error",
          code: "FORBIDDEN",
          message: "Not a participant in this call",
          ref: callId,
        });
        return;
      }
      if (oneToOne.state !== "active") {
        this.hub.sendFrame(ws, {
          type: "error",
          code: "INVALID_STATE",
          message: "Call must be active before adding participants",
          ref: callId,
        });
        return;
      }
      if (targetUserId === oneToOne.callerUserId || targetUserId === oneToOne.calleeUserId) {
        this.hub.sendFrame(ws, {
          type: "error",
          code: "ALREADY_IN_CALL",
          message: "User is already in this call",
          ref: callId,
        });
        return;
      }

      const calleeInfo = this.lookupUser(oneToOne.calleeUserId);
      if (!calleeInfo) {
        this.hub.sendFrame(ws, {
          type: "error",
          code: "USER_NOT_FOUND",
          message: "Existing call participant not found",
          ref: callId,
        });
        return;
      }

      const confConversationId = oneToOne.conversationId ?? `conf_${oneToOne.callId}`;
      const room: GroupCallRoom = {
        callId: oneToOne.callId,
        conversationId: confConversationId,
        groupTitle: "Conference Call",
        mediaType: oneToOne.mediaType,
        startedBy: actorInfo,
        participants: new Map([
          [oneToOne.callerUserId, this.toParticipant(oneToOne.callerInfo)],
          [oneToOne.calleeUserId, this.toParticipant(calleeInfo)],
        ]),
        invitedUserIds: new Set([targetUserId]),
        pendingInvites: new Map(),
        isConference: true,
        createdAt: Date.now(),
      };

      this.removeCall(oneToOne);
      this.groupCallsById.set(room.callId, room);
      this.userActiveGroupCall.set(oneToOne.callerUserId, room.callId);
      this.userActiveGroupCall.set(oneToOne.calleeUserId, room.callId);

      const participantList = Array.from(room.participants.values());
      this.hub.broadcastToUsers([oneToOne.callerUserId, oneToOne.calleeUserId], {
        type: "call.promoted_to_conference",
        callId: room.callId,
        conversationId: room.conversationId,
        mediaType: room.mediaType,
        participants: participantList,
      });

      this.scheduleConferenceInvite(room, targetUserId, actorInfo);
      return;
    }

    // Case 2: Invite a new user into an existing group or conference call.
    const room = this.groupCallsById.get(callId);
    if (!room) {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "CALL_NOT_FOUND",
        message: "Active call not found",
        ref: callId,
      });
      return;
    }
    if (!room.participants.has(actorUserId)) {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "FORBIDDEN",
        message: "Not an active participant in this call",
        ref: callId,
      });
      return;
    }
    if (room.participants.has(targetUserId)) {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "ALREADY_IN_CALL",
        message: "User is already in this call",
        ref: callId,
      });
      return;
    }

    this.scheduleConferenceInvite(room, targetUserId, actorInfo);
  }

  private toParticipant(info: CallCallerInfo): GroupCallParticipant {
    return {
      userId: info.id,
      username: info.username,
      displayName: info.displayName,
      avatarUrl: info.avatarUrl,
    };
  }

  getActiveGroupCall(conversationId: string): ActiveGroupCallSummary | null {
    const callId = this.groupCallByConv.get(conversationId);
    if (!callId) return null;
    const room = this.groupCallsById.get(callId);
    if (!room) return null;
    return {
      callId: room.callId,
      mediaType: room.mediaType,
      participantCount: room.participants.size,
    };
  }

  handleGroupCallStart(
    ws: ServerWebSocket<WsData>,
    input: { conversationId: string; mediaType: "audio" | "video" },
  ): void {
    const userId = ws.data.userId;
    const groupInfo = this.getGroupInfo(input.conversationId);
    if (!groupInfo) {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "CONVERSATION_NOT_FOUND",
        message: "Conversation not found",
        ref: input.conversationId,
      });
      return;
    }
    if (groupInfo.type !== "group") {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "NOT_A_GROUP",
        message: "Group calls are only available in group conversations",
        ref: input.conversationId,
      });
      return;
    }
    if (!this.isMember(input.conversationId, userId)) {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "FORBIDDEN",
        message: "Not a member of this group",
        ref: input.conversationId,
      });
      return;
    }

    // If a group call is already running in this conversation, join idempotently.
    const existingCallId = this.groupCallByConv.get(input.conversationId);
    if (existingCallId) {
      this.handleGroupCallJoin(ws, existingCallId);
      return;
    }

    const callerInfo = this.lookupUser(userId);
    if (!callerInfo) {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "USER_NOT_FOUND",
        message: "Caller user not found",
      });
      return;
    }

    const callId = ulid();
    const room: GroupCallRoom = {
      callId,
      conversationId: input.conversationId,
      groupTitle: groupInfo.title,
      mediaType: input.mediaType,
      startedBy: callerInfo,
      participants: new Map([[userId, this.toParticipant(callerInfo)]]),
      invitedUserIds: new Set(),
      pendingInvites: new Map(),
      isConference: false,
      createdAt: Date.now(),
    };

    this.groupCallsById.set(callId, room);
    this.groupCallByConv.set(input.conversationId, callId);
    this.userActiveGroupCall.set(userId, callId);

    const participantList = Array.from(room.participants.values());
    const memberIds = this.getMemberIds(input.conversationId);
    const otherMembers = memberIds.filter((id) => id !== userId);

    this.hub.sendToUser(userId, {
      type: "group_call.participants",
      callId,
      conversationId: input.conversationId,
      mediaType: room.mediaType,
      participants: participantList,
    });

    if (otherMembers.length > 0) {
      this.hub.broadcastToUsers(otherMembers, {
        type: "group_call.ring",
        callId,
        conversationId: input.conversationId,
        groupTitle: room.groupTitle,
        mediaType: room.mediaType,
        startedBy: room.startedBy,
        participants: participantList,
      });
    }
  }

  handleGroupCallJoin(ws: ServerWebSocket<WsData>, callId: string): void {
    const userId = ws.data.userId;
    const room = this.groupCallsById.get(callId);
    if (!room) {
      this.hub.sendFrame(ws, {
        type: "group_call.ended",
        callId,
        conversationId: "",
        reason: "not_found",
      });
      return;
    }
    if (!this.canAccessRoom(room, userId)) {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "FORBIDDEN",
        message: "Not a member of this group",
        ref: callId,
      });
      return;
    }

    const prevGroupCallId = this.userActiveGroupCall.get(userId);
    if (prevGroupCallId && prevGroupCallId !== callId) {
      this.removeUserFromGroupCall(userId, prevGroupCallId);
    }

    const userInfo = this.lookupUser(userId);
    if (!userInfo) return;

    this.clearPendingInvite(room, userId);
    room.participants.set(userId, this.toParticipant(userInfo));
    this.userActiveGroupCall.set(userId, callId);

    const notifyIds = this.getRoomNotifyIds(room);
    this.hub.broadcastToUsers(notifyIds, {
      type: "group_call.participants",
      callId: room.callId,
      conversationId: room.conversationId,
      mediaType: room.mediaType,
      participants: Array.from(room.participants.values()),
    });
  }

  private removeUserFromGroupCall(userId: string, callId: string): void {
    const room = this.groupCallsById.get(callId);
    if (!room) {
      if (this.userActiveGroupCall.get(userId) === callId) {
        this.userActiveGroupCall.delete(userId);
      }
      return;
    }

    const removed = room.participants.delete(userId);
    if (this.userActiveGroupCall.get(userId) === callId) {
      this.userActiveGroupCall.delete(userId);
    }
    if (!removed) return;

    const notifyIds = this.getRoomNotifyIds(room, userId);

    if (room.participants.size === 0) {
      this.clearAllPendingInvites(room);
      this.groupCallsById.delete(room.callId);
      if (this.groupCallByConv.get(room.conversationId) === room.callId) {
        this.groupCallByConv.delete(room.conversationId);
      }
      this.hub.broadcastToUsers(notifyIds, {
        type: "group_call.ended",
        callId: room.callId,
        conversationId: room.conversationId,
        reason: "empty",
      });
    } else {
      this.hub.broadcastToUsers(notifyIds, {
        type: "group_call.participants",
        callId: room.callId,
        conversationId: room.conversationId,
        mediaType: room.mediaType,
        participants: Array.from(room.participants.values()),
      });
    }
  }

  handleGroupCallLeave(ws: ServerWebSocket<WsData>, callId: string): void {
    const room = this.groupCallsById.get(callId);
    if (!room) return;
    if (!this.canAccessRoom(room, ws.data.userId)) {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "FORBIDDEN",
        message: "Not a member of this group call",
        ref: callId,
      });
      return;
    }
    this.removeUserFromGroupCall(ws.data.userId, callId);
  }

  private relayGroupSignal(
    ws: ServerWebSocket<WsData>,
    callId: string,
    targetUserId: string,
    frame: Record<string, unknown>,
  ): void {
    const room = this.groupCallsById.get(callId);
    if (
      !room ||
      !this.canAccessRoom(room, ws.data.userId) ||
      !room.participants.has(ws.data.userId) ||
      !room.participants.has(targetUserId)
    ) {
      this.hub.sendFrame(ws, {
        type: "error",
        code: "FORBIDDEN",
        message: "Not an active participant in this group call",
        ref: callId,
      });
      return;
    }
    this.hub.sendToUser(targetUserId, frame);
  }

  handleGroupCallOffer(
    ws: ServerWebSocket<WsData>,
    input: { callId: string; targetUserId: string; sdp: string; sdpType: string },
  ): void {
    this.relayGroupSignal(ws, input.callId, input.targetUserId, {
      type: "group_call.offer",
      callId: input.callId,
      fromUserId: ws.data.userId,
      sdp: input.sdp,
      sdpType: input.sdpType,
    });
  }

  handleGroupCallAnswer(
    ws: ServerWebSocket<WsData>,
    input: { callId: string; targetUserId: string; sdp: string; sdpType: string },
  ): void {
    this.relayGroupSignal(ws, input.callId, input.targetUserId, {
      type: "group_call.answer",
      callId: input.callId,
      fromUserId: ws.data.userId,
      sdp: input.sdp,
      sdpType: input.sdpType,
    });
  }

  handleGroupCallIce(
    ws: ServerWebSocket<WsData>,
    input: {
      callId: string;
      targetUserId: string;
      candidate: string;
      sdpMid?: string | null;
      sdpMLineIndex?: number | null;
    },
  ): void {
    this.relayGroupSignal(ws, input.callId, input.targetUserId, {
      type: "group_call.ice",
      callId: input.callId,
      fromUserId: ws.data.userId,
      candidate: input.candidate,
      sdpMid: input.sdpMid ?? null,
      sdpMLineIndex: input.sdpMLineIndex ?? null,
    });
  }

  handleUserOffline(userId: string): void {
    const activeGroupCallId = this.userActiveGroupCall.get(userId);
    if (activeGroupCallId) {
      this.removeUserFromGroupCall(userId, activeGroupCallId);
    }

    const activeCallId = this.userActiveCall.get(userId);
    if (!activeCallId) return;
    const call = this.calls.get(activeCallId);
    if (!call) {
      this.userActiveCall.delete(userId);
      return;
    }

    // Keep ringing calls alive when callee is offline so reconnects replay call.incoming.
    if (call.state === "ringing" && call.calleeUserId === userId) {
      return;
    }

    this.removeCall(call);
    this.finalizeOneToOneCall(call, "disconnected");
    const peerUserId = call.callerUserId === userId ? call.calleeUserId : call.callerUserId;
    this.hub.sendToUser(peerUserId, {
      type: "call.ended",
      callId: call.callId,
      reason: "disconnected",
      endedByUserId: userId,
    });
  }

  getActiveCallCount(): number {
    return this.calls.size;
  }

  getActiveGroupCallCount(): number {
    return this.groupCallsById.size;
  }

  stop(): void {
    for (const call of this.calls.values()) {
      if (call.ringTimer !== null) {
        clearTimeout(call.ringTimer);
        call.ringTimer = null;
      }
    }
    for (const room of this.groupCallsById.values()) {
      this.clearAllPendingInvites(room);
    }
    this.calls.clear();
    this.userActiveCall.clear();
    this.groupCallsById.clear();
    this.groupCallByConv.clear();
    this.userActiveGroupCall.clear();
  }
}
