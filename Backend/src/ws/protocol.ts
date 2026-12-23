import { z } from "zod";

export const messageKindSchema = z.enum([
  "text",
  "media",
  "voice",
  "snap",
  "system",
  "file",
  "video",
  "location",
  "gif",
  "call",
]);

export const receiptStatusSchema = z.enum([
  "delivered",
  "read",
  "opened",
  "screenshotted",
]);

export const msgSendFrameSchema = z.object({
  type: z.literal("msg.send"),
  clientTempId: z.string().min(1).max(128).optional(),
  conversationId: z.string().min(1).max(128),
  kind: messageKindSchema.default("text"),
  ciphertext: z.string().min(1).max(65_536),
  nonce: z.string().min(1).max(512),
  ephemeralPubKey: z.string().min(1).max(512).optional(),
  mediaId: z.string().min(1).max(128).optional(),
  replyToId: z.string().min(1).max(128).optional(),
  expiresAt: z.number().int().positive().optional(),
  viewOnce: z.boolean().optional(),
  maxViews: z.number().int().min(1).max(10).optional(),
});

export const msgAckFrameSchema = z.object({
  type: z.literal("msg.ack"),
  messageId: z.string().min(1).max(128),
  conversationId: z.string().min(1).max(128).optional(),
  status: receiptStatusSchema,
});

export const typingStartFrameSchema = z.object({
  type: z.literal("typing.start"),
  conversationId: z.string().min(1).max(128),
});

export const typingStopFrameSchema = z.object({
  type: z.literal("typing.stop"),
  conversationId: z.string().min(1).max(128),
});

export const presenceSubscribeFrameSchema = z.object({
  type: z.literal("presence.subscribe"),
  userIds: z.array(z.string().min(1).max(128)).max(200),
});

export const pingFrameSchema = z.object({
  type: z.literal("ping"),
  ts: z.number().int().optional(),
});

export const callMediaTypeSchema = z.enum(["audio", "video"]);

export const callInviteFrameSchema = z.object({
  type: z.literal("call.invite"),
  callId: z.string().min(1).max(128),
  targetUserId: z.string().min(1).max(128),
  conversationId: z.string().min(1).max(128).optional(),
  mediaType: callMediaTypeSchema,
});

export const callAcceptFrameSchema = z.object({
  type: z.literal("call.accept"),
  callId: z.string().min(1).max(128),
});

export const callDeclineFrameSchema = z.object({
  type: z.literal("call.decline"),
  callId: z.string().min(1).max(128),
  reason: z.string().min(1).max(64).optional(),
});

export const callEndFrameSchema = z.object({
  type: z.literal("call.end"),
  callId: z.string().min(1).max(128),
  reason: z.string().min(1).max(64).optional(),
});

export const callOfferFrameSchema = z.object({
  type: z.literal("call.offer"),
  callId: z.string().min(1).max(128),
  sdp: z.string().min(1).max(65_536),
  sdpType: z.string().min(1).max(32),
});

export const callAnswerFrameSchema = z.object({
  type: z.literal("call.answer"),
  callId: z.string().min(1).max(128),
  sdp: z.string().min(1).max(65_536),
  sdpType: z.string().min(1).max(32),
});

export const callIceFrameSchema = z.object({
  type: z.literal("call.ice"),
  callId: z.string().min(1).max(128),
  candidate: z.string().min(1).max(4096),
  sdpMid: z.string().max(128).nullable().optional(),
  sdpMLineIndex: z.number().int().min(0).max(100).nullable().optional(),
});

export const callVideoUpgradeRequestFrameSchema = z.object({
  type: z.literal("call.video_upgrade_request"),
  callId: z.string().min(1).max(128),
});

export const callVideoUpgradeResponseFrameSchema = z.object({
  type: z.literal("call.video_upgrade_response"),
  callId: z.string().min(1).max(128),
  accepted: z.boolean(),
});

export const callAddParticipantFrameSchema = z.object({
  type: z.literal("call.add_participant"),
  callId: z.string().min(1).max(128),
  targetUserId: z.string().min(1).max(128),
});

export const groupCallStartFrameSchema = z.object({
  type: z.literal("group_call.start"),
  conversationId: z.string().min(1).max(128),
  mediaType: callMediaTypeSchema,
});

export const groupCallJoinFrameSchema = z.object({
  type: z.literal("group_call.join"),
  callId: z.string().min(1).max(128),
});

export const groupCallLeaveFrameSchema = z.object({
  type: z.literal("group_call.leave"),
  callId: z.string().min(1).max(128),
});

export const groupCallOfferFrameSchema = z.object({
  type: z.literal("group_call.offer"),
  callId: z.string().min(1).max(128),
  targetUserId: z.string().min(1).max(128),
  sdp: z.string().min(1).max(65_536),
  sdpType: z.string().min(1).max(32),
});

export const groupCallAnswerFrameSchema = z.object({
  type: z.literal("group_call.answer"),
  callId: z.string().min(1).max(128),
  targetUserId: z.string().min(1).max(128),
  sdp: z.string().min(1).max(65_536),
  sdpType: z.string().min(1).max(32),
});

export const groupCallIceFrameSchema = z.object({
  type: z.literal("group_call.ice"),
  callId: z.string().min(1).max(128),
  targetUserId: z.string().min(1).max(128),
  candidate: z.string().min(1).max(4096),
  sdpMid: z.string().max(128).nullable().optional(),
  sdpMLineIndex: z.number().int().min(0).max(100).nullable().optional(),
});

export const clientFrameSchema = z.discriminatedUnion("type", [
  msgSendFrameSchema,
  msgAckFrameSchema,
  typingStartFrameSchema,
  typingStopFrameSchema,
  presenceSubscribeFrameSchema,
  pingFrameSchema,
  callInviteFrameSchema,
  callAcceptFrameSchema,
  callDeclineFrameSchema,
  callEndFrameSchema,
  callOfferFrameSchema,
  callAnswerFrameSchema,
  callIceFrameSchema,
  callVideoUpgradeRequestFrameSchema,
  callVideoUpgradeResponseFrameSchema,
  callAddParticipantFrameSchema,
  groupCallStartFrameSchema,
  groupCallJoinFrameSchema,
  groupCallLeaveFrameSchema,
  groupCallOfferFrameSchema,
  groupCallAnswerFrameSchema,
  groupCallIceFrameSchema,
]);

export type ClientFrame = z.infer<typeof clientFrameSchema>;
export type MsgSendFrame = z.infer<typeof msgSendFrameSchema>;
export type MsgAckFrame = z.infer<typeof msgAckFrameSchema>;
export type MessageKind = z.infer<typeof messageKindSchema>;
export type ReceiptStatus = z.infer<typeof receiptStatusSchema>;

export const messagePayloadSchema = z.object({
  id: z.string(),
  conversationId: z.string(),
  senderId: z.string(),
  kind: messageKindSchema,
  ciphertext: z.string(),
  nonce: z.string(),
  ephemeralPubKey: z.string().nullable(),
  mediaId: z.string().nullable(),
  replyToId: z.string().nullable(),
  expiresAt: z.number().int().nullable(),
  editedAt: z.number().int().nullable().optional(),
  deletedAt: z.number().int().nullable().optional(),
  createdAt: z.number().int(),
  clientTempId: z.string().optional(),
});

export const msgNewServerFrameSchema = z.object({
  type: z.literal("msg.new"),
  message: messagePayloadSchema,
});

export const msgAckServerFrameSchema = z.object({
  type: z.literal("msg.ack"),
  messageId: z.string(),
  conversationId: z.string(),
  userId: z.string(),
  status: receiptStatusSchema,
  updatedAt: z.number().int(),
  clientTempId: z.string().optional(),
});

export const typingServerFrameSchema = z.object({
  type: z.literal("typing"),
  conversationId: z.string(),
  userId: z.string(),
  isTyping: z.boolean(),
  ts: z.number().int(),
});

export const presenceServerFrameSchema = z.object({
  type: z.literal("presence"),
  userId: z.string(),
  online: z.boolean(),
  status: z.enum(["active", "offline"]),
  lastSeenAt: z.number().int().nullable(),
});

export const msgEditServerFrameSchema = z.object({
  type: z.literal("msg.edit"),
  conversationId: z.string(),
  messageId: z.string(),
  ciphertext: z.string(),
  nonce: z.string(),
  ephemeralPubKey: z.string().nullable(),
  editedAt: z.number().int(),
});

export const msgDeleteServerFrameSchema = z.object({
  type: z.literal("msg.delete"),
  conversationId: z.string(),
  messageId: z.string(),
  deletedAt: z.number().int(),
});

export const reactionServerFrameSchema = z.object({
  type: z.literal("msg.reaction"),
  conversationId: z.string(),
  messageId: z.string(),
  userId: z.string(),
  emoji: z.string(),
  action: z.enum(["added", "removed"]),
  ts: z.number().int(),
});

export const errorServerFrameSchema = z.object({
  type: z.literal("error"),
  code: z.string(),
  message: z.string(),
  ref: z.string().optional(),
});

export const pongServerFrameSchema = z.object({
  type: z.literal("pong"),
  ts: z.number().int(),
});

export const convUpdatedServerFrameSchema = z.object({
  type: z.literal("conv.updated"),
  conversationId: z.string(),
  reason: z.enum(["metadata", "members", "role"]),
  actorUserId: z.string(),
});

export const callIncomingServerFrameSchema = z.object({
  type: z.literal("call.incoming"),
  callId: z.string(),
  conversationId: z.string().nullable(),
  mediaType: callMediaTypeSchema,
  caller: z.object({
    id: z.string(),
    username: z.string(),
    displayName: z.string(),
    avatarUrl: z.string().nullable(),
  }),
  createdAt: z.number().int(),
});

export const callRingingServerFrameSchema = z.object({
  type: z.literal("call.ringing"),
  callId: z.string(),
  calleeOnline: z.boolean(),
});

export const callAcceptedServerFrameSchema = z.object({
  type: z.literal("call.accepted"),
  callId: z.string(),
  acceptedByUserId: z.string(),
  acceptedByDeviceId: z.string(),
});

export const callDeclinedServerFrameSchema = z.object({
  type: z.literal("call.declined"),
  callId: z.string(),
  reason: z.string(),
});

export const callEndedServerFrameSchema = z.object({
  type: z.literal("call.ended"),
  callId: z.string(),
  reason: z.string(),
  endedByUserId: z.string(),
});

export const callOfferServerFrameSchema = z.object({
  type: z.literal("call.offer"),
  callId: z.string(),
  fromUserId: z.string(),
  sdp: z.string(),
  sdpType: z.string(),
});

export const callAnswerServerFrameSchema = z.object({
  type: z.literal("call.answer"),
  callId: z.string(),
  fromUserId: z.string(),
  sdp: z.string(),
  sdpType: z.string(),
});

export const callIceServerFrameSchema = z.object({
  type: z.literal("call.ice"),
  callId: z.string(),
  fromUserId: z.string(),
  candidate: z.string(),
  sdpMid: z.string().nullable(),
  sdpMLineIndex: z.number().int().nullable(),
});

export const callVideoUpgradeRequestServerFrameSchema = z.object({
  type: z.literal("call.video_upgrade_request"),
  callId: z.string(),
  fromUserId: z.string(),
});

export const callVideoUpgradeResponseServerFrameSchema = z.object({
  type: z.literal("call.video_upgrade_response"),
  callId: z.string(),
  fromUserId: z.string(),
  accepted: z.boolean(),
});

export const groupCallParticipantSchema = z.object({
  userId: z.string(),
  username: z.string(),
  displayName: z.string(),
  avatarUrl: z.string().nullable(),
});

export const callPromotedToConferenceServerFrameSchema = z.object({
  type: z.literal("call.promoted_to_conference"),
  callId: z.string(),
  conversationId: z.string(),
  mediaType: callMediaTypeSchema,
  participants: z.array(groupCallParticipantSchema),
});

export const groupCallRingServerFrameSchema = z.object({
  type: z.literal("group_call.ring"),
  callId: z.string(),
  conversationId: z.string(),
  groupTitle: z.string(),
  mediaType: callMediaTypeSchema,
  startedBy: z.object({
    id: z.string(),
    username: z.string(),
    displayName: z.string(),
    avatarUrl: z.string().nullable(),
  }),
  participants: z.array(groupCallParticipantSchema),
});

export const groupCallParticipantsServerFrameSchema = z.object({
  type: z.literal("group_call.participants"),
  callId: z.string(),
  conversationId: z.string(),
  mediaType: callMediaTypeSchema,
  participants: z.array(groupCallParticipantSchema),
});

export const groupCallOfferServerFrameSchema = z.object({
  type: z.literal("group_call.offer"),
  callId: z.string(),
  fromUserId: z.string(),
  sdp: z.string(),
  sdpType: z.string(),
});

export const groupCallAnswerServerFrameSchema = z.object({
  type: z.literal("group_call.answer"),
  callId: z.string(),
  fromUserId: z.string(),
  sdp: z.string(),
  sdpType: z.string(),
});

export const groupCallIceServerFrameSchema = z.object({
  type: z.literal("group_call.ice"),
  callId: z.string(),
  fromUserId: z.string(),
  candidate: z.string(),
  sdpMid: z.string().nullable(),
  sdpMLineIndex: z.number().int().nullable(),
});

export const groupCallEndedServerFrameSchema = z.object({
  type: z.literal("group_call.ended"),
  callId: z.string(),
  conversationId: z.string(),
  reason: z.string(),
});

export const serverFrameSchema = z.discriminatedUnion("type", [
  msgNewServerFrameSchema,
  msgAckServerFrameSchema,
  msgEditServerFrameSchema,
  msgDeleteServerFrameSchema,
  typingServerFrameSchema,
  presenceServerFrameSchema,
  reactionServerFrameSchema,
  convUpdatedServerFrameSchema,
  callIncomingServerFrameSchema,
  callRingingServerFrameSchema,
  callAcceptedServerFrameSchema,
  callDeclinedServerFrameSchema,
  callEndedServerFrameSchema,
  callOfferServerFrameSchema,
  callAnswerServerFrameSchema,
  callIceServerFrameSchema,
  callVideoUpgradeRequestServerFrameSchema,
  callVideoUpgradeResponseServerFrameSchema,
  callPromotedToConferenceServerFrameSchema,
  groupCallRingServerFrameSchema,
  groupCallParticipantsServerFrameSchema,
  groupCallOfferServerFrameSchema,
  groupCallAnswerServerFrameSchema,
  groupCallIceServerFrameSchema,
  groupCallEndedServerFrameSchema,
  errorServerFrameSchema,
  pongServerFrameSchema,
]);

export type ServerFrame = z.infer<typeof serverFrameSchema>;
export type MessagePayload = z.infer<typeof messagePayloadSchema>;
