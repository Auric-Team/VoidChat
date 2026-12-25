import type { ServerWebSocket } from "bun";
import type { WsData } from "../../ws/hub";

const MAX_BACKPRESSURE_BYTES = 512 * 1024;
const MAX_PENDING_FRAMES = 32;
const SKYDIVE_MEDIA_SCREEN_FRAME = 1;

export interface SkydiveRelayOptions {
  brainUrl?: string;
  allowedUserIds?: string[];
  wsFactory?: (url: string) => WebSocket;
}

interface ActiveRelaySession {
  userId: string;
  deviceId: string;
  clientWs: ServerWebSocket<WsData>;
  upstream: WebSocket;
  pending: Array<string | Uint8Array>;
  connectedAt: number;
}

/**
 * Authenticated, SSRF-safe single-controller WebSocket relay between a
 * VoidChat client and a server-configured Open Skydive Brain (`/v1/session`).
 *
 * Security invariants:
 * - Upstream URL comes strictly from server env (`SKYDIVE_BRAIN_URL`), never client input.
 * - Optional `SKYDIVE_ALLOWED_USER_IDS` allowlist gates access on shared servers.
 * - Single-controller mutex prevents two users from driving the same Brain simultaneously.
 * - Binary `screen_frame` frames (`kind === 1`) are dropped under upstream backpressure (>512 KB).
 */
export class SkydiveRelayManager {
  private readonly brainUrl: string;
  private readonly allowedUsers: Set<string>;
  private readonly wsFactory: (url: string) => WebSocket;
  private active: ActiveRelaySession | null = null;

  constructor(options: SkydiveRelayOptions = {}) {
    this.brainUrl = (options.brainUrl ?? "").trim();
    this.allowedUsers = new Set(
      (options.allowedUserIds ?? []).map((id) => id.trim()).filter(Boolean),
    );
    this.wsFactory = options.wsFactory ?? ((url) => new WebSocket(url));
  }

  isEnabled(): boolean {
    return (
      this.brainUrl.startsWith("ws://") || this.brainUrl.startsWith("wss://")
    );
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
      pending: [],
      connectedAt: Date.now(),
    };
    this.active = session;

    upstream.onopen = () => {
      if (this.active !== session) return;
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
      const code = event.code >= 1000 && event.code <= 4999 ? event.code : 1000;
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

    const upstream = session.upstream;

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
    session.pending.length = 0;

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

    try {
      session.clientWs.close(code, reason);
    } catch {
      // Ignore client teardown errors.
    }
  }
}
