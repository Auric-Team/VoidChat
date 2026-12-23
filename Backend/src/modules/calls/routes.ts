import { createHmac } from "node:crypto";
import { and, desc, eq, inArray, or } from "drizzle-orm";
import { Hono } from "hono";
import { env } from "../../config/env";
import { db } from "../../db/client";
import { callLogs, users } from "../../db/schema/index";
import { type AppVariables, authMiddleware } from "../../middleware/auth";

export const callsRoutes = new Hono<{ Variables: AppVariables }>();

callsRoutes.use("*", authMiddleware);

function parseLimit(raw: string | undefined): number {
  if (!raw) return 50;
  const parsed = Number.parseInt(raw, 10);
  if (!Number.isFinite(parsed) || parsed < 1) return 50;
  return Math.min(parsed, 100);
}

callsRoutes.get("/ice-servers", (c) => {
  const auth = c.get("auth");
  const expiresAt = Math.floor(Date.now() / 1000) + env.TURN_TTL_SECONDS;
  const username = `${expiresAt}:${auth.userId}`;
  const credential = createHmac("sha1", env.TURN_SECRET).update(username).digest("base64");

  return c.json({
    iceServers: [
      {
        urls: [`stun:${env.TURN_HOST}:${env.TURN_PORT}`],
      },
      {
        urls: [
          `turn:${env.TURN_HOST}:${env.TURN_PORT}?transport=udp`,
          `turn:${env.TURN_HOST}:${env.TURN_PORT}?transport=tcp`,
        ],
        username,
        credential,
      },
    ],
    ttlSeconds: env.TURN_TTL_SECONDS,
  });
});

callsRoutes.get("/history", (c) => {
  const auth = c.get("auth");
  const filter = (c.req.query("filter") ?? "all").trim().toLowerCase();
  const limit = parseLimit(c.req.query("limit"));

  const whereClause =
    filter === "missed"
      ? and(
          eq(callLogs.calleeId, auth.userId),
          inArray(callLogs.outcome, ["missed", "cancelled"]),
        )
      : or(eq(callLogs.callerId, auth.userId), eq(callLogs.calleeId, auth.userId));

  const rows = db
    .select()
    .from(callLogs)
    .where(whereClause)
    .orderBy(desc(callLogs.startedAt))
    .limit(limit)
    .all();

  if (rows.length === 0) {
    return c.json({ calls: [] });
  }

  const peerIds = Array.from(
    new Set(rows.map((r) => (r.callerId === auth.userId ? r.calleeId : r.callerId))),
  );
  const peerRows = db
    .select({
      id: users.id,
      username: users.username,
      displayName: users.displayName,
      avatarUrl: users.avatarUrl,
    })
    .from(users)
    .where(inArray(users.id, peerIds))
    .all();
  const peerMap = new Map(peerRows.map((p) => [p.id, p]));

  return c.json({
    calls: rows.map((row) => {
      const direction = row.callerId === auth.userId ? ("outgoing" as const) : ("incoming" as const);
      const peerId = direction === "outgoing" ? row.calleeId : row.callerId;
      const peer = peerMap.get(peerId) ?? {
        id: peerId,
        username: "unknown",
        displayName: "Deleted User",
        avatarUrl: null,
      };
      return {
        id: row.id,
        callId: row.callId,
        conversationId: row.conversationId,
        callerId: row.callerId,
        calleeId: row.calleeId,
        mediaType: row.mediaType,
        outcome: row.outcome,
        durationSeconds: row.durationSeconds,
        startedAt: row.startedAt,
        answeredAt: row.answeredAt,
        endedAt: row.endedAt,
        direction,
        peer,
      };
    }),
  });
});

callsRoutes.delete("/history/:id", (c) => {
  const auth = c.get("auth");
  const id = c.req.param("id").trim();

  const existing = db
    .select({ id: callLogs.id, callerId: callLogs.callerId, calleeId: callLogs.calleeId })
    .from(callLogs)
    .where(eq(callLogs.id, id))
    .get();

  if (!existing) {
    return c.json({ error: "Call log not found" }, 404);
  }
  if (existing.callerId !== auth.userId && existing.calleeId !== auth.userId) {
    return c.json({ error: "Forbidden" }, 403);
  }

  db.delete(callLogs).where(eq(callLogs.id, id)).run();
  return c.json({ deleted: true, id });
});
