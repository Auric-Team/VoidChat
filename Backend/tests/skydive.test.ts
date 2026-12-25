import { afterAll, beforeAll, describe, expect, test } from "bun:test";

process.env.NODE_ENV = "test";
delete process.env.SKYDIVE_LLM_API_KEY;
delete process.env.SKYDIVE_LLM_PROVIDER;
delete process.env.SKYDIVE_LLM_MODEL;
delete process.env.SKYDIVE_LLM_BASE_URL;
delete process.env.GEMINI_API_KEY;
delete process.env.ANTHROPIC_API_KEY;
delete process.env.OPENAI_API_KEY;
delete process.env.OPENROUTER_API_KEY;
process.env.JWT_SECRET =
  process.env.JWT_SECRET || "skydive-test-jwt-secret-key-32-bytes-minimum";
process.env.JWT_REFRESH_SECRET =
  process.env.JWT_REFRESH_SECRET || "skydive-test-refresh-secret-key-32-bytes";

const { signAccessToken, verifyAccessToken } = await import("../src/middleware/auth");
const { SkydiveRelayManager } = await import("../src/modules/skydive/relay");
const { createSkydiveRoutes } = await import("../src/modules/skydive/routes");
const {
  buildProviderRequest,
  findRecentsCardElement,
  findSearchInputElement,
  parseIntentSteps,
} = await import("../src/modules/skydive/brain");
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
    expect(body.mode).toBe("external-relay");
    expect(body.provider).toBe("external");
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

describe("Skydive Built-in Brain (Intent + AX-Tree Planner & LLM Mode)", () => {
  test("parseIntentSteps handles implicit chaining and 'and <verb>' without splitting query phrases", () => {
    const steps = parseIntentSteps(
      "open chrome search who is tony stark and close chrome and open whatsapp",
    );
    expect(steps.map((s) => s.kind)).toEqual(["open", "search", "close", "open"]);
    expect(steps[0]?.app).toBe("Chrome");
    expect(steps[1]?.query).toBe("who is tony stark");
    expect(steps[2]?.app).toBe("Chrome");
    expect(steps[3]?.app).toBe("WhatsApp");

    const foodSteps = parseIntentSteps("search peanut butter and jelly recipes");
    expect(foodSteps).toHaveLength(1);
    expect(foodSteps[0]?.kind).toBe("search");
    expect(foodSteps[0]?.query).toBe("peanut butter and jelly recipes");
  });

  test("findSearchInputElement prefers active url_bar over NTP search_box_text", () => {
    const chosen = findSearchInputElement([
      {
        n: 1,
        role: "text",
        enabled: true,
        x: 60,
        y: 620,
        w: 960,
        h: 120,
        id: "com.android.chrome:id/search_box_text",
        placeholder: "Search or type URL",
      },
      {
        n: 2,
        role: "field",
        enabled: true,
        x: 100,
        y: 120,
        w: 840,
        h: 100,
        id: "com.android.chrome:id/url_bar",
        placeholder: "Search or type web address",
      },
    ]);
    expect(chosen?.n).toBe(2);
  });

  test(
    "executes 'open chrome search who is tony stark and close chrome and open whatsapp' end-to-end over /ws/skydive",
    async () => {
      const builtinManager = new SkydiveRelayManager({});
      const builtinApp = new Hono();
      builtinApp.route("/api/skydive", createSkydiveRoutes(builtinManager));

      const builtinServer = Bun.serve<WsData>({
        hostname: "127.0.0.1",
        port: 0,
        fetch(req, srv) {
          const url = new URL(req.url);
          if (url.pathname === "/ws/skydive") {
            const token = url.searchParams.get("token")?.trim() ?? "";
            const auth = verifyAccessToken(token);
            if (!auth) return new Response("unauthorized", { status: 401 });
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
          return builtinApp.fetch(req);
        },
        websocket: {
          maxPayloadLength: 2 * 1024 * 1024,
          open(ws) {
            builtinManager.open(ws);
          },
          message(ws, raw) {
            builtinManager.message(ws, raw);
          },
          close(ws) {
            builtinManager.close(ws);
          },
        },
      });

      try {
        const infoRes = await fetch(`http://127.0.0.1:${builtinServer.port}/api/skydive/info`, {
          headers: { Authorization: `Bearer ${aliceToken}` },
        });
        expect(infoRes.status).toBe(200);
        const info = (await infoRes.json()) as Record<string, unknown>;
        expect(info.relayEnabled).toBe(true);
        expect(info.mode).toBe("builtin-planner");
        expect(info.provider).toBe("builtin-planner");

        const ws = new WebSocket(
          `ws://127.0.0.1:${builtinServer.port}/ws/skydive?token=${encodeURIComponent(aliceToken)}`,
        );

        const executedLines: string[] = [];
        let createdSession = false;
        let chromeSearchExpanded = false;
        let inRecents = false;
        let taskDoneResolve: (() => void) | null = null;
        const taskDone = new Promise<void>((resolve, reject) => {
          const timer = setTimeout(() => reject(new Error(`timed out; executed=${executedLines.join(" | ")}`)), 12_000);
          taskDoneResolve = () => {
            clearTimeout(timer);
            resolve();
          };
        });

        await new Promise<void>((resolve, reject) => {
          ws.onopen = () => resolve();
          ws.onerror = () => reject(new Error("builtin ws open failed"));
        });

        ws.addEventListener("message", (ev) => {
          const env = JSON.parse(String(ev.data)) as {
            type: string;
            data: Record<string, unknown>;
          };

          if (env.type === "session.created") {
            createdSession = true;
            expect(env.data.brain).toBe("voidchat-builtin-planner/1.0");
            expect(env.data.provider).toBe("builtin-planner");
            ws.send(
              JSON.stringify({
                type: "input.text.append",
                data: {
                  text: "open chrome search who is tony stark and close chrome and open whatsapp",
                },
              }),
            );
          } else if (env.type === "ax.query") {
            const queryId = String(env.data.query_id ?? "");
            const elements = inRecents
              ? [
                  {
                    n: 10,
                    role: "card",
                    enabled: true,
                    x: 240,
                    y: 720,
                    w: 600,
                    h: 960,
                    title: "VoidChat",
                  },
                  {
                    n: 11,
                    role: "card",
                    enabled: true,
                    x: 780,
                    y: 720,
                    w: 280,
                    h: 960,
                    title: "Chrome",
                  },
                ]
              : chromeSearchExpanded
                ? [
                    {
                      n: 2,
                      role: "field",
                      enabled: true,
                      x: 80,
                      y: 120,
                      w: 900,
                      h: 96,
                      id: "com.android.chrome:id/url_bar",
                      placeholder: "Search or type web address",
                    },
                  ]
                : [
                    {
                      n: 1,
                      role: "text",
                      enabled: true,
                      x: 60,
                      y: 620,
                      w: 960,
                      h: 120,
                      id: "com.android.chrome:id/search_box_text",
                      placeholder: "Search or type URL",
                    },
                  ];
            ws.send(
              JSON.stringify({
                type: "ax.result",
                data: {
                  query_id: queryId,
                  app: inRecents ? "One UI Home" : "Chrome",
                  frame: [1080, 2400],
                  elements,
                },
              }),
            );
          } else if (env.type === "computer.commands") {
            const cmds = (env.data.cmds as Array<{ cmd_id: string; line: string }>) ?? [];
            const results = cmds.map((cmd) => {
              executedLines.push(cmd.line);
              if (cmd.line === "click #1") {
                chromeSearchExpanded = true;
              } else if (cmd.line === "press recents") {
                inRecents = true;
              } else if (cmd.line === "press home" || cmd.line === "close_app") {
                inRecents = false;
              }
              return { cmd_id: cmd.cmd_id, ok: true, at: Date.now() / 1000 };
            });
            ws.send(
              JSON.stringify({
                type: "computer.command.results",
                data: { results },
              }),
            );
          } else if (env.type === "task.updated" && env.data.state === "done") {
            taskDoneResolve?.();
          }
        });

        ws.send(
          JSON.stringify({
            type: "session.create",
            data: {
              mode: "drive",
              modes: ["dry-run", "guide", "drive"],
              displays: [{ id: 1, width_pt: 1080, height_pt: 2400, scale: 1.0, origin: [0, 0] }],
            },
          }),
        );

        await taskDone;
        ws.close(1000, "done");

        expect(createdSession).toBe(true);
        expect(executedLines).toEqual([
          'open "Chrome"',
          "click #1",
          'type #2 "who is tony stark"',
          "press enter",
          "press recents",
          "drag 920 1200 920 288",
          "press home",
          'open "WhatsApp"',
        ]);
      } finally {
        builtinManager.stop();
        void builtinServer.stop(true);
      }
    },
    15_000,
  );

  test("builtin-llm mode executes Gemini JSON plan and supports emergency stop via computer.input.nack", async () => {
    let llmCalls = 0;
    const mockFetch = (async () => {
      llmCalls += 1;
      const body =
        llmCalls === 1
          ? {
              candidates: [
                {
                  content: {
                    parts: [
                      {
                        text: JSON.stringify({
                          commands: ['open "Chrome"'],
                          say: "Opening Chrome via LLM",
                          done: false,
                        }),
                      },
                    ],
                  },
                },
              ],
            }
          : {
              candidates: [
                {
                  content: {
                    parts: [
                      {
                        text: JSON.stringify({
                          commands: [],
                          say: "Chrome is open",
                          done: true,
                        }),
                      },
                    ],
                  },
                },
              ],
            };
      return new Response(JSON.stringify(body), {
        status: 200,
        headers: { "Content-Type": "application/json" },
      });
    }) as unknown as typeof fetch;

    const llmManager = new SkydiveRelayManager({
      brain: {
        llmApiKey: "AIza-fake-test-key",
        llmProvider: "gemini",
        fetchImpl: mockFetch,
      },
    });
    const llmApp = new Hono();
    llmApp.route("/api/skydive", createSkydiveRoutes(llmManager));
    const llmServer = Bun.serve<WsData>({
      hostname: "127.0.0.1",
      port: 0,
      fetch(req, srv) {
        const url = new URL(req.url);
        if (url.pathname === "/ws/skydive") {
          const auth = verifyAccessToken(url.searchParams.get("token")?.trim() ?? "");
          if (!auth) return new Response("unauthorized", { status: 401 });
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
        }
        return llmApp.fetch(req);
      },
      websocket: {
        open(ws) {
          llmManager.open(ws);
        },
        message(ws, raw) {
          llmManager.message(ws, raw);
        },
        close(ws) {
          llmManager.close(ws);
        },
      },
    });

    try {
      const infoRes = await fetch(`http://127.0.0.1:${llmServer.port}/api/skydive/info`, {
        headers: { Authorization: `Bearer ${aliceToken}` },
      });
      const info = (await infoRes.json()) as Record<string, unknown>;
      expect(info.relayEnabled).toBe(true);
      expect(info.mode).toBe("builtin-llm");
      expect(info.provider).toBe("gemini");

      const ws = new WebSocket(
        `ws://127.0.0.1:${llmServer.port}/ws/skydive?token=${encodeURIComponent(aliceToken)}`,
      );
      const cmdsSeen: string[] = [];
      let doneResolve: (() => void) | null = null;
      const done = new Promise<void>((resolve, reject) => {
        const t = setTimeout(() => reject(new Error("llm test timeout")), 8000);
        doneResolve = () => {
          clearTimeout(t);
          resolve();
        };
      });

      await new Promise<void>((resolve) => {
        ws.onopen = () => resolve();
      });

      ws.addEventListener("message", (ev) => {
        const env = JSON.parse(String(ev.data)) as {
          type: string;
          data: Record<string, unknown>;
        };
        if (env.type === "session.created") {
          ws.send(JSON.stringify({ type: "input.text.append", data: { text: "open chrome" } }));
        } else if (env.type === "ax.query") {
          ws.send(
            JSON.stringify({
              type: "ax.result",
              data: { query_id: env.data.query_id, app: "Chrome", frame: [1080, 2400], elements: [] },
            }),
          );
        } else if (env.type === "computer.commands") {
          const cmds = (env.data.cmds as Array<{ cmd_id: string; line: string }>) ?? [];
          cmdsSeen.push(...cmds.map((c) => c.line));
          ws.send(
            JSON.stringify({
              type: "computer.command.results",
              data: { results: cmds.map((c) => ({ cmd_id: c.cmd_id, ok: true })) },
            }),
          );
        } else if (env.type === "task.updated" && env.data.state === "done") {
          doneResolve?.();
        }
      });

      ws.send(JSON.stringify({ type: "session.create", data: { mode: "drive" } }));
      await done;
      expect(cmdsSeen).toEqual(['open "Chrome"']);
      expect(llmCalls).toBe(2);

      // Verify computer.input.nack stops cleanly.
      const stopPromise = new Promise<string>((resolve) => {
        ws.addEventListener("message", (ev) => {
          const env = JSON.parse(String(ev.data)) as {
            type: string;
            data: Record<string, unknown>;
          };
          if (env.type === "computer.label.updated" && env.data.label === "Stopped") {
            resolve("Stopped");
          }
        });
      });
      ws.send(JSON.stringify({ type: "computer.input.nack", data: { scope: "escape" } }));
      expect(await stopPromise).toBe("Stopped");
      ws.close(1000, "done");
    } finally {
      llmManager.stop();
      void llmServer.stop(true);
    }
  });

  test(
    "search falls back to open_url in Chrome when AX tree has no search field so multi-step chain completes",
    async () => {
      const fbManager = new SkydiveRelayManager({});
      const fbServer = Bun.serve<WsData>({
        hostname: "127.0.0.1",
        port: 0,
        fetch(req, srv) {
          const url = new URL(req.url);
          if (url.pathname === "/ws/skydive") {
            const auth = verifyAccessToken(url.searchParams.get("token")?.trim() ?? "");
            if (!auth) return new Response("unauthorized", { status: 401 });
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
          }
          return new Response("not found", { status: 404 });
        },
        websocket: {
          open(ws) {
            fbManager.open(ws);
          },
          message(ws, raw) {
            fbManager.message(ws, raw);
          },
          close(ws) {
            fbManager.close(ws);
          },
        },
      });

      try {
        const ws = new WebSocket(
          `ws://127.0.0.1:${fbServer.port}/ws/skydive?token=${encodeURIComponent(aliceToken)}`,
        );
        const cmds: string[] = [];
        let doneResolve: (() => void) | null = null;
        const done = new Promise<void>((resolve, reject) => {
          const t = setTimeout(() => reject(new Error(`fallback timeout: ${cmds.join(" | ")}`)), 12_000);
          doneResolve = () => {
            clearTimeout(t);
            resolve();
          };
        });
        await new Promise<void>((resolve) => {
          ws.onopen = () => resolve();
        });
        ws.addEventListener("message", (ev) => {
          const env = JSON.parse(String(ev.data)) as {
            type: string;
            data: Record<string, unknown>;
          };
          if (env.type === "session.created") {
            ws.send(
              JSON.stringify({
                type: "input.text.append",
                data: { text: "open chrome search tony stark and close chrome and open whatsapp" },
              }),
            );
          } else if (env.type === "ax.query") {
            ws.send(
              JSON.stringify({
                type: "ax.result",
                data: { query_id: env.data.query_id, app: "Chrome", frame: [1080, 2400], elements: [] },
              }),
            );
          } else if (env.type === "computer.commands") {
            const list = (env.data.cmds as Array<{ cmd_id: string; line: string }>) ?? [];
            cmds.push(...list.map((c) => c.line));
            ws.send(
              JSON.stringify({
                type: "computer.command.results",
                data: { results: list.map((c) => ({ cmd_id: c.cmd_id, ok: true })) },
              }),
            );
          } else if (env.type === "task.updated" && env.data.state === "done") {
            doneResolve?.();
          }
        });
        ws.send(
          JSON.stringify({
            type: "session.create",
            data: {
              mode: "drive",
              displays: [{ id: 1, width_pt: 1080, height_pt: 2400, scale: 1.0, origin: [0, 0] }],
            },
          }),
        );
        await done;
        ws.close(1000, "done");
        expect(cmds).toEqual([
          'open "Chrome"',
          'open_url "https://www.google.com/search?q=tony%20stark"',
          "press recents",
          "close_app",
          'open "WhatsApp"',
        ]);
      } finally {
        fbManager.stop();
        void fbServer.stop(true);
      }
    },
    15_000,
  );

  test("Samsung One UI Recents guard never matches VoidChat and compound 'open discord and send someone dm hi' splits cleanly", () => {
    const voidChatOnly = findRecentsCardElement(
      [
        {
          n: 1,
          role: "card",
          enabled: true,
          x: 240,
          y: 720,
          w: 600,
          h: 960,
          title: "VoidChat",
        },
      ],
      "Chrome",
      1080,
      2340,
    );
    expect(voidChatOnly).toBeNull();

    const chromeOnRight = findRecentsCardElement(
      [
        {
          n: 1,
          role: "card",
          enabled: true,
          x: 240,
          y: 720,
          w: 600,
          h: 960,
          title: "VoidChat",
        },
        {
          n: 2,
          role: "card",
          enabled: true,
          x: 820,
          y: 720,
          w: 240,
          h: 960,
          title: "Chrome",
        },
      ],
      "Chrome",
      1080,
      2340,
    );
    expect(chromeOnRight?.n).toBe(2);

    const discordSteps = parseIntentSteps("Open discord and send someone dm hi");
    expect(discordSteps.map((s) => s.kind)).toEqual(["open", "assist"]);
    expect(discordSteps[0]?.app).toBe("Discord");
    expect(discordSteps[1]?.raw).toBe("send someone dm hi");

    const implicitDiscord = parseIntentSteps("Open discord send dm to someone");
    expect(implicitDiscord.map((s) => s.kind)).toEqual(["open", "assist"]);
    expect(implicitDiscord[0]?.app).toBe("Discord");
    expect(implicitDiscord[1]?.raw).toBe("send dm to someone");
  });

  test("buildProviderRequest formats Gemini, Anthropic, OpenAI, and OpenRouter vision payloads", () => {
    const gemini = buildProviderRequest({
      provider: "gemini",
      apiKey: "AIzaTest",
      model: "gemini-2.5-flash",
      systemPrompt: "sys",
      userText: "goal",
      jpegBase64: "AAAA",
    });
    expect(gemini.url).toContain("generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent?key=AIzaTest");
    expect(gemini.extractText({ candidates: [{ content: { parts: [{ text: '{"done":true}' }] } }] })).toBe('{"done":true}');
    const geminiParts = ((gemini.body.contents as Array<{ parts: Array<Record<string, unknown>> }>)[0]?.parts) ?? [];
    expect(geminiParts.some((p) => "inlineData" in p)).toBe(true);

    const anthropic = buildProviderRequest({
      provider: "anthropic",
      apiKey: "sk-ant-test",
      model: "claude-sonnet-4-20250514",
      systemPrompt: "sys",
      userText: "goal",
      jpegBase64: "BBBB",
    });
    expect(anthropic.url).toBe("https://api.anthropic.com/v1/messages");
    expect(anthropic.headers["x-api-key"]).toBe("sk-ant-test");
    expect(anthropic.headers["anthropic-version"]).toBe("2023-06-01");
    expect(anthropic.extractText({ content: [{ type: "text", text: '{"done":false}' }] })).toBe('{"done":false}');
    const anthropicContent = ((anthropic.body.messages as Array<{ content: Array<Record<string, unknown>> }>)[0]?.content) ?? [];
    expect(anthropicContent[0]?.type).toBe("image");

    const openai = buildProviderRequest({
      provider: "openai",
      apiKey: "sk-test",
      model: "gpt-4o",
      systemPrompt: "sys",
      userText: "goal",
      jpegBase64: "CCCC",
    });
    expect(openai.url).toBe("https://api.openai.com/v1/chat/completions");
    expect(openai.headers.Authorization).toBe("Bearer sk-test");
    expect(openai.extractText({ choices: [{ message: { content: '{"ok":true}' } }] })).toBe('{"ok":true}');

    const openrouter = buildProviderRequest({
      provider: "openrouter",
      apiKey: "sk-or-test",
      model: "google/gemini-2.5-flash",
      systemPrompt: "sys",
      userText: "goal",
      jpegBase64: "DDDD",
    });
    expect(openrouter.url).toBe("https://openrouter.ai/api/v1/chat/completions");
    expect(openrouter.headers.Authorization).toBe("Bearer sk-or-test");
    expect(openrouter.headers["X-Title"]).toBe("VoidChat Skydive");
    expect(openrouter.extractText({ choices: [{ message: { content: [{ text: '{"ok":1}' }] } }] })).toBe('{"ok":1}');
  });

  test(
    "autonomous ReAct loop runs per-session BYOK, sends JPEG vision, self-corrects on failure, detects stagnation, and sends one finalReply",
    async () => {
      const capturedBodies: Array<Record<string, unknown>> = [];
      let turn = 0;

      const mockFetch = (async (_url: string, init?: RequestInit) => {
        turn += 1;
        capturedBodies.push(JSON.parse(String(init?.body ?? "{}")) as Record<string, unknown>);
        const reply =
          turn === 1
            ? {
                thought: "Open Discord first",
                status: "Opening Discord",
                commands: ['open "Discord"', "wait 200"],
                done: false,
                finalReply: "",
                askUser: null,
              }
            : turn === 2
              ? {
                  thought: "Open Sam DM via #4",
                  status: "Opening chat",
                  commands: ["click #4"],
                  done: false,
                  finalReply: "",
                  askUser: null,
                }
              : turn === 3
                ? {
                    thought: "Previous click failed, retrying #4 to verify stagnation warning fires on turn 4",
                    status: "Checking chat",
                    commands: ["click #4"],
                    done: false,
                    finalReply: "",
                    askUser: null,
                  }
                : turn === 4
                  ? {
                      thought: "Stagnated on #4; adapt by tapping #5",
                      status: "Opening Sam DM",
                      commands: ["click #5"],
                      done: false,
                      finalReply: "",
                      askUser: null,
                    }
                  : turn === 5
                    ? {
                        thought: "Type hi and submit",
                        status: "Sending message",
                        commands: ['type #9 "hi" submit'],
                        done: false,
                        finalReply: "",
                        askUser: null,
                      }
                    : {
                        thought: "Message sent and visible",
                        status: "Done",
                        commands: [],
                        done: true,
                        finalReply: "Sent hi to Sam on Discord.",
                        askUser: null,
                      };

        return new Response(
          JSON.stringify({
            choices: [{ message: { content: JSON.stringify(reply) } }],
          }),
          { status: 200, headers: { "Content-Type": "application/json" } },
        );
      }) as unknown as typeof fetch;

      const reactManager = new SkydiveRelayManager({
        brain: { fetchImpl: mockFetch },
      });
      const reactServer = Bun.serve<WsData>({
        hostname: "127.0.0.1",
        port: 0,
        fetch(req, srv) {
          const url = new URL(req.url);
          if (url.pathname === "/ws/skydive") {
            const auth = verifyAccessToken(url.searchParams.get("token")?.trim() ?? "");
            if (!auth) return new Response("unauthorized", { status: 401 });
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
          }
          return new Response("not found", { status: 404 });
        },
        websocket: {
          open(ws) {
            reactManager.open(ws);
          },
          message(ws, raw) {
            reactManager.message(ws, raw);
          },
          close(ws) {
            reactManager.close(ws);
          },
        },
      });

      try {
        const ws = new WebSocket(
          `ws://127.0.0.1:${reactServer.port}/ws/skydive?token=${encodeURIComponent(aliceToken)}`,
        );
        const executed: string[] = [];
        const says: string[] = [];
        let stage: "home" | "discord_list" | "discord_dm" = "home";
        let doneResolve: (() => void) | null = null;
        const done = new Promise<void>((resolve, reject) => {
          const t = setTimeout(
            () => reject(new Error(`react timeout turn=${turn} executed=${executed.join(" | ")}`)),
            15_000,
          );
          doneResolve = () => {
            clearTimeout(t);
            resolve();
          };
        });

        await new Promise<void>((resolve) => {
          ws.onopen = () => resolve();
        });

        ws.addEventListener("message", (ev) => {
          const env = JSON.parse(String(ev.data)) as {
            type: string;
            data: Record<string, unknown>;
          };
          if (env.type === "session.created") {
            expect(env.data.provider).toBe("openrouter");
            expect(env.data.decider).toBe("builtin-llm");
            // Upload a synthetic JPEG frame (kind=1, 13-byte header + JPEG bytes).
            const frame = new Uint8Array(17);
            frame[0] = 1;
            frame[13] = 0xff;
            frame[14] = 0xd8;
            frame[15] = 0xff;
            frame[16] = 0xd9;
            ws.send(frame);
            ws.send(
              JSON.stringify({
                type: "input.text.append",
                data: { text: "open discord and send someone dm hi" },
              }),
            );
          } else if (env.type === "ax.query") {
            const elements =
              stage === "home"
                ? [{ n: 1, role: "button", enabled: true, x: 50, y: 100, w: 120, h: 120, title: "Discord" }]
                : stage === "discord_list"
                  ? [
                      { n: 4, role: "button", enabled: true, x: 40, y: 300, w: 800, h: 120, title: "Old Channel" },
                      { n: 5, role: "button", enabled: true, x: 40, y: 450, w: 800, h: 120, title: "Sam DM" },
                    ]
                  : [
                      { n: 9, role: "field", enabled: true, x: 40, y: 2100, w: 860, h: 110, placeholder: "Message @Sam" },
                    ];
            ws.send(
              JSON.stringify({
                type: "ax.result",
                data: {
                  query_id: env.data.query_id,
                  app: stage === "home" ? "Launcher" : "Discord",
                  frame: [1080, 2400],
                  elements,
                },
              }),
            );
          } else if (env.type === "computer.commands") {
            const list = (env.data.cmds as Array<{ cmd_id: string; line: string }>) ?? [];
            const results = list.map((c) => {
              executed.push(c.line);
              if (c.line === 'open "Discord"') {
                stage = "discord_list";
                return { cmd_id: c.cmd_id, ok: true };
              }
              if (c.line === "click #4") {
                return { cmd_id: c.cmd_id, ok: false, error: "stale_target" };
              }
              if (c.line === "click #5") {
                stage = "discord_dm";
                return { cmd_id: c.cmd_id, ok: true };
              }
              return { cmd_id: c.cmd_id, ok: true };
            });
            ws.send(JSON.stringify({ type: "computer.command.results", data: { results } }));
          } else if (env.type === "say") {
            says.push(String(env.data.text ?? ""));
          } else if (env.type === "task.updated" && env.data.state === "done") {
            doneResolve?.();
          }
        });

        ws.send(
          JSON.stringify({
            type: "session.create",
            data: {
              mode: "drive",
              llm_provider: "openrouter",
              llm_model: "google/gemini-2.5-flash",
              llm_api_key: "sk-or-session-test",
            },
          }),
        );

        await done;
        ws.close(1000, "done");

        // `wait 200` is handled server-side and never sent to Android.
        expect(executed).toEqual([
          'open "Discord"',
          "click #4",
          "click #4",
          "click #5",
          'type #9 "hi" submit',
        ]);
        expect(says).toEqual(["Sent hi to Sam on Discord."]);
        expect(turn).toBe(6);

        // Verify live JPEG was attached to LLM vision request.
        const turn1Json = JSON.stringify(capturedBodies[0]);
        expect(turn1Json).toContain("data:image/jpeg;base64,");
        // Verify failed command error + stagnation warning fed back to LLM on turn 4.
        const turn4Json = JSON.stringify(capturedBodies[3]);
        expect(turn4Json).toContain("FAILED: stale_target");
        expect(turn4Json).toContain("STAGNATION WARNING");
      } finally {
        reactManager.stop();
        void reactServer.stop(true);
      }
    },
    15_000,
  );
});
