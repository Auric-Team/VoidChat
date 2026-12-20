import { eq, inArray, lte } from "drizzle-orm";
import { db } from "../db/client";
import { mediaObjects, messages, stories, streaks } from "../db/schema/index";
import type { MediaStorage } from "../modules/media/storage";

export interface ExpiryPassResult {
  expiredMessages: number;
  expiredStories: number;
  expiredMedia: number;
  resetStreaks: number;
}

export async function runExpiryPass(
  storage: MediaStorage,
  now: number = Date.now(),
): Promise<ExpiryPassResult> {
  // Capture mediaIds attached to expiring messages and stories before deleting rows.
  const expiredMsgRows = db
    .select({ id: messages.id, mediaId: messages.mediaId })
    .from(messages)
    .where(lte(messages.expiresAt, now))
    .all();

  const expiredStoryRows = db
    .select({ id: stories.id, mediaId: stories.mediaId })
    .from(stories)
    .where(lte(stories.expiresAt, now))
    .all();

  let expiredMessages = 0;
  if (expiredMsgRows.length > 0) {
    const ids = expiredMsgRows.map((m) => m.id);
    const deleted = db
      .delete(messages)
      .where(inArray(messages.id, ids))
      .returning({ id: messages.id })
      .all();
    expiredMessages = deleted.length;
  }

  let expiredStories = 0;
  if (expiredStoryRows.length > 0) {
    const ids = expiredStoryRows.map((s) => s.id);
    const deleted = db
      .delete(stories)
      .where(inArray(stories.id, ids))
      .returning({ id: stories.id })
      .all();
    expiredStories = deleted.length;
  }

  // Delete media rows that have explicitly expired.
  const expiredMediaRows = db
    .select({ id: mediaObjects.id, storageKey: mediaObjects.storageKey })
    .from(mediaObjects)
    .where(lte(mediaObjects.expiresAt, now))
    .all();

  const storageKeysToRemove = new Set<string>();
  let expiredMedia = 0;

  if (expiredMediaRows.length > 0) {
    const ids = expiredMediaRows.map((m) => m.id);
    const deleted = db
      .delete(mediaObjects)
      .where(inArray(mediaObjects.id, ids))
      .returning({ id: mediaObjects.id })
      .all();
    expiredMedia = deleted.length;
    for (const row of expiredMediaRows) {
      storageKeysToRemove.add(row.storageKey);
    }
  }

  // Remove orphaned media objects from just-expired messages/stories.
  const candidateMediaIds = new Set<string>();
  for (const row of expiredMsgRows) {
    if (row.mediaId) candidateMediaIds.add(row.mediaId);
  }
  for (const row of expiredStoryRows) {
    candidateMediaIds.add(row.mediaId);
  }

  for (const mediaId of candidateMediaIds) {
    const stillMsgRef = db
      .select({ id: messages.id })
      .from(messages)
      .where(eq(messages.mediaId, mediaId))
      .get();
    const stillStoryRef = db
      .select({ id: stories.id })
      .from(stories)
      .where(eq(stories.mediaId, mediaId))
      .get();
    if (stillMsgRef || stillStoryRef) continue;

    const mediaRow = db
      .select({ id: mediaObjects.id, storageKey: mediaObjects.storageKey })
      .from(mediaObjects)
      .where(eq(mediaObjects.id, mediaId))
      .get();
    if (mediaRow) {
      db.delete(mediaObjects).where(eq(mediaObjects.id, mediaRow.id)).run();
      storageKeysToRemove.add(mediaRow.storageKey);
      expiredMedia += 1;
    }
  }

  for (const storageKey of storageKeysToRemove) {
    await storage.remove(storageKey).catch((err) => {
      console.error("[expiry] failed to delete media blob:", storageKey, err);
    });
  }

  const deletedStreaks = db
    .delete(streaks)
    .where(lte(streaks.expiresAt, now))
    .returning({ userA: streaks.userA })
    .all();

  return {
    expiredMessages,
    expiredStories,
    expiredMedia,
    resetStreaks: deletedStreaks.length,
  };
}

export interface ExpiryWorkerHandle {
  stop(): void;
}

export function startExpiryWorker(
  storage: MediaStorage,
  intervalMs = 60_000,
): ExpiryWorkerHandle {
  let running = false;

  const tick = async () => {
    if (running) return;
    running = true;
    try {
      await runExpiryPass(storage);
    } catch (err) {
      console.error("[expiry] worker pass failed:", err);
    } finally {
      running = false;
    }
  };

  const timer = setInterval(() => {
    void tick();
  }, intervalMs);

  if (typeof timer === "object" && "unref" in timer) {
    timer.unref();
  }

  return {
    stop() {
      clearInterval(timer);
    },
  };
}
