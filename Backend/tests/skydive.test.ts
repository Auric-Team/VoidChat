import { afterAll, beforeAll, describe, expect, test } from "bun:test";

process.env.NODE_ENV = "test";
process.env.JWT_SECRET =
  process.env.JWT_SECRET || "skydive-test-jwt-secret-key-32-bytes-minimum";
process.env.JWT_REFRESH_SECRET =
  process.env.JWT_REFRESH_SECRET || "skydive-test-refresh-secret-key-32-bytes";

const { signAccessToken, verifyAccessToken } = await import("../src/middleware/auth");
const { SkydiveRelayManager } = await import("../src/modules/skydive/relay");
const { createSkydiveRoutes } = await import("../src/modules/skydive/routes");
const { Hono } = await import("hono");
import type { WsData } from "../src/ws/hub";

let mockBrainServer: ReturnType<typeof Bun.serve> | null = null;
let relayServer: ReturnType<typeof Bun.serve<WsData>> | null = null;
let relayManager: InstanceType<typeof SkydiveRelayManager> | null = null;
let baseUrl = "";
let wsBaseUrl = "";

let aliceToken = "";
let bobToken = "";

beforeAll(() => {
  // Spin up a local mock Open Skydive Brain at /v1/session.
  mockBrainServer = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    fetch(req, srv) {
      if (new URL(req.url).pathname === "/v1/session" && srv.upgrade(req, { data: undefined })) {
        return undefined;
      }
      return new Response("not found", { status: 404 });
    },
    websocket: {
      maxPayloadLength: 4 * 1024 * 1024,
      message(ws, msg) {
        if (typeof msg === "string") {
          const parsed = JSON.parse(msg) as { type: string };
          if (parsed.type === "session.create") {
            ws.send(
              JSON.stringify({
                type: "session.created",
                id: "evt_1",
                session: "s_mock",
                ts: Date.now() / 1000,
                data: {
                  session: "s_mock",
                  brain: "openskydive-mock/1.0",
                  provider: "fake:demo",
                  decider: "local",
                  voice_local: false,
                },
              }),
            );
          }
        } else {
          const bytes = msg instanceof Uint8Array ? msg : new Uint8Array(msg);
          ws.send(
            JSON.stringify({
              type: "say",
              id: "evt_bin",
              session: "s_mock",
              ts: Date.now() / 1000,
              data: { text: `bin:${bytes[0]}:${bytes.byteLength}` },
            }),
          );
        }
      },
    },
  });

  const mockBrainUrl = `ws://127.0.0.1:${mockBrainServer.port}/v1/session`;
  relayManager = new SkydiveRelayManager({
    brainUrl: mockBrainUrl,
    allowedUserIds: [],
  });

  const app = new Hono();
  app.route("/api/skydive", createSkydiveRoutes(relayManager));

  relayServer = Bun.serve<WsData>({
    hostname: "127.0.0.1",
    port: 0,
    fetch(req, srv) {
      const url = new URL(req.url);
      if (url.pathname === "/ws/skydive") {
        const queryToken = url.searchParams.get("token")?.trim();
        const header = req.headers.get("authorization") ?? "";
        const bearerToken = header.startsWith("Bearer ") ? header.slice(7).trim() : "";
        const token = queryToken || bearerToken;
        if (!token) {
          return new Response(JSON.stringify({ error: "Missing WebSocket auth token" }), {
            status: 401,
          });
        }
        const auth = verifyAccessToken(token);
        if (!auth) {
          return new Response(JSON.stringify({ error: "Invalid token" }), {
            status: 401,
          });
        }
        if (relayManager!.isBusy(auth.userId)) {
          return new Response(JSON.stringify({ error: "Busy" }), {
            status: 409,
          });
        }
        if (
          srv.upgrade(req, {
            data: {
              channel: "skydive",
              userId: auth.userId,
              deviceId: auth.deviceId,
              mode: "foreground",
              connectedAt: Date.now(),
              lastPongAt: Date.now(),
              subscriptions: new Set<string>(),
            },
          })
        ) {
          return undefined;
        }
        return new Response("upgrade failed", { status: 400 });
      }
      return app.fetch(req);
    },
    websocket: {
      maxPayloadLength: 2 * 1024 * 1024,
      open(ws) {
        relayManager!.open(ws);
      },
      message(ws, raw) {
        relayManager!.message(ws, raw);
      },
      close(ws) {
        relayManager!.close(ws);
      },
    },
  });

  baseUrl = `http://127.0.0.1:${relayServer.port}`;
  wsBaseUrl = `ws://127.0.0.1:${relayServer.port}`;
  aliceToken = signAccessToken("user-alice", "dev-alice");
  bobToken = signAccessToken("user-bob", "dev-bob");
});

afterAll(() => {
  relayManager?.stop();
  void relayServer?.stop(true);
  void mockBrainServer?.stop(true);
});

describe("Skydive Backend Info & Authenticated WS Relay", () => {
  test("GET /api/skydive/info returns relay capabilities without leaking internal brainUrl", async () => {
    const res = await fetch(`${baseUrl}/api/skydive/info`, {
      headers: { Authorization: `Bearer ${aliceToken}` },
    });
    expect(res.status).toBe(200);
    const body = (await res.json()) as Record<string, unknown>;
    expect(body.protocolVersion).toBe(1);
    expect(body.relayEnabled).toBe(true);
    expect(body.allowed).toBe(true);
    expect(body.busy).toBe(false);
    expect(body.wsPath).toBe("/ws/skydive");
    expect(JSON.stringify(body)).not.toContain("127.0.0.1");
  });

  test("GET /ws/skydive rejects unauthenticated upgrades with 401", async () => {
    const res = await fetch(`${baseUrl}/ws/skydive`);
    expect(res.status).toBe(401);
  });

  test("relays JSON envelopes, >200KB binary screen frames, and enforces single-controller mutex", async () => {
    const aliceWs = new WebSocket(
      `${wsBaseUrl}/ws/skydive?token=${encodeURIComponent(aliceToken)}`,
    );

    const nextMessage = () =>
      new Promise<Record<string, unknown>>((resolve, reject) => {
        const timer = setTimeout(() => reject(new Error("timeout")), 4000);
        const handler = (ev: MessageEvent) => {
          clearTimeout(timer);
          aliceWs.removeEventListener("message", handler);
          resolve(JSON.parse(String(ev.data)) as Record<string, unknown>);
        };
        aliceWs.addEventListener("message", handler);
      });

    await new Promise<void>((resolve, reject) => {
      aliceWs.onopen = () => resolve();
      aliceWs.onerror = () => reject(new Error("alice ws failed"));
    });

    const createdPromise = nextMessage();
    aliceWs.send(
      JSON.stringify({
        type: "session.create",
        data: { mode: "dry-run", modes: ["dry-run"] },
      }),
    );
    const created = await createdPromise;
    expect(created.type).toBe("session.created");

    // While Alice controls the Brain, Bob gets 409 Conflict
    const bobRes = await fetch(`${baseUrl}/ws/skydive`, {
      headers: {
        Authorization: `Bearer ${bobToken}`,
        Upgrade: "websocket",
      },
    });
    expect(bobRes.status).toBe(409);

    // Send a >200 KB binary frame (>128 KB chat limit) with 13-byte header (kind=1)
    const bigFrame = new Uint8Array(220 * 1024);
    bigFrame[0] = 1;
    const binReplyPromise = nextMessage();
    aliceWs.send(bigFrame);
    const binReply = await binReplyPromise;
    expect(binReply.type).toBe("say");
    expect((binReply.data as { text: string }).text).toBe(`bin:1:${220 * 1024}`);

    aliceWs.close(1000, "done");
  });
});
