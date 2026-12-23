import { and, count, desc, eq, gt, inArray, isNull, lt, ne, or } from "drizzle-orm";
import { Hono } from "hono";
import { ulid } from "ulid";
import { z } from "zod";
import { db, sqlite } from "../../db/client";
import {
  conversationMembers,
  conversations,
  messageReactions,
  messageReceipts,
  messages,
  users,
} from "../../db/schema/index";
import { type AppVariables, authMiddleware } from "../../middleware/auth";
import { type WsHub, wsHub } from "../../ws/hub";
import { messageKindSchema } from "../../ws/protocol";
import {
  type ActiveCallInfo,
  ChatServiceError,
  addGroupMembers,
  deleteMessage,
  editMessage,
  getBlockedSetForUsers,
  getConversationDetails,
  getPublicMembersForConversations,
  isBlockedBetween,
  isConversationMember,
  markConversationRead,
  persistMessage,
  removeGroupMember,
  toggleReaction,
  updateGroupMemberRole,
  updateGroupMetadata,
} from "./service";

const createDmSchema = z.object({
  targetUserId: z.string().trim().min(1).max(128),
});

const createGroupSchema = z.object({
  title: z.string().trim().min(1).max(80),
  memberIds: z.array(z.string().trim().min(1).max(128)).min(1).max(200),
});

const sendMessageSchema = z.object({
  clientTempId: z.string().min(1).max(128).optional(),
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

const editMessageSchema = z.object({
  ciphertext: z.string().min(1).max(65_536),
  nonce: z.string().min(1).max(512),
  ephemeralPubKey: z.string().min(1).max(512).optional(),
});

const reactionSchema = z.object({
  emoji: z.string().trim().min(1).max(16),
});

const readSchema = z.object({
  messageId: z.string().trim().min(1).max(128).optional(),
});

const groupAvatarUrlSchema = z
  .string()
  .trim()
  .max(512)
  .refine(
    (v) => v.startsWith("/api/media/") || /^https?:\/\//i.test(v),
    "avatarUrl must be an /api/media/... path or http(s) URL",
  );

const updateGroupSchema = z
  .object({
    title: z.string().trim().min(1).max(80).optional(),
    avatarUrl: groupAvatarUrlSchema.nullable().optional(),
  })
  .refine((v) => Object.keys(v).length > 0, { message: "At least one field is required" });

const addMembersSchema = z.object({
  userIds: z.array(z.string().trim().min(1).max(128)).min(1).max(100),
});

const updateRoleSchema = z.object({
  role: z.enum(["admin", "member"]),
});

export function createChatRoutes(
  hub: WsHub = wsHub,
  getActiveGroupCall?: (conversationId: string) => ActiveCallInfo | null,
) {
  const router = new Hono<{ Variables: AppVariables }>();
  router.use("*", authMiddleware);

  router.get("/conversations", (c) => {
    const auth = c.get("auth");
    const now = Date.now();

    const memberships = db
      .select({
        conversationId: conversationMembers.conversationId,
        lastReadMsgId: conversationMembers.lastReadMsgId,
        mutedUntil: conversationMembers.mutedUntil,
        role: conversationMembers.role,
      })
      .from(conversationMembers)
      .where(eq(conversationMembers.userId, auth.userId))
      .all();

    if (memberships.length === 0) {
      return c.json({ conversations: [] });
    }

    const convIds = memberships.map((m) => m.conversationId);
    const membershipMap = new Map(memberships.map((m) => [m.conversationId, m]));

    const convRows = db
      .select()
      .from(conversations)
      .where(inArray(conversations.id, convIds))
      .orderBy(desc(conversations.lastMessageAt))
      .all();

    const membersByConv = getPublicMembersForConversations(convIds, hub, auth.userId);

    const seenConvIds = new Set<string>();
    const seenDmKeys = new Set<string>();
    const uniqueConvRows = convRows.filter((conv) => {
      if (seenConvIds.has(conv.id)) return false;
      seenConvIds.add(conv.id);

      if (conv.type === "dm") {
        const members = membersByConv.get(conv.id) ?? [];
        const peerKey =
          conv.dmKey ??
          (members.length === 2
            ? members
                .map((m) => m.id)
                .sort()
                .join(":")
            : null);
        if (peerKey) {
          if (seenDmKeys.has(peerKey)) return false;
          seenDmKeys.add(peerKey);
        }
      }
      return true;
    });

    const items = uniqueConvRows.map((conv) => {
      const mem = membershipMap.get(conv.id);
      const lastMsg = db
        .select({
          id: messages.id,
          conversationId: messages.conversationId,
          senderId: messages.senderId,
          kind: messages.kind,
          ciphertext: messages.ciphertext,
          nonce: messages.nonce,
          ephemeralPubKey: messages.ephemeralPubKey,
          mediaId: messages.mediaId,
          replyToId: messages.replyToId,
          expiresAt: messages.expiresAt,
          editedAt: messages.editedAt,
          deletedAt: messages.deletedAt,
          createdAt: messages.createdAt,
        })
        .from(messages)
        .where(
          and(
            eq(messages.conversationId, conv.id),
            or(isNull(messages.expiresAt), gt(messages.expiresAt, now)),
          ),
        )
        .orderBy(desc(messages.id))
        .limit(1)
        .get();

      const unreadConditions = [
        eq(messages.conversationId, conv.id),
        ne(messages.senderId, auth.userId),
        or(isNull(messages.expiresAt), gt(messages.expiresAt, now)),
      ];
      if (mem?.lastReadMsgId) {
        unreadConditions.push(gt(messages.id, mem.lastReadMsgId));
      }

      const unreadRow = db
        .select({ value: count() })
        .from(messages)
        .where(and(...unreadConditions))
        .get();

      return {
        id: conv.id,
        type: conv.type,
        title: conv.title,
        avatarUrl: conv.avatarUrl,
        disappearSeconds: conv.disappearSeconds,
        createdAt: conv.createdAt,
        lastMessageAt: conv.lastMessageAt,
        mutedUntil: mem?.mutedUntil ?? null,
        lastReadMsgId: mem?.lastReadMsgId ?? null,
        members: membersByConv.get(conv.id) ?? [],
        lastMessage: lastMsg ?? null,
        unreadCount: unreadRow?.value ?? 0,
      };
    });

    return c.json({ conversations: items });
  });

  router.post("/conversations/dm", async (c) => {
    const auth = c.get("auth");
    const body = await c.req.json().catch(() => null);
    const parsed = createDmSchema.safeParse(body);
    if (!parsed.success) {
      return c.json({ error: "Invalid request payload", details: parsed.error.flatten() }, 400);
    }

    const { targetUserId } = parsed.data;
    if (targetUserId === auth.userId) {
      return c.json({ error: "Cannot start a DM with yourself" }, 400);
    }

    const target = db
      .select({ id: users.id })
      .from(users)
      .where(eq(users.id, targetUserId))
      .get();
    if (!target) {
      return c.json({ error: "Target user not found" }, 404);
    }

    if (isBlockedBetween(auth.userId, targetUserId)) {
      return c.json({ error: "Cannot message this user due to block" }, 403);
    }

    const dmKey = [auth.userId, targetUserId].sort().join(":");
    let conv = db
      .select()
      .from(conversations)
      .where(eq(conversations.dmKey, dmKey))
      .get();

    let created = false;
    if (!conv) {
      const now = Date.now();
      const newConvId = ulid();
      sqlite.transaction(() => {
        const inserted = db
          .insert(conversations)
          .values({
            id: newConvId,
            type: "dm",
            title: null,
            avatarUrl: null,
            dmKey,
            disappearSeconds: null,
            createdAt: now,
            lastMessageAt: now,
          })
          .onConflictDoNothing()
          .returning({ id: conversations.id })
          .get();

        if (inserted) {
          created = true;
          db.insert(conversationMembers)
            .values([
              {
                conversationId: newConvId,
                userId: auth.userId,
                role: "member",
                mutedUntil: null,
                lastReadMsgId: null,
                joinedAt: now,
              },
              {
                conversationId: newConvId,
                userId: targetUserId,
                role: "member",
                mutedUntil: null,
                lastReadMsgId: null,
                joinedAt: now,
              },
            ])
            .run();
        }
      })();

      conv = db
        .select()
        .from(conversations)
        .where(eq(conversations.dmKey, dmKey))
        .get();
    }

    if (!conv) {
      return c.json({ error: "Failed to create conversation" }, 500);
    }

    const membersByConv = getPublicMembersForConversations([conv.id], hub, auth.userId);
    return c.json(
      {
        conversation: {
          id: conv.id,
          type: conv.type,
          title: conv.title,
          avatarUrl: conv.avatarUrl,
          disappearSeconds: conv.disappearSeconds,
          createdAt: conv.createdAt,
          lastMessageAt: conv.lastMessageAt,
          members: membersByConv.get(conv.id) ?? [],
        },
        created,
      },
      created ? 201 : 200,
    );
  });

  router.post("/conversations/group", async (c) => {
    const auth = c.get("auth");
    const body = await c.req.json().catch(() => null);
    const parsed = createGroupSchema.safeParse(body);
    if (!parsed.success) {
      return c.json({ error: "Invalid request payload", details: parsed.error.flatten() }, 400);
    }

    const uniqueOtherIds = Array.from(
      new Set(parsed.data.memberIds.filter((id) => id !== auth.userId)),
    );
    if (uniqueOtherIds.length === 0) {
      return c.json({ error: "Group requires at least one other member" }, 400);
    }

    const existingUsers = db
      .select({ id: users.id })
      .from(users)
      .where(inArray(users.id, uniqueOtherIds))
      .all();
    if (existingUsers.length !== uniqueOtherIds.length) {
      return c.json({ error: "One or more members do not exist" }, 400);
    }

    const blocked = getBlockedSetForUsers(auth.userId, uniqueOtherIds);
    if (blocked.size > 0) {
      return c.json({ error: "Cannot add blocked users to a group" }, 403);
    }

    const now = Date.now();
    const convId = ulid();
    sqlite.transaction(() => {
      db.insert(conversations)
        .values({
          id: convId,
          type: "group",
          title: parsed.data.title,
          avatarUrl: null,
          dmKey: null,
          disappearSeconds: null,
          createdAt: now,
          lastMessageAt: now,
        })
        .run();

      db.insert(conversationMembers)
        .values([
          {
            conversationId: convId,
            userId: auth.userId,
            role: "owner",
            mutedUntil: null,
            lastReadMsgId: null,
            joinedAt: now,
          },
          ...uniqueOtherIds.map((userId) => ({
            conversationId: convId,
            userId,
            role: "member" as const,
            mutedUntil: null,
            lastReadMsgId: null,
            joinedAt: now,
          })),
        ])
        .run();
    })();

    const membersByConv = getPublicMembersForConversations([convId], hub, auth.userId);
    return c.json(
      {
        conversation: {
          id: convId,
          type: "group",
          title: parsed.data.title,
          avatarUrl: null,
          disappearSeconds: null,
          createdAt: now,
          lastMessageAt: now,
          members: membersByConv.get(convId) ?? [],
        },
      },
      201,
    );
  });

  router.get("/conversations/:id/messages", (c) => {
    const auth = c.get("auth");
    const conversationId = c.req.param("id");
    if (!isConversationMember(conversationId, auth.userId)) {
      return c.json({ error: "Forbidden" }, 403);
    }

    const before = c.req.query("before")?.trim();
    const rawLimit = Number.parseInt(c.req.query("limit") ?? "50", 10);
    const limit = Number.isFinite(rawLimit) ? Math.min(Math.max(rawLimit, 1), 100) : 50;
    const now = Date.now();

    const conditions = [
      eq(messages.conversationId, conversationId),
      or(isNull(messages.expiresAt), gt(messages.expiresAt, now)),
    ];
    if (before) {
      conditions.push(lt(messages.id, before));
    }

    const rows = db
      .select()
      .from(messages)
      .where(and(...conditions))
      .orderBy(desc(messages.id))
      .limit(limit + 1)
      .all();

    const hasMore = rows.length > limit;
    const page = hasMore ? rows.slice(0, limit) : rows;
    const msgIds = page.map((m) => m.id);

    const receiptsByMsg = new Map<
      string,
      Array<{ userId: string; status: string; updatedAt: number }>
    >();
    const reactionsByMsg = new Map<
      string,
      Array<{ userId: string; emoji: string; createdAt: number }>
    >();

    if (msgIds.length > 0) {
      const receiptRows = db
        .select()
        .from(messageReceipts)
        .where(inArray(messageReceipts.messageId, msgIds))
        .all();
      for (const r of receiptRows) {
        let list = receiptsByMsg.get(r.messageId);
        if (!list) {
          list = [];
          receiptsByMsg.set(r.messageId, list);
        }
        list.push({ userId: r.userId, status: r.status, updatedAt: r.updatedAt });
      }

      const reactionRows = db
        .select()
        .from(messageReactions)
        .where(inArray(messageReactions.messageId, msgIds))
        .all();
      for (const r of reactionRows) {
        let list = reactionsByMsg.get(r.messageId);
        if (!list) {
          list = [];
          reactionsByMsg.set(r.messageId, list);
        }
        list.push({ userId: r.userId, emoji: r.emoji, createdAt: r.createdAt });
      }
    }

    const items = page.map((m) => ({
      id: m.id,
      conversationId: m.conversationId,
      senderId: m.senderId,
      kind: m.kind,
      ciphertext: m.ciphertext,
      nonce: m.nonce,
      ephemeralPubKey: m.ephemeralPubKey,
      mediaId: m.mediaId,
      replyToId: m.replyToId,
      expiresAt: m.expiresAt,
      editedAt: m.editedAt,
      deletedAt: m.deletedAt,
      createdAt: m.createdAt,
      receipts: receiptsByMsg.get(m.id) ?? [],
      reactions: reactionsByMsg.get(m.id) ?? [],
    }));

    return c.json({
      messages: items,
      hasMore,
      nextCursor: hasMore ? (page[page.length - 1]?.id ?? null) : null,
    });
  });

  router.post("/conversations/:id/messages", async (c) => {
    const auth = c.get("auth");
    const conversationId = c.req.param("id");
    const body = await c.req.json().catch(() => null);
    const parsed = sendMessageSchema.safeParse(body);
    if (!parsed.success) {
      return c.json({ error: "Invalid request payload", details: parsed.error.flatten() }, 400);
    }

    try {
      const result = persistMessage(
        {
          conversationId,
          senderId: auth.userId,
          ...parsed.data,
        },
        hub,
      );
      return c.json(
        { message: result.message, duplicate: result.duplicate },
        result.duplicate ? 200 : 201,
      );
    } catch (err) {
      if (err instanceof ChatServiceError) {
        return c.json({ error: err.message, code: err.code }, err.status);
      }
      throw err;
    }
  });

  router.patch("/messages/:id", async (c) => {
    const auth = c.get("auth");
    const messageId = c.req.param("id");
    const body = await c.req.json().catch(() => null);
    const parsed = editMessageSchema.safeParse(body);
    if (!parsed.success) {
      return c.json({ error: "Invalid request payload", details: parsed.error.flatten() }, 400);
    }

    try {
      const result = editMessage(auth.userId, messageId, parsed.data, hub);
      return c.json(result);
    } catch (err) {
      if (err instanceof ChatServiceError) {
        return c.json({ error: err.message, code: err.code }, err.status);
      }
      throw err;
    }
  });

  router.delete("/messages/:id", (c) => {
    const auth = c.get("auth");
    const messageId = c.req.param("id");

    try {
      const result = deleteMessage(auth.userId, messageId, hub);
      return c.json(result);
    } catch (err) {
      if (err instanceof ChatServiceError) {
        return c.json({ error: err.message, code: err.code }, err.status);
      }
      throw err;
    }
  });

  router.post("/messages/:id/reactions", async (c) => {
    const auth = c.get("auth");
    const messageId = c.req.param("id");
    const body = await c.req.json().catch(() => null);
    const parsed = reactionSchema.safeParse(body);
    if (!parsed.success) {
      return c.json({ error: "Invalid request payload", details: parsed.error.flatten() }, 400);
    }

    try {
      const result = toggleReaction(auth.userId, messageId, parsed.data.emoji, hub);
      return c.json(result);
    } catch (err) {
      if (err instanceof ChatServiceError) {
        return c.json({ error: err.message, code: err.code }, err.status);
      }
      throw err;
    }
  });

  router.patch("/conversations/:id/read", async (c) => {
    const auth = c.get("auth");
    const conversationId = c.req.param("id");
    const body = await c.req.json().catch(() => ({}));
    const parsed = readSchema.safeParse(body ?? {});
    if (!parsed.success) {
      return c.json({ error: "Invalid request payload", details: parsed.error.flatten() }, 400);
    }

    try {
      const result = markConversationRead(auth.userId, conversationId, parsed.data.messageId, hub);
      return c.json(result);
    } catch (err) {
      if (err instanceof ChatServiceError) {
        return c.json({ error: err.message, code: err.code }, err.status);
      }
      throw err;
    }
  });

  router.get("/conversations/:id/details", (c) => {
    const auth = c.get("auth");
    const conversationId = c.req.param("id");
    try {
      const result = getConversationDetails(auth.userId, conversationId, hub, getActiveGroupCall);
      return c.json(result);
    } catch (err) {
      if (err instanceof ChatServiceError) {
        return c.json({ error: err.message, code: err.code }, err.status);
      }
      throw err;
    }
  });

  router.patch("/conversations/:id", async (c) => {
    const auth = c.get("auth");
    const conversationId = c.req.param("id");
    const body = await c.req.json().catch(() => null);
    const parsed = updateGroupSchema.safeParse(body);
    if (!parsed.success) {
      return c.json({ error: "Invalid request payload", details: parsed.error.flatten() }, 400);
    }

    try {
      const result = updateGroupMetadata(auth.userId, conversationId, parsed.data, hub);
      return c.json(result);
    } catch (err) {
      if (err instanceof ChatServiceError) {
        return c.json({ error: err.message, code: err.code }, err.status);
      }
      throw err;
    }
  });

  router.post("/conversations/:id/members", async (c) => {
    const auth = c.get("auth");
    const conversationId = c.req.param("id");
    const body = await c.req.json().catch(() => null);
    const parsed = addMembersSchema.safeParse(body);
    if (!parsed.success) {
      return c.json({ error: "Invalid request payload", details: parsed.error.flatten() }, 400);
    }

    try {
      const result = addGroupMembers(auth.userId, conversationId, parsed.data.userIds, hub);
      return c.json(result);
    } catch (err) {
      if (err instanceof ChatServiceError) {
        return c.json({ error: err.message, code: err.code }, err.status);
      }
      throw err;
    }
  });

  router.delete("/conversations/:id/members/:targetUserId", (c) => {
    const auth = c.get("auth");
    const conversationId = c.req.param("id");
    const targetUserId = c.req.param("targetUserId");

    try {
      const result = removeGroupMember(auth.userId, conversationId, targetUserId, hub);
      return c.json(result);
    } catch (err) {
      if (err instanceof ChatServiceError) {
        return c.json({ error: err.message, code: err.code }, err.status);
      }
      throw err;
    }
  });

  router.patch("/conversations/:id/members/:targetUserId/role", async (c) => {
    const auth = c.get("auth");
    const conversationId = c.req.param("id");
    const targetUserId = c.req.param("targetUserId");
    const body = await c.req.json().catch(() => null);
    const parsed = updateRoleSchema.safeParse(body);
    if (!parsed.success) {
      return c.json({ error: "Invalid request payload", details: parsed.error.flatten() }, 400);
    }

    try {
      const result = updateGroupMemberRole(
        auth.userId,
        conversationId,
        targetUserId,
        parsed.data.role,
        hub,
      );
      return c.json(result);
    } catch (err) {
      if (err instanceof ChatServiceError) {
        return c.json({ error: err.message, code: err.code }, err.status);
      }
      throw err;
    }
  });

  return router;
}

export const chatRoutes = createChatRoutes(wsHub);
