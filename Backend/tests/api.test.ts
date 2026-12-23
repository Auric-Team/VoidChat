import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { createHmac } from "node:crypto";
import { mkdtempSync, readdirSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { inflateRawSync } from "node:zlib";

const tempRoot = mkdtempSync(join(tmpdir(), "voidchat-test-"));
const testDbPath = join(tempRoot, "voidchat.sqlite");
const testMediaDir = join(tempRoot, "media");
const testUpdateDir = join(tempRoot, "update");
const testUpdateCacheDir = join(tempRoot, "update-cache");

process.env.NODE_ENV = "test";
process.env.DB_PATH = testDbPath;
process.env.MEDIA_DIR = testMediaDir;
process.env.JWT_SECRET = "test-jwt-secret-key-at-least-32-bytes-long";
process.env.JWT_REFRESH_SECRET = "test-refresh-secret-key-at-least-32-bytes-long";
process.env.MAX_MEDIA_MB = "1";
process.env.TURN_HOST = "turn.voidchat.test";
process.env.TURN_PORT = "3478";
process.env.TURN_SECRET = "test-turn-hmac-secret";
process.env.TURN_TTL_SECONDS = "3600";

const { sqlite, db } = await import("../src/db/client");
const { stories, streaks } = await import("../src/db/schema/index");
const { getPresenceRecipients } = await import("../src/modules/chat/service");
const { LocalDiskMediaStorage } = await import("../src/modules/media/storage");
const { crc32 } = await import("../src/modules/updates/zip_builder");
const { runExpiryPass } = await import("../src/workers/expiry");
const { startServer } = await import("../src/index");
const { CallManager } = await import("../src/ws/call_manager");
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
  const mockGifFetch: typeof fetch = (async () =>
    new Response(
      JSON.stringify({
        results: [
          {
            id: "gif-1",
            title: "Void Pulse",
            media: [
              {
                tinygif: { url: "https://media.example.com/tiny1.gif", dims: [220, 180] },
                gif: { url: "https://media.example.com/full1.gif", dims: [480, 360] },
              },
            ],
          },
        ],
      }),
      { status: 200, headers: { "Content-Type": "application/json" } },
    )) as unknown as typeof fetch;

  const running = startServer(0, {
    hub: new WsHub(),
    mediaStorage,
    maxMediaBytes: 1024 * 1024,
    enableLogger: false,
    updates: {
      updateDir: testUpdateDir,
      cacheDir: testUpdateCacheDir,
    },
    gifs: {
      fetchFn: mockGifFetch,
      klipyApiKey: "",
    },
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
        mode: "foreground",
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

  test("username availability check, edit, and 409 duplicate rejection", async () => {
    // Invalid username format.
    const invalidRes = await api("/api/users/check-username?username=ab", {}, alice.accessToken);
    expect(invalidRes.status).toBe(200);
    const invalidBody = (await invalidRes.json()) as { available: boolean; reason?: string };
    expect(invalidBody.available).toBe(false);
    expect(invalidBody.reason).toBeTruthy();

    // Taken by Bob.
    const takenRes = await api("/api/users/check-username?username=bob", {}, alice.accessToken);
    expect(takenRes.status).toBe(200);
    expect(((await takenRes.json()) as { available: boolean }).available).toBe(false);

    // Own username counts as available.
    const selfRes = await api("/api/users/check-username?username=ALICE", {}, alice.accessToken);
    expect(selfRes.status).toBe(200);
    expect(((await selfRes.json()) as { available: boolean }).available).toBe(true);

    // Fresh username available.
    const freshRes = await api("/api/users/check-username?username=alice_v2", {}, alice.accessToken);
    expect(freshRes.status).toBe(200);
    expect(((await freshRes.json()) as { available: boolean }).available).toBe(true);

    // Attempting to take Bob's username returns 409.
    const dupPatch = await api(
      "/api/users/me",
      { method: "PATCH", body: JSON.stringify({ username: "bob" }) },
      alice.accessToken,
    );
    expect(dupPatch.status).toBe(409);

    // Updating to alice_v2 succeeds, then revert back to alice.
    const okPatch = await api(
      "/api/users/me",
      { method: "PATCH", body: JSON.stringify({ username: "alice_v2" }) },
      alice.accessToken,
    );
    expect(okPatch.status).toBe(200);
    expect(((await okPatch.json()) as { user: { username: string } }).user.username).toBe("alice_v2");

    const revertPatch = await api(
      "/api/users/me",
      { method: "PATCH", body: JSON.stringify({ username: "alice" }) },
      alice.accessToken,
    );
    expect(revertPatch.status).toBe(200);
  });

  test("message edit & delete with sender authz and live WS fanout", async () => {
    const aliceWs = await WsTestClient.connect(`${wsBaseUrl}/ws?token=${alice.accessToken}`);
    const bobWs = await WsTestClient.connect(`${wsBaseUrl}/ws?token=${bob.accessToken}`);

    try {
      const sendRes = await api(
        `/api/chat/conversations/${dmId}/messages`,
        {
          method: "POST",
          body: JSON.stringify({
            kind: "text",
            ciphertext: "orig-cipher",
            nonce: "orig-nonce",
            ephemeralPubKey: "orig-eph",
          }),
        },
        alice.accessToken,
      );
      expect(sendRes.status).toBe(201);
      const created = (await sendRes.json()) as { message: { id: string } };
      const msgId = created.message.id;

      // Bob cannot edit or delete Alice's message.
      const bobEdit = await api(
        `/api/chat/messages/${msgId}`,
        {
          method: "PATCH",
          body: JSON.stringify({ ciphertext: "pwn", nonce: "n" }),
        },
        bob.accessToken,
      );
      expect(bobEdit.status).toBe(403);
      const bobDelete = await api(`/api/chat/messages/${msgId}`, { method: "DELETE" }, bob.accessToken);
      expect(bobDelete.status).toBe(403);

      // Alice edits -> both WS sockets receive msg.edit.
      const editRes = await api(
        `/api/chat/messages/${msgId}`,
        {
          method: "PATCH",
          body: JSON.stringify({
            ciphertext: "edited-cipher",
            nonce: "edited-nonce",
            ephemeralPubKey: "edited-eph",
          }),
        },
        alice.accessToken,
      );
      expect(editRes.status).toBe(200);
      const editData = (await editRes.json()) as { editedAt: number };
      expect(editData.editedAt).toBeGreaterThan(0);

      const bobEditFrame = await bobWs.waitFor(
        (f) => f.type === "msg.edit" && f.messageId === msgId,
      );
      expect(bobEditFrame.ciphertext).toBe("edited-cipher");
      expect(bobEditFrame.editedAt).toBe(editData.editedAt);

      // Alice deletes -> both WS sockets receive msg.delete.
      const delRes = await api(`/api/chat/messages/${msgId}`, { method: "DELETE" }, alice.accessToken);
      expect(delRes.status).toBe(200);
      const delData = (await delRes.json()) as { deletedAt: number };
      expect(delData.deletedAt).toBeGreaterThan(0);

      const bobDelFrame = await bobWs.waitFor(
        (f) => f.type === "msg.delete" && f.messageId === msgId,
      );
      expect(bobDelFrame.deletedAt).toBe(delData.deletedAt);

      // Editing a deleted message is rejected.
      const editAfterDel = await api(
        `/api/chat/messages/${msgId}`,
        { method: "PATCH", body: JSON.stringify({ ciphertext: "late", nonce: "n" }) },
        alice.accessToken,
      );
      expect(editAfterDel.status).toBe(400);

      // History exposes editedAt and deletedAt with cleared ciphertext.
      const histRes = await api(`/api/chat/conversations/${dmId}/messages?limit=5`, {}, bob.accessToken);
      const hist = (await histRes.json()) as {
        messages: Array<{ id: string; ciphertext: string; editedAt: number | null; deletedAt: number | null }>;
      };
      const row = hist.messages.find((m) => m.id === msgId);
      expect(row?.ciphertext).toBe("");
      expect(row?.editedAt).toBe(editData.editedAt);
      expect(row?.deletedAt).toBe(delData.deletedAt);
    } finally {
      aliceWs.close();
      bobWs.close();
    }
  });

  test("audio/mp4 upload and public vs encrypted media authorization", async () => {
    const audioForm = new FormData();
    audioForm.append(
      "file",
      new File([new Uint8Array([0, 0, 0, 16, 102, 116, 121, 112])], "voice.m4a", {
        type: "audio/mp4",
      }),
    );
    audioForm.append("isEncrypted", "false");
    const audioRes = await api("/api/media/upload", { method: "POST", body: audioForm }, alice.accessToken);
    expect(audioRes.status).toBe(201);
    const audioData = (await audioRes.json()) as { media: { id: string; mimeType: string } };
    expect(audioData.media.mimeType).toBe("audio/mp4");

    // Any authenticated user (Charlie) can read non-encrypted media.
    const charlieRead = await api(`/api/media/${audioData.media.id}`, {}, charlie.accessToken);
    expect(charlieRead.status).toBe(200);
    await charlieRead.arrayBuffer();

    // Encrypted media remains strictly restricted.
    const encForm = new FormData();
    encForm.append("file", new File([new TextEncoder().encode("secret")], "v.bin", { type: "audio/mp4" }));
    encForm.append("isEncrypted", "true");
    const encRes = await api("/api/media/upload", { method: "POST", body: encForm }, alice.accessToken);
    expect(encRes.status).toBe(201);
    const encId = ((await encRes.json()) as { media: { id: string } }).media.id;
    const denied = await api(`/api/media/${encId}`, {}, charlie.accessToken);
    expect(denied.status).toBe(403);
    await denied.body?.cancel();
  });

  test("stories CRUD, view tracking, viewer authz, and delete", async () => {
    const pubForm = new FormData();
    pubForm.append("file", new File([new Uint8Array([1, 2, 3, 4])], "story.webp", { type: "image/webp" }));
    pubForm.append("isEncrypted", "false");
    const upRes = await api("/api/media/upload", { method: "POST", body: pubForm }, alice.accessToken);
    expect(upRes.status).toBe(201);
    const mediaId = ((await upRes.json()) as { media: { id: string } }).media.id;

    // Create story.
    const createRes = await api(
      "/api/stories",
      { method: "POST", body: JSON.stringify({ mediaId, caption: "late night build" }) },
      alice.accessToken,
    );
    expect(createRes.status).toBe(201);
    const storyId = ((await createRes.json()) as { story: { id: string } }).story.id;

    // Bob lists stories -> Alice visible with viewedByMe=false.
    const bobList1 = await api("/api/stories", {}, bob.accessToken);
    expect(bobList1.status).toBe(200);
    const g1 = (await bobList1.json()) as {
      groups: Array<{ author: { id: string }; hasUnviewed: boolean; stories: Array<{ id: string; viewedByMe: boolean }> }>;
    };
    const aliceGroup = g1.groups.find((g) => g.author.id === alice.user.id);
    expect(aliceGroup?.hasUnviewed).toBe(true);
    expect(aliceGroup?.stories[0]?.viewedByMe).toBe(false);

    // Bob views story idempotently.
    expect((await api(`/api/stories/${storyId}/view`, { method: "POST" }, bob.accessToken)).status).toBe(200);
    expect((await api(`/api/stories/${storyId}/view`, { method: "POST" }, bob.accessToken)).status).toBe(200);

    // Bob cannot read viewers or delete Alice's story.
    expect((await api(`/api/stories/${storyId}/viewers`, {}, bob.accessToken)).status).toBe(403);
    expect((await api(`/api/stories/${storyId}`, { method: "DELETE" }, bob.accessToken)).status).toBe(403);

    // Alice sees Bob in viewer list and viewCount=1.
    const viewersRes = await api(`/api/stories/${storyId}/viewers`, {}, alice.accessToken);
    expect(viewersRes.status).toBe(200);
    const viewersData = (await viewersRes.json()) as { viewers: Array<{ userId: string }> };
    expect(viewersData.viewers.length).toBe(1);
    expect(viewersData.viewers[0]?.userId).toBe(bob.user.id);

    const aliceList = await api("/api/stories", {}, alice.accessToken);
    const aliceGroups = ((await aliceList.json()) as {
      groups: Array<{ author: { id: string }; stories: Array<{ id: string; viewCount?: number }> }>;
    }).groups;
    expect(aliceGroups[0]?.author.id).toBe(alice.user.id);
    expect(aliceGroups[0]?.stories[0]?.viewCount).toBe(1);

    // Alice deletes story.
    expect((await api(`/api/stories/${storyId}`, { method: "DELETE" }, alice.accessToken)).status).toBe(200);
  });

  test("feed posts, likes, saves, comments, filtering, and delete", async () => {
    const pubForm = new FormData();
    pubForm.append("file", new File([new Uint8Array([9, 8, 7, 6])], "post.webp", { type: "image/webp" }));
    pubForm.append("isEncrypted", "false");
    const upRes = await api("/api/media/upload", { method: "POST", body: pubForm }, alice.accessToken);
    expect(upRes.status).toBe(201);
    const mediaId = ((await upRes.json()) as { media: { id: string } }).media.id;

    // Create post.
    const createRes = await api(
      "/api/feed/posts",
      { method: "POST", body: JSON.stringify({ mediaIds: [mediaId], caption: "first shot", kind: "photo" }) },
      alice.accessToken,
    );
    expect(createRes.status).toBe(201);
    const postId = ((await createRes.json()) as { post: { id: string } }).post.id;

    // Like toggle on.
    const likeOn = await api(`/api/feed/posts/${postId}/like`, { method: "POST" }, bob.accessToken);
    expect(likeOn.status).toBe(200);
    expect(await likeOn.json()).toEqual({ liked: true, likeCount: 1 });

    // Save toggle on.
    const saveOn = await api(`/api/feed/posts/${postId}/save`, { method: "POST" }, bob.accessToken);
    expect(saveOn.status).toBe(200);
    expect(await saveOn.json()).toEqual({ saved: true });

    // Comment add & list.
    const commentRes = await api(
      `/api/feed/posts/${postId}/comments`,
      { method: "POST", body: JSON.stringify({ body: "clean frame" }) },
      bob.accessToken,
    );
    expect(commentRes.status).toBe(201);

    const commentsRes = await api(`/api/feed/posts/${postId}/comments`, {}, alice.accessToken);
    expect(commentsRes.status).toBe(200);
    const commentsData = (await commentsRes.json()) as { comments: Array<{ body: string }> };
    expect(commentsData.comments.length).toBe(1);
    expect(commentsData.comments[0]?.body).toBe("clean frame");

    // Feed list reflects counts and flags for Bob.
    const feedRes = await api(`/api/feed?userId=${alice.user.id}`, {}, bob.accessToken);
    expect(feedRes.status).toBe(200);
    const feedData = (await feedRes.json()) as {
      posts: Array<{
        id: string;
        likeCount: number;
        commentCount: number;
        likedByMe: boolean;
        savedByMe: boolean;
      }>;
    };
    const p = feedData.posts.find((item) => item.id === postId);
    expect(p?.likeCount).toBe(1);
    expect(p?.commentCount).toBe(1);
    expect(p?.likedByMe).toBe(true);
    expect(p?.savedByMe).toBe(true);

    // Non-author cannot delete.
    expect((await api(`/api/feed/posts/${postId}`, { method: "DELETE" }, bob.accessToken)).status).toBe(403);

    // Like/save toggle off.
    expect(await (await api(`/api/feed/posts/${postId}/like`, { method: "POST" }, bob.accessToken)).json()).toEqual({
      liked: false,
      likeCount: 0,
    });
    expect(await (await api(`/api/feed/posts/${postId}/save`, { method: "POST" }, bob.accessToken)).json()).toEqual({
      saved: false,
    });

    // Author deletes post.
    expect((await api(`/api/feed/posts/${postId}`, { method: "DELETE" }, alice.accessToken)).status).toBe(200);
  });

  test("encryptedKeyBackup on register, login, and PUT/GET /api/auth/key-backup", async () => {
    const initialBackup = JSON.stringify({
      v: 1,
      salt: "c2FsdDEyMzQ1Njc4OTA=",
      nonce: "bm9uY2UxMjM0NTY=",
      ct: "Y2lwaGVydGV4dC1pbml0aWFs",
    });

    const regRes = await api("/api/auth/register", {
      method: "POST",
      body: JSON.stringify({
        username: "backup_user",
        displayName: "Backup User",
        password: "strong-password-123",
        identityPubKey: "id-pub-backup-0123456789abcdef",
        signedPrekeyPub: "spk-pub-backup-0123456789abcdef",
        signedPrekeySig: "spk-sig-backup-0123456789abcdef",
        encryptedKeyBackup: initialBackup,
      }),
    });
    expect(regRes.status).toBe(201);
    const regData = (await regRes.json()) as { accessToken: string };

    // Unauthenticated access rejected.
    expect((await api("/api/auth/key-backup")).status).toBe(401);

    // Login returns stored encryptedKeyBackup.
    const loginRes = await api("/api/auth/login", {
      method: "POST",
      body: JSON.stringify({ username: "backup_user", password: "strong-password-123" }),
    });
    expect(loginRes.status).toBe(200);
    const loginData = (await loginRes.json()) as {
      accessToken: string;
      encryptedKeyBackup: string | null;
    };
    expect(loginData.encryptedKeyBackup).toBe(initialBackup);

    // GET returns initialBackup.
    const get1 = await api("/api/auth/key-backup", {}, regData.accessToken);
    expect(get1.status).toBe(200);
    expect(await get1.json()).toEqual({ encryptedKeyBackup: initialBackup });

    // PUT updates backup and subsequent GET + login reflect update.
    const rotatedBackup = JSON.stringify({
      v: 1,
      salt: "cm90YXRlZC1zYWx0",
      nonce: "cm90YXRlZC1ub25jZQ==",
      ct: "Y2lwaGVydGV4dC1yb3RhdGVk",
    });
    const putRes = await api(
      "/api/auth/key-backup",
      { method: "PUT", body: JSON.stringify({ encryptedKeyBackup: rotatedBackup }) },
      loginData.accessToken,
    );
    expect(putRes.status).toBe(200);
    expect(await putRes.json()).toEqual({ ok: true });

    const get2 = await api("/api/auth/key-backup", {}, loginData.accessToken);
    expect(get2.status).toBe(200);
    expect(await get2.json()).toEqual({ encryptedKeyBackup: rotatedBackup });

    const login2 = await api("/api/auth/login", {
      method: "POST",
      body: JSON.stringify({ username: "backup_user", password: "strong-password-123" }),
    });
    const login2Data = (await login2.json()) as { encryptedKeyBackup: string | null };
    expect(login2Data.encryptedKeyBackup).toBe(rotatedBackup);
  });

  test("auto-update latest selection, ZIP cache cleanup, and 3-part Range download", async () => {
    const { mkdirSync } = await import("node:fs");
    mkdirSync(testUpdateDir, { recursive: true });

    // Empty dir -> available: false.
    const emptyRes = await api("/api/updates/latest");
    expect(emptyRes.status).toBe(200);
    expect(await emptyRes.json()).toEqual({ available: false });

    // Drop v1 APK.
    const v1Path = join(testUpdateDir, "voidchat-v1.apk");
    const v1Bytes = new TextEncoder().encode("VOIDCHAT-APK-V1-".repeat(120));
    writeFileSync(v1Path, v1Bytes);
    const t1 = new Date(Date.now() - 20_000);
    utimesSync(v1Path, t1, t1);

    const latest1Res = await api("/api/updates/latest");
    expect(latest1Res.status).toBe(200);
    const latest1 = (await latest1Res.json()) as {
      available: boolean;
      versionId: string;
      fileName: string;
      uploadedAtMs: number;
      apkSizeBytes: number;
      apkSha256: string;
      zipSizeBytes: number;
      zipSha256: string;
      downloadUrl: string;
    };
    expect(latest1.available).toBe(true);
    expect(latest1.fileName).toBe("voidchat-v1.apk");
    expect(latest1.apkSizeBytes).toBe(v1Bytes.byteLength);

    // Drop v2 APK with newer mtime and mixed data (ensures zip size > 300 bytes for 3-part range).
    const v2Path = join(testUpdateDir, "voidchat-v2.apk");
    const v2Chunks: Uint8Array[] = [];
    for (let i = 0; i < 64; i++) {
      v2Chunks.push(new TextEncoder().encode(`PK-V2-${i.toString(16).padStart(4, "0")}-${(i * 2654435761) >>> 0}-`));
    }
    const v2TotalLen = v2Chunks.reduce((acc, c) => acc + c.byteLength, 0);
    const v2Bytes = new Uint8Array(v2TotalLen);
    let writeOffset = 0;
    for (const chunk of v2Chunks) {
      v2Bytes.set(chunk, writeOffset);
      writeOffset += chunk.byteLength;
    }
    // Add uncompressible tail bytes to keep ZIP > 300 bytes.
    const rawTail = new Uint8Array(512);
    crypto.getRandomValues(rawTail);
    const v2Full = new Uint8Array(v2Bytes.byteLength + rawTail.byteLength);
    v2Full.set(v2Bytes, 0);
    v2Full.set(rawTail, v2Bytes.byteLength);
    writeFileSync(v2Path, v2Full);
    const t2 = new Date(Date.now() - 2_000);
    utimesSync(v2Path, t2, t2);

    const latest2Res = await api("/api/updates/latest");
    expect(latest2Res.status).toBe(200);
    const latest2 = (await latest2Res.json()) as typeof latest1;
    expect(latest2.available).toBe(true);
    expect(latest2.fileName).toBe("voidchat-v2.apk");
    expect(latest2.versionId).not.toBe(latest1.versionId);
    expect(latest2.zipSizeBytes).toBeGreaterThan(300);

    // Stale v1 cached zip cleaned up.
    const cacheFiles = readdirSync(testUpdateCacheDir);
    expect(cacheFiles).toEqual([`${latest2.versionId}.zip`]);

    // Traversal / invalid versionId returns 400.
    expect((await api("/api/updates/download/..%2Fsecret")).status).toBe(400);
    expect((await api("/api/updates/download/999-deadbeef0000")).status).toBe(404);

    // Invalid ranges return 416.
    const oobRes = await api(latest2.downloadUrl, {
      headers: { Range: `bytes=${latest2.zipSizeBytes}-` },
    });
    expect(oobRes.status).toBe(416);
    expect(oobRes.headers.get("content-range")).toBe(`bytes */${latest2.zipSizeBytes}`);

    const badRangeRes = await api(latest2.downloadUrl, {
      headers: { Range: "bytes=10abc-20" },
    });
    expect(badRangeRes.status).toBe(416);

    // 3-part Range download: 0-99, 100-249, 250-
    const p1Res = await api(latest2.downloadUrl, { headers: { Range: "bytes=0-99" } });
    expect(p1Res.status).toBe(206);
    expect(p1Res.headers.get("content-range")).toBe(`bytes 0-99/${latest2.zipSizeBytes}`);
    expect(p1Res.headers.get("content-length")).toBe("100");
    expect(p1Res.headers.get("accept-ranges")).toBe("bytes");
    expect(p1Res.headers.get("x-content-sha256")).toBe(latest2.zipSha256);
    const p1 = new Uint8Array(await p1Res.arrayBuffer());

    const p2Res = await api(latest2.downloadUrl, { headers: { Range: "bytes=100-249" } });
    expect(p2Res.status).toBe(206);
    expect(p2Res.headers.get("content-range")).toBe(`bytes 100-249/${latest2.zipSizeBytes}`);
    expect(p2Res.headers.get("content-length")).toBe("150");
    const p2 = new Uint8Array(await p2Res.arrayBuffer());

    const p3Res = await api(latest2.downloadUrl, { headers: { Range: "bytes=250-" } });
    expect(p3Res.status).toBe(206);
    expect(p3Res.headers.get("content-range")).toBe(
      `bytes 250-${latest2.zipSizeBytes - 1}/${latest2.zipSizeBytes}`,
    );
    const p3 = new Uint8Array(await p3Res.arrayBuffer());

    const reassembled = new Uint8Array(p1.byteLength + p2.byteLength + p3.byteLength);
    reassembled.set(p1, 0);
    reassembled.set(p2, p1.byteLength);
    reassembled.set(p3, p1.byteLength + p2.byteLength);
    expect(reassembled.byteLength).toBe(latest2.zipSizeBytes);

    const zipHasher = new Bun.CryptoHasher("sha256");
    zipHasher.update(reassembled);
    expect(zipHasher.digest("hex")).toBe(latest2.zipSha256);

    // Parse ZIP local file header & decompress/verify byte-exact APK matching apkSha256.
    const view = new DataView(reassembled.buffer, reassembled.byteOffset, reassembled.byteLength);
    expect(view.getUint32(0, true)).toBe(0x04034b50);
    const method = view.getUint16(8, true);
    const expectedCrc = view.getUint32(14, true);
    const compSize = view.getUint32(18, true);
    const uncompSize = view.getUint32(22, true);
    const nameLen = view.getUint16(26, true);
    const extraLen = view.getUint16(28, true);
    const entryName = new TextDecoder().decode(reassembled.subarray(30, 30 + nameLen));
    expect(entryName).toBe("voidchat-v2.apk");
    const payloadStart = 30 + nameLen + extraLen;
    const payload = reassembled.subarray(payloadStart, payloadStart + compSize);
    const extracted = method === 8 ? new Uint8Array(inflateRawSync(payload)) : payload;
    expect(extracted.byteLength).toBe(uncompSize);
    expect(crc32(extracted)).toBe(expectedCrc);

    const apkHasher = new Bun.CryptoHasher("sha256");
    apkHasher.update(extracted);
    expect(apkHasher.digest("hex")).toBe(latest2.apkSha256);

    // Verify full 200 download + ETag 304.
    const fullRes = await api(latest2.downloadUrl);
    expect(fullRes.status).toBe(200);
    expect(fullRes.headers.get("accept-ranges")).toBe("bytes");
    const etag = fullRes.headers.get("etag");
    expect(etag).toBe(`"${latest2.zipSha256}"`);
    await fullRes.arrayBuffer();

    const notModRes = await api(latest2.downloadUrl, {
      headers: { "If-None-Match": etag! },
    });
    expect(notModRes.status).toBe(304);

    // Direct APK download endpoint supports Range 206, APK MIME, attachment filename, and SHA-256 header.
    const apkPartialRes = await api("/api/updates/apk", {
      headers: { Range: "bytes=0-3" },
    });
    expect(apkPartialRes.status).toBe(206);
    expect(apkPartialRes.headers.get("content-type")).toBe("application/vnd.android.package-archive");
    expect(apkPartialRes.headers.get("content-disposition")).toBe(
      'attachment; filename="voidchat-v2.apk"',
    );
    expect(apkPartialRes.headers.get("content-range")).toBe(`bytes 0-3/${latest2.apkSizeBytes}`);
    expect(apkPartialRes.headers.get("x-content-sha256")).toBe(latest2.apkSha256);
    const apkPrefix = new Uint8Array(await apkPartialRes.arrayBuffer());
    expect(new TextDecoder().decode(apkPrefix)).toBe("PK-V");

    const apkBadRange = await api("/api/updates/apk", {
      headers: { Range: `bytes=${latest2.apkSizeBytes}-` },
    });
    expect(apkBadRange.status).toBe(416);

    // Separate /android, /ios (404 when empty), /ipa alias, and /releases endpoints.
    const androidAlias = await api("/api/updates/android", { headers: { Range: "bytes=0-3" } });
    expect(androidAlias.status).toBe(206);
    expect(androidAlias.headers.get("content-type")).toBe("application/vnd.android.package-archive");
    await androidAlias.arrayBuffer();

    const iosEmpty = await api("/api/updates/ios");
    expect(iosEmpty.status).toBe(404);
    expect(await iosEmpty.json()).toEqual({ error: "No iOS release uploaded yet" });

    const rel1 = (await (await api("/api/updates/releases")).json()) as {
      android: { available: boolean; fileName?: string; downloadUrl: string };
      ios: { available: boolean; fileName?: string; downloadUrl: string };
    };
    expect(rel1.android.available).toBe(true);
    expect(rel1.android.fileName).toBe("voidchat-v2.apk");
    expect(rel1.android.downloadUrl).toBe("/api/updates/android");
    expect(rel1.ios.available).toBe(false);
    expect(rel1.ios.downloadUrl).toBe("/api/updates/ios");

    // Drop an .ipa under updateDir/ios/ and verify /ios, /ipa, and /releases.
    const iosDir = join(testUpdateDir, "ios");
    mkdirSync(iosDir, { recursive: true });
    const ipaBytes = new TextEncoder().encode("PK-IOS-IPA-ARCHIVE-TEST");
    writeFileSync(join(iosDir, "VoidChat-v1.0.6-ios.ipa"), ipaBytes);

    const iosPartial = await api("/api/updates/ios", { headers: { Range: "bytes=0-5" } });
    expect(iosPartial.status).toBe(206);
    expect(iosPartial.headers.get("content-type")).toBe("application/octet-stream");
    expect(iosPartial.headers.get("content-disposition")).toBe(
      'attachment; filename="VoidChat-v1.0.6-ios.ipa"',
    );
    expect(iosPartial.headers.get("content-range")).toBe(`bytes 0-5/${ipaBytes.byteLength}`);
    expect(new TextDecoder().decode(new Uint8Array(await iosPartial.arrayBuffer()))).toBe("PK-IOS");

    const ipaAlias = await api("/api/updates/ipa", { headers: { Range: "bytes=0-1" } });
    expect(ipaAlias.status).toBe(206);
    await ipaAlias.arrayBuffer();

    const rel2 = (await (await api("/api/updates/releases")).json()) as typeof rel1 & {
      ios: { sizeBytes?: number; sha256?: string };
    };
    expect(rel2.ios.available).toBe(true);
    expect(rel2.ios.fileName).toBe("VoidChat-v1.0.6-ios.ipa");
    expect(rel2.ios.sizeBytes).toBe(ipaBytes.byteLength);
    expect(rel2.ios.sha256?.length).toBe(64);
  });

  test("user profile by id returns counts and mutualGroupsCount", async () => {
    const res = await api(`/api/users/id/${bob.user.id}`, {}, alice.accessToken);
    expect(res.status).toBe(200);
    const body = (await res.json()) as {
      user: { id: string; username: string };
      followerCount: number;
      followingCount: number;
      postCount: number;
      mutualGroupsCount: number;
      isFollowing: boolean;
      isBlocked: boolean;
      blockedByTarget: boolean;
    };
    expect(body.user.id).toBe(bob.user.id);
    expect(body.user.username).toBe("bob");
    expect(typeof body.followerCount).toBe("number");
    expect(typeof body.followingCount).toBe("number");
    expect(typeof body.postCount).toBe("number");
    expect(body.mutualGroupsCount).toBeGreaterThanOrEqual(1);
    expect(body.isBlocked).toBe(false);
    expect(body.blockedByTarget).toBe(false);
  });

  test("group management: details, metadata authz, add, roles, admin-cannot-kick/demote-admin, owner leave", async () => {
    const dave = await registerUser("dave", "Dave");
    const aliceWs = await WsTestClient.connect(`${wsBaseUrl}/ws?token=${alice.accessToken}`);
    const bobWs = await WsTestClient.connect(`${wsBaseUrl}/ws?token=${bob.accessToken}`);

    try {
      // Alice creates group with Bob and Charlie.
      const createRes = await api(
        "/api/chat/conversations/group",
        {
          method: "POST",
          body: JSON.stringify({ title: "Ops Room", memberIds: [bob.user.id, charlie.user.id] }),
        },
        alice.accessToken,
      );
      expect(createRes.status).toBe(201);
      const groupId = ((await createRes.json()) as { conversation: { id: string } }).conversation.id;

      // Details.
      const detailsRes = await api(`/api/chat/conversations/${groupId}/details`, {}, bob.accessToken);
      expect(detailsRes.status).toBe(200);
      const details = (await detailsRes.json()) as {
        myRole: string;
        members: Array<{ userId: string; role: string }>;
      };
      expect(details.myRole).toBe("member");
      expect(details.members.length).toBe(3);

      // Member (Bob) cannot edit metadata or add members.
      expect(
        (
          await api(
            `/api/chat/conversations/${groupId}`,
            { method: "PATCH", body: JSON.stringify({ title: "Hacked" }) },
            bob.accessToken,
          )
        ).status,
      ).toBe(403);
      expect(
        (
          await api(
            `/api/chat/conversations/${groupId}/members`,
            { method: "POST", body: JSON.stringify({ userIds: [dave.user.id] }) },
            bob.accessToken,
          )
        ).status,
      ).toBe(403);

      // Alice (owner) promotes Bob and Charlie to admin.
      expect(
        (
          await api(
            `/api/chat/conversations/${groupId}/members/${bob.user.id}/role`,
            { method: "PATCH", body: JSON.stringify({ role: "admin" }) },
            alice.accessToken,
          )
        ).status,
      ).toBe(200);
      const roleEvent = await bobWs.waitFor(
        (f) => f.type === "conv.updated" && f.conversationId === groupId && f.reason === "role",
      );
      expect(roleEvent.actorUserId).toBe(alice.user.id);

      expect(
        (
          await api(
            `/api/chat/conversations/${groupId}/members/${charlie.user.id}/role`,
            { method: "PATCH", body: JSON.stringify({ role: "admin" }) },
            alice.accessToken,
          )
        ).status,
      ).toBe(200);

      // Admin (Bob) CAN edit title/avatarUrl and add Dave as member.
      const patchRes = await api(
        `/api/chat/conversations/${groupId}`,
        { method: "PATCH", body: JSON.stringify({ title: "Ops Core", avatarUrl: "/api/media/01ICON" }) },
        bob.accessToken,
      );
      expect(patchRes.status).toBe(200);
      expect(
        ((await patchRes.json()) as { conversation: { title: string; avatarUrl: string } }).conversation.title,
      ).toBe("Ops Core");
      await aliceWs.waitFor(
        (f) => f.type === "conv.updated" && f.conversationId === groupId && f.reason === "metadata",
      );

      const addRes = await api(
        `/api/chat/conversations/${groupId}/members`,
        { method: "POST", body: JSON.stringify({ userIds: [dave.user.id] }) },
        bob.accessToken,
      );
      expect(addRes.status).toBe(200);
      expect(((await addRes.json()) as { addedCount: number }).addedCount).toBe(1);

      // Admin (Bob) CANNOT kick another admin (Charlie) or owner (Alice).
      const adminKickAdmin = await api(
        `/api/chat/conversations/${groupId}/members/${charlie.user.id}`,
        { method: "DELETE" },
        bob.accessToken,
      );
      expect(adminKickAdmin.status).toBe(403);
      expect(((await adminKickAdmin.json()) as { error: string }).error).toBe(
        "Admins cannot remove other admins or the group owner",
      );

      const adminKickOwner = await api(
        `/api/chat/conversations/${groupId}/members/${alice.user.id}`,
        { method: "DELETE" },
        bob.accessToken,
      );
      expect(adminKickOwner.status).toBe(403);

      // Admin (Bob) CANNOT demote another admin (Charlie).
      const adminDemoteAdmin = await api(
        `/api/chat/conversations/${groupId}/members/${charlie.user.id}/role`,
        { method: "PATCH", body: JSON.stringify({ role: "member" }) },
        bob.accessToken,
      );
      expect(adminDemoteAdmin.status).toBe(403);

      // Admin (Bob) CAN kick regular member (Dave).
      expect(
        (
          await api(
            `/api/chat/conversations/${groupId}/members/${dave.user.id}`,
            { method: "DELETE" },
            bob.accessToken,
          )
        ).status,
      ).toBe(200);

      // Owner (Alice) CAN demote and kick admin (Charlie).
      expect(
        (
          await api(
            `/api/chat/conversations/${groupId}/members/${charlie.user.id}/role`,
            { method: "PATCH", body: JSON.stringify({ role: "member" }) },
            alice.accessToken,
          )
        ).status,
      ).toBe(200);
      expect(
        (
          await api(
            `/api/chat/conversations/${groupId}/members/${charlie.user.id}`,
            { method: "DELETE" },
            alice.accessToken,
          )
        ).status,
      ).toBe(200);

      // Owner (Alice) leaves -> Bob (oldest admin) auto-promoted to owner.
      const leaveRes = await api(
        `/api/chat/conversations/${groupId}/members/${alice.user.id}`,
        { method: "DELETE" },
        alice.accessToken,
      );
      expect(leaveRes.status).toBe(200);
      const leaveData = (await leaveRes.json()) as { promotedOwnerId: string | null };
      expect(leaveData.promotedOwnerId).toBe(bob.user.id);

      const postLeaveDetails = (await (
        await api(`/api/chat/conversations/${groupId}/details`, {}, bob.accessToken)
      ).json()) as { myRole: string };
      expect(postLeaveDetails.myRole).toBe("owner");
    } finally {
      aliceWs.close();
      bobWs.close();
    }
  });

  test("GET /api/calls/ice-servers returns Coturn STUN/TURN with valid HMAC-SHA1 credential", async () => {
    expect((await api("/api/calls/ice-servers")).status).toBe(401);

    const res = await api("/api/calls/ice-servers", {}, alice.accessToken);
    expect(res.status).toBe(200);
    const data = (await res.json()) as {
      iceServers: Array<{ urls: string[]; username?: string; credential?: string }>;
      ttlSeconds: number;
    };
    expect(data.ttlSeconds).toBe(3600);
    expect(data.iceServers[0]?.urls).toEqual(["stun:turn.voidchat.test:3478"]);
    const turn = data.iceServers[1]!;
    expect(turn.urls).toEqual([
      "turn:turn.voidchat.test:3478?transport=udp",
      "turn:turn.voidchat.test:3478?transport=tcp",
    ]);
    expect(turn.username?.endsWith(`:${alice.user.id}`)).toBe(true);
    const expectedCred = createHmac("sha1", "test-turn-hmac-secret")
      .update(turn.username!)
      .digest("base64");
    expect(turn.credential).toBe(expectedCred);
  });

  test("live WebRTC WS signaling: invite, accept, offer/answer/ice relay, busy, end, and late-connect replay", async () => {
    const aliceWs = await WsTestClient.connect(`${wsBaseUrl}/ws?token=${alice.accessToken}`);
    const bobWs = await WsTestClient.connect(`${wsBaseUrl}/ws?token=${bob.accessToken}`);
    const charlieWs = await WsTestClient.connect(`${wsBaseUrl}/ws?token=${charlie.accessToken}`);

    try {
      // 1. Invite -> ringing + incoming.
      aliceWs.send({
        type: "call.invite",
        callId: "call-1",
        targetUserId: bob.user.id,
        conversationId: dmId,
        mediaType: "video",
      });
      const ringing = await aliceWs.waitFor((f) => f.type === "call.ringing" && f.callId === "call-1");
      expect(ringing.calleeOnline).toBe(true);
      const incoming = await bobWs.waitFor((f) => f.type === "call.incoming" && f.callId === "call-1");
      expect(incoming.mediaType).toBe("video");
      expect((incoming.caller as { id: string }).id).toBe(alice.user.id);

      // 2. Busy check: Charlie calling Bob gets call.declined reason "busy".
      charlieWs.send({
        type: "call.invite",
        callId: "call-busy",
        targetUserId: bob.user.id,
        mediaType: "audio",
      });
      const busyFrame = await charlieWs.waitFor(
        (f) => f.type === "call.declined" && f.callId === "call-busy",
      );
      expect(busyFrame.reason).toBe("busy");

      // 3. Accept -> caller receives call.accepted.
      bobWs.send({ type: "call.accept", callId: "call-1" });
      const accepted = await aliceWs.waitFor((f) => f.type === "call.accepted" && f.callId === "call-1");
      expect(accepted.acceptedByUserId).toBe(bob.user.id);

      // 4. Offer / Answer / ICE relay strictly between participants.
      aliceWs.send({ type: "call.offer", callId: "call-1", sdp: "v=0-offer", sdpType: "offer" });
      const offer = await bobWs.waitFor((f) => f.type === "call.offer" && f.callId === "call-1");
      expect(offer.sdp).toBe("v=0-offer");
      expect(offer.fromUserId).toBe(alice.user.id);

      bobWs.send({ type: "call.answer", callId: "call-1", sdp: "v=0-answer", sdpType: "answer" });
      const answer = await aliceWs.waitFor((f) => f.type === "call.answer" && f.callId === "call-1");
      expect(answer.sdp).toBe("v=0-answer");
      expect(answer.fromUserId).toBe(bob.user.id);

      aliceWs.send({
        type: "call.ice",
        callId: "call-1",
        candidate: "candidate:1 1 UDP 2122252543 127.0.0.1 5000 typ host",
        sdpMid: "0",
        sdpMLineIndex: 0,
      });
      const ice = await bobWs.waitFor((f) => f.type === "call.ice" && f.callId === "call-1");
      expect(ice.sdpMid).toBe("0");
      expect(ice.sdpMLineIndex).toBe(0);

      // Non-participant Charlie cannot inject ICE into call-1.
      charlieWs.send({
        type: "call.ice",
        callId: "call-1",
        candidate: "candidate:evil",
      });
      const charlieErr = await charlieWs.waitFor(
        (f) => f.type === "error" && f.ref === "call-1",
      );
      expect(charlieErr.code).toBe("FORBIDDEN");

      // 5. End call -> both peers receive call.ended.
      aliceWs.send({ type: "call.end", callId: "call-1", reason: "hangup" });
      const bobEnded = await bobWs.waitFor((f) => f.type === "call.ended" && f.callId === "call-1");
      expect(bobEnded.endedByUserId).toBe(alice.user.id);
      await aliceWs.waitFor((f) => f.type === "call.ended" && f.callId === "call-1");

      // 6. Late-connecting callee replay: Bob disconnects, Alice calls, Bob reconnects and gets call.incoming immediately.
      bobWs.close();
      await Bun.sleep(40);

      aliceWs.send({
        type: "call.invite",
        callId: "call-replay",
        targetUserId: bob.user.id,
        mediaType: "audio",
      });
      const replayRinging = await aliceWs.waitFor(
        (f) => f.type === "call.ringing" && f.callId === "call-replay",
      );
      expect(replayRinging.calleeOnline).toBe(false);

      const bobReconnected = await WsTestClient.connect(`${wsBaseUrl}/ws?token=${bob.accessToken}`);
      try {
        const replayed = await bobReconnected.waitFor(
          (f) => f.type === "call.incoming" && f.callId === "call-replay",
        );
        expect(replayed.mediaType).toBe("audio");
        expect((replayed.caller as { id: string }).id).toBe(alice.user.id);

        bobReconnected.send({ type: "call.decline", callId: "call-replay", reason: "declined" });
        const declined = await aliceWs.waitFor(
          (f) => f.type === "call.declined" && f.callId === "call-replay",
        );
        expect(declined.reason).toBe("declined");
      } finally {
        bobReconnected.close();
      }
    } finally {
      aliceWs.close();
      bobWs.close();
      charlieWs.close();
    }
  });

  test("presence ignores background sockets while background still receives call.incoming", async () => {
    const aliceFg = await WsTestClient.connect(
      `${wsBaseUrl}/ws?token=${alice.accessToken}&mode=foreground`,
    );
    const bobBg = await WsTestClient.connect(
      `${wsBaseUrl}/ws?token=${bob.accessToken}&mode=background`,
    );

    try {
      await Bun.sleep(30);
      aliceFg.send({ type: "presence.subscribe", userIds: [bob.user.id] });
      const bgPresence = await aliceFg.waitFor(
        (f) => f.type === "presence" && f.userId === bob.user.id,
      );
      expect(bgPresence.online).toBe(false);
      expect(bgPresence.status).toBe("offline");

      // Background socket still receives incoming calls!
      aliceFg.send({
        type: "call.invite",
        callId: "bg-ring-1",
        targetUserId: bob.user.id,
        mediaType: "audio",
      });
      const bgIncoming = await bobBg.waitFor(
        (f) => f.type === "call.incoming" && f.callId === "bg-ring-1",
      );
      expect((bgIncoming.caller as { id: string }).id).toBe(alice.user.id);
      bobBg.send({ type: "call.decline", callId: "bg-ring-1", reason: "declined" });
      await aliceFg.waitFor((f) => f.type === "call.declined" && f.callId === "bg-ring-1");

      // Connecting foreground socket flips Bob to active/online.
      const bobFg = await WsTestClient.connect(
        `${wsBaseUrl}/ws?token=${bob.accessToken}&mode=foreground`,
      );
      try {
        const activeEvt = await aliceFg.waitFor(
          (f) => f.type === "presence" && f.userId === bob.user.id && f.status === "active",
        );
        expect(activeEvt.online).toBe(true);
      } finally {
        bobFg.close();
      }

      // Closing foreground socket while background stays connected flips Bob back to offline.
      const offlineEvt = await aliceFg.waitFor(
        (f) => f.type === "presence" && f.userId === bob.user.id && f.status === "offline",
      );
      expect(offlineEvt.online).toBe(false);
    } finally {
      aliceFg.close();
      bobBg.close();
    }
  });

  test("document/video media upload and file/video/location/gif message kinds", async () => {
    const pdfForm = new FormData();
    pdfForm.append(
      "file",
      new File([new TextEncoder().encode("%PDF-1.7 mock")], "report.pdf", {
        type: "application/pdf",
      }),
    );
    const pdfRes = await api("/api/media/upload", { method: "POST", body: pdfForm }, alice.accessToken);
    expect(pdfRes.status).toBe(201);
    const pdfId = ((await pdfRes.json()) as { media: { id: string } }).media.id;

    const vidForm = new FormData();
    vidForm.append(
      "file",
      new File([new Uint8Array([0, 0, 0, 24, 102, 116, 121, 112])], "clip.mp4", {
        type: "video/mp4",
      }),
    );
    const vidRes = await api("/api/media/upload", { method: "POST", body: vidForm }, alice.accessToken);
    expect(vidRes.status).toBe(201);
    const vidId = ((await vidRes.json()) as { media: { id: string } }).media.id;

    for (const payload of [
      { kind: "file", ciphertext: "enc-file", nonce: "n1", mediaId: pdfId },
      { kind: "video", ciphertext: "enc-vid", nonce: "n2", mediaId: vidId },
      { kind: "location", ciphertext: "enc-loc", nonce: "n3" },
      { kind: "gif", ciphertext: "enc-gif", nonce: "n4" },
    ]) {
      const msgRes = await api(
        `/api/chat/conversations/${dmId}/messages`,
        { method: "POST", body: JSON.stringify(payload) },
        alice.accessToken,
      );
      expect(msgRes.status).toBe(201);
      const data = (await msgRes.json()) as { message: { kind: string } };
      expect(data.message.kind).toBe(payload.kind);
    }
  });

  test("server filter catalog, install/uninstall persistence, and default uninstall guard", async () => {
    const allowedIcons = new Set([
      "contrast",
      "film",
      "movie",
      "face",
      "auto_awesome",
      "wb_sunny",
      "nights_stay",
      "palette",
      "blur_on",
      "grain",
      "flare",
      "landscape",
      "filter_vintage",
      "camera",
      "tonality",
      "invert_colors",
    ]);

    const list1Res = await api("/api/filters", {}, alice.accessToken);
    expect(list1Res.status).toBe(200);
    const list1 = (await list1Res.json()) as {
      filters: Array<{
        id: string;
        category: string;
        icon: string;
        swatchHex: string;
        isDefault: boolean;
        installed: boolean;
        matrix: number[];
      }>;
    };
    expect(list1.filters.length).toBe(50);
    expect(new Set(list1.filters.map((f) => f.id)).size).toBe(50);
    expect(list1.filters.filter((f) => f.isDefault).length).toBe(10);
    expect(list1.filters.filter((f) => !f.isDefault).length).toBe(40);
    expect(
      list1.filters.every(
        (f) =>
          f.matrix.length === 20 &&
          f.matrix.every((n) => typeof n === "number" && Number.isFinite(n)),
      ),
    ).toBe(true);
    expect(list1.filters.every((f) => allowedIcons.has(f.icon))).toBe(true);
    expect(list1.filters.every((f) => /^#[0-9A-Fa-f]{6}$/.test(f.swatchHex))).toBe(true);

    const installable = list1.filters.find((f) => !f.isDefault)!;
    expect(installable.installed).toBe(false);

    // Install server filter.
    const instRes = await api(
      `/api/filters/${installable.id}/install`,
      { method: "POST" },
      alice.accessToken,
    );
    expect(instRes.status).toBe(200);
    expect(((await instRes.json()) as { installed: boolean }).installed).toBe(true);

    // Persisted on subsequent GET.
    const list2 = (await (await api("/api/filters", {}, alice.accessToken)).json()) as typeof list1;
    expect(list2.filters.find((f) => f.id === installable.id)?.installed).toBe(true);

    // Default filter cannot be uninstalled.
    const defaultDel = await api(
      "/api/filters/noir_mono/uninstall",
      { method: "DELETE" },
      alice.accessToken,
    );
    expect(defaultDel.status).toBe(400);

    // Installed non-default filter uninstalls cleanly.
    const uninstRes = await api(
      `/api/filters/${installable.id}/uninstall`,
      { method: "DELETE" },
      alice.accessToken,
    );
    expect(uninstRes.status).toBe(200);
    expect(((await uninstRes.json()) as { installed: boolean }).installed).toBe(false);
  });

  test("conversations list deduplicates DM pairs and conversation IDs", async () => {
    const res = await api("/api/chat/conversations", {}, alice.accessToken);
    expect(res.status).toBe(200);
    const body = (await res.json()) as {
      conversations: Array<{ id: string; type: string; members: Array<{ id: string }> }>;
    };
    const ids = body.conversations.map((c) => c.id);
    expect(new Set(ids).size).toBe(ids.length);

    const dmPairs = body.conversations
      .filter((c) => c.type === "dm")
      .map((c) => c.members.map((m) => m.id).sort().join(":"));
    expect(new Set(dmPairs).size).toBe(dmPairs.length);
  });

  test("GIF trending and search normalize upstream payload", async () => {
    const trRes = await api("/api/gifs/trending?limit=12", {}, alice.accessToken);
    expect(trRes.status).toBe(200);
    const tr = (await trRes.json()) as {
      provider: string;
      gifs: Array<{ id: string; title: string; previewUrl: string; url: string; width: number; height: number }>;
    };
    expect(tr.gifs.length).toBe(1);
    expect(tr.gifs[0]?.title).toBe("Void Pulse");
    expect(tr.gifs[0]?.width).toBe(480);

    const srRes = await api("/api/gifs/search?q=void&limit=12", {}, alice.accessToken);
    expect(srRes.status).toBe(200);
    const sr = (await srRes.json()) as typeof tr;
    expect(sr.gifs[0]?.id).toBe("gif-1");
  });

  test("group call mesh lifecycle: start, ring, activeCall detail, join, SDP/ICE relay, authz, leave, ended", async () => {
    const grpRes = await api(
      "/api/chat/conversations/group",
      {
        method: "POST",
        body: JSON.stringify({ title: "Mesh Room", memberIds: [bob.user.id, charlie.user.id] }),
      },
      alice.accessToken,
    );
    expect(grpRes.status).toBe(201);
    const groupId = ((await grpRes.json()) as { conversation: { id: string } }).conversation.id;

    const aliceWs = await WsTestClient.connect(`${wsBaseUrl}/ws?token=${alice.accessToken}`);
    const bobWs = await WsTestClient.connect(`${wsBaseUrl}/ws?token=${bob.accessToken}`);
    const charlieWs = await WsTestClient.connect(`${wsBaseUrl}/ws?token=${charlie.accessToken}`);

    try {
      aliceWs.send({ type: "group_call.start", conversationId: groupId, mediaType: "video" });
      const aliceParts1 = await aliceWs.waitFor(
        (f) => f.type === "group_call.participants" && f.conversationId === groupId,
      );
      const callId = aliceParts1.callId as string;
      expect((aliceParts1.participants as unknown[]).length).toBe(1);

      const bobRing = await bobWs.waitFor((f) => f.type === "group_call.ring" && f.callId === callId);
      expect(bobRing.groupTitle).toBe("Mesh Room");
      expect(bobRing.mediaType).toBe("video");
      await charlieWs.waitFor((f) => f.type === "group_call.ring" && f.callId === callId);

      // Conversation details expose activeCall.
      const det1 = (await (
        await api(`/api/chat/conversations/${groupId}/details`, {}, bob.accessToken)
      ).json()) as {
        activeCall: { callId: string; mediaType: string; participantCount: number } | null;
      };
      expect(det1.activeCall).toEqual({
        callId,
        mediaType: "video",
        participantCount: 1,
      });

      // Bob joins -> participants count becomes 2.
      bobWs.send({ type: "group_call.join", callId });
      const parts2 = await aliceWs.waitFor(
        (f) =>
          f.type === "group_call.participants" &&
          f.callId === callId &&
          (f.participants as unknown[]).length === 2,
      );
      expect((parts2.participants as unknown[]).length).toBe(2);

      // Offer / Answer / ICE relay strictly between joined participants.
      aliceWs.send({
        type: "group_call.offer",
        callId,
        targetUserId: bob.user.id,
        sdp: "mesh-offer",
        sdpType: "offer",
      });
      const offer = await bobWs.waitFor((f) => f.type === "group_call.offer" && f.callId === callId);
      expect(offer.fromUserId).toBe(alice.user.id);
      expect(offer.sdp).toBe("mesh-offer");

      bobWs.send({
        type: "group_call.answer",
        callId,
        targetUserId: alice.user.id,
        sdp: "mesh-answer",
        sdpType: "answer",
      });
      const answer = await aliceWs.waitFor((f) => f.type === "group_call.answer" && f.callId === callId);
      expect(answer.fromUserId).toBe(bob.user.id);

      aliceWs.send({
        type: "group_call.ice",
        callId,
        targetUserId: bob.user.id,
        candidate: "candidate:mesh",
        sdpMid: "0",
        sdpMLineIndex: 0,
      });
      const ice = await bobWs.waitFor((f) => f.type === "group_call.ice" && f.callId === callId);
      expect(ice.candidate).toBe("candidate:mesh");

      // Charlie hasn't joined yet -> cannot inject SDP into mesh room.
      charlieWs.send({
        type: "group_call.offer",
        callId,
        targetUserId: bob.user.id,
        sdp: "spoof",
        sdpType: "offer",
      });
      const err = await charlieWs.waitFor((f) => f.type === "error" && f.ref === callId);
      expect(err.code).toBe("FORBIDDEN");

      // Alice leaves -> count drops to 1; Bob leaves -> group_call.ended broadcast & activeCall null.
      aliceWs.send({ type: "group_call.leave", callId });
      await bobWs.waitFor(
        (f) =>
          f.type === "group_call.participants" &&
          f.callId === callId &&
          (f.participants as unknown[]).length === 1,
      );

      bobWs.send({ type: "group_call.leave", callId });
      const ended = await bobWs.waitFor((f) => f.type === "group_call.ended" && f.callId === callId);
      expect(ended.reason).toBe("empty");

      const det2 = (await (
        await api(`/api/chat/conversations/${groupId}/details`, {}, alice.accessToken)
      ).json()) as { activeCall: null };
      expect(det2.activeCall).toBeNull();
    } finally {
      aliceWs.close();
      bobWs.close();
      charlieWs.close();
    }
  });

  test("Phase 7: voice->video upgrade signaling & mid-call 1:1 to 3-way conference promotion", async () => {
    const outsider = await registerUser("outsider_p7", "Outsider");
    const aliceWs = await WsTestClient.connect(`${wsBaseUrl}/ws?token=${alice.accessToken}`);
    const bobWs = await WsTestClient.connect(`${wsBaseUrl}/ws?token=${bob.accessToken}`);
    const charlieWs = await WsTestClient.connect(`${wsBaseUrl}/ws?token=${charlie.accessToken}`);
    const outsiderWs = await WsTestClient.connect(`${wsBaseUrl}/ws?token=${outsider.accessToken}`);

    try {
      // 1. Start active 1:1 voice call (Alice -> Bob).
      aliceWs.send({
        type: "call.invite",
        callId: "p7-call-1",
        targetUserId: bob.user.id,
        mediaType: "audio",
      });
      await bobWs.waitFor((f) => f.type === "call.incoming" && f.callId === "p7-call-1");
      bobWs.send({ type: "call.accept", callId: "p7-call-1" });
      await aliceWs.waitFor((f) => f.type === "call.accepted" && f.callId === "p7-call-1");

      // 2. Non-participant Charlie cannot request video upgrade.
      charlieWs.send({ type: "call.video_upgrade_request", callId: "p7-call-1" });
      const badUpgrade = await charlieWs.waitFor((f) => f.type === "error" && f.ref === "p7-call-1");
      expect(badUpgrade.code).toBe("FORBIDDEN");

      // 3. Alice requests video upgrade -> Bob accepts -> Alice gets accepted: true.
      aliceWs.send({ type: "call.video_upgrade_request", callId: "p7-call-1" });
      const upReq = await bobWs.waitFor(
        (f) => f.type === "call.video_upgrade_request" && f.callId === "p7-call-1",
      );
      expect(upReq.fromUserId).toBe(alice.user.id);

      bobWs.send({ type: "call.video_upgrade_response", callId: "p7-call-1", accepted: true });
      const upResp = await aliceWs.waitFor(
        (f) => f.type === "call.video_upgrade_response" && f.callId === "p7-call-1",
      );
      expect(upResp.fromUserId).toBe(bob.user.id);
      expect(upResp.accepted).toBe(true);

      // 4. Alice adds Charlie -> promotes active 1:1 call to 3-way conference room.
      aliceWs.send({
        type: "call.add_participant",
        callId: "p7-call-1",
        targetUserId: charlie.user.id,
      });

      const alicePromoted = await aliceWs.waitFor(
        (f) => f.type === "call.promoted_to_conference" && f.callId === "p7-call-1",
      );
      const bobPromoted = await bobWs.waitFor(
        (f) => f.type === "call.promoted_to_conference" && f.callId === "p7-call-1",
      );
      expect(alicePromoted.mediaType).toBe("video");
      expect(alicePromoted.conversationId).toBe("conf_p7-call-1");
      expect((alicePromoted.participants as unknown[]).length).toBe(2);
      expect((bobPromoted.participants as unknown[]).length).toBe(2);

      const charlieRing = await charlieWs.waitFor(
        (f) => f.type === "group_call.ring" && f.callId === "p7-call-1",
      );
      expect(charlieRing.groupTitle).toBe("Conference Call");
      expect(charlieRing.mediaType).toBe("video");
      expect((charlieRing.startedBy as { id: string }).id).toBe(alice.user.id);

      // Reconnecting invited user receives group_call.ring replay within TTL.
      const charlieReconnected = await WsTestClient.connect(
        `${wsBaseUrl}/ws?token=${charlie.accessToken}`,
      );
      try {
        const replayed = await charlieReconnected.waitFor(
          (f) => f.type === "group_call.ring" && f.callId === "p7-call-1",
        );
        expect(replayed.conversationId).toBe("conf_p7-call-1");
      } finally {
        charlieReconnected.close();
      }

      // Uninvited outsider cannot join the conf_ room.
      outsiderWs.send({ type: "group_call.join", callId: "p7-call-1" });
      const outsiderErr = await outsiderWs.waitFor(
        (f) => f.type === "error" && f.ref === "p7-call-1",
      );
      expect(outsiderErr.code).toBe("FORBIDDEN");

      // Charlie joins -> all 3 participants synced, offer/answer relay cleanly.
      charlieWs.send({ type: "group_call.join", callId: "p7-call-1" });
      const parts3 = await aliceWs.waitFor(
        (f) =>
          f.type === "group_call.participants" &&
          f.callId === "p7-call-1" &&
          (f.participants as unknown[]).length === 3,
      );
      expect((parts3.participants as unknown[]).length).toBe(3);

      aliceWs.send({
        type: "group_call.offer",
        callId: "p7-call-1",
        targetUserId: charlie.user.id,
        sdp: "conf-offer",
        sdpType: "offer",
      });
      const offer = await charlieWs.waitFor(
        (f) => f.type === "group_call.offer" && f.callId === "p7-call-1",
      );
      expect(offer.fromUserId).toBe(alice.user.id);
      expect(offer.sdp).toBe("conf-offer");

      charlieWs.send({
        type: "group_call.answer",
        callId: "p7-call-1",
        targetUserId: alice.user.id,
        sdp: "conf-answer",
        sdpType: "answer",
      });
      const answer = await aliceWs.waitFor(
        (f) => f.type === "group_call.answer" && f.callId === "p7-call-1",
      );
      expect(answer.fromUserId).toBe(charlie.user.id);
      expect(answer.sdp).toBe("conf-answer");

      // All 3 leave -> group_call.ended broadcast.
      aliceWs.send({ type: "group_call.leave", callId: "p7-call-1" });
      bobWs.send({ type: "group_call.leave", callId: "p7-call-1" });
      charlieWs.send({ type: "group_call.leave", callId: "p7-call-1" });
      const ended = await charlieWs.waitFor(
        (f) => f.type === "group_call.ended" && f.callId === "p7-call-1",
      );
      expect(ended.reason).toBe("empty");
    } finally {
      aliceWs.close();
      bobWs.close();
      charlieWs.close();
      outsiderWs.close();
    }
  });

  test("Phase 8: call logs + in-chat call event cards (completed/missed/declined/cancelled/busy) + history/delete", async () => {
    const aliceWs = await WsTestClient.connect(`${wsBaseUrl}/ws?token=${alice.accessToken}`);
    const bobWs = await WsTestClient.connect(`${wsBaseUrl}/ws?token=${bob.accessToken}`);

    try {
      // 1. Completed call -> durationSeconds >= 1 + msg.new(kind: "call") broadcast to both.
      aliceWs.send({
        type: "call.invite",
        callId: "p8-completed",
        targetUserId: bob.user.id,
        conversationId: dmId,
        mediaType: "audio",
      });
      await bobWs.waitFor((f) => f.type === "call.incoming" && f.callId === "p8-completed");
      bobWs.send({ type: "call.accept", callId: "p8-completed" });
      await aliceWs.waitFor((f) => f.type === "call.accepted" && f.callId === "p8-completed");
      await Bun.sleep(40);
      aliceWs.send({ type: "call.end", callId: "p8-completed", reason: "hangup" });

      const compCardAlice = await aliceWs.waitFor(
        (f) =>
          f.type === "msg.new" &&
          (f.message as { kind: string; ciphertext: string }).kind === "call" &&
          (f.message as { ciphertext: string }).ciphertext.includes("p8-completed"),
      );
      const compMeta = JSON.parse(
        (compCardAlice.message as { ciphertext: string }).ciphertext,
      ) as { outcome: string; durationSeconds: number; mediaType: string };
      expect(compMeta.outcome).toBe("completed");
      expect(compMeta.durationSeconds).toBeGreaterThanOrEqual(1);
      expect(compMeta.mediaType).toBe("audio");

      await bobWs.waitFor(
        (f) =>
          f.type === "msg.new" &&
          (f.message as { kind: string; ciphertext: string }).kind === "call" &&
          (f.message as { ciphertext: string }).ciphertext.includes("p8-completed"),
      );

      // 2. Declined call -> outcome "declined" + in-chat call card.
      aliceWs.send({
        type: "call.invite",
        callId: "p8-declined",
        targetUserId: bob.user.id,
        conversationId: dmId,
        mediaType: "video",
      });
      await bobWs.waitFor((f) => f.type === "call.incoming" && f.callId === "p8-declined");
      bobWs.send({ type: "call.decline", callId: "p8-declined", reason: "declined" });
      const decCard = await aliceWs.waitFor(
        (f) =>
          f.type === "msg.new" &&
          (f.message as { kind: string; ciphertext: string }).kind === "call" &&
          (f.message as { ciphertext: string }).ciphertext.includes("p8-declined"),
      );
      expect(
        JSON.parse((decCard.message as { ciphertext: string }).ciphertext).outcome,
      ).toBe("declined");

      // 3. Cancelled call (caller hangs up before answer) -> outcome "cancelled".
      aliceWs.send({
        type: "call.invite",
        callId: "p8-cancelled",
        targetUserId: bob.user.id,
        conversationId: dmId,
        mediaType: "audio",
      });
      await bobWs.waitFor((f) => f.type === "call.incoming" && f.callId === "p8-cancelled");
      aliceWs.send({ type: "call.end", callId: "p8-cancelled", reason: "hangup" });
      const canCard = await bobWs.waitFor(
        (f) =>
          f.type === "msg.new" &&
          (f.message as { kind: string; ciphertext: string }).kind === "call" &&
          (f.message as { ciphertext: string }).ciphertext.includes("p8-cancelled"),
      );
      expect(
        JSON.parse((canCard.message as { ciphertext: string }).ciphertext).outcome,
      ).toBe("cancelled");

      // 4. Missed call (ring timeout using dedicated CallManager with 50ms timeout).
      const timeoutHub = new WsHub();
      const timeoutMgr = new CallManager(timeoutHub, { ringTimeoutMs: 50 });
      const mockCallerWs = {
        data: {
          userId: alice.user.id,
          deviceId: alice.deviceId,
          mode: "foreground" as const,
          connectedAt: Date.now(),
          lastPongAt: Date.now(),
          subscriptions: new Set<string>(),
        },
        send() {},
        ping() {},
        close() {},
      } as unknown as Parameters<typeof timeoutMgr.handleInvite>[0];
      timeoutMgr.handleInvite(mockCallerWs, {
        callId: "p8-missed",
        targetUserId: bob.user.id,
        conversationId: dmId,
        mediaType: "video",
      });
      await Bun.sleep(100);
      timeoutMgr.stop();

      // 5. GET /api/calls/history?filter=all & filter=missed (for Bob).
      const allRes = await api("/api/calls/history?filter=all&limit=50", {}, bob.accessToken);
      expect(allRes.status).toBe(200);
      const allBody = (await allRes.json()) as {
        calls: Array<{
          id: string;
          callId: string;
          outcome: string;
          direction: string;
          durationSeconds: number;
          peer: { id: string; username: string };
        }>;
      };
      const missedRow = allBody.calls.find((c) => c.callId === "p8-missed");
      const completedRow = allBody.calls.find((c) => c.callId === "p8-completed");
      const declinedRow = allBody.calls.find((c) => c.callId === "p8-declined");
      const cancelledRow = allBody.calls.find((c) => c.callId === "p8-cancelled");
      expect(missedRow?.outcome).toBe("missed");
      expect(missedRow?.direction).toBe("incoming");
      expect(missedRow?.peer.id).toBe(alice.user.id);
      expect(completedRow?.outcome).toBe("completed");
      expect(completedRow?.durationSeconds).toBeGreaterThanOrEqual(1);
      expect(declinedRow?.outcome).toBe("declined");
      expect(cancelledRow?.outcome).toBe("cancelled");

      // Busy call created in Phase 4 should also be persisted.
      const busyRow = allBody.calls.find((c) => c.callId === "call-busy");
      expect(busyRow?.outcome).toBe("busy");

      // Missed filter returns incoming missed/cancelled only.
      const missedRes = await api("/api/calls/history?filter=missed&limit=50", {}, bob.accessToken);
      expect(missedRes.status).toBe(200);
      const missedBody = (await missedRes.json()) as typeof allBody;
      expect(missedBody.calls.some((c) => c.callId === "p8-missed")).toBe(true);
      expect(missedBody.calls.some((c) => c.callId === "p8-cancelled")).toBe(true);
      expect(missedBody.calls.some((c) => c.callId === "p8-completed")).toBe(false);
      expect(missedBody.calls.some((c) => c.callId === "p8-declined")).toBe(false);

      // Non-participant Charlie cannot delete; participant Alice can delete.
      const delForbidden = await api(
        `/api/calls/history/${missedRow!.id}`,
        { method: "DELETE" },
        charlie.accessToken,
      );
      expect(delForbidden.status).toBe(403);

      const delOk = await api(
        `/api/calls/history/${missedRow!.id}`,
        { method: "DELETE" },
        alice.accessToken,
      );
      expect(delOk.status).toBe(200);
      expect(await delOk.json()).toEqual({ deleted: true, id: missedRow!.id });

      // Confirm timeline contains kind="call" message for p8-missed too.
      const histRes = await api(`/api/chat/conversations/${dmId}/messages?limit=20`, {}, bob.accessToken);
      const histBody = (await histRes.json()) as {
        messages: Array<{ kind: string; ciphertext: string }>;
      };
      expect(
        histBody.messages.some(
          (m) => m.kind === "call" && m.ciphertext.includes("p8-missed"),
        ),
      ).toBe(true);
    } finally {
      aliceWs.close();
      bobWs.close();
    }
  });

  test("Phase 9: lastSeenAt persistence on WS disconnect and hideLastSeen privacy masking", async () => {
    const aliceWs = await WsTestClient.connect(`${wsBaseUrl}/ws?token=${alice.accessToken}&mode=foreground`);
    const bobWs = await WsTestClient.connect(`${wsBaseUrl}/ws?token=${bob.accessToken}&mode=foreground`);

    try {
      // Drain Bob's initial online presence event before testing disconnect.
      await aliceWs.waitFor(
        (f) => f.type === "presence" && f.userId === bob.user.id && f.status === "active",
      );
      await Bun.sleep(25);
      // Bob disconnects -> Alice receives presence offline with lastSeenAt timestamp.
      const beforeClose = Date.now() - 100;
      bobWs.close();
      const offEvt = await aliceWs.waitFor(
        (f) => f.type === "presence" && f.userId === bob.user.id && f.status === "offline",
      );
      expect(offEvt.online).toBe(false);
      expect(typeof offEvt.lastSeenAt).toBe("number");
      expect((offEvt.lastSeenAt as number) >= beforeClose).toBe(true);
      const persistedTs = offEvt.lastSeenAt as number;

      // Visible in GET /api/chat/conversations and GET /api/users/id/:userId.
      const convRes = await api("/api/chat/conversations", {}, alice.accessToken);
      const convData = (await convRes.json()) as {
        conversations: Array<{
          id: string;
          members: Array<{ id: string; online: boolean; lastSeenAt: number | null }>;
        }>;
      };
      const dmConv = convData.conversations.find((c) => c.id === dmId);
      const bobMember = dmConv?.members.find((m) => m.id === bob.user.id);
      expect(bobMember?.lastSeenAt).toBe(persistedTs);

      const userProf = (await (
        await api(`/api/users/id/${bob.user.id}`, {}, alice.accessToken)
      ).json()) as { user: { lastSeenAt: number | null } };
      expect(userProf.user.lastSeenAt).toBe(persistedTs);

      // Enable hideLastSeen privacy on Bob.
      const hideRes = await api(
        "/api/users/me",
        { method: "PATCH", body: JSON.stringify({ hideLastSeen: true }) },
        bob.accessToken,
      );
      expect(hideRes.status).toBe(200);
      const hideData = (await hideRes.json()) as {
        user: { hideLastSeen: boolean; lastSeenAt: number | null };
      };
      expect(hideData.user.hideLastSeen).toBe(true);
      // Self still sees own lastSeenAt.
      expect(hideData.user.lastSeenAt).toBe(persistedTs);

      // Peers see null lastSeenAt and online=false on REST and WS presence.subscribe.
      const maskedProf = (await (
        await api(`/api/users/id/${bob.user.id}`, {}, alice.accessToken)
      ).json()) as { user: { lastSeenAt: number | null }; lastSeenAt: number | null };
      expect(maskedProf.user.lastSeenAt).toBeNull();
      expect(maskedProf.lastSeenAt).toBeNull();

      const maskedConvs = (await (
        await api("/api/chat/conversations", {}, alice.accessToken)
      ).json()) as typeof convData;
      const maskedBob = maskedConvs.conversations
        .find((c) => c.id === dmId)
        ?.members.find((m) => m.id === bob.user.id);
      expect(maskedBob?.lastSeenAt).toBeNull();
      expect(maskedBob?.online).toBe(false);

      // Connect Bob foreground while hideLastSeen=true -> Alice receives offline/null!
      const bobHiddenWs = await WsTestClient.connect(
        `${wsBaseUrl}/ws?token=${bob.accessToken}&mode=foreground`,
      );
      try {
        const maskedWs = await aliceWs.waitFor(
          (f) => f.type === "presence" && f.userId === bob.user.id,
        );
        expect(maskedWs.online).toBe(false);
        expect(maskedWs.status).toBe("offline");
        expect(maskedWs.lastSeenAt).toBeNull();

        aliceWs.send({ type: "presence.subscribe", userIds: [bob.user.id] });
        const subMasked = await aliceWs.waitFor(
          (f) => f.type === "presence" && f.userId === bob.user.id,
        );
        expect(subMasked.online).toBe(false);
        expect(subMasked.lastSeenAt).toBeNull();
      } finally {
        bobHiddenWs.close();
      }

      // Restore hideLastSeen=false.
      await api(
        "/api/users/me",
        { method: "PATCH", body: JSON.stringify({ hideLastSeen: false }) },
        bob.accessToken,
      );
    } finally {
      aliceWs.close();
    }
  });
});
