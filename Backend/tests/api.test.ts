import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const tempRoot = mkdtempSync(join(tmpdir(), "voidchat-test-"));
const testDbPath = join(tempRoot, "voidchat.sqlite");
const testMediaDir = join(tempRoot, "media");

process.env.NODE_ENV = "test";
process.env.DB_PATH = testDbPath;
process.env.MEDIA_DIR = testMediaDir;
process.env.JWT_SECRET = "test-jwt-secret-key-at-least-32-bytes-long";
process.env.JWT_REFRESH_SECRET = "test-refresh-secret-key-at-least-32-bytes-long";
process.env.MAX_MEDIA_MB = "1";

const { sqlite, db } = await import("../src/db/client");
const { stories, streaks } = await import("../src/db/schema/index");
const { getPresenceRecipients } = await import("../src/modules/chat/service");
const { LocalDiskMediaStorage } = await import("../src/modules/media/storage");
const { runExpiryPass } = await import("../src/workers/expiry");
const { startServer } = await import("../src/index");
const { WsHub } = await import("../src/ws/hub");

type UserSession = {
  user: { id: string; username: string; displayName: string; identityPubKey: string };
  deviceId: string;
  accessToken: string;
  refreshToken: string;
  recoveryKey: string;
};

let baseUrl = "";
let wsBaseUrl = "";
let stopServer: () => void = () => {};
let mediaStorage: InstanceType<typeof LocalDiskMediaStorage>;

let alice: UserSession;
let bob: UserSession;
let charlie: UserSession;
let dmId = "";
let uploadedMediaId = "";
let expiredMediaId = "";
let expiredMediaStorageKey = "";

async function api(path: string, init: RequestInit = {}, token?: string) {
  const headers = new Headers(init.headers);
  if (token) headers.set("Authorization", `Bearer ${token}`);
  if (init.body && !(init.body instanceof FormData) && !headers.has("Content-Type")) {
    headers.set("Content-Type", "application/json");
  }
  return fetch(`${baseUrl}${path}`, { ...init, headers });
}

async function registerUser(username: string, displayName: string): Promise<UserSession> {
  const res = await api("/api/auth/register", {
    method: "POST",
    body: JSON.stringify({
      username,
      displayName,
      password: "strong-password-123",
      identityPubKey: `id-pub-${username}-0123456789abcdef`,
      signedPrekeyPub: `spk-pub-${username}-0123456789abcdef`,
      signedPrekeySig: `spk-sig-${username}-0123456789abcdef`,
      oneTimePrekeys: [
        `otp-1-${username}-0123456789abcdef`,
        `otp-2-${username}-0123456789abcdef`,
      ],
      deviceName: "test-device",
    }),
  });
  expect(res.status).toBe(201);
  return (await res.json()) as UserSession;
}

class WsTestClient {
  private readonly queue: Record<string, unknown>[] = [];
  private readonly waiters: Array<{
    predicate: (frame: Record<string, unknown>) => boolean;
    resolve: (frame: Record<string, unknown>) => void;
    reject: (err: Error) => void;
    timer: ReturnType<typeof setTimeout>;
  }> = [];

  private constructor(readonly ws: WebSocket) {
    ws.addEventListener("message", (event) => {
      const frame = JSON.parse(String(event.data)) as Record<string, unknown>;
      const matchIdx = this.waiters.findIndex((w) => w.predicate(frame));
      if (matchIdx !== -1) {
        const waiter = this.waiters.splice(matchIdx, 1)[0];
        if (waiter) {
          clearTimeout(waiter.timer);
          waiter.resolve(frame);
        }
        return;
      }
      this.queue.push(frame);
    });
  }

  static connect(url: string): Promise<WsTestClient> {
    return new Promise((resolve, reject) => {
      const ws = new WebSocket(url);
      const client = new WsTestClient(ws);
      const timer = setTimeout(() => reject(new Error("WS connect timeout")), 5000);
      ws.addEventListener("open", () => {
        clearTimeout(timer);
        resolve(client);
      });
      ws.addEventListener("error", () => {
        clearTimeout(timer);
        reject(new Error("WS connection error"));
      });
    });
  }

  send(frame: Record<string, unknown>): void {
    this.ws.send(JSON.stringify(frame));
  }

  waitFor(
    predicate: (frame: Record<string, unknown>) => boolean,
    timeoutMs = 5000,
  ): Promise<Record<string, unknown>> {
    const queuedIdx = this.queue.findIndex(predicate);
    if (queuedIdx !== -1) {
      const frame = this.queue.splice(queuedIdx, 1)[0]!;
      return Promise.resolve(frame);
    }

    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        const idx = this.waiters.findIndex((w) => w.resolve === resolve);
        if (idx !== -1) this.waiters.splice(idx, 1);
        reject(new Error(`Timed out waiting for WS frame after ${timeoutMs}ms`));
      }, timeoutMs);
      this.waiters.push({ predicate, resolve, reject, timer });
    });
  }

  close(): void {
    this.ws.close();
  }
}

beforeAll(() => {
  mediaStorage = new LocalDiskMediaStorage(testMediaDir);
  const running = startServer(0, {
    hub: new WsHub(),
    mediaStorage,
    maxMediaBytes: 1024 * 1024,
    enableLogger: false,
  });
  baseUrl = `http://127.0.0.1:${running.server.port}`;
  wsBaseUrl = `ws://127.0.0.1:${running.server.port}`;
  stopServer = running.stop;
});

afterAll(async () => {
  stopServer();
  await Bun.sleep(100);
  Bun.gc(true);
  try {
    sqlite.exec("PRAGMA wal_checkpoint(TRUNCATE);");
  } catch {
    // Ignore checkpoint errors during teardown.
  }
  sqlite.close(true);
  rmSync(tempRoot, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 });
});

describe("VoidChat Backend Phase 1", () => {
  test("health endpoint and SQLite WAL pragmas", async () => {
    const res = await api("/health");
    expect(res.status).toBe(200);
    const body = (await res.json()) as { status: string };
    expect(body.status).toBe("ok");

    const mode = sqlite.query<{ journal_mode: string }, []>("PRAGMA journal_mode;").get();
    expect(mode?.journal_mode.toLowerCase()).toBe("wal");

    const fk = sqlite.query<{ foreign_keys: number }, []>("PRAGMA foreign_keys;").get();
    expect(fk?.foreign_keys).toBe(1);
  });

  test("register, duplicate rejection, login, refresh rotation & reuse revocation", async () => {
    alice = await registerUser("alice", "Alice");
    bob = await registerUser("bob", "Bob");
    charlie = await registerUser("charlie", "Charlie");

    expect(alice.recoveryKey.length).toBe(64);

    // Duplicate username rejected.
    const dupRes = await api("/api/auth/register", {
      method: "POST",
      body: JSON.stringify({
        username: "alice",
        displayName: "Alice Two",
        password: "strong-password-123",
        identityPubKey: "id-pub-dup-0123456789abcdef",
        signedPrekeyPub: "spk-pub-dup-0123456789abcdef",
        signedPrekeySig: "spk-sig-dup-0123456789abcdef",
      }),
    });
    expect(dupRes.status).toBe(409);

    // Password stored as Argon2id hash, never plaintext.
    const stored = sqlite
      .query<{ password_hash: string }, [string]>("SELECT password_hash FROM users WHERE id = ?")
      .get(alice.user.id);
    expect(stored?.password_hash.startsWith("$argon2id$")).toBe(true);

    // Login.
    const loginRes = await api("/api/auth/login", {
      method: "POST",
      body: JSON.stringify({
        username: "alice",
        password: "strong-password-123",
      }),
    });
    expect(loginRes.status).toBe(200);
    const loginData = (await loginRes.json()) as {
      accessToken: string;
      refreshToken: string;
    };
    const oldRefresh = loginData.refreshToken;

    // Refresh rotates token.
    const refreshRes = await api("/api/auth/refresh", {
      method: "POST",
      body: JSON.stringify({ refreshToken: oldRefresh }),
    });
    expect(refreshRes.status).toBe(200);
    const rotated = (await refreshRes.json()) as {
      accessToken: string;
      refreshToken: string;
    };
    expect(rotated.refreshToken).not.toBe(oldRefresh);

    // Reusing old refresh token triggers revocation.
    const reuseRes = await api("/api/auth/refresh", {
      method: "POST",
      body: JSON.stringify({ refreshToken: oldRefresh }),
    });
    expect(reuseRes.status).toBe(401);

    // Re-login so alice holds a fresh active refresh token.
    const relogin = await api("/api/auth/login", {
      method: "POST",
      body: JSON.stringify({ username: "alice", password: "strong-password-123" }),
    });
    const reloginData = (await relogin.json()) as { accessToken: string; refreshToken: string };
    alice.accessToken = reloginData.accessToken;
    alice.refreshToken = reloginData.refreshToken;
  });

  test("prekey bundle exchange pops one-time prekey atomically", async () => {
    const res1 = await api(`/api/auth/keys/${bob.user.id}`, {}, alice.accessToken);
    expect(res1.status).toBe(200);
    const b1 = (await res1.json()) as {
      oneTimePrekey: string | null;
      remainingOneTimePrekeys: number;
      identityPubKey: string;
    };
    expect(b1.oneTimePrekey).toBe("otp-1-bob-0123456789abcdef");
    expect(b1.remainingOneTimePrekeys).toBe(1);
    expect(b1.identityPubKey).toBe(bob.user.identityPubKey);

    const res2 = await api(`/api/auth/keys/${bob.user.id}`, {}, alice.accessToken);
    const b2 = (await res2.json()) as { oneTimePrekey: string | null; remainingOneTimePrekeys: number };
    expect(b2.oneTimePrekey).toBe("otp-2-bob-0123456789abcdef");
    expect(b2.remainingOneTimePrekeys).toBe(0);

    const res3 = await api(`/api/auth/keys/${bob.user.id}`, {}, alice.accessToken);
    const b3 = (await res3.json()) as { oneTimePrekey: string | null };
    expect(b3.oneTimePrekey).toBeNull();
  });

  test("user search, DM creation idempotency, group creation, membership auth", async () => {
    const searchRes = await api("/api/users/search?q=bo", {}, alice.accessToken);
    expect(searchRes.status).toBe(200);
    const searchBody = (await searchRes.json()) as { users: Array<{ username: string }> };
    expect(searchBody.users.some((u) => u.username === "bob")).toBe(true);

    // Self-DM rejected.
    const selfDm = await api(
      "/api/chat/conversations/dm",
      { method: "POST", body: JSON.stringify({ targetUserId: alice.user.id }) },
      alice.accessToken,
    );
    expect(selfDm.status).toBe(400);

    // Create DM.
    const dmRes1 = await api(
      "/api/chat/conversations/dm",
      { method: "POST", body: JSON.stringify({ targetUserId: bob.user.id }) },
      alice.accessToken,
    );
    expect(dmRes1.status).toBe(201);
    const dm1 = (await dmRes1.json()) as { conversation: { id: string }; created: boolean };
    expect(dm1.created).toBe(true);
    dmId = dm1.conversation.id;

    // Reverse creation returns same DM idempotently.
    const dmRes2 = await api(
      "/api/chat/conversations/dm",
      { method: "POST", body: JSON.stringify({ targetUserId: alice.user.id }) },
      bob.accessToken,
    );
    expect(dmRes2.status).toBe(200);
    const dm2 = (await dmRes2.json()) as { conversation: { id: string }; created: boolean };
    expect(dm2.created).toBe(false);
    expect(dm2.conversation.id).toBe(dmId);

    // Group creation.
    const groupRes = await api(
      "/api/chat/conversations/group",
      {
        method: "POST",
        body: JSON.stringify({ title: "Core Team", memberIds: [bob.user.id, charlie.user.id] }),
      },
      alice.accessToken,
    );
    expect(groupRes.status).toBe(201);
    const groupBody = (await groupRes.json()) as {
      conversation: { type: string; members: Array<{ id: string }> };
    };
    expect(groupBody.conversation.type).toBe("group");
    expect(groupBody.conversation.members.length).toBe(3);

    // Non-member Charlie cannot read or write Alice-Bob DM.
    const forbiddenRead = await api(`/api/chat/conversations/${dmId}/messages`, {}, charlie.accessToken);
    expect(forbiddenRead.status).toBe(403);

    const forbiddenWrite = await api(
      `/api/chat/conversations/${dmId}/messages`,
      {
        method: "POST",
        body: JSON.stringify({ kind: "text", ciphertext: "hack", nonce: "n1" }),
      },
      charlie.accessToken,
    );
    expect(forbiddenWrite.status).toBe(403);
  });

  test("E2EE ciphertext REST send, idempotency, pagination, and reactions", async () => {
    const send1 = await api(
      `/api/chat/conversations/${dmId}/messages`,
      {
        method: "POST",
        body: JSON.stringify({
          clientTempId: "tmp-rest-1",
          kind: "text",
          ciphertext: "b64-ciphertext-1",
          nonce: "b64-nonce-1",
          ephemeralPubKey: "b64-eph-1",
        }),
      },
      alice.accessToken,
    );
    expect(send1.status).toBe(201);
    const m1 = (await send1.json()) as { message: { id: string; ciphertext: string }; duplicate: boolean };
    expect(m1.duplicate).toBe(false);
    expect(m1.message.ciphertext).toBe("b64-ciphertext-1");

    // Duplicate clientTempId returns same message id.
    const sendDup = await api(
      `/api/chat/conversations/${dmId}/messages`,
      {
        method: "POST",
        body: JSON.stringify({
          clientTempId: "tmp-rest-1",
          kind: "text",
          ciphertext: "b64-ciphertext-1",
          nonce: "b64-nonce-1",
        }),
      },
      alice.accessToken,
    );
    expect(sendDup.status).toBe(200);
    const mDup = (await sendDup.json()) as { message: { id: string }; duplicate: boolean };
    expect(mDup.duplicate).toBe(true);
    expect(mDup.message.id).toBe(m1.message.id);

    // Send second message.
    await api(
      `/api/chat/conversations/${dmId}/messages`,
      {
        method: "POST",
        body: JSON.stringify({
          kind: "text",
          ciphertext: "b64-ciphertext-2",
          nonce: "b64-nonce-2",
        }),
      },
      alice.accessToken,
    );

    // Toggle reaction on message 1.
    const reactAdd = await api(
      `/api/chat/messages/${m1.message.id}/reactions`,
      { method: "POST", body: JSON.stringify({ emoji: "👍" }) },
      bob.accessToken,
    );
    expect(reactAdd.status).toBe(200);
    expect(((await reactAdd.json()) as { action: string }).action).toBe("added");

    // Paginate limit=1.
    const page1 = await api(
      `/api/chat/conversations/${dmId}/messages?limit=1`,
      {},
      bob.accessToken,
    );
    expect(page1.status).toBe(200);
    const p1 = (await page1.json()) as {
      messages: Array<{ id: string }>;
      hasMore: boolean;
      nextCursor: string | null;
    };
    expect(p1.messages.length).toBe(1);
    expect(p1.hasMore).toBe(true);
    expect(p1.nextCursor).toBeTruthy();

    const page2 = await api(
      `/api/chat/conversations/${dmId}/messages?limit=1&before=${p1.nextCursor}`,
      {},
      bob.accessToken,
    );
    const p2 = (await page2.json()) as {
      messages: Array<{ id: string; reactions: Array<{ emoji: string }> }>;
      hasMore: boolean;
    };
    expect(p2.messages.length).toBe(1);
    expect(p2.messages[0]?.id).toBe(m1.message.id);
    expect(p2.messages[0]?.reactions[0]?.emoji).toBe("👍");
    expect(p2.hasMore).toBe(false);

    // Toggle reaction off.
    const reactRemove = await api(
      `/api/chat/messages/${m1.message.id}/reactions`,
      { method: "POST", body: JSON.stringify({ emoji: "👍" }) },
      bob.accessToken,
    );
    expect(((await reactRemove.json()) as { action: string }).action).toBe("removed");

    // Mark conversation read resets unread count.
    const readRes = await api(
      `/api/chat/conversations/${dmId}/read`,
      { method: "PATCH", body: JSON.stringify({}) },
      bob.accessToken,
    );
    expect(readRes.status).toBe(200);
    const listRes = await api("/api/chat/conversations", {}, bob.accessToken);
    const listData = (await listRes.json()) as {
      conversations: Array<{ id: string; unreadCount: number }>;
    };
    const dmEntry = listData.conversations.find((c) => c.id === dmId);
    expect(dmEntry?.unreadCount).toBe(0);
  });

  test("media upload, MIME/size validation, authz, ETag/304", async () => {
    // Reject disallowed MIME type.
    const badForm = new FormData();
    badForm.append("file", new File(["<script>alert(1)</script>"], "evil.html", { type: "text/html" }));
    const badRes = await api("/api/media/upload", { method: "POST", body: badForm }, alice.accessToken);
    expect(badRes.status).toBe(415);

    // Reject oversized file (>1 MB configured for tests).
    const bigBytes = new Uint8Array(1024 * 1024 + 1024);
    const bigForm = new FormData();
    bigForm.append("file", new File([bigBytes], "huge.bin", { type: "application/octet-stream" }));
    const bigRes = await api("/api/media/upload", { method: "POST", body: bigForm }, alice.accessToken);
    expect(bigRes.status).toBe(413);

    // Valid encrypted media blob upload.
    const blobBytes = new TextEncoder().encode("encrypted-media-payload-xyz");
    const form = new FormData();
    form.append(
      "file",
      new File([blobBytes], "photo.bin", { type: "application/octet-stream" }),
    );
    form.append("isEncrypted", "true");
    form.append("width", "1280");
    form.append("height", "720");

    const uploadRes = await api("/api/media/upload", { method: "POST", body: form }, alice.accessToken);
    expect(uploadRes.status).toBe(201);
    const uploaded = (await uploadRes.json()) as {
      media: { id: string; sha256: string; isEncrypted: boolean; sizeBytes: number };
    };
    uploadedMediaId = uploaded.media.id;
    expect(uploaded.media.isEncrypted).toBe(true);
    expect(uploaded.media.sizeBytes).toBe(blobBytes.byteLength);

    // Unattached media is forbidden to both Bob and Charlie.
    expect((await api(`/api/media/${uploadedMediaId}`, {}, bob.accessToken)).status).toBe(403);
    expect((await api(`/api/media/${uploadedMediaId}`, {}, charlie.accessToken)).status).toBe(403);

    // Uploader can download + ETag 304 works.
    const dl1 = await api(`/api/media/${uploadedMediaId}`, {}, alice.accessToken);
    expect(dl1.status).toBe(200);
    const etag = dl1.headers.get("etag");
    expect(etag).toBe(`"${uploaded.media.sha256}"`);
    const downloadedBytes = new Uint8Array(await dl1.arrayBuffer());
    expect(Buffer.from(downloadedBytes).toString("utf8")).toBe("encrypted-media-payload-xyz");

    const dl304 = await api(
      `/api/media/${uploadedMediaId}`,
      { headers: { "If-None-Match": etag! } },
      alice.accessToken,
    );
    expect(dl304.status).toBe(304);

    // Once Alice attaches the media to her DM with Bob, Bob can fetch it; Charlie still gets 403.
    const attachRes = await api(
      `/api/chat/conversations/${dmId}/messages`,
      {
        method: "POST",
        body: JSON.stringify({
          kind: "media",
          ciphertext: "enc-media-key-meta",
          nonce: "nonce-media",
          mediaId: uploadedMediaId,
        }),
      },
      alice.accessToken,
    );
    expect(attachRes.status).toBe(201);
    const bobDl = await api(`/api/media/${uploadedMediaId}`, {}, bob.accessToken);
    expect(bobDl.status).toBe(200);
    await bobDl.arrayBuffer();
    const charlieDl = await api(`/api/media/${uploadedMediaId}`, {}, charlie.accessToken);
    expect(charlieDl.status).toBe(403);
    await charlieDl.body?.cancel();
  });

  test("live WebSocket auth, delivery, typing, read receipts, and authz", async () => {
    // Missing or invalid token fails upgrade with 401.
    const missingRes = await fetch(`${baseUrl}/ws`);
    expect(missingRes.status).toBe(401);
    const badRes = await fetch(`${baseUrl}/ws?token=invalid.token.here`);
    expect(badRes.status).toBe(401);

    const aliceWs = await WsTestClient.connect(`${wsBaseUrl}/ws?token=${alice.accessToken}`);
    const bobWs = await WsTestClient.connect(`${wsBaseUrl}/ws?token=${bob.accessToken}`);
    const charlieWs = await WsTestClient.connect(`${wsBaseUrl}/ws?token=${charlie.accessToken}`);

    try {
      // Ping / pong.
      aliceWs.send({ type: "ping", ts: 12345 });
      const pong = await aliceWs.waitFor((f) => f.type === "pong");
      expect(pong.ts).toBe(12345);

      // Presence snapshot.
      aliceWs.send({ type: "presence.subscribe", userIds: [bob.user.id] });
      const presence = await aliceWs.waitFor(
        (f) => f.type === "presence" && f.userId === bob.user.id,
      );
      expect(presence.online).toBe(true);

      // Typing indicator.
      aliceWs.send({ type: "typing.start", conversationId: dmId });
      const typing = await bobWs.waitFor(
        (f) => f.type === "typing" && f.conversationId === dmId && f.userId === alice.user.id,
      );
      expect(typing.isTyping).toBe(true);

      // Live E2EE message delivery.
      aliceWs.send({
        type: "msg.send",
        clientTempId: "ws-temp-42",
        conversationId: dmId,
        kind: "text",
        ciphertext: "ws-ciphertext-payload",
        nonce: "ws-nonce-payload",
        ephemeralPubKey: "ws-eph-key",
      });

      const aliceEcho = await aliceWs.waitFor(
        (f) => f.type === "msg.new" && (f.message as { clientTempId?: string }).clientTempId === "ws-temp-42",
      );
      const bobReceived = await bobWs.waitFor(
        (f) =>
          f.type === "msg.new" &&
          (f.message as { ciphertext?: string }).ciphertext === "ws-ciphertext-payload",
      );

      const sentMsg = aliceEcho.message as { id: string; clientTempId?: string };
      const recvMsg = bobReceived.message as { id: string; clientTempId?: string; ciphertext: string };
      expect(recvMsg.id).toBe(sentMsg.id);
      expect(recvMsg.clientTempId).toBeUndefined();
      expect(recvMsg.ciphertext).toBe("ws-ciphertext-payload");

      // Bob sends read receipt; Alice receives msg.ack.
      bobWs.send({
        type: "msg.ack",
        messageId: recvMsg.id,
        status: "read",
      });
      const ack = await aliceWs.waitFor(
        (f) =>
          f.type === "msg.ack" &&
          f.messageId === recvMsg.id &&
          f.userId === bob.user.id &&
          f.status === "read",
      );
      expect(ack.conversationId).toBe(dmId);

      // Unauthorized user cannot send into Alice-Bob DM.
      charlieWs.send({
        type: "msg.send",
        clientTempId: "evil-1",
        conversationId: dmId,
        kind: "text",
        ciphertext: "evil",
        nonce: "evil",
      });
      const errFrame = await charlieWs.waitFor((f) => f.type === "error");
      expect(errFrame.code).toBe("FORBIDDEN");
    } finally {
      aliceWs.close();
      bobWs.close();
      charlieWs.close();
    }
  });

  test("expiry worker purges expired messages, stories, media blobs, and streaks", async () => {
    const past = Date.now() - 60_000;

    // Upload a media item destined to expire with a story.
    const form = new FormData();
    form.append("file", new File([new TextEncoder().encode("ephemeral-story")], "s.bin", { type: "application/octet-stream" }));
    const upRes = await api("/api/media/upload", { method: "POST", body: form }, alice.accessToken);
    expect(upRes.status).toBe(201);
    const upData = (await upRes.json()) as { media: { id: string } };
    expiredMediaId = upData.media.id;

    const mediaRow = sqlite
      .query<{ storage_key: string }, [string]>("SELECT storage_key FROM media_objects WHERE id = ?")
      .get(expiredMediaId);
    expiredMediaStorageKey = mediaRow!.storage_key;

    // Insert expired story & expired streak.
    db.insert(stories)
      .values({
        id: "expired-story-1",
        userId: alice.user.id,
        mediaId: expiredMediaId,
        caption: "bye",
        audience: "followers",
        expiresAt: past,
        createdAt: past - 86_400_000,
      })
      .run();

    const [ua, ub] = [alice.user.id, bob.user.id].sort();
    db.insert(streaks)
      .values({
        userA: ua!,
        userB: ub!,
        count: 5,
        lastSnapAt: past - 86_400_000,
        expiresAt: past,
      })
      .run();

    // Insert expired message.
    await api(
      `/api/chat/conversations/${dmId}/messages`,
      {
        method: "POST",
        body: JSON.stringify({
          kind: "text",
          ciphertext: "poof",
          nonce: "n-poof",
          expiresAt: past,
        }),
      },
      alice.accessToken,
    );

    const summary = await runExpiryPass(mediaStorage, Date.now());
    expect(summary.expiredMessages).toBeGreaterThanOrEqual(1);
    expect(summary.expiredStories).toBe(1);
    expect(summary.expiredMedia).toBe(1);
    expect(summary.resetStreaks).toBe(1);

    // Media blob removed from disk.
    expect(await mediaStorage.readStream(expiredMediaStorageKey)).toBeNull();
  });

  test("presence excludes blocked peers and heartbeat invokes onUserOffline", async () => {
    // Charlie shares the group chat with Alice initially, so he receives presence.
    expect(getPresenceRecipients(alice.user.id)).toContain(charlie.user.id);

    // After Alice blocks Charlie, Charlie must be excluded from Alice's presence recipients.
    const blockRes = await api(`/api/users/${charlie.user.id}/block`, { method: "POST" }, alice.accessToken);
    expect(blockRes.status).toBe(200);
    expect(getPresenceRecipients(alice.user.id)).not.toContain(charlie.user.id);
    expect(getPresenceRecipients(charlie.user.id)).not.toContain(alice.user.id);

    const unblockRes = await api(`/api/users/${charlie.user.id}/block`, { method: "DELETE" }, alice.accessToken);
    expect(unblockRes.status).toBe(200);
    expect(getPresenceRecipients(alice.user.id)).toContain(charlie.user.id);

    // Heartbeat stale eviction fires onUserOffline exactly once.
    const testHub = new WsHub();
    const offlineEvents: string[] = [];
    let closedCode: number | undefined;
    const fakeWs = {
      data: {
        userId: "stale-user",
        deviceId: "dev-1",
        connectedAt: Date.now() - 10_000,
        lastPongAt: Date.now() - 10_000,
        subscriptions: new Set<string>(),
      },
      ping() {},
      close(code?: number) {
        closedCode = code;
      },
      send() {},
    } as unknown as Parameters<typeof testHub.register>[0];

    testHub.register(fakeWs);
    fakeWs.data.lastPongAt = Date.now() - 10_000;
    testHub.startHeartbeat({
      intervalMs: 15,
      staleTimeoutMs: 50,
      onUserOffline: (uid) => offlineEvents.push(uid),
    });

    await Bun.sleep(45);
    testHub.stopHeartbeat();
    expect(closedCode).toBe(1001);
    expect(offlineEvents).toEqual(["stale-user"]);
    expect(testHub.isOnline("stale-user")).toBe(false);
  });
});
