import { Hono } from "hono";
import { cors } from "hono/cors";
import { env } from "./config/env";
import { initDb, sqlite } from "./db/client";
import { type AppVariables, verifyAccessToken } from "./middleware/auth";
import { authRoutes } from "./modules/auth/routes";
import { callsRoutes } from "./modules/calls/routes";
import { createChatRoutes } from "./modules/chat/routes";
import { createFeedRoutes } from "./modules/feed/routes";
import { filtersRoutes } from "./modules/filters/routes";
import { createGifsRoutes, type GifsRouteOptions } from "./modules/gifs/routes";
import { createMediaRoutes } from "./modules/media/routes";
import { LocalDiskMediaStorage, type MediaStorage } from "./modules/media/storage";
import { SkydiveRelayManager, type SkydiveRelayOptions } from "./modules/skydive/relay";
import { createSkydiveRoutes } from "./modules/skydive/routes";
import { createStoriesRoutes } from "./modules/stories/routes";
import { createUpdatesRoutes, type UpdatesRouteOptions } from "./modules/updates/routes";
import { usersRoutes } from "./modules/users/routes";
import { startExpiryWorker } from "./workers/expiry";
import type { CallManagerOptions } from "./ws/call_manager";
import { createWsHandlers } from "./ws/handlers";
import { type WsConnectionMode, type WsData, type WsHub, wsHub } from "./ws/hub";

export interface AppOptions {
  hub?: WsHub;
  mediaStorage?: MediaStorage;
  maxMediaBytes?: number;
  enableLogger?: boolean;
  updates?: UpdatesRouteOptions;
  calls?: CallManagerOptions;
  gifs?: GifsRouteOptions;
  skydive?: SkydiveRelayOptions;
  skydiveRelay?: SkydiveRelayManager;
  wsHandlers?: ReturnType<typeof createWsHandlers>;
}

export function createApp(options: AppOptions = {}) {
  const hub = options.hub ?? wsHub;
  const mediaStorage = options.mediaStorage ?? new LocalDiskMediaStorage(env.MEDIA_DIR);
  const maxMediaBytes = options.maxMediaBytes ?? env.MAX_MEDIA_BYTES;
  const enableLogger = options.enableLogger ?? env.NODE_ENV !== "test";
  const wsHandlers = options.wsHandlers;
  const skydiveRelay =
    options.skydiveRelay ??
    new SkydiveRelayManager({
      brainUrl: options.skydive?.brainUrl ?? env.SKYDIVE_BRAIN_URL,
      allowedUserIds: options.skydive?.allowedUserIds ?? env.SKYDIVE_ALLOWED_USER_IDS,
      wsFactory: options.skydive?.wsFactory,
    });

  const app = new Hono<{ Variables: AppVariables }>();

  const allowedOrigins =
    env.CORS_ORIGIN === "*"
      ? "*"
      : env.CORS_ORIGIN.split(",").map((origin) => origin.trim()).filter(Boolean);

  app.use(
    "*",
    cors({
      origin: allowedOrigins,
      allowMethods: ["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"],
      allowHeaders: ["Authorization", "Content-Type", "If-None-Match"],
      exposeHeaders: ["ETag", "Content-Length"],
      maxAge: 600,
    }),
  );

  if (enableLogger) {
    app.use("*", async (c, next) => {
      const start = performance.now();
      await next();
      const durationMs = (performance.now() - start).toFixed(1);
      console.log(`${c.req.method} ${c.req.path} ${c.res.status} ${durationMs}ms`);
    });
  }

  app.onError((err, c) => {
    console.error("[http] unhandled error:", err);
    return c.json({ error: "Internal server error" }, 500);
  });

  app.notFound((c) => {
    return c.json({ error: "Route not found" }, 404);
  });

  app.get("/health", (c) => {
    const dbOk = sqlite.query<{ ok: number }, []>("SELECT 1 AS ok").get()?.ok === 1;
    return c.json({
      status: dbOk ? "ok" : "degraded",
      uptimeSeconds: Math.floor(process.uptime()),
      wsConnections: hub.getConnectionCount(),
      onlineUsers: hub.getOnlineUserIds().length,
      ts: Date.now(),
    });
  });

  app.route("/api/auth", authRoutes);
  app.route("/api/users", usersRoutes);
  app.route(
    "/api/chat",
    createChatRoutes(
      hub,
      wsHandlers ? (convId) => wsHandlers.callManager.getActiveGroupCall(convId) : undefined,
    ),
  );
  app.route("/api/media", createMediaRoutes(mediaStorage, maxMediaBytes));
  app.route("/api/stories", createStoriesRoutes());
  app.route("/api/feed", createFeedRoutes());
  app.route("/api/updates", createUpdatesRoutes(options.updates));
  app.route("/api/calls", callsRoutes);
  app.route("/api/filters", filtersRoutes);
  app.route("/api/gifs", createGifsRoutes(options.gifs));
  app.route("/api/skydive", createSkydiveRoutes(skydiveRelay));

  return app;
}

export interface RunningServer {
  server: ReturnType<typeof Bun.serve<WsData>>;
  app: ReturnType<typeof createApp>;
  hub: WsHub;
  stop: () => void;
}

export function startServer(port: number = env.PORT, options: AppOptions = {}): RunningServer {
  initDb(sqlite);
  const hub = options.hub ?? wsHub;
  const mediaStorage = options.mediaStorage ?? new LocalDiskMediaStorage(env.MEDIA_DIR);
  const wsHandlers = options.wsHandlers ?? createWsHandlers(hub, options.calls);
  const skydiveRelay =
    options.skydiveRelay ??
    new SkydiveRelayManager({
      brainUrl: options.skydive?.brainUrl ?? env.SKYDIVE_BRAIN_URL,
      allowedUserIds: options.skydive?.allowedUserIds ?? env.SKYDIVE_ALLOWED_USER_IDS,
      wsFactory: options.skydive?.wsFactory,
    });
  const app = createApp({ ...options, hub, mediaStorage, wsHandlers, skydiveRelay });

  hub.startHeartbeat({
    intervalMs: 30_000,
    staleTimeoutMs: 90_000,
    onUserOffline: (userId) => {
      const now = Date.now();
      wsHandlers.persistUserLastSeen(userId, now);
      wsHandlers.broadcastPresence(userId, false, now);
    },
    onUserDisconnected: (userId) => {
      wsHandlers.callManager.handleUserOffline(userId);
    },
  });
  const expiryWorker = startExpiryWorker(mediaStorage, 60_000);

  const server = Bun.serve<WsData>({
    hostname: "0.0.0.0",
    port,
    fetch(req, srv) {
      const url = new URL(req.url);
      if (url.pathname === "/ws" || url.pathname === "/ws/skydive") {
        const queryToken = url.searchParams.get("token")?.trim();
        const header = req.headers.get("authorization") ?? "";
        const bearerToken = header.startsWith("Bearer ") ? header.slice(7).trim() : "";
        const token = queryToken || bearerToken;

        if (!token) {
          return new Response(JSON.stringify({ error: "Missing WebSocket auth token" }), {
            status: 401,
            headers: { "Content-Type": "application/json" },
          });
        }

        const auth = verifyAccessToken(token);
        if (!auth) {
          return new Response(JSON.stringify({ error: "Invalid or expired WebSocket token" }), {
            status: 401,
            headers: { "Content-Type": "application/json" },
          });
        }

        const isSkydive = url.pathname === "/ws/skydive";
        if (isSkydive) {
          if (!skydiveRelay.isEnabled()) {
            return new Response(
              JSON.stringify({ error: "Skydive relay is not configured on this server" }),
              { status: 503, headers: { "Content-Type": "application/json" } },
            );
          }
          if (!skydiveRelay.isUserAllowed(auth.userId)) {
            return new Response(
              JSON.stringify({ error: "User is not authorized for Skydive relay" }),
              { status: 403, headers: { "Content-Type": "application/json" } },
            );
          }
          if (skydiveRelay.isBusy(auth.userId)) {
            return new Response(
              JSON.stringify({ error: "Skydive Brain is currently controlled by another user" }),
              { status: 409, headers: { "Content-Type": "application/json" } },
            );
          }
        }

        const rawMode = url.searchParams.get("mode")?.trim().toLowerCase();
        const mode: WsConnectionMode = rawMode === "background" ? "background" : "foreground";

        const upgraded = srv.upgrade(req, {
          data: {
            channel: isSkydive ? "skydive" : "chat",
            userId: auth.userId,
            deviceId: auth.deviceId,
            mode,
            connectedAt: Date.now(),
            lastPongAt: Date.now(),
            subscriptions: new Set<string>(),
          },
        });

        if (upgraded) {
          return undefined;
        }
        return new Response(JSON.stringify({ error: "WebSocket upgrade failed" }), {
          status: 400,
          headers: { "Content-Type": "application/json" },
        });
      }

      return app.fetch(req);
    },
    websocket: {
      maxPayloadLength: 2 * 1024 * 1024,
      idleTimeout: 120,
      open(ws) {
        if (ws.data.channel === "skydive") {
          skydiveRelay.open(ws);
          return;
        }
        wsHandlers.open(ws);
      },
      message(ws, raw) {
        if (ws.data.channel === "skydive") {
          skydiveRelay.message(ws, raw);
          return;
        }
        wsHandlers.message(ws, raw);
      },
      pong(ws) {
        if (ws.data.channel === "skydive") return;
        wsHandlers.pong(ws);
      },
      close(ws) {
        if (ws.data.channel === "skydive") {
          skydiveRelay.close(ws);
          return;
        }
        wsHandlers.close(ws);
      },
    },
  });

  return {
    server,
    app,
    hub,
    stop() {
      expiryWorker.stop();
      skydiveRelay.stop();
      wsHandlers.callManager.stop();
      hub.closeAll(1001, "server shutdown");
      void server.stop(true);
    },
  };
}

if (import.meta.main) {
  const running = startServer(env.PORT);
  console.log(`VoidChat backend listening on http://0.0.0.0:${running.server.port}`);

  const shutdown = () => {
    running.stop();
    process.exit(0);
  };
  process.once("SIGINT", shutdown);
  process.once("SIGTERM", shutdown);
}
