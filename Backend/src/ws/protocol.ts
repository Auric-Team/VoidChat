import { z } from "zod";

export const messageKindSchema = z.enum([
  "text",
  "media",
  "voice",
  "snap",
  "system",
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

export const clientFrameSchema = z.discriminatedUnion("type", [
  msgSendFrameSchema,
  msgAckFrameSchema,
  typingStartFrameSchema,
  typingStopFrameSchema,
  presenceSubscribeFrameSchema,
  pingFrameSchema,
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

export const serverFrameSchema = z.discriminatedUnion("type", [
  msgNewServerFrameSchema,
  msgAckServerFrameSchema,
  msgEditServerFrameSchema,
  msgDeleteServerFrameSchema,
  typingServerFrameSchema,
  presenceServerFrameSchema,
  reactionServerFrameSchema,
  errorServerFrameSchema,
  pongServerFrameSchema,
]);

export type ServerFrame = z.infer<typeof serverFrameSchema>;
export type MessagePayload = z.infer<typeof messagePayloadSchema>;
