import type { ServerWebSocket } from "bun";

export type WsConnectionMode = "foreground" | "background";
export type WsChannel = "chat" | "skydive";

export interface WsData {
  channel?: WsChannel;
  userId: string;
  deviceId: string;
  mode: WsConnectionMode;
  connectedAt: number;
  lastPongAt: number;
  subscriptions: Set<string>;
}

export interface WsHeartbeatOptions {
  intervalMs?: number;
  staleTimeoutMs?: number;
  onUserOffline?: (userId: string) => void;
  onUserDisconnected?: (userId: string) => void;
}

export class WsHub {
  private readonly connections = new Map<string, Set<ServerWebSocket<WsData>>>();
  private readonly presenceSubscribers = new Map<string, Set<string>>();
  private heartbeatTimer: ReturnType<typeof setInterval> | null = null;

  private countForegroundSockets(sockets: Set<ServerWebSocket<WsData>> | undefined): number {
    if (!sockets) return 0;
    let count = 0;
    for (const ws of sockets) {
      if (ws.data.mode !== "background") {
        count += 1;
      }
    }
    return count;
  }

  /**
   * Registers an upgraded socket.
   * Returns true ONLY when a foreground socket transitions foreground count 0 -> 1.
   */
  register(ws: ServerWebSocket<WsData>): boolean {
    const { userId } = ws.data;
    const now = Date.now();
    ws.data.connectedAt = now;
    ws.data.lastPongAt = now;
    if (!ws.data.mode) {
      ws.data.mode = "foreground";
    }

    let sockets = this.connections.get(userId);
    const hadForeground = this.countForegroundSockets(sockets) > 0;
    if (!sockets) {
      sockets = new Set();
      this.connections.set(userId, sockets);
    }
    sockets.add(ws);
    return ws.data.mode !== "background" && !hadForeground;
  }

  /**
   * Unregisters a closed socket.
   * Returns true ONLY when a foreground socket transitions foreground count 1 -> 0.
   */
  unregister(ws: ServerWebSocket<WsData>): boolean {
    const { userId, subscriptions } = ws.data;
    const sockets = this.connections.get(userId);
    if (!sockets) return false;

    const wasForeground = ws.data.mode !== "background";
    const fgBefore = this.countForegroundSockets(sockets);
    sockets.delete(ws);

    if (sockets.size === 0) {
      this.connections.delete(userId);
      for (const targetId of subscriptions) {
        const subs = this.presenceSubscribers.get(targetId);
        if (!subs) continue;
        subs.delete(userId);
        if (subs.size === 0) {
          this.presenceSubscribers.delete(targetId);
        }
      }
    }
    subscriptions.clear();

    const fgAfter = this.countForegroundSockets(this.connections.get(userId));
    return wasForeground && fgBefore === 1 && fgAfter === 0;
  }

  /**
   * Subscribes a socket's user to presence updates for target user IDs.
   */
  subscribePresence(ws: ServerWebSocket<WsData>, targetUserIds: string[]): void {
    const subscriberId = ws.data.userId;
    for (const targetId of targetUserIds) {
      if (!targetId || targetId === subscriberId) continue;
      ws.data.subscriptions.add(targetId);
      let subs = this.presenceSubscribers.get(targetId);
      if (!subs) {
        subs = new Set();
        this.presenceSubscribers.set(targetId, subs);
      }
      subs.add(subscriberId);
    }
  }

  getPresenceSubscribers(targetUserId: string): string[] {
    const subs = this.presenceSubscribers.get(targetUserId);
    if (!subs) return [];
    return Array.from(subs);
  }

  markPong(ws: ServerWebSocket<WsData>): void {
    ws.data.lastPongAt = Date.now();
  }

  /**
   * True ONLY when user has at least one active foreground socket.
   */
  isOnline(userId: string): boolean {
    return this.countForegroundSockets(this.connections.get(userId)) > 0;
  }

  /**
   * True when user has any socket (foreground or background call-service).
   */
  hasAnyConnection(userId: string): boolean {
    const sockets = this.connections.get(userId);
    return sockets !== undefined && sockets.size > 0;
  }

  getOnlineUserIds(): string[] {
    const online: string[] = [];
    for (const [userId, sockets] of this.connections) {
      if (this.countForegroundSockets(sockets) > 0) {
        online.push(userId);
      }
    }
    return online;
  }

  getConnectionCount(userId?: string): number {
    if (userId !== undefined) {
      return this.connections.get(userId)?.size ?? 0;
    }
    let total = 0;
    for (const sockets of this.connections.values()) {
      total += sockets.size;
    }
    return total;
  }

  sendRaw(ws: ServerWebSocket<WsData>, payload: string): boolean {
    try {
      ws.send(payload);
      return true;
    } catch {
      return false;
    }
  }

  sendFrame(ws: ServerWebSocket<WsData>, frame: unknown): boolean {
    return this.sendRaw(ws, JSON.stringify(frame));
  }

  sendToUser(
    userId: string,
    frame: unknown,
    excludeSocket?: ServerWebSocket<WsData>,
  ): number {
    const sockets = this.connections.get(userId);
    if (!sockets || sockets.size === 0) return 0;

    const payload = JSON.stringify(frame);
    let delivered = 0;
    for (const ws of sockets) {
      if (excludeSocket && ws === excludeSocket) continue;
      if (this.sendRaw(ws, payload)) {
        delivered += 1;
      }
    }
    return delivered;
  }

  broadcastToUsers(
    userIds: Iterable<string>,
    frame: unknown,
    excludeSocket?: ServerWebSocket<WsData>,
  ): number {
    const payload = JSON.stringify(frame);
    const seenUsers = new Set<string>();
    let delivered = 0;

    for (const userId of userIds) {
      if (seenUsers.has(userId)) continue;
      seenUsers.add(userId);

      const sockets = this.connections.get(userId);
      if (!sockets) continue;

      for (const ws of sockets) {
        if (excludeSocket && ws === excludeSocket) continue;
        if (this.sendRaw(ws, payload)) {
          delivered += 1;
        }
      }
    }
    return delivered;
  }

  startHeartbeat(options: WsHeartbeatOptions = {}): void {
    this.stopHeartbeat();
    const intervalMs = options.intervalMs ?? 30_000;
    const staleTimeoutMs = options.staleTimeoutMs ?? 90_000;

    this.heartbeatTimer = setInterval(() => {
      const now = Date.now();
      const staleSockets: ServerWebSocket<WsData>[] = [];

      for (const sockets of this.connections.values()) {
        for (const ws of sockets) {
          if (now - ws.data.lastPongAt > staleTimeoutMs) {
            staleSockets.push(ws);
            continue;
          }
          try {
            ws.ping();
          } catch {
            staleSockets.push(ws);
          }
        }
      }

      for (const ws of staleSockets) {
        const userId = ws.data.userId;
        const wentOffline = this.unregister(ws);
        const lostAllConnections = !this.hasAnyConnection(userId);
        try {
          ws.close(1001, "heartbeat timeout");
        } catch {
          // Socket already closed.
        }
        if (wentOffline && options.onUserOffline) {
          options.onUserOffline(userId);
        }
        if (lostAllConnections && options.onUserDisconnected) {
          options.onUserDisconnected(userId);
        }
      }
    }, intervalMs);

    if (typeof this.heartbeatTimer === "object" && "unref" in this.heartbeatTimer) {
      this.heartbeatTimer.unref();
    }
  }

  stopHeartbeat(): void {
    if (this.heartbeatTimer !== null) {
      clearInterval(this.heartbeatTimer);
      this.heartbeatTimer = null;
    }
  }

  closeAll(code = 1001, reason = "server shutdown"): void {
    this.stopHeartbeat();
    for (const sockets of this.connections.values()) {
      for (const ws of sockets) {
        try {
          ws.close(code, reason);
        } catch {
          // Ignore close errors on already-terminated sockets.
        }
      }
    }
    this.connections.clear();
    this.presenceSubscribers.clear();
  }
}

export const wsHub = new WsHub();
