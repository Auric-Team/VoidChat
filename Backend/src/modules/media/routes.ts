import { and, eq } from "drizzle-orm";
import { Hono } from "hono";
import { ulid } from "ulid";
import { env } from "../../config/env";
import { db } from "../../db/client";
import {
  conversationMembers,
  mediaObjects,
  messages,
  posts,
  relationships,
  stories,
} from "../../db/schema/index";
import { type AppVariables, authMiddleware } from "../../middleware/auth";
import { isBlockedBetween } from "../chat/service";
import {
  LocalDiskMediaStorage,
  type MediaStorage,
  UnsupportedMediaTypeError,
  assertAllowedMimeType,
} from "./storage";

function parseOptionalInt(raw: string | File | null): number | null {
  if (typeof raw !== "string" || raw.trim() === "") return null;
  const parsed = Number.parseInt(raw, 10);
  return Number.isFinite(parsed) && parsed >= 0 ? parsed : null;
}

function parseBoolean(raw: string | File | null): boolean {
  if (typeof raw !== "string") return false;
  const lowered = raw.trim().toLowerCase();
  return lowered === "true" || lowered === "1";
}

function canReadMedia(userId: string, media: typeof mediaObjects.$inferSelect): boolean {
  if (media.uploaderId === userId) return true;
  if (!media.isEncrypted) return true;

  // Check if attached to any message in a conversation the user belongs to.
  const msgAccess = db
    .select({ conversationId: messages.conversationId })
    .from(messages)
    .innerJoin(
      conversationMembers,
      and(
        eq(conversationMembers.conversationId, messages.conversationId),
        eq(conversationMembers.userId, userId),
      ),
    )
    .where(eq(messages.mediaId, media.id))
    .get();
  if (msgAccess) return true;

  // Check if attached to an active story visible to the user.
  const now = Date.now();
  const story = db
    .select({ userId: stories.userId, audience: stories.audience, expiresAt: stories.expiresAt })
    .from(stories)
    .where(eq(stories.mediaId, media.id))
    .get();
  if (story && story.expiresAt > now) {
    if (isBlockedBetween(userId, story.userId)) return false;
    const requiredRel = story.audience === "close_friends" ? "close_friend" : "follow";
    const rel = db
      .select({ type: relationships.type })
      .from(relationships)
      .where(
        and(
          eq(relationships.userId, story.audience === "close_friends" ? story.userId : userId),
          eq(relationships.targetId, story.audience === "close_friends" ? userId : story.userId),
          eq(relationships.type, requiredRel),
        ),
      )
      .get();
    if (rel) return true;
  }

  // Check if referenced by a post from a non-blocked user.
  const uploaderPosts = db
    .select({ mediaIdsJson: posts.mediaIdsJson })
    .from(posts)
    .where(eq(posts.userId, media.uploaderId))
    .all();
  if (uploaderPosts.length > 0 && !isBlockedBetween(userId, media.uploaderId)) {
    for (const post of uploaderPosts) {
      try {
        const ids: unknown = JSON.parse(post.mediaIdsJson);
        if (Array.isArray(ids) && ids.includes(media.id)) {
          return true;
        }
      } catch {
        // Ignore malformed JSON.
      }
    }
  }

  return false;
}

export function createMediaRoutes(
  storage: MediaStorage = new LocalDiskMediaStorage(env.MEDIA_DIR),
  maxBytes: number = env.MAX_MEDIA_BYTES,
) {
  const router = new Hono<{ Variables: AppVariables }>();
  router.use("*", authMiddleware);

  router.post("/upload", async (c) => {
    const auth = c.get("auth");

    const contentLengthHeader = c.req.header("content-length");
    if (contentLengthHeader) {
      const declared = Number.parseInt(contentLengthHeader, 10);
      if (Number.isFinite(declared) && declared > maxBytes + 1024 * 1024) {
        return c.json({ error: `Media exceeds maximum size of ${maxBytes} bytes` }, 413);
      }
    }

    const formData = await c.req.formData().catch(() => null);
    if (!formData) {
      return c.json({ error: "Expected multipart/form-data payload" }, 400);
    }

    const fileEntry = formData.get("file");
    if (!(fileEntry instanceof File)) {
      return c.json({ error: "Missing 'file' field" }, 400);
    }

    if (fileEntry.size === 0) {
      return c.json({ error: "Uploaded file is empty" }, 400);
    }
    if (fileEntry.size > maxBytes) {
      return c.json({ error: `File exceeds maximum size of ${maxBytes} bytes` }, 413);
    }

    const overrideMime = formData.get("mimeType");
    const rawMime =
      typeof overrideMime === "string" && overrideMime.trim() !== ""
        ? overrideMime
        : fileEntry.type || "application/octet-stream";

    let mimeType: string;
    try {
      mimeType = assertAllowedMimeType(rawMime);
    } catch (err) {
      if (err instanceof UnsupportedMediaTypeError) {
        return c.json({ error: err.message }, 415);
      }
      throw err;
    }

    const isEncrypted = parseBoolean(formData.get("isEncrypted"));
    const width = parseOptionalInt(formData.get("width"));
    const height = parseOptionalInt(formData.get("height"));
    const durationMs = parseOptionalInt(formData.get("durationMs"));
    const expiresAt = parseOptionalInt(formData.get("expiresAt"));

    const saved = await storage.save(fileEntry, mimeType, fileEntry.name);
    const id = ulid();
    const createdAt = Date.now();

    try {
      db.insert(mediaObjects)
        .values({
          id,
          uploaderId: auth.userId,
          mimeType: saved.mimeType,
          sizeBytes: saved.sizeBytes,
          width,
          height,
          durationMs,
          storageKey: saved.storageKey,
          isEncrypted,
          sha256: saved.sha256,
          expiresAt,
          createdAt,
        })
        .run();
    } catch (err) {
      await storage.remove(saved.storageKey);
      throw err;
    }

    return c.json(
      {
        media: {
          id,
          mimeType: saved.mimeType,
          sizeBytes: saved.sizeBytes,
          width,
          height,
          durationMs,
          isEncrypted,
          sha256: saved.sha256,
          expiresAt,
          createdAt,
          url: `/api/media/${id}`,
        },
      },
      201,
    );
  });

  router.get("/:id", async (c) => {
    const auth = c.get("auth");
    const mediaId = c.req.param("id");

    const media = db
      .select()
      .from(mediaObjects)
      .where(eq(mediaObjects.id, mediaId))
      .get();
    if (!media) {
      return c.json({ error: "Media not found" }, 404);
    }

    if (media.expiresAt !== null && media.expiresAt <= Date.now()) {
      return c.json({ error: "Media has expired" }, 410);
    }

    if (!canReadMedia(auth.userId, media)) {
      return c.json({ error: "Forbidden" }, 403);
    }

    const etag = `"${media.sha256}"`;
    const ifNoneMatch = c.req.header("if-none-match");
    if (ifNoneMatch && ifNoneMatch === etag) {
      return c.body(null, 304, { ETag: etag });
    }

    const stream = await storage.readStream(media.storageKey);
    if (!stream) {
      return c.json({ error: "Media blob missing" }, 404);
    }

    const cacheControl =
      media.expiresAt !== null
        ? "private, max-age=60"
        : "private, max-age=31536000, immutable";

    return new Response(stream, {
      status: 200,
      headers: {
        "Content-Type": media.mimeType,
        "Content-Length": String(media.sizeBytes),
        ETag: etag,
        "Cache-Control": cacheControl,
        "X-Content-Type-Options": "nosniff",
      },
    });
  });

  return router;
}

export const mediaRoutes = createMediaRoutes();
