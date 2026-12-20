import { and, asc, count, desc, eq, inArray, lt, notInArray } from "drizzle-orm";
import { Hono } from "hono";
import { ulid } from "ulid";
import { z } from "zod";
import { db } from "../../db/client";
import {
  mediaObjects,
  postComments,
  postLikes,
  postSaves,
  posts,
  relationships,
  users,
} from "../../db/schema/index";
import { type AppVariables, authMiddleware } from "../../middleware/auth";
import { isBlockedBetween } from "../chat/service";

const createPostSchema = z.object({
  mediaIds: z.array(z.string().trim().min(1).max(128)).min(1).max(10),
  caption: z.string().trim().max(2200).default(""),
  kind: z.enum(["photo", "video"]).default("photo"),
});

const createCommentSchema = z.object({
  body: z.string().trim().min(1).max(1000),
  replyToId: z.string().trim().min(1).max(128).optional(),
});

function parseMediaIds(raw: string): string[] {
  try {
    const parsed: unknown = JSON.parse(raw);
    if (!Array.isArray(parsed)) return [];
    return parsed.filter((id): id is string => typeof id === "string" && id.length > 0);
  } catch {
    return [];
  }
}

function getAllBlockedUserIds(currentUserId: string): string[] {
  const rows = db
    .select({ userId: relationships.userId, targetId: relationships.targetId })
    .from(relationships)
    .where(eq(relationships.type, "block"))
    .all();

  const blocked = new Set<string>();
  for (const row of rows) {
    if (row.userId === currentUserId) blocked.add(row.targetId);
    if (row.targetId === currentUserId) blocked.add(row.userId);
  }
  return Array.from(blocked);
}

export function createFeedRoutes() {
  const router = new Hono<{ Variables: AppVariables }>();
  router.use("*", authMiddleware);

  router.get("/", (c) => {
    const auth = c.get("auth");
    const before = c.req.query("before")?.trim();
    const filterUserId = c.req.query("userId")?.trim();
    const rawLimit = Number.parseInt(c.req.query("limit") ?? "20", 10);
    const limit = Number.isFinite(rawLimit) ? Math.min(Math.max(rawLimit, 1), 50) : 20;

    if (filterUserId && filterUserId !== auth.userId && isBlockedBetween(auth.userId, filterUserId)) {
      return c.json({ posts: [], hasMore: false, nextCursor: null });
    }

    const conditions = [];
    if (filterUserId) {
      conditions.push(eq(posts.userId, filterUserId));
    } else {
      const blockedIds = getAllBlockedUserIds(auth.userId);
      if (blockedIds.length > 0) {
        conditions.push(notInArray(posts.userId, blockedIds));
      }
    }
    if (before) {
      conditions.push(lt(posts.id, before));
    }

    const rows = db
      .select({
        id: posts.id,
        userId: posts.userId,
        mediaIdsJson: posts.mediaIdsJson,
        caption: posts.caption,
        kind: posts.kind,
        createdAt: posts.createdAt,
        authorUsername: users.username,
        authorDisplayName: users.displayName,
        authorAvatarUrl: users.avatarUrl,
      })
      .from(posts)
      .innerJoin(users, eq(users.id, posts.userId))
      .where(conditions.length > 0 ? and(...conditions) : undefined)
      .orderBy(desc(posts.id))
      .limit(limit + 1)
      .all();

    const hasMore = rows.length > limit;
    const page = hasMore ? rows.slice(0, limit) : rows;
    if (page.length === 0) {
      return c.json({ posts: [], hasMore: false, nextCursor: null });
    }

    const postIds = page.map((p) => p.id);

    const likeCountRows = db
      .select({ postId: postLikes.postId, value: count() })
      .from(postLikes)
      .where(inArray(postLikes.postId, postIds))
      .groupBy(postLikes.postId)
      .all();
    const likeCounts = new Map(likeCountRows.map((r) => [r.postId, r.value]));

    const commentCountRows = db
      .select({ postId: postComments.postId, value: count() })
      .from(postComments)
      .where(inArray(postComments.postId, postIds))
      .groupBy(postComments.postId)
      .all();
    const commentCounts = new Map(commentCountRows.map((r) => [r.postId, r.value]));

    const myLikes = new Set(
      db
        .select({ postId: postLikes.postId })
        .from(postLikes)
        .where(and(inArray(postLikes.postId, postIds), eq(postLikes.userId, auth.userId)))
        .all()
        .map((r) => r.postId),
    );

    const mySaves = new Set(
      db
        .select({ postId: postSaves.postId })
        .from(postSaves)
        .where(and(inArray(postSaves.postId, postIds), eq(postSaves.userId, auth.userId)))
        .all()
        .map((r) => r.postId),
    );

    const items = page.map((p) => {
      const mediaIds = parseMediaIds(p.mediaIdsJson);
      return {
        id: p.id,
        userId: p.userId,
        author: {
          id: p.userId,
          username: p.authorUsername,
          displayName: p.authorDisplayName,
          avatarUrl: p.authorAvatarUrl,
        },
        mediaIds,
        mediaUrls: mediaIds.map((id) => `/api/media/${id}`),
        caption: p.caption,
        kind: p.kind,
        likeCount: likeCounts.get(p.id) ?? 0,
        commentCount: commentCounts.get(p.id) ?? 0,
        likedByMe: myLikes.has(p.id),
        savedByMe: mySaves.has(p.id),
        createdAt: p.createdAt,
      };
    });

    return c.json({
      posts: items,
      hasMore,
      nextCursor: hasMore ? (page[page.length - 1]?.id ?? null) : null,
    });
  });

  router.post("/posts", async (c) => {
    const auth = c.get("auth");
    const body = await c.req.json().catch(() => null);
    const parsed = createPostSchema.safeParse(body);
    if (!parsed.success) {
      return c.json({ error: "Invalid request payload", details: parsed.error.flatten() }, 400);
    }

    const uniqueMediaIds = Array.from(new Set(parsed.data.mediaIds));
    const mediaRows = db
      .select({
        id: mediaObjects.id,
        uploaderId: mediaObjects.uploaderId,
        isEncrypted: mediaObjects.isEncrypted,
      })
      .from(mediaObjects)
      .where(inArray(mediaObjects.id, uniqueMediaIds))
      .all();

    if (mediaRows.length !== uniqueMediaIds.length) {
      return c.json({ error: "One or more media objects were not found" }, 404);
    }
    for (const media of mediaRows) {
      if (media.uploaderId !== auth.userId) {
        return c.json({ error: "Cannot attach another user's media object" }, 403);
      }
      if (media.isEncrypted) {
        return c.json({ error: "Feed posts require non-encrypted public media" }, 400);
      }
    }

    const author = db
      .select({
        id: users.id,
        username: users.username,
        displayName: users.displayName,
        avatarUrl: users.avatarUrl,
      })
      .from(users)
      .where(eq(users.id, auth.userId))
      .get();
    if (!author) {
      return c.json({ error: "User not found" }, 404);
    }

    const now = Date.now();
    const id = ulid();
    db.insert(posts)
      .values({
        id,
        userId: auth.userId,
        mediaIdsJson: JSON.stringify(uniqueMediaIds),
        caption: parsed.data.caption,
        kind: parsed.data.kind,
        createdAt: now,
      })
      .run();

    return c.json(
      {
        post: {
          id,
          userId: auth.userId,
          author,
          mediaIds: uniqueMediaIds,
          mediaUrls: uniqueMediaIds.map((mId) => `/api/media/${mId}`),
          caption: parsed.data.caption,
          kind: parsed.data.kind,
          likeCount: 0,
          commentCount: 0,
          likedByMe: false,
          savedByMe: false,
          createdAt: now,
        },
      },
      201,
    );
  });

  router.delete("/posts/:id", (c) => {
    const auth = c.get("auth");
    const postId = c.req.param("id");

    const post = db
      .select({ id: posts.id, userId: posts.userId })
      .from(posts)
      .where(eq(posts.id, postId))
      .get();
    if (!post) {
      return c.json({ error: "Post not found" }, 404);
    }
    if (post.userId !== auth.userId) {
      return c.json({ error: "Forbidden" }, 403);
    }

    db.delete(posts).where(eq(posts.id, postId)).run();
    return c.json({ deleted: true, id: postId });
  });

  router.post("/posts/:id/like", (c) => {
    const auth = c.get("auth");
    const postId = c.req.param("id");

    const post = db
      .select({ id: posts.id, userId: posts.userId })
      .from(posts)
      .where(eq(posts.id, postId))
      .get();
    if (!post || (post.userId !== auth.userId && isBlockedBetween(auth.userId, post.userId))) {
      return c.json({ error: "Post not found" }, 404);
    }

    const existing = db
      .select({ postId: postLikes.postId })
      .from(postLikes)
      .where(and(eq(postLikes.postId, postId), eq(postLikes.userId, auth.userId)))
      .get();

    let liked: boolean;
    if (existing) {
      db.delete(postLikes)
        .where(and(eq(postLikes.postId, postId), eq(postLikes.userId, auth.userId)))
        .run();
      liked = false;
    } else {
      db.insert(postLikes)
        .values({ postId, userId: auth.userId, createdAt: Date.now() })
        .run();
      liked = true;
    }

    const countRow = db
      .select({ value: count() })
      .from(postLikes)
      .where(eq(postLikes.postId, postId))
      .get();

    return c.json({ liked, likeCount: countRow?.value ?? 0 });
  });

  router.post("/posts/:id/save", (c) => {
    const auth = c.get("auth");
    const postId = c.req.param("id");

    const post = db
      .select({ id: posts.id, userId: posts.userId })
      .from(posts)
      .where(eq(posts.id, postId))
      .get();
    if (!post || (post.userId !== auth.userId && isBlockedBetween(auth.userId, post.userId))) {
      return c.json({ error: "Post not found" }, 404);
    }

    const existing = db
      .select({ postId: postSaves.postId })
      .from(postSaves)
      .where(and(eq(postSaves.postId, postId), eq(postSaves.userId, auth.userId)))
      .get();

    let saved: boolean;
    if (existing) {
      db.delete(postSaves)
        .where(and(eq(postSaves.postId, postId), eq(postSaves.userId, auth.userId)))
        .run();
      saved = false;
    } else {
      db.insert(postSaves)
        .values({ postId, userId: auth.userId, createdAt: Date.now() })
        .run();
      saved = true;
    }

    return c.json({ saved });
  });

  router.get("/posts/:id/comments", (c) => {
    const auth = c.get("auth");
    const postId = c.req.param("id");

    const post = db
      .select({ id: posts.id, userId: posts.userId })
      .from(posts)
      .where(eq(posts.id, postId))
      .get();
    if (!post || (post.userId !== auth.userId && isBlockedBetween(auth.userId, post.userId))) {
      return c.json({ error: "Post not found" }, 404);
    }

    const blockedIds = getAllBlockedUserIds(auth.userId);
    const conditions = [eq(postComments.postId, postId)];
    if (blockedIds.length > 0) {
      conditions.push(notInArray(postComments.userId, blockedIds));
    }

    const rows = db
      .select({
        id: postComments.id,
        postId: postComments.postId,
        userId: postComments.userId,
        body: postComments.body,
        replyToId: postComments.replyToId,
        createdAt: postComments.createdAt,
        authorUsername: users.username,
        authorDisplayName: users.displayName,
        authorAvatarUrl: users.avatarUrl,
      })
      .from(postComments)
      .innerJoin(users, eq(users.id, postComments.userId))
      .where(and(...conditions))
      .orderBy(asc(postComments.createdAt), asc(postComments.id))
      .all();

    return c.json({
      comments: rows.map((r) => ({
        id: r.id,
        postId: r.postId,
        userId: r.userId,
        author: {
          id: r.userId,
          username: r.authorUsername,
          displayName: r.authorDisplayName,
          avatarUrl: r.authorAvatarUrl,
        },
        body: r.body,
        replyToId: r.replyToId,
        createdAt: r.createdAt,
      })),
    });
  });

  router.post("/posts/:id/comments", async (c) => {
    const auth = c.get("auth");
    const postId = c.req.param("id");
    const body = await c.req.json().catch(() => null);
    const parsed = createCommentSchema.safeParse(body);
    if (!parsed.success) {
      return c.json({ error: "Invalid request payload", details: parsed.error.flatten() }, 400);
    }

    const post = db
      .select({ id: posts.id, userId: posts.userId })
      .from(posts)
      .where(eq(posts.id, postId))
      .get();
    if (!post || (post.userId !== auth.userId && isBlockedBetween(auth.userId, post.userId))) {
      return c.json({ error: "Post not found" }, 404);
    }

    if (parsed.data.replyToId) {
      const parent = db
        .select({ id: postComments.id, postId: postComments.postId })
        .from(postComments)
        .where(eq(postComments.id, parsed.data.replyToId))
        .get();
      if (!parent || parent.postId !== postId) {
        return c.json({ error: "Reply target not found in post" }, 400);
      }
    }

    const author = db
      .select({
        id: users.id,
        username: users.username,
        displayName: users.displayName,
        avatarUrl: users.avatarUrl,
      })
      .from(users)
      .where(eq(users.id, auth.userId))
      .get();
    if (!author) {
      return c.json({ error: "User not found" }, 404);
    }

    const now = Date.now();
    const id = ulid();
    db.insert(postComments)
      .values({
        id,
        postId,
        userId: auth.userId,
        body: parsed.data.body,
        replyToId: parsed.data.replyToId ?? null,
        createdAt: now,
      })
      .run();

    return c.json(
      {
        comment: {
          id,
          postId,
          userId: auth.userId,
          author,
          body: parsed.data.body,
          replyToId: parsed.data.replyToId ?? null,
          createdAt: now,
        },
      },
      201,
    );
  });

  return router;
}

export const feedRoutes = createFeedRoutes();
