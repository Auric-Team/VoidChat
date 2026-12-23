import { and, asc, desc, eq, gt, inArray, isNull, lte, ne, or } from "drizzle-orm";
import { ulid } from "ulid";
import { db, sqlite } from "../../db/client";
import {
  callLogs,
  conversationMembers,
  conversations,
  mediaObjects,
  messageReactions,
  messageReceipts,
  messages,
  relationships,
  snapsMeta,
  users,
} from "../../db/schema/index";
import { type WsHub, wsHub } from "../../ws/hub";
import type { MessageKind, MessagePayload, ReceiptStatus } from "../../ws/protocol";

const RECEIPT_RANK: Record<ReceiptStatus, number> = {
  delivered: 1,
  read: 2,
  opened: 3,
  screenshotted: 4,
};

export class ChatServiceError extends Error {
  constructor(
    readonly status: 400 | 403 | 404 | 409,
    readonly code: string,
    message: string,
  ) {
    super(message);
    this.name = "ChatServiceError";
  }
}

export function isConversationMember(conversationId: string, userId: string): boolean {
  const row = db
    .select({ userId: conversationMembers.userId })
    .from(conversationMembers)
    .where(
      and(
        eq(conversationMembers.conversationId, conversationId),
        eq(conversationMembers.userId, userId),
      ),
    )
    .get();
  return row !== undefined;
}

export function getConversationMemberIds(conversationId: string): string[] {
  const rows = db
    .select({ userId: conversationMembers.userId })
    .from(conversationMembers)
    .where(eq(conversationMembers.conversationId, conversationId))
    .all();
  return rows.map((r) => r.userId);
}

export function isBlockedBetween(userA: string, userB: string): boolean {
  const row = db
    .select({ userId: relationships.userId })
    .from(relationships)
    .where(
      and(
        eq(relationships.type, "block"),
        or(
          and(eq(relationships.userId, userA), eq(relationships.targetId, userB)),
          and(eq(relationships.userId, userB), eq(relationships.targetId, userA)),
        ),
      ),
    )
    .get();
  return row !== undefined;
}

export function getBlockedSetForUsers(userId: string, candidateIds: string[]): Set<string> {
  if (candidateIds.length === 0) return new Set();
  const rows = db
    .select({ userId: relationships.userId, targetId: relationships.targetId })
    .from(relationships)
    .where(
      and(
        eq(relationships.type, "block"),
        or(
          and(eq(relationships.userId, userId), inArray(relationships.targetId, candidateIds)),
          and(inArray(relationships.userId, candidateIds), eq(relationships.targetId, userId)),
        ),
      ),
    )
    .all();

  const blocked = new Set<string>();
  for (const row of rows) {
    if (row.userId !== userId) blocked.add(row.userId);
    if (row.targetId !== userId) blocked.add(row.targetId);
  }
  return blocked;
}

export function getPresenceRecipients(userId: string, hub: WsHub = wsHub): string[] {
  const convRows = db
    .select({ conversationId: conversationMembers.conversationId })
    .from(conversationMembers)
    .where(eq(conversationMembers.userId, userId))
    .all();

  const recipients = new Set<string>(hub.getPresenceSubscribers(userId));
  if (convRows.length > 0) {
    const convIds = convRows.map((r) => r.conversationId);
    const peerRows = db
      .select({ userId: conversationMembers.userId })
      .from(conversationMembers)
      .where(
        and(
          inArray(conversationMembers.conversationId, convIds),
          ne(conversationMembers.userId, userId),
        ),
      )
      .all();
    for (const peer of peerRows) {
      recipients.add(peer.userId);
    }
  }
  recipients.delete(userId);
  const candidateIds = Array.from(recipients);
  if (candidateIds.length === 0) return [];
  const blocked = getBlockedSetForUsers(userId, candidateIds);
  if (blocked.size === 0) return candidateIds;
  return candidateIds.filter((id) => !blocked.has(id));
}

export interface PersistMessageInput {
  conversationId: string;
  senderId: string;
  clientTempId?: string;
  kind: MessageKind;
  ciphertext: string;
  nonce: string;
  ephemeralPubKey?: string;
  mediaId?: string;
  replyToId?: string;
  expiresAt?: number;
  viewOnce?: boolean;
  maxViews?: number;
}

function toMessagePayload(
  row: typeof messages.$inferSelect,
  clientTempId?: string,
): MessagePayload {
  const base: MessagePayload = {
    id: row.id,
    conversationId: row.conversationId,
    senderId: row.senderId,
    kind: row.kind,
    ciphertext: row.ciphertext,
    nonce: row.nonce,
    ephemeralPubKey: row.ephemeralPubKey,
    mediaId: row.mediaId,
    replyToId: row.replyToId,
    expiresAt: row.expiresAt,
    editedAt: row.editedAt ?? null,
    deletedAt: row.deletedAt ?? null,
    createdAt: row.createdAt,
  };
  if (clientTempId) {
    base.clientTempId = clientTempId;
  }
  return base;
}

export function persistMessage(
  input: PersistMessageInput,
  hub: WsHub = wsHub,
): { message: MessagePayload; duplicate: boolean; memberIds: string[] } {
  const conversation = db
    .select()
    .from(conversations)
    .where(eq(conversations.id, input.conversationId))
    .get();
  if (!conversation) {
    throw new ChatServiceError(404, "CONVERSATION_NOT_FOUND", "Conversation not found");
  }

  if (!isConversationMember(input.conversationId, input.senderId)) {
    throw new ChatServiceError(403, "FORBIDDEN", "Not a member of this conversation");
  }

  if (conversation.type === "dm") {
    const memberIds = getConversationMemberIds(input.conversationId);
    const otherId = memberIds.find((id) => id !== input.senderId);
    if (otherId && isBlockedBetween(input.senderId, otherId)) {
      throw new ChatServiceError(403, "BLOCKED", "Messaging unavailable due to block");
    }
  }

  if (input.clientTempId) {
    const existing = db
      .select()
      .from(messages)
      .where(
        and(
          eq(messages.conversationId, input.conversationId),
          eq(messages.senderId, input.senderId),
          eq(messages.clientTempId, input.clientTempId),
        ),
      )
      .get();
    if (existing) {
      return {
        message: toMessagePayload(existing, input.clientTempId),
        duplicate: true,
        memberIds: getConversationMemberIds(input.conversationId),
      };
    }
  }

  if (input.mediaId) {
    const media = db
      .select({ id: mediaObjects.id, uploaderId: mediaObjects.uploaderId })
      .from(mediaObjects)
      .where(eq(mediaObjects.id, input.mediaId))
      .get();
    if (!media) {
      throw new ChatServiceError(404, "MEDIA_NOT_FOUND", "Referenced media not found");
    }
    if (media.uploaderId !== input.senderId) {
      throw new ChatServiceError(403, "FORBIDDEN", "Cannot attach another user's media object");
    }
  }

  if (input.replyToId) {
    const replied = db
      .select({ id: messages.id, conversationId: messages.conversationId })
      .from(messages)
      .where(eq(messages.id, input.replyToId))
      .get();
    if (!replied || replied.conversationId !== input.conversationId) {
      throw new ChatServiceError(400, "INVALID_REPLY_TARGET", "Reply target not in conversation");
    }
  }

  const now = Date.now();
  const messageId = ulid();
  let expiresAt: number | null = input.expiresAt ?? null;
  if (conversation.disappearSeconds && conversation.disappearSeconds > 0) {
    const convExpiry = now + conversation.disappearSeconds * 1000;
    expiresAt = expiresAt !== null ? Math.min(expiresAt, convExpiry) : convExpiry;
  }

  const created = sqlite.transaction(() => {
    db.insert(messages)
      .values({
        id: messageId,
        conversationId: input.conversationId,
        senderId: input.senderId,
        clientTempId: input.clientTempId ?? null,
        kind: input.kind,
        ciphertext: input.ciphertext,
        nonce: input.nonce,
        ephemeralPubKey: input.ephemeralPubKey ?? null,
        mediaId: input.mediaId ?? null,
        replyToId: input.replyToId ?? null,
        expiresAt,
        createdAt: now,
      })
      .run();

    if (input.kind === "snap") {
      db.insert(snapsMeta)
        .values({
          messageId,
          viewOnce: input.viewOnce ?? true,
          maxViews: input.maxViews ?? 1,
          viewCount: 0,
          burnedAt: null,
        })
        .run();
    }

    db.update(conversations)
      .set({ lastMessageAt: now })
      .where(eq(conversations.id, input.conversationId))
      .run();

    db.update(conversationMembers)
      .set({ lastReadMsgId: messageId })
      .where(
        and(
          eq(conversationMembers.conversationId, input.conversationId),
          eq(conversationMembers.userId, input.senderId),
        ),
      )
      .run();

    return db.select().from(messages).where(eq(messages.id, messageId)).get();
  })();

  if (!created) {
    throw new ChatServiceError(409, "INSERT_FAILED", "Failed to persist message");
  }

  const memberIds = getConversationMemberIds(input.conversationId);
  const senderPayload = toMessagePayload(created, input.clientTempId);
  const recipientPayload = toMessagePayload(created);

  hub.sendToUser(input.senderId, { type: "msg.new", message: senderPayload });
  const recipients = memberIds.filter((id) => id !== input.senderId);
  if (recipients.length > 0) {
    hub.broadcastToUsers(recipients, { type: "msg.new", message: recipientPayload });
  }

  return { message: senderPayload, duplicate: false, memberIds };
}

export function recordReceipt(
  userId: string,
  messageId: string,
  status: ReceiptStatus,
  hub: WsHub = wsHub,
): { messageId: string; conversationId: string; status: ReceiptStatus; updatedAt: number } {
  const msg = db
    .select({
      id: messages.id,
      conversationId: messages.conversationId,
      senderId: messages.senderId,
    })
    .from(messages)
    .where(eq(messages.id, messageId))
    .get();
  if (!msg) {
    throw new ChatServiceError(404, "MESSAGE_NOT_FOUND", "Message not found");
  }

  if (!isConversationMember(msg.conversationId, userId)) {
    throw new ChatServiceError(403, "FORBIDDEN", "Not a member of this conversation");
  }

  const now = Date.now();
  const existing = db
    .select({ status: messageReceipts.status, updatedAt: messageReceipts.updatedAt })
    .from(messageReceipts)
    .where(and(eq(messageReceipts.messageId, messageId), eq(messageReceipts.userId, userId)))
    .get();

  let effectiveStatus = status;
  if (existing && RECEIPT_RANK[existing.status] > RECEIPT_RANK[status]) {
    effectiveStatus = existing.status;
  }

  sqlite.transaction(() => {
    if (!existing) {
      db.insert(messageReceipts)
        .values({ messageId, userId, status: effectiveStatus, updatedAt: now })
        .run();
    } else if (RECEIPT_RANK[status] > RECEIPT_RANK[existing.status]) {
      db.update(messageReceipts)
        .set({ status: effectiveStatus, updatedAt: now })
        .where(and(eq(messageReceipts.messageId, messageId), eq(messageReceipts.userId, userId)))
        .run();
    }

    if (effectiveStatus === "read" || effectiveStatus === "opened") {
      const member = db
        .select({ lastReadMsgId: conversationMembers.lastReadMsgId })
        .from(conversationMembers)
        .where(
          and(
            eq(conversationMembers.conversationId, msg.conversationId),
            eq(conversationMembers.userId, userId),
          ),
        )
        .get();
      if (member && (!member.lastReadMsgId || member.lastReadMsgId < messageId)) {
        db.update(conversationMembers)
          .set({ lastReadMsgId: messageId })
          .where(
            and(
              eq(conversationMembers.conversationId, msg.conversationId),
              eq(conversationMembers.userId, userId),
            ),
          )
          .run();
      }
    }
  })();

  const memberIds = getConversationMemberIds(msg.conversationId);
  hub.broadcastToUsers(memberIds, {
    type: "msg.ack",
    messageId,
    conversationId: msg.conversationId,
    userId,
    status: effectiveStatus,
    updatedAt: now,
  });

  return { messageId, conversationId: msg.conversationId, status: effectiveStatus, updatedAt: now };
}

export function toggleReaction(
  userId: string,
  messageId: string,
  emoji: string,
  hub: WsHub = wsHub,
): {
  conversationId: string;
  messageId: string;
  userId: string;
  emoji: string;
  action: "added" | "removed";
  ts: number;
} {
  const msg = db
    .select({
      id: messages.id,
      conversationId: messages.conversationId,
      deletedAt: messages.deletedAt,
    })
    .from(messages)
    .where(eq(messages.id, messageId))
    .get();
  if (!msg) {
    throw new ChatServiceError(404, "MESSAGE_NOT_FOUND", "Message not found");
  }
  if (!isConversationMember(msg.conversationId, userId)) {
    throw new ChatServiceError(403, "FORBIDDEN", "Not a member of this conversation");
  }
  if (msg.deletedAt !== null) {
    throw new ChatServiceError(400, "MESSAGE_DELETED", "Cannot react to a deleted message");
  }

  const now = Date.now();
  const existing = db
    .select({ emoji: messageReactions.emoji })
    .from(messageReactions)
    .where(
      and(
        eq(messageReactions.messageId, messageId),
        eq(messageReactions.userId, userId),
        eq(messageReactions.emoji, emoji),
      ),
    )
    .get();

  let action: "added" | "removed";
  if (existing) {
    db.delete(messageReactions)
      .where(
        and(
          eq(messageReactions.messageId, messageId),
          eq(messageReactions.userId, userId),
          eq(messageReactions.emoji, emoji),
        ),
      )
      .run();
    action = "removed";
  } else {
    db.insert(messageReactions)
      .values({ messageId, userId, emoji, createdAt: now })
      .run();
    action = "added";
  }

  const memberIds = getConversationMemberIds(msg.conversationId);
  hub.broadcastToUsers(memberIds, {
    type: "msg.reaction",
    conversationId: msg.conversationId,
    messageId,
    userId,
    emoji,
    action,
    ts: now,
  });

  return {
    conversationId: msg.conversationId,
    messageId,
    userId,
    emoji,
    action,
    ts: now,
  };
}

export function markConversationRead(
  userId: string,
  conversationId: string,
  requestedMsgId?: string,
  hub: WsHub = wsHub,
): { conversationId: string; lastReadMsgId: string | null; markedCount: number } {
  const member = db
    .select({ lastReadMsgId: conversationMembers.lastReadMsgId })
    .from(conversationMembers)
    .where(
      and(
        eq(conversationMembers.conversationId, conversationId),
        eq(conversationMembers.userId, userId),
      ),
    )
    .get();
  if (!member) {
    throw new ChatServiceError(403, "FORBIDDEN", "Not a member of this conversation");
  }

  const now = Date.now();
  let targetMsgId: string | null = null;
  if (requestedMsgId) {
    const target = db
      .select({ id: messages.id, conversationId: messages.conversationId })
      .from(messages)
      .where(eq(messages.id, requestedMsgId))
      .get();
    if (!target || target.conversationId !== conversationId) {
      throw new ChatServiceError(404, "MESSAGE_NOT_FOUND", "Message not found in conversation");
    }
    targetMsgId = target.id;
  } else {
    const latest = db
      .select({ id: messages.id })
      .from(messages)
      .where(
        and(
          eq(messages.conversationId, conversationId),
          or(isNull(messages.expiresAt), gt(messages.expiresAt, now)),
        ),
      )
      .orderBy(desc(messages.id))
      .limit(1)
      .get();
    targetMsgId = latest?.id ?? null;
  }

  if (!targetMsgId) {
    return { conversationId, lastReadMsgId: member.lastReadMsgId, markedCount: 0 };
  }

  const prevLastRead = member.lastReadMsgId;
  const effectiveLastRead =
    prevLastRead && prevLastRead > targetMsgId ? prevLastRead : targetMsgId;

  const unreadFilters = [
    eq(messages.conversationId, conversationId),
    ne(messages.senderId, userId),
    lte(messages.id, effectiveLastRead),
    or(isNull(messages.expiresAt), gt(messages.expiresAt, now)),
  ];
  if (prevLastRead) {
    unreadFilters.push(gt(messages.id, prevLastRead));
  }

  const unreadMsgs = db
    .select({ id: messages.id })
    .from(messages)
    .where(and(...unreadFilters))
    .orderBy(desc(messages.id))
    .limit(500)
    .all();

  sqlite.transaction(() => {
    db.update(conversationMembers)
      .set({ lastReadMsgId: effectiveLastRead })
      .where(
        and(
          eq(conversationMembers.conversationId, conversationId),
          eq(conversationMembers.userId, userId),
        ),
      )
      .run();

    for (const m of unreadMsgs) {
      const existing = db
        .select({ status: messageReceipts.status })
        .from(messageReceipts)
        .where(and(eq(messageReceipts.messageId, m.id), eq(messageReceipts.userId, userId)))
        .get();
      if (!existing) {
        db.insert(messageReceipts)
          .values({ messageId: m.id, userId, status: "read", updatedAt: now })
          .run();
      } else if (RECEIPT_RANK[existing.status] < RECEIPT_RANK.read) {
        db.update(messageReceipts)
          .set({ status: "read", updatedAt: now })
          .where(and(eq(messageReceipts.messageId, m.id), eq(messageReceipts.userId, userId)))
          .run();
      }
    }
  })();

  if (unreadMsgs.length > 0 || !prevLastRead || effectiveLastRead > prevLastRead) {
    const memberIds = getConversationMemberIds(conversationId);
    hub.broadcastToUsers(memberIds, {
      type: "msg.ack",
      messageId: effectiveLastRead,
      conversationId,
      userId,
      status: "read",
      updatedAt: now,
    });
  }

  return {
    conversationId,
    lastReadMsgId: effectiveLastRead,
    markedCount: unreadMsgs.length,
  };
}

export function editMessage(
  userId: string,
  messageId: string,
  input: { ciphertext: string; nonce: string; ephemeralPubKey?: string },
  hub: WsHub = wsHub,
): {
  conversationId: string;
  messageId: string;
  ciphertext: string;
  nonce: string;
  ephemeralPubKey: string | null;
  editedAt: number;
} {
  const msg = db
    .select({
      id: messages.id,
      conversationId: messages.conversationId,
      senderId: messages.senderId,
      deletedAt: messages.deletedAt,
      ephemeralPubKey: messages.ephemeralPubKey,
    })
    .from(messages)
    .where(eq(messages.id, messageId))
    .get();
  if (!msg) {
    throw new ChatServiceError(404, "MESSAGE_NOT_FOUND", "Message not found");
  }
  if (!isConversationMember(msg.conversationId, userId) || msg.senderId !== userId) {
    throw new ChatServiceError(403, "FORBIDDEN", "Only the sender can edit this message");
  }
  if (msg.deletedAt !== null) {
    throw new ChatServiceError(400, "MESSAGE_DELETED", "Cannot edit a deleted message");
  }

  const editedAt = Date.now();
  const nextEphemeralPubKey = input.ephemeralPubKey ?? msg.ephemeralPubKey ?? null;

  db.update(messages)
    .set({
      ciphertext: input.ciphertext,
      nonce: input.nonce,
      ephemeralPubKey: nextEphemeralPubKey,
      editedAt,
    })
    .where(eq(messages.id, messageId))
    .run();

  const memberIds = getConversationMemberIds(msg.conversationId);
  hub.broadcastToUsers(memberIds, {
    type: "msg.edit",
    conversationId: msg.conversationId,
    messageId,
    ciphertext: input.ciphertext,
    nonce: input.nonce,
    ephemeralPubKey: nextEphemeralPubKey,
    editedAt,
  });

  return {
    conversationId: msg.conversationId,
    messageId,
    ciphertext: input.ciphertext,
    nonce: input.nonce,
    ephemeralPubKey: nextEphemeralPubKey,
    editedAt,
  };
}

export function deleteMessage(
  userId: string,
  messageId: string,
  hub: WsHub = wsHub,
): { conversationId: string; messageId: string; deletedAt: number } {
  const msg = db
    .select({
      id: messages.id,
      conversationId: messages.conversationId,
      senderId: messages.senderId,
      deletedAt: messages.deletedAt,
    })
    .from(messages)
    .where(eq(messages.id, messageId))
    .get();
  if (!msg) {
    throw new ChatServiceError(404, "MESSAGE_NOT_FOUND", "Message not found");
  }
  if (!isConversationMember(msg.conversationId, userId) || msg.senderId !== userId) {
    throw new ChatServiceError(403, "FORBIDDEN", "Only the sender can delete this message");
  }
  if (msg.deletedAt !== null) {
    return {
      conversationId: msg.conversationId,
      messageId,
      deletedAt: msg.deletedAt,
    };
  }

  const deletedAt = Date.now();
  db.update(messages)
    .set({
      ciphertext: "",
      nonce: "",
      ephemeralPubKey: "",
      mediaId: null,
      deletedAt,
    })
    .where(eq(messages.id, messageId))
    .run();

  const memberIds = getConversationMemberIds(msg.conversationId);
  hub.broadcastToUsers(memberIds, {
    type: "msg.delete",
    conversationId: msg.conversationId,
    messageId,
    deletedAt,
  });

  return {
    conversationId: msg.conversationId,
    messageId,
    deletedAt,
  };
}

export interface ActiveCallInfo {
  callId: string;
  mediaType: "audio" | "video";
  participantCount: number;
}

export function getConversationDetails(
  userId: string,
  conversationId: string,
  hub: WsHub = wsHub,
  getActiveGroupCall?: (conversationId: string) => ActiveCallInfo | null,
) {
  const conv = db
    .select({
      id: conversations.id,
      type: conversations.type,
      title: conversations.title,
      avatarUrl: conversations.avatarUrl,
      disappearSeconds: conversations.disappearSeconds,
      createdAt: conversations.createdAt,
    })
    .from(conversations)
    .where(eq(conversations.id, conversationId))
    .get();
  if (!conv) {
    throw new ChatServiceError(404, "CONVERSATION_NOT_FOUND", "Conversation not found");
  }

  const rows = db
    .select({
      userId: conversationMembers.userId,
      role: conversationMembers.role,
      joinedAt: conversationMembers.joinedAt,
      username: users.username,
      displayName: users.displayName,
      avatarUrl: users.avatarUrl,
      lastSeenAt: users.lastSeenAt,
      hideLastSeen: users.hideLastSeen,
    })
    .from(conversationMembers)
    .innerJoin(users, eq(users.id, conversationMembers.userId))
    .where(eq(conversationMembers.conversationId, conversationId))
    .orderBy(asc(conversationMembers.joinedAt), asc(conversationMembers.userId))
    .all();

  const myMembership = rows.find((r) => r.userId === userId);
  if (!myMembership) {
    throw new ChatServiceError(403, "FORBIDDEN", "Not a member of this conversation");
  }

  const activeCall =
    conv.type === "group" && getActiveGroupCall ? getActiveGroupCall(conversationId) : null;

  return {
    conversation: conv,
    myRole: myMembership.role,
    activeCall,
    members: rows.map((r) => {
      const isSelf = r.userId === userId;
      const masked = !isSelf && Boolean(r.hideLastSeen);
      return {
        userId: r.userId,
        username: r.username,
        displayName: r.displayName,
        avatarUrl: r.avatarUrl,
        role: r.role,
        joinedAt: r.joinedAt,
        online: masked ? false : hub.isOnline(r.userId),
        lastSeenAt: masked ? null : (r.lastSeenAt ?? null),
      };
    }),
  };
}

export function updateGroupMetadata(
  actorUserId: string,
  conversationId: string,
  patch: { title?: string; avatarUrl?: string | null },
  hub: WsHub = wsHub,
) {
  const conv = db
    .select({ id: conversations.id, type: conversations.type })
    .from(conversations)
    .where(eq(conversations.id, conversationId))
    .get();
  if (!conv) {
    throw new ChatServiceError(404, "CONVERSATION_NOT_FOUND", "Conversation not found");
  }
  if (conv.type !== "group") {
    throw new ChatServiceError(400, "NOT_A_GROUP", "Only group conversations can be updated");
  }

  const actor = db
    .select({ role: conversationMembers.role })
    .from(conversationMembers)
    .where(
      and(
        eq(conversationMembers.conversationId, conversationId),
        eq(conversationMembers.userId, actorUserId),
      ),
    )
    .get();
  if (!actor) {
    throw new ChatServiceError(403, "FORBIDDEN", "Not a member of this conversation");
  }
  if (actor.role !== "owner" && actor.role !== "admin") {
    throw new ChatServiceError(403, "FORBIDDEN", "Only group owners and admins can edit group details");
  }

  const updateFields: Partial<{ title: string; avatarUrl: string | null }> = {};
  if (patch.title !== undefined) updateFields.title = patch.title;
  if (patch.avatarUrl !== undefined) updateFields.avatarUrl = patch.avatarUrl;

  db.update(conversations).set(updateFields).where(eq(conversations.id, conversationId)).run();

  const memberIds = getConversationMemberIds(conversationId);
  hub.broadcastToUsers(memberIds, {
    type: "conv.updated",
    conversationId,
    reason: "metadata",
    actorUserId,
  });

  return getConversationDetails(actorUserId, conversationId, hub);
}

export function addGroupMembers(
  actorUserId: string,
  conversationId: string,
  userIds: string[],
  hub: WsHub = wsHub,
) {
  const conv = db
    .select({ id: conversations.id, type: conversations.type })
    .from(conversations)
    .where(eq(conversations.id, conversationId))
    .get();
  if (!conv) {
    throw new ChatServiceError(404, "CONVERSATION_NOT_FOUND", "Conversation not found");
  }
  if (conv.type !== "group") {
    throw new ChatServiceError(400, "NOT_A_GROUP", "Members can only be added to group chats");
  }

  const actor = db
    .select({ role: conversationMembers.role })
    .from(conversationMembers)
    .where(
      and(
        eq(conversationMembers.conversationId, conversationId),
        eq(conversationMembers.userId, actorUserId),
      ),
    )
    .get();
  if (!actor) {
    throw new ChatServiceError(403, "FORBIDDEN", "Not a member of this conversation");
  }
  if (actor.role !== "owner" && actor.role !== "admin") {
    throw new ChatServiceError(403, "FORBIDDEN", "Only group owners and admins can add members");
  }

  const uniqueIds = Array.from(new Set(userIds));
  const existingUsers = db
    .select({ id: users.id })
    .from(users)
    .where(inArray(users.id, uniqueIds))
    .all();
  if (existingUsers.length !== uniqueIds.length) {
    throw new ChatServiceError(400, "INVALID_MEMBER", "One or more users do not exist");
  }

  const blocked = getBlockedSetForUsers(actorUserId, uniqueIds);
  if (blocked.size > 0) {
    throw new ChatServiceError(403, "BLOCKED", "Cannot add blocked users to a group");
  }

  const now = Date.now();
  let addedCount = 0;
  sqlite.transaction(() => {
    for (const memberId of uniqueIds) {
      const inserted = db
        .insert(conversationMembers)
        .values({
          conversationId,
          userId: memberId,
          role: "member",
          mutedUntil: null,
          lastReadMsgId: null,
          joinedAt: now,
        })
        .onConflictDoNothing()
        .returning({ userId: conversationMembers.userId })
        .get();
      if (inserted) addedCount += 1;
    }
  })();

  const allMemberIds = getConversationMemberIds(conversationId);
  hub.broadcastToUsers(allMemberIds, {
    type: "conv.updated",
    conversationId,
    reason: "members",
    actorUserId,
  });

  return {
    addedCount,
    ...getConversationDetails(actorUserId, conversationId, hub),
  };
}

export function removeGroupMember(
  actorUserId: string,
  conversationId: string,
  targetUserId: string,
  hub: WsHub = wsHub,
) {
  const conv = db
    .select({ id: conversations.id, type: conversations.type })
    .from(conversations)
    .where(eq(conversations.id, conversationId))
    .get();
  if (!conv) {
    throw new ChatServiceError(404, "CONVERSATION_NOT_FOUND", "Conversation not found");
  }
  if (conv.type !== "group") {
    throw new ChatServiceError(400, "NOT_A_GROUP", "Cannot remove members from a DM conversation");
  }

  const actor = db
    .select({ role: conversationMembers.role })
    .from(conversationMembers)
    .where(
      and(
        eq(conversationMembers.conversationId, conversationId),
        eq(conversationMembers.userId, actorUserId),
      ),
    )
    .get();
  if (!actor) {
    throw new ChatServiceError(403, "FORBIDDEN", "Not a member of this conversation");
  }

  const target = db
    .select({ role: conversationMembers.role })
    .from(conversationMembers)
    .where(
      and(
        eq(conversationMembers.conversationId, conversationId),
        eq(conversationMembers.userId, targetUserId),
      ),
    )
    .get();
  if (!target) {
    throw new ChatServiceError(404, "MEMBER_NOT_FOUND", "Target user is not in this group");
  }

  const isSelfLeave = targetUserId === actorUserId;
  if (!isSelfLeave) {
    if (actor.role === "member") {
      throw new ChatServiceError(403, "FORBIDDEN", "Members cannot remove other users");
    }
    if (actor.role === "admin" && (target.role === "admin" || target.role === "owner")) {
      throw new ChatServiceError(
        403,
        "FORBIDDEN",
        "Admins cannot remove other admins or the group owner",
      );
    }
  }

  const beforeMemberIds = getConversationMemberIds(conversationId);
  let promotedOwnerId: string | null = null;

  sqlite.transaction(() => {
    db.delete(conversationMembers)
      .where(
        and(
          eq(conversationMembers.conversationId, conversationId),
          eq(conversationMembers.userId, targetUserId),
        ),
      )
      .run();

    if (target.role === "owner") {
      const remaining = db
        .select({
          userId: conversationMembers.userId,
          role: conversationMembers.role,
          joinedAt: conversationMembers.joinedAt,
        })
        .from(conversationMembers)
        .where(eq(conversationMembers.conversationId, conversationId))
        .orderBy(asc(conversationMembers.joinedAt), asc(conversationMembers.userId))
        .all();

      const nextOwner =
        remaining.find((r) => r.role === "admin") ?? remaining[0] ?? null;
      if (nextOwner) {
        db.update(conversationMembers)
          .set({ role: "owner" })
          .where(
            and(
              eq(conversationMembers.conversationId, conversationId),
              eq(conversationMembers.userId, nextOwner.userId),
            ),
          )
          .run();
        promotedOwnerId = nextOwner.userId;
      }
    }
  })();

  // Notify remaining members AND the removed/leaving user.
  const notifyIds = Array.from(new Set([...beforeMemberIds, targetUserId]));
  hub.broadcastToUsers(notifyIds, {
    type: "conv.updated",
    conversationId,
    reason: "members",
    actorUserId,
  });

  return {
    removed: true,
    conversationId,
    targetUserId,
    promotedOwnerId,
  };
}

export function updateGroupMemberRole(
  actorUserId: string,
  conversationId: string,
  targetUserId: string,
  newRole: "admin" | "member",
  hub: WsHub = wsHub,
) {
  const conv = db
    .select({ id: conversations.id, type: conversations.type })
    .from(conversations)
    .where(eq(conversations.id, conversationId))
    .get();
  if (!conv) {
    throw new ChatServiceError(404, "CONVERSATION_NOT_FOUND", "Conversation not found");
  }
  if (conv.type !== "group") {
    throw new ChatServiceError(400, "NOT_A_GROUP", "Roles only exist in group conversations");
  }

  const actor = db
    .select({ role: conversationMembers.role })
    .from(conversationMembers)
    .where(
      and(
        eq(conversationMembers.conversationId, conversationId),
        eq(conversationMembers.userId, actorUserId),
      ),
    )
    .get();
  if (!actor) {
    throw new ChatServiceError(403, "FORBIDDEN", "Not a member of this conversation");
  }

  const target = db
    .select({ role: conversationMembers.role })
    .from(conversationMembers)
    .where(
      and(
        eq(conversationMembers.conversationId, conversationId),
        eq(conversationMembers.userId, targetUserId),
      ),
    )
    .get();
  if (!target) {
    throw new ChatServiceError(404, "MEMBER_NOT_FOUND", "Target user is not in this group");
  }

  if (target.role === "owner") {
    throw new ChatServiceError(403, "FORBIDDEN", "Cannot modify the group owner's role");
  }
  if (actor.role === "member") {
    throw new ChatServiceError(403, "FORBIDDEN", "Members cannot change roles");
  }
  if (actor.role === "admin" && target.role === "admin" && newRole === "member") {
    throw new ChatServiceError(
      403,
      "FORBIDDEN",
      "Only the group owner can demote another admin",
    );
  }

  db.update(conversationMembers)
    .set({ role: newRole })
    .where(
      and(
        eq(conversationMembers.conversationId, conversationId),
        eq(conversationMembers.userId, targetUserId),
      ),
    )
    .run();

  const memberIds = getConversationMemberIds(conversationId);
  hub.broadcastToUsers(memberIds, {
    type: "conv.updated",
    conversationId,
    reason: "role",
    actorUserId,
  });

  return {
    updated: true,
    conversationId,
    targetUserId,
    role: newRole,
  };
}

export type CallLogOutcome = "completed" | "missed" | "declined" | "cancelled" | "busy";

export interface RecordCallLogInput {
  callId: string;
  conversationId?: string | null;
  callerId: string;
  calleeId: string;
  mediaType: "audio" | "video";
  outcome: CallLogOutcome;
  durationSeconds: number;
  startedAt: number;
  answeredAt?: number | null;
  endedAt: number;
}

export function recordCallLogAndTimelineMessage(
  input: RecordCallLogInput,
  hub: WsHub = wsHub,
): { inserted: boolean; logId?: string; message?: MessagePayload; conversationId?: string } {
  const durationSeconds = Math.max(0, Math.floor(input.durationSeconds));

  const result = sqlite.transaction(() => {
    // Resolve existing conversation or get-or-create canonical 1:1 DM.
    let resolvedConvId: string | null = null;
    if (input.conversationId && !input.conversationId.startsWith("conf_")) {
      const existingConv = db
        .select({ id: conversations.id })
        .from(conversations)
        .where(eq(conversations.id, input.conversationId))
        .get();
      if (existingConv) {
        resolvedConvId = existingConv.id;
      }
    }

    if (!resolvedConvId) {
      const dmKey = [input.callerId, input.calleeId].sort().join(":");
      const existingDm = db
        .select({ id: conversations.id })
        .from(conversations)
        .where(eq(conversations.dmKey, dmKey))
        .get();
      if (existingDm) {
        resolvedConvId = existingDm.id;
      } else {
        const newConvId = ulid();
        const now = input.endedAt;
        const insertedConv = db
          .insert(conversations)
          .values({
            id: newConvId,
            type: "dm",
            title: null,
            avatarUrl: null,
            dmKey,
            disappearSeconds: null,
            createdAt: input.startedAt,
            lastMessageAt: now,
          })
          .onConflictDoNothing()
          .returning({ id: conversations.id })
          .get();

        if (insertedConv) {
          resolvedConvId = insertedConv.id;
          db.insert(conversationMembers)
            .values([
              {
                conversationId: newConvId,
                userId: input.callerId,
                role: "member",
                mutedUntil: null,
                lastReadMsgId: null,
                joinedAt: input.startedAt,
              },
              {
                conversationId: newConvId,
                userId: input.calleeId,
                role: "member",
                mutedUntil: null,
                lastReadMsgId: null,
                joinedAt: input.startedAt,
              },
            ])
            .run();
        } else {
          resolvedConvId =
            db
              .select({ id: conversations.id })
              .from(conversations)
              .where(eq(conversations.dmKey, dmKey))
              .get()?.id ?? null;
        }
      }
    }

    const logId = ulid();
    const insertedLog = db
      .insert(callLogs)
      .values({
        id: logId,
        callId: input.callId,
        conversationId: resolvedConvId,
        callerId: input.callerId,
        calleeId: input.calleeId,
        mediaType: input.mediaType,
        outcome: input.outcome,
        durationSeconds,
        startedAt: input.startedAt,
        answeredAt: input.answeredAt ?? null,
        endedAt: input.endedAt,
      })
      .onConflictDoNothing()
      .returning({ id: callLogs.id })
      .get();

    if (!insertedLog || !resolvedConvId) {
      return { inserted: false as const };
    }

    const messageId = ulid();
    const payloadJson = JSON.stringify({
      v: 1,
      callId: input.callId,
      mediaType: input.mediaType,
      outcome: input.outcome,
      callerId: input.callerId,
      calleeId: input.calleeId,
      durationSeconds,
      startedAt: input.startedAt,
      endedAt: input.endedAt,
    });

    db.insert(messages)
      .values({
        id: messageId,
        conversationId: resolvedConvId,
        senderId: input.callerId,
        clientTempId: null,
        kind: "call",
        ciphertext: payloadJson,
        nonce: "call",
        ephemeralPubKey: null,
        mediaId: null,
        replyToId: null,
        expiresAt: null,
        createdAt: input.endedAt,
      })
      .run();

    db.update(conversations)
      .set({ lastMessageAt: input.endedAt })
      .where(eq(conversations.id, resolvedConvId))
      .run();

    const row = db.select().from(messages).where(eq(messages.id, messageId)).get();
    return {
      inserted: true as const,
      logId: insertedLog.id,
      conversationId: resolvedConvId,
      message: row ? toMessagePayload(row) : undefined,
    };
  })();

  if (result.inserted && result.message && result.conversationId) {
    const memberIds = getConversationMemberIds(result.conversationId);
    const recipients = Array.from(new Set([...memberIds, input.callerId, input.calleeId]));
    hub.broadcastToUsers(recipients, {
      type: "msg.new",
      message: result.message,
    });
  }

  return result;
}

export function getPublicMembersForConversations(
  conversationIds: string[],
  hub: WsHub = wsHub,
  viewerUserId?: string,
) {
  if (conversationIds.length === 0) {
    return new Map<
      string,
      Array<{
        id: string;
        username: string;
        displayName: string;
        avatarUrl: string | null;
        identityPubKey: string;
        role: "owner" | "admin" | "member";
        lastReadMsgId: string | null;
        online: boolean;
        lastSeenAt: number | null;
      }>
    >();
  }

  const rows = db
    .select({
      conversationId: conversationMembers.conversationId,
      role: conversationMembers.role,
      lastReadMsgId: conversationMembers.lastReadMsgId,
      id: users.id,
      username: users.username,
      displayName: users.displayName,
      avatarUrl: users.avatarUrl,
      identityPubKey: users.identityPubKey,
      lastSeenAt: users.lastSeenAt,
      hideLastSeen: users.hideLastSeen,
    })
    .from(conversationMembers)
    .innerJoin(users, eq(users.id, conversationMembers.userId))
    .where(inArray(conversationMembers.conversationId, conversationIds))
    .all();

  const grouped = new Map<
    string,
    Array<{
      id: string;
      username: string;
      displayName: string;
      avatarUrl: string | null;
      identityPubKey: string;
      role: "owner" | "admin" | "member";
      lastReadMsgId: string | null;
      online: boolean;
      lastSeenAt: number | null;
    }>
  >();

  for (const row of rows) {
    let list = grouped.get(row.conversationId);
    if (!list) {
      list = [];
      grouped.set(row.conversationId, list);
    }
    const isSelf = viewerUserId !== undefined && row.id === viewerUserId;
    const masked = !isSelf && Boolean(row.hideLastSeen);
    list.push({
      id: row.id,
      username: row.username,
      displayName: row.displayName,
      avatarUrl: row.avatarUrl,
      identityPubKey: row.identityPubKey,
      role: row.role,
      lastReadMsgId: row.lastReadMsgId,
      online: masked ? false : hub.isOnline(row.id),
      lastSeenAt: masked ? null : (row.lastSeenAt ?? null),
    });
  }

  return grouped;
}
