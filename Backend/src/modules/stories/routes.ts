import { and, count, desc, eq, gt, inArray } from "drizzle-orm";
import { Hono } from "hono";
import { ulid } from "ulid";
import { z } from "zod";
import { db } from "../../db/client";
import { mediaObjects, relationships, stories, storyViews, users } from "../../db/schema/index";
import { type AppVariables, authMiddleware } from "../../middleware/auth";
import { getBlockedSetForUsers, isBlockedBetween } from "../chat/service";

const STORY_TTL_MS = 24 * 60 * 60 * 1000;

const createStorySchema = z.object({
  mediaId: z.string().trim().min(1).max(128),
  caption: z.string().trim().max(300).optional(),
  audience: z.enum(["followers", "close_friends"]).default("followers"),
});

export function createStoriesRoutes() {
  const router = new Hono<{ Variables: AppVariables }>();
  router.use("*", authMiddleware);

  router.get("/", (c) => {
    const auth = c.get("auth");
    const now = Date.now();

    const rows = db
      .select({
        id: stories.id,
        userId: stories.userId,
        mediaId: stories.mediaId,
        caption: stories.caption,
        audience: stories.audience,
        expiresAt: stories.expiresAt,
        createdAt: stories.createdAt,
        authorUsername: users.username,
        authorDisplayName: users.displayName,
        authorAvatarUrl: users.avatarUrl,
      })
      .from(stories)
      .innerJoin(users, eq(users.id, stories.userId))
      .where(gt(stories.expiresAt, now))
      .orderBy(desc(stories.createdAt))
      .all();

    if (rows.length === 0) {
      return c.json({ groups: [] });
    }

    const authorIds = Array.from(new Set(rows.map((r) => r.userId)));
    const otherAuthorIds = authorIds.filter((id) => id !== auth.userId);
    const blocked = getBlockedSetForUsers(auth.userId, otherAuthorIds);

    const closeFriendAuthorRows =
      otherAuthorIds.length > 0
        ? db
            .select({ userId: relationships.userId })
            .from(relationships)
            .where(
              and(
                inArray(relationships.userId, otherAuthorIds),
                eq(relationships.targetId, auth.userId),
                eq(relationships.type, "close_friend"),
              ),
            )
            .all()
        : [];
    const closeFriendAuthors = new Set(closeFriendAuthorRows.map((r) => r.userId));

    const visible = rows.filter((r) => {
      if (r.userId === auth.userId) return true;
      if (blocked.has(r.userId)) return false;
      if (r.audience === "close_friends") {
        return closeFriendAuthors.has(r.userId);
      }
      return true;
    });

    if (visible.length === 0) {
      return c.json({ groups: [] });
    }

    const visibleIds = visible.map((r) => r.id);
    const viewedRows = db
      .select({ storyId: storyViews.storyId })
      .from(storyViews)
      .where(and(inArray(storyViews.storyId, visibleIds), eq(storyViews.viewerId, auth.userId)))
      .all();
    const viewedSet = new Set(viewedRows.map((r) => r.storyId));

    const ownStoryIds = visible.filter((r) => r.userId === auth.userId).map((r) => r.id);
    const viewCounts = new Map<string, number>();
    if (ownStoryIds.length > 0) {
      const countRows = db
        .select({ storyId: storyViews.storyId, value: count() })
        .from(storyViews)
        .where(inArray(storyViews.storyId, ownStoryIds))
        .groupBy(storyViews.storyId)
        .all();
      for (const row of countRows) {
        viewCounts.set(row.storyId, row.value);
      }
    }

    type StoryItem = {
      id: string;
      userId: string;
      mediaId: string;
      mediaUrl: string;
      caption: string | null;
      audience: "followers" | "close_friends";
      expiresAt: number;
      createdAt: number;
      viewedByMe: boolean;
      viewCount?: number;
    };

    type StoryGroup = {
      author: {
        id: string;
        username: string;
        displayName: string;
        avatarUrl: string | null;
      };
      hasUnviewed: boolean;
      latestAt: number;
      stories: StoryItem[];
    };

    const grouped = new Map<string, StoryGroup>();
    for (const r of visible) {
      let group = grouped.get(r.userId);
      if (!group) {
        group = {
          author: {
            id: r.userId,
            username: r.authorUsername,
            displayName: r.authorDisplayName,
            avatarUrl: r.authorAvatarUrl,
          },
          hasUnviewed: false,
          latestAt: r.createdAt,
          stories: [],
        };
        grouped.set(r.userId, group);
      }

      const viewedByMe = r.userId === auth.userId ? true : viewedSet.has(r.id);
      if (!viewedByMe) {
        group.hasUnviewed = true;
      }
      if (r.createdAt > group.latestAt) {
        group.latestAt = r.createdAt;
      }

      const item: StoryItem = {
        id: r.id,
        userId: r.userId,
        mediaId: r.mediaId,
        mediaUrl: `/api/media/${r.mediaId}`,
        caption: r.caption,
        audience: r.audience,
        expiresAt: r.expiresAt,
        createdAt: r.createdAt,
        viewedByMe,
      };
      if (r.userId === auth.userId) {
        item.viewCount = viewCounts.get(r.id) ?? 0;
      }
      group.stories.push(item);
    }

    const groups = Array.from(grouped.values());
    for (const group of groups) {
      group.stories.sort((a, b) => a.createdAt - b.createdAt);
    }

    groups.sort((a, b) => {
      if (a.author.id === auth.userId) return -1;
      if (b.author.id === auth.userId) return 1;
      return b.latestAt - a.latestAt;
    });

    return c.json({ groups });
  });

  router.post("/", async (c) => {
    const auth = c.get("auth");
    const body = await c.req.json().catch(() => null);
    const parsed = createStorySchema.safeParse(body);
    if (!parsed.success) {
      return c.json({ error: "Invalid request payload", details: parsed.error.flatten() }, 400);
    }

    const media = db
      .select({
        id: mediaObjects.id,
        uploaderId: mediaObjects.uploaderId,
        isEncrypted: mediaObjects.isEncrypted,
      })
      .from(mediaObjects)
      .where(eq(mediaObjects.id, parsed.data.mediaId))
      .get();

    if (!media) {
      return c.json({ error: "Media not found" }, 404);
    }
    if (media.uploaderId !== auth.userId) {
      return c.json({ error: "Cannot use another user's media object" }, 403);
    }
    if (media.isEncrypted) {
      return c.json({ error: "Stories require non-encrypted public media" }, 400);
    }

    const now = Date.now();
    const id = ulid();
    const expiresAt = now + STORY_TTL_MS;
    const caption = parsed.data.caption && parsed.data.caption.length > 0 ? parsed.data.caption : null;

    db.insert(stories)
      .values({
        id,
        userId: auth.userId,
        mediaId: parsed.data.mediaId,
        caption,
        audience: parsed.data.audience,
        expiresAt,
        createdAt: now,
      })
      .run();

    return c.json(
      {
        story: {
          id,
          userId: auth.userId,
          mediaId: parsed.data.mediaId,
          mediaUrl: `/api/media/${parsed.data.mediaId}`,
          caption,
          audience: parsed.data.audience,
          expiresAt,
          createdAt: now,
          viewedByMe: true,
          viewCount: 0,
        },
      },
      201,
    );
  });

  router.post("/:id/view", (c) => {
    const auth = c.get("auth");
    const storyId = c.req.param("id");
    const now = Date.now();

    const story = db
      .select({
        id: stories.id,
        userId: stories.userId,
        audience: stories.audience,
        expiresAt: stories.expiresAt,
      })
      .from(stories)
      .where(eq(stories.id, storyId))
      .get();

    if (!story) {
      return c.json({ error: "Story not found" }, 404);
    }
    if (story.expiresAt <= now) {
      return c.json({ error: "Story has expired" }, 410);
    }

    if (story.userId !== auth.userId) {
      if (isBlockedBetween(auth.userId, story.userId)) {
        return c.json({ error: "Story not found" }, 404);
      }
      if (story.audience === "close_friends") {
        const cf = db
          .select({ type: relationships.type })
          .from(relationships)
          .where(
            and(
              eq(relationships.userId, story.userId),
              eq(relationships.targetId, auth.userId),
              eq(relationships.type, "close_friend"),
            ),
          )
          .get();
        if (!cf) {
          return c.json({ error: "Forbidden" }, 403);
        }
      }

      db.insert(storyViews)
        .values({
          storyId,
          viewerId: auth.userId,
          viewedAt: now,
        })
        .onConflictDoNothing()
        .run();
    }

    return c.json({ viewed: true, storyId });
  });

  router.get("/:id/viewers", (c) => {
    const auth = c.get("auth");
    const storyId = c.req.param("id");

    const story = db
      .select({ id: stories.id, userId: stories.userId })
      .from(stories)
      .where(eq(stories.id, storyId))
      .get();

    if (!story) {
      return c.json({ error: "Story not found" }, 404);
    }
    if (story.userId !== auth.userId) {
      return c.json({ error: "Forbidden" }, 403);
    }

    const viewers = db
      .select({
        userId: storyViews.viewerId,
        username: users.username,
        displayName: users.displayName,
        avatarUrl: users.avatarUrl,
        viewedAt: storyViews.viewedAt,
      })
      .from(storyViews)
      .innerJoin(users, eq(users.id, storyViews.viewerId))
      .where(eq(storyViews.storyId, storyId))
      .orderBy(desc(storyViews.viewedAt))
      .all();

    return c.json({ viewers });
  });

  router.delete("/:id", (c) => {
    const auth = c.get("auth");
    const storyId = c.req.param("id");

    const story = db
      .select({ id: stories.id, userId: stories.userId })
      .from(stories)
      .where(eq(stories.id, storyId))
      .get();

    if (!story) {
      return c.json({ error: "Story not found" }, 404);
    }
    if (story.userId !== auth.userId) {
      return c.json({ error: "Forbidden" }, 403);
    }

    db.delete(stories).where(eq(stories.id, storyId)).run();
    return c.json({ deleted: true, id: storyId });
  });

  return router;
}

export const storiesRoutes = createStoriesRoutes();
