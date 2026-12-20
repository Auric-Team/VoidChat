import type { ServerWebSocket } from "bun";

export interface WsData {
  userId: string;
  deviceId: string;
  connectedAt: number;
  lastPongAt: number;
  subscriptions: Set<string>;
}

export interface WsHeartbeatOptions {
  intervalMs?: number;
  staleTimeoutMs?: number;
  onUserOffline?: (userId: string) => void;
}

export class WsHub {
  private readonly connections = new Map<string, Set<ServerWebSocket<WsData>>>();
  private readonly presenceSubscribers = new Map<string, Set<string>>();
  private heartbeatTimer: ReturnType<typeof setInterval> | null = null;

  /**
   * Registers an upgraded socket. Returns true when the user transitions offline -> online.
   */
  register(ws: ServerWebSocket<WsData>): boolean {
    const { userId } = ws.data;
    const now = Date.now();
    ws.data.connectedAt = now;
    ws.data.lastPongAt = now;

    let sockets = this.connections.get(userId);
    const wasOffline = !sockets || sockets.size === 0;
    if (!sockets) {
      sockets = new Set();
      this.connections.set(userId, sockets);
    }
    sockets.add(ws);
    return wasOffline;
  }

  /**
   * Unregisters a closed socket. Returns true when the user transitions online -> offline.
   */
  unregister(ws: ServerWebSocket<WsData>): boolean {
    const { userId, subscriptions } = ws.data;
    const sockets = this.connections.get(userId);
    if (!sockets) return false;

    sockets.delete(ws);
    if (sockets.size > 0) {
      return false;
    }

    this.connections.delete(userId);
    for (const targetId of subscriptions) {
      const subs = this.presenceSubscribers.get(targetId);
      if (!subs) continue;
      subs.delete(userId);
      if (subs.size === 0) {
        this.presenceSubscribers.delete(targetId);
      }
    }
    subscriptions.clear();
    return true;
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

  isOnline(userId: string): boolean {
    const sockets = this.connections.get(userId);
    return sockets !== undefined && sockets.size > 0;
  }

  getOnlineUserIds(): string[] {
    return Array.from(this.connections.keys());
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
        try {
          ws.close(1001, "heartbeat timeout");
        } catch {
          // Socket already closed.
        }
        if (wentOffline && options.onUserOffline) {
          options.onUserOffline(userId);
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
