import { and, eq, inArray, ne, or, sql } from "drizzle-orm";
import { Hono } from "hono";
import { z } from "zod";
import { db, sqlite } from "../../db/client";
import {
  conversationMembers,
  conversations,
  posts,
  relationships,
  users,
} from "../../db/schema/index";
import { type AppVariables, authMiddleware } from "../../middleware/auth";
import { wsHub } from "../../ws/hub";
import { getPresenceRecipients } from "../chat/service";

const USERNAME_REGEX = /^[a-z0-9_]{3,24}$/;

const updateUsernameSchema = z
  .string()
  .trim()
  .toLowerCase()
  .regex(USERNAME_REGEX, "Username must be 3-24 chars using lowercase letters, numbers, or underscores");

const updateProfileSchema = z
  .object({
    username: updateUsernameSchema.optional(),
    displayName: z.string().trim().min(1).max(64).optional(),
    bio: z.string().trim().max(240).optional(),
    avatarUrl: z.string().trim().max(512).refine(
      (v) => v.startsWith("/") || v.startsWith("http://") || v.startsWith("https://"),
      "avatarUrl must be a relative path or http(s) URL",
    ).nullable().optional(),
    hideLastSeen: z.boolean().optional(),
  })
  .refine((v) => Object.keys(v).length > 0, { message: "At least one field is required" });

function escapeLike(input: string): string {
  return input.replace(/[%_\\]/g, "\\$&");
}

function getBlockedUserIds(currentUserId: string): Set<string> {
  const rows = db
    .select({ userId: relationships.userId, targetId: relationships.targetId })
    .from(relationships)
    .where(
      and(
        eq(relationships.type, "block"),
        or(eq(relationships.userId, currentUserId), eq(relationships.targetId, currentUserId)),
      ),
    )
    .all();

  const blocked = new Set<string>();
  for (const row of rows) {
    if (row.userId !== currentUserId) blocked.add(row.userId);
    if (row.targetId !== currentUserId) blocked.add(row.targetId);
  }
  return blocked;
}

export const usersRoutes = new Hono<{ Variables: AppVariables }>();

usersRoutes.use("*", authMiddleware);

usersRoutes.get("/check-username", (c) => {
  const auth = c.get("auth");
  const raw = (c.req.query("username") ?? "").trim().replace(/^@/, "").toLowerCase();

  if (!USERNAME_REGEX.test(raw)) {
    return c.json({
      available: false,
      username: raw,
      reason: "Username must be 3-24 characters using lowercase letters, numbers, or underscores",
    });
  }

  const existing = db
    .select({ id: users.id })
    .from(users)
    .where(and(sql`LOWER(${users.username}) = ${raw}`, ne(users.id, auth.userId)))
    .get();

  if (existing) {
    return c.json({
      available: false,
      username: raw,
      reason: "Username is already taken",
    });
  }

  return c.json({
    available: true,
    username: raw,
  });
});

usersRoutes.get("/search", (c) => {
  const auth = c.get("auth");
  const rawQuery = (c.req.query("q") ?? "").trim().replace(/^@/, "").toLowerCase();
  if (rawQuery.length < 1) {
    return c.json({ users: [] });
  }

  const pattern = `${escapeLike(rawQuery)}%`;
  const candidates = db
    .select({
      id: users.id,
      username: users.username,
      displayName: users.displayName,
      bio: users.bio,
      avatarUrl: users.avatarUrl,
      identityPubKey: users.identityPubKey,
    })
    .from(users)
    .where(
      and(
        ne(users.id, auth.userId),
        or(
          sql`${users.username} LIKE ${pattern} ESCAPE '\\'`,
          sql`${users.displayName} LIKE ${pattern} ESCAPE '\\'`,
        ),
      ),
    )
    .limit(30)
    .all();

  const blocked = getBlockedUserIds(auth.userId);
  const filtered = candidates.filter((u) => !blocked.has(u.id)).slice(0, 20);

  return c.json({ users: filtered });
});

usersRoutes.patch("/me", async (c) => {
  const auth = c.get("auth");
  const body = await c.req.json().catch(() => null);
  const parsed = updateProfileSchema.safeParse(body);
  if (!parsed.success) {
    return c.json({ error: "Invalid request payload", details: parsed.error.flatten() }, 400);
  }

  const patch: Partial<{
    username: string;
    displayName: string;
    bio: string;
    avatarUrl: string | null;
    hideLastSeen: boolean;
  }> = {};

  if (parsed.data.username !== undefined) patch.username = parsed.data.username;
  if (parsed.data.displayName !== undefined) patch.displayName = parsed.data.displayName;
  if (parsed.data.bio !== undefined) patch.bio = parsed.data.bio;
  if (parsed.data.avatarUrl !== undefined) patch.avatarUrl = parsed.data.avatarUrl;
  if (parsed.data.hideLastSeen !== undefined) patch.hideLastSeen = parsed.data.hideLastSeen;

  const updateResult = sqlite.transaction(() => {
    const current = db
      .select({ id: users.id, username: users.username })
      .from(users)
      .where(eq(users.id, auth.userId))
      .get();
    if (!current) return { status: "not_found" as const };

    if (patch.username !== undefined && patch.username !== current.username.toLowerCase()) {
      const taken = db
        .select({ id: users.id })
        .from(users)
        .where(and(sql`LOWER(${users.username}) = ${patch.username}`, ne(users.id, auth.userId)))
        .get();
      if (taken) return { status: "conflict" as const };
    }

    db.update(users).set(patch).where(eq(users.id, auth.userId)).run();
    return { status: "ok" as const };
  })();

  if (updateResult.status === "not_found") {
    return c.json({ error: "User not found" }, 404);
  }
  if (updateResult.status === "conflict") {
    return c.json({ error: "Username is already taken" }, 409);
  }

  const updated = db
    .select({
      id: users.id,
      username: users.username,
      displayName: users.displayName,
      bio: users.bio,
      avatarUrl: users.avatarUrl,
      email: users.email,
      identityPubKey: users.identityPubKey,
      lastSeenAt: users.lastSeenAt,
      hideLastSeen: users.hideLastSeen,
      createdAt: users.createdAt,
    })
    .from(users)
    .where(eq(users.id, auth.userId))
    .get();

  if (!updated) {
    return c.json({ error: "User not found" }, 404);
  }

  if (patch.hideLastSeen !== undefined) {
    const recipients = getPresenceRecipients(auth.userId, wsHub);
    if (recipients.length > 0) {
      if (updated.hideLastSeen) {
        wsHub.broadcastToUsers(recipients, {
          type: "presence",
          userId: auth.userId,
          online: false,
          status: "offline",
          lastSeenAt: null,
        });
      } else {
        const online = wsHub.isOnline(auth.userId);
        wsHub.broadcastToUsers(recipients, {
          type: "presence",
          userId: auth.userId,
          online,
          status: online ? "active" : "offline",
          lastSeenAt: online ? null : (updated.lastSeenAt ?? null),
        });
      }
    }
  }

  return c.json({ user: updated });
});

usersRoutes.post("/:userId/follow", (c) => {
  const auth = c.get("auth");
  const targetId = c.req.param("userId");
  if (targetId === auth.userId) {
    return c.json({ error: "Cannot follow yourself" }, 400);
  }

  const target = db.select({ id: users.id }).from(users).where(eq(users.id, targetId)).get();
  if (!target) {
    return c.json({ error: "User not found" }, 404);
  }

  const blocked = getBlockedUserIds(auth.userId);
  if (blocked.has(targetId)) {
    return c.json({ error: "Action unavailable due to block" }, 403);
  }

  db.insert(relationships)
    .values({
      userId: auth.userId,
      targetId,
      type: "follow",
      createdAt: Date.now(),
    })
    .onConflictDoNothing()
    .run();

  return c.json({ following: true, targetId });
});

usersRoutes.delete("/:userId/follow", (c) => {
  const auth = c.get("auth");
  const targetId = c.req.param("userId");

  db.delete(relationships)
    .where(
      and(
        eq(relationships.userId, auth.userId),
        eq(relationships.targetId, targetId),
        eq(relationships.type, "follow"),
      ),
    )
    .run();

  return c.json({ following: false, targetId });
});

usersRoutes.post("/:userId/block", (c) => {
  const auth = c.get("auth");
  const targetId = c.req.param("userId");
  if (targetId === auth.userId) {
    return c.json({ error: "Cannot block yourself" }, 400);
  }

  const target = db.select({ id: users.id }).from(users).where(eq(users.id, targetId)).get();
  if (!target) {
    return c.json({ error: "User not found" }, 404);
  }

  db.delete(relationships)
    .where(
      and(
        inArray(relationships.type, ["follow", "close_friend"]),
        or(
          and(eq(relationships.userId, auth.userId), eq(relationships.targetId, targetId)),
          and(eq(relationships.userId, targetId), eq(relationships.targetId, auth.userId)),
        ),
      ),
    )
    .run();

  db.insert(relationships)
    .values({
      userId: auth.userId,
      targetId,
      type: "block",
      createdAt: Date.now(),
    })
    .onConflictDoNothing()
    .run();

  return c.json({ blocked: true, targetId });
});

usersRoutes.delete("/:userId/block", (c) => {
  const auth = c.get("auth");
  const targetId = c.req.param("userId");

  db.delete(relationships)
    .where(
      and(
        eq(relationships.userId, auth.userId),
        eq(relationships.targetId, targetId),
        eq(relationships.type, "block"),
      ),
    )
    .run();

  return c.json({ blocked: false, targetId });
});

function getUserStats(viewerUserId: string, targetUserId: string) {
  const followerRow = db
    .select({ count: sql<number>`count(*)` })
    .from(relationships)
    .where(and(eq(relationships.targetId, targetUserId), eq(relationships.type, "follow")))
    .get();
  const followingRow = db
    .select({ count: sql<number>`count(*)` })
    .from(relationships)
    .where(and(eq(relationships.userId, targetUserId), eq(relationships.type, "follow")))
    .get();
  const postRow = db
    .select({ count: sql<number>`count(*)` })
    .from(posts)
    .where(eq(posts.userId, targetUserId))
    .get();

  let mutualGroupsCount = 0;
  if (viewerUserId !== targetUserId) {
    const viewerGroups = db
      .select({ conversationId: conversationMembers.conversationId })
      .from(conversationMembers)
      .innerJoin(conversations, eq(conversations.id, conversationMembers.conversationId))
      .where(and(eq(conversationMembers.userId, viewerUserId), eq(conversations.type, "group")))
      .all();

    if (viewerGroups.length > 0) {
      const groupIds = viewerGroups.map((g) => g.conversationId);
      const mutualRow = db
        .select({ count: sql<number>`count(*)` })
        .from(conversationMembers)
        .where(
          and(
            eq(conversationMembers.userId, targetUserId),
            inArray(conversationMembers.conversationId, groupIds),
          ),
        )
        .get();
      mutualGroupsCount = Number(mutualRow?.count ?? 0);
    }
  }

  return {
    followerCount: Number(followerRow?.count ?? 0),
    followingCount: Number(followingRow?.count ?? 0),
    postCount: Number(postRow?.count ?? 0),
    mutualGroupsCount,
  };
}

function buildPublicProfileResponse(
  viewerUserId: string,
  target: {
    id: string;
    username: string;
    displayName: string;
    bio: string;
    avatarUrl: string | null;
    identityPubKey: string;
    lastSeenAt: number | null;
    hideLastSeen: boolean;
    createdAt: number;
  },
) {
  const stats = getUserStats(viewerUserId, target.id);
  const isSelf = target.id === viewerUserId;
  const visibleLastSeenAt = target.hideLastSeen && !isSelf ? null : (target.lastSeenAt ?? null);
  const visibleOnline = target.hideLastSeen && !isSelf ? false : wsHub.isOnline(target.id);
  const publicUserObj = isSelf
    ? {
        id: target.id,
        username: target.username,
        displayName: target.displayName,
        bio: target.bio,
        avatarUrl: target.avatarUrl,
        identityPubKey: target.identityPubKey,
        lastSeenAt: visibleLastSeenAt,
        online: visibleOnline,
        hideLastSeen: target.hideLastSeen,
        createdAt: target.createdAt,
      }
    : {
        id: target.id,
        username: target.username,
        displayName: target.displayName,
        bio: target.bio,
        avatarUrl: target.avatarUrl,
        identityPubKey: target.identityPubKey,
        lastSeenAt: visibleLastSeenAt,
        online: visibleOnline,
        createdAt: target.createdAt,
      };

  if (isSelf) {
    return {
      found: true as const,
      payload: {
        user: publicUserObj,
        lastSeenAt: visibleLastSeenAt,
        online: visibleOnline,
        hideLastSeen: target.hideLastSeen,
        isFollowing: false,
        isBlocked: false,
        blockedByTarget: false,
        ...stats,
        relationship: {
          isSelf: true,
          isFollowing: false,
          isFollowedBy: false,
          isCloseFriend: false,
          isBlocked: false,
          isBlockedBy: false,
        },
      },
    };
  }

  const relRows = db
    .select({
      userId: relationships.userId,
      targetId: relationships.targetId,
      type: relationships.type,
    })
    .from(relationships)
    .where(
      or(
        and(eq(relationships.userId, viewerUserId), eq(relationships.targetId, target.id)),
        and(eq(relationships.userId, target.id), eq(relationships.targetId, viewerUserId)),
      ),
    )
    .all();

  const isFollowing = relRows.some(
    (r) => r.userId === viewerUserId && r.targetId === target.id && r.type === "follow",
  );
  const isFollowedBy = relRows.some(
    (r) => r.userId === target.id && r.targetId === viewerUserId && r.type === "follow",
  );
  const isCloseFriend = relRows.some(
    (r) => r.userId === viewerUserId && r.targetId === target.id && r.type === "close_friend",
  );
  const isBlocked = relRows.some(
    (r) => r.userId === viewerUserId && r.targetId === target.id && r.type === "block",
  );
  const isBlockedBy = relRows.some(
    (r) => r.userId === target.id && r.targetId === viewerUserId && r.type === "block",
  );

  return {
    found: true as const,
    blockedByTarget: isBlockedBy,
    payload: {
      user: publicUserObj,
      lastSeenAt: visibleLastSeenAt,
      online: visibleOnline,
      isFollowing,
      isBlocked,
      blockedByTarget: isBlockedBy,
      ...stats,
      relationship: {
        isSelf: false,
        isFollowing,
        isFollowedBy,
        isCloseFriend,
        isBlocked,
        isBlockedBy,
      },
    },
  };
}

usersRoutes.get("/id/:userId", (c) => {
  const auth = c.get("auth");
  const targetId = c.req.param("userId").trim();

  const target = db
    .select({
      id: users.id,
      username: users.username,
      displayName: users.displayName,
      bio: users.bio,
      avatarUrl: users.avatarUrl,
      identityPubKey: users.identityPubKey,
      lastSeenAt: users.lastSeenAt,
      hideLastSeen: users.hideLastSeen,
      createdAt: users.createdAt,
    })
    .from(users)
    .where(eq(users.id, targetId))
    .get();

  if (!target) {
    return c.json({ error: "User not found" }, 404);
  }

  const profile = buildPublicProfileResponse(auth.userId, target);
  return c.json(profile.payload);
});

usersRoutes.get("/:username", (c) => {
  const auth = c.get("auth");
  const normalizedUsername = c.req.param("username").trim().replace(/^@/, "").toLowerCase();

  const target = db
    .select({
      id: users.id,
      username: users.username,
      displayName: users.displayName,
      bio: users.bio,
      avatarUrl: users.avatarUrl,
      identityPubKey: users.identityPubKey,
      lastSeenAt: users.lastSeenAt,
      hideLastSeen: users.hideLastSeen,
      createdAt: users.createdAt,
    })
    .from(users)
    .where(eq(users.username, normalizedUsername))
    .get();

  if (!target) {
    return c.json({ error: "User not found" }, 404);
  }

  const profile = buildPublicProfileResponse(auth.userId, target);
  if (profile.blockedByTarget) {
    return c.json({ error: "User not found" }, 404);
  }

  return c.json(profile.payload);
});
