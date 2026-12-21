import type { ServerWebSocket } from "bun";
import { eq } from "drizzle-orm";
import { db } from "../db/client";
import { users } from "../db/schema/index";
import { isBlockedBetween } from "../modules/chat/service";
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
  ringTimer: ReturnType<typeof setTimeout> | null;
}

export interface CallManagerOptions {
  ringTimeoutMs?: number;
  isBlocked?: (userA: string, userB: string) => boolean;
  lookupUser?: (userId: string) => CallCallerInfo | null;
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

export class CallManager {
  private readonly calls = new Map<string, ActiveCall>();
  private readonly userActiveCall = new Map<string, string>();
  private readonly ringTimeoutMs: number;
  private readonly isBlocked: (userA: string, userB: string) => boolean;
  private readonly lookupUser: (userId: string) => CallCallerInfo | null;

  constructor(
    private readonly hub: WsHub,
    options: CallManagerOptions = {},
  ) {
    this.ringTimeoutMs = options.ringTimeoutMs ?? DEFAULT_RING_TIMEOUT_MS;
    this.isBlocked = options.isBlocked ?? isBlockedBetween;
    this.lookupUser = options.lookupUser ?? defaultLookupUser;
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
      ringTimer: null,
    };

    call.ringTimer = setTimeout(() => {
      const current = this.calls.get(callId);
      if (!current || current.state !== "ringing") return;
      this.removeCall(current);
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

    const calleeOnline = this.hub.isOnline(targetUserId);
    if (calleeOnline) {
      this.hub.sendToUser(targetUserId, this.buildIncomingFrame(call));
    }

    this.hub.sendFrame(ws, {
      type: "call.ringing",
      callId,
      calleeOnline,
    });
  }

  handleUserConnected(ws: ServerWebSocket<WsData>): void {
    const activeCallId = this.userActiveCall.get(ws.data.userId);
    if (!activeCallId) return;
    const call = this.calls.get(activeCallId);
    if (!call || call.state !== "ringing" || call.calleeUserId !== ws.data.userId) return;
    this.hub.sendFrame(ws, this.buildIncomingFrame(call));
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

  handleUserOffline(userId: string): void {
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

  stop(): void {
    for (const call of this.calls.values()) {
      if (call.ringTimer !== null) {
        clearTimeout(call.ringTimer);
        call.ringTimer = null;
      }
    }
    this.calls.clear();
    this.userActiveCall.clear();
  }
}
