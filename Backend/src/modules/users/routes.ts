import { and, eq, inArray, ne, or, sql } from "drizzle-orm";
import { Hono } from "hono";
import { z } from "zod";
import { db } from "../../db/client";
import { relationships, users } from "../../db/schema/index";
import { type AppVariables, authMiddleware } from "../../middleware/auth";

const updateProfileSchema = z
  .object({
    displayName: z.string().trim().min(1).max(64).optional(),
    bio: z.string().trim().max(240).optional(),
    avatarUrl: z.string().trim().url().max(512).nullable().optional(),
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
    displayName: string;
    bio: string;
    avatarUrl: string | null;
  }> = {};

  if (parsed.data.displayName !== undefined) patch.displayName = parsed.data.displayName;
  if (parsed.data.bio !== undefined) patch.bio = parsed.data.bio;
  if (parsed.data.avatarUrl !== undefined) patch.avatarUrl = parsed.data.avatarUrl;

  db.update(users).set(patch).where(eq(users.id, auth.userId)).run();

  const updated = db
    .select({
      id: users.id,
      username: users.username,
      displayName: users.displayName,
      bio: users.bio,
      avatarUrl: users.avatarUrl,
      email: users.email,
      identityPubKey: users.identityPubKey,
      createdAt: users.createdAt,
    })
    .from(users)
    .where(eq(users.id, auth.userId))
    .get();

  if (!updated) {
    return c.json({ error: "User not found" }, 404);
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
      createdAt: users.createdAt,
    })
    .from(users)
    .where(eq(users.username, normalizedUsername))
    .get();

  if (!target) {
    return c.json({ error: "User not found" }, 404);
  }

  if (target.id === auth.userId) {
    return c.json({
      user: target,
      relationship: {
        isSelf: true,
        isFollowing: false,
        isFollowedBy: false,
        isCloseFriend: false,
        isBlocked: false,
        isBlockedBy: false,
      },
    });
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
        and(eq(relationships.userId, auth.userId), eq(relationships.targetId, target.id)),
        and(eq(relationships.userId, target.id), eq(relationships.targetId, auth.userId)),
      ),
    )
    .all();

  const isFollowing = relRows.some(
    (r) => r.userId === auth.userId && r.targetId === target.id && r.type === "follow",
  );
  const isFollowedBy = relRows.some(
    (r) => r.userId === target.id && r.targetId === auth.userId && r.type === "follow",
  );
  const isCloseFriend = relRows.some(
    (r) => r.userId === auth.userId && r.targetId === target.id && r.type === "close_friend",
  );
  const isBlocked = relRows.some(
    (r) => r.userId === auth.userId && r.targetId === target.id && r.type === "block",
  );
  const isBlockedBy = relRows.some(
    (r) => r.userId === target.id && r.targetId === auth.userId && r.type === "block",
  );

  if (isBlockedBy) {
    return c.json({ error: "User not found" }, 404);
  }

  return c.json({
    user: target,
    relationship: {
      isSelf: false,
      isFollowing,
      isFollowedBy,
      isCloseFriend,
      isBlocked,
      isBlockedBy: false,
    },
  });
});
