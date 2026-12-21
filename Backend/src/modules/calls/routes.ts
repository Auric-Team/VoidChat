import { createHmac } from "node:crypto";
import { Hono } from "hono";
import { env } from "../../config/env";
import { type AppVariables, authMiddleware } from "../../middleware/auth";

export const callsRoutes = new Hono<{ Variables: AppVariables }>();

callsRoutes.use("*", authMiddleware);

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
