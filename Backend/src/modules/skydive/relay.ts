import type { ServerWebSocket } from "bun";
import { env } from "../../config/env";
import type { WsData } from "../../ws/hub";
import {
  resolveBrainConfig,
  type SkydiveBrainConfig,
  SkydiveBrainSession,
} from "./brain";

const MAX_BACKPRESSURE_BYTES = 512 * 1024;
const MAX_PENDING_FRAMES = 32;
const UPSTREAM_CONNECT_TIMEOUT_MS = 10_000;
const SKYDIVE_MEDIA_SCREEN_FRAME = 1;

function sanitizeWsCloseCode(rawCode: number): number {
  if (
    rawCode >= 1000 &&
    rawCode <= 4999 &&
    rawCode !== 1004 &&
    rawCode !== 1005 &&
    rawCode !== 1006 &&
    rawCode !== 1015
  ) {
    return rawCode;
  }
  return rawCode === 1005 ? 1000 : 1011;
}

export interface SkydiveRelayOptions {
  brainUrl?: string;
  allowedUserIds?: string[];
  wsFactory?: (url: string) => WebSocket;
  brain?: SkydiveBrainConfig;
}

interface ActiveRelaySession {
  userId: string;
  deviceId: string;
  clientWs: ServerWebSocket<WsData>;
  upstream: WebSocket | null;
  brain: SkydiveBrainSession | null;
  pending: Array<string | Uint8Array>;
  connectTimer: ReturnType<typeof setTimeout> | null;
  connectedAt: number;
}

/**
 * Authenticated, SSRF-safe single-controller WebSocket endpoint for VoidChat
 * Skydive (`/ws/skydive`).
 *
 * Priority order:
 * 1. If server env `SKYDIVE_BRAIN_URL` (`ws://` or `wss://`) is set, relays
 *    frames verbatim to that external Open Skydive Brain.
 * 2. Otherwise runs the built-in in-process `SkydiveBrainSession`
 *    (`builtin-llm` when a Gemini/OpenAI API key is set in env, else the
 *    deterministic multi-step intent + AX-tree planner `builtin-planner`).
 *
 * Security invariants:
 * - External upstream URL comes strictly from server config, never client input.
 * - Optional `SKYDIVE_ALLOWED_USER_IDS` allowlist gates access on shared servers.
 * - Single-controller mutex prevents two users from driving the same session.
 * - Binary `screen_frame` frames (`kind === 1`) are dropped under upstream
 *   backpressure (>512 KB) in external relay mode.
 */
export class SkydiveRelayManager {
  private readonly brainUrl: string;
  private readonly allowedUsers: Set<string>;
  private readonly wsFactory: (url: string) => WebSocket;
  private readonly brainConfig: SkydiveBrainConfig;
  private active: ActiveRelaySession | null = null;

  constructor(options: SkydiveRelayOptions = {}) {
    this.brainUrl = (options.brainUrl ?? "").trim();
    this.allowedUsers = new Set(
      (options.allowedUserIds ?? []).map((id) => id.trim()).filter(Boolean),
    );
    this.wsFactory = options.wsFactory ?? ((url) => new WebSocket(url));
    this.brainConfig = options.brain ?? {};
  }

  private hasExternalBrain(): boolean {
    return (
      this.brainUrl.startsWith("ws://") || this.brainUrl.startsWith("wss://")
    );
  }

  isEnabled(): boolean {
    // External WS relay when configured, otherwise built-in in-process Brain.
    return true;
  }

  getMode(): "external-relay" | "gemini-live" | "builtin-llm" | "builtin-planner" {
    if (this.hasExternalBrain()) return "external-relay";
    return resolveBrainConfig(this.brainConfig).mode;
  }

  getProvider(): string {
    if (this.hasExternalBrain()) return "external";
    return resolveBrainConfig(this.brainConfig).provider;
  }

  getModel(): string {
    if (this.hasExternalBrain()) return "external";
    const cfg = resolveBrainConfig(this.brainConfig);
    return cfg.mode === "gemini-live" ? cfg.liveModel : cfg.model;
  }

  isUserAllowed(userId: string): boolean {
    if (!this.isEnabled()) return false;
    if (this.allowedUsers.size === 0) return true;
    return this.allowedUsers.has(userId);
  }

  isBusy(forUserId?: string): boolean {
    if (!this.active) return false;
    if (forUserId && this.active.userId === forUserId) return false;
    return true;
  }

  getInfo(userId: string) {
    return {
      protocolVersion: 1,
      relayEnabled: this.isEnabled(),
      allowed: this.isUserAllowed(userId),
      busy: this.isBusy(userId),
      wsPath: "/ws/skydive",
      mode: this.getMode(),
      provider: this.getProvider(),
      model: this.getModel(),
    };
  }

  open(clientWs: ServerWebSocket<WsData>): void {
    const { userId, deviceId } = clientWs.data;
    if (!this.isUserAllowed(userId)) {
      clientWs.close(1008, "skydive relay unavailable or unauthorized");
      return;
    }

    if (this.active) {
      if (this.active.userId === userId) {
        // Same user reconnecting: cleanly tear down their stale session first.
        this.teardownActive(1000, "replaced by newer session");
      } else {
        clientWs.close(1013, "skydive brain busy with another controller");
        return;
      }
    }

    if (!this.hasExternalBrain()) {
      this.openBuiltinSession(clientWs);
      return;
    }

    this.openExternalRelay(clientWs);
  }

  private openBuiltinSession(clientWs: ServerWebSocket<WsData>): void {
    const { userId, deviceId } = clientWs.data;
    const session: ActiveRelaySession = {
      userId,
      deviceId,
      clientWs,
      upstream: null,
      brain: null,
      pending: [],
      connectTimer: null,
      connectedAt: Date.now(),
    };
    const brain = new SkydiveBrainSession(
      {
        sendText: (payload) => {
          if (this.active !== session) return;
          try {
            clientWs.sendText(payload);
          } catch {
            this.teardownActive(1011, "client send failed");
          }
        },
        sendBinary: (payload) => {
          if (this.active !== session) return;
          try {
            clientWs.sendBinary(payload);
          } catch {
            this.teardownActive(1011, "client binary send failed");
          }
        },
        close: (code = 1000, reason = "skydive brain closed") => {
          if (this.active !== session) return;
          this.teardownActive(sanitizeWsCloseCode(code), reason);
        },
      },
      {
        ...this.brainConfig,
        userId,
        memoryDbPath:
          this.brainConfig.memoryDbPath ??
          (process.env.NODE_ENV === "test" ? undefined : env.DB_PATH),
      },
    );
    session.brain = brain;
    this.active = session;
  }

  private openExternalRelay(clientWs: ServerWebSocket<WsData>): void {
    const { userId, deviceId } = clientWs.data;
    let upstream: WebSocket;
    try {
      upstream = this.wsFactory(this.brainUrl);
      upstream.binaryType = "arraybuffer";
    } catch {
      clientWs.close(1011, "failed to connect to skydive brain");
      return;
    }

    const session: ActiveRelaySession = {
      userId,
      deviceId,
      clientWs,
      upstream,
      brain: null,
      pending: [],
      connectTimer: null,
      connectedAt: Date.now(),
    };
    this.active = session;

    session.connectTimer = setTimeout(() => {
      if (this.active !== session) return;
      if (upstream.readyState === WebSocket.CONNECTING) {
        this.teardownActive(1011, "skydive brain connect timeout");
      }
    }, UPSTREAM_CONNECT_TIMEOUT_MS);
    session.connectTimer.unref?.();

    upstream.onopen = () => {
      if (this.active !== session) return;
      if (session.connectTimer) {
        clearTimeout(session.connectTimer);
        session.connectTimer = null;
      }
      while (session.pending.length > 0 && upstream.readyState === WebSocket.OPEN) {
        const frame = session.pending.shift()!;
        try {
          upstream.send(frame);
        } catch {
          break;
        }
      }
    };

    upstream.onmessage = (event) => {
      if (this.active !== session) return;
      try {
        if (typeof event.data === "string") {
          clientWs.sendText(event.data);
        } else if (event.data instanceof ArrayBuffer) {
          clientWs.sendBinary(new Uint8Array(event.data));
        } else if (ArrayBuffer.isView(event.data)) {
          clientWs.sendBinary(
            new Uint8Array(
              event.data.buffer,
              event.data.byteOffset,
              event.data.byteLength,
            ),
          );
        }
      } catch {
        this.teardownActive(1011, "client send failed");
      }
    };

    upstream.onerror = () => {
      if (this.active !== session) return;
      this.teardownActive(1011, "skydive brain connection error");
    };

    upstream.onclose = (event) => {
      if (this.active !== session) return;
      if (session.connectTimer) {
        clearTimeout(session.connectTimer);
        session.connectTimer = null;
      }
      const code = sanitizeWsCloseCode(event.code);
      const reason = event.reason || "skydive brain closed";
      this.active = null;
      try {
        clientWs.close(code, reason);
      } catch {
        // Already closed.
      }
    };
  }

  message(
    clientWs: ServerWebSocket<WsData>,
    raw: string | Buffer | Uint8Array,
  ): void {
    const session = this.active;
    if (!session || session.clientWs !== clientWs) {
      return;
    }

    if (session.brain) {
      session.brain.handleMessage(raw);
      return;
    }

    const upstream = session.upstream;
    if (!upstream) return;

    if (typeof raw !== "string") {
      const bytes = raw instanceof Uint8Array ? raw : new Uint8Array(raw);
      // Drop screen_frame binary packets (`kind === 1`) under backpressure so
      // control events and audio_in are never starved.
      const isScreenFrame = bytes.length >= 13 && bytes[0] === SKYDIVE_MEDIA_SCREEN_FRAME;
      if (isScreenFrame && upstream.bufferedAmount > MAX_BACKPRESSURE_BYTES) {
        return;
      }

      if (upstream.readyState === WebSocket.CONNECTING) {
        if (!isScreenFrame && session.pending.length < MAX_PENDING_FRAMES) {
          session.pending.push(new Uint8Array(bytes));
        }
        return;
      }

      if (upstream.readyState === WebSocket.OPEN) {
        try {
          upstream.send(bytes);
        } catch {
          this.teardownActive(1011, "upstream binary send failed");
        }
      }
      return;
    }

    if (upstream.readyState === WebSocket.CONNECTING) {
      if (session.pending.length < MAX_PENDING_FRAMES) {
        session.pending.push(raw);
      }
      return;
    }

    if (upstream.readyState === WebSocket.OPEN) {
      try {
        upstream.send(raw);
      } catch {
        this.teardownActive(1011, "upstream text send failed");
      }
    }
  }

  close(clientWs: ServerWebSocket<WsData>): void {
    if (this.active?.clientWs !== clientWs) return;
    this.teardownActive(1000, "client disconnected");
  }

  stop(): void {
    this.teardownActive(1001, "server shutdown");
  }

  private teardownActive(code: number, reason: string): void {
    const session = this.active;
    if (!session) return;
    this.active = null;
    if (session.connectTimer) {
      clearTimeout(session.connectTimer);
      session.connectTimer = null;
    }
    session.pending.length = 0;

    if (session.brain) {
      session.brain.close();
    }

    if (session.upstream) {
      try {
        if (
          session.upstream.readyState === WebSocket.OPEN ||
          session.upstream.readyState === WebSocket.CONNECTING
        ) {
          session.upstream.close(code, reason);
        }
      } catch {
        // Ignore upstream teardown errors.
      }
    }

    try {
      session.clientWs.close(code, reason);
    } catch {
      // Ignore client teardown errors.
    }
  }
}
