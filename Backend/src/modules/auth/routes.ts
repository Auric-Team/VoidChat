import { randomBytes, timingSafeEqual } from "node:crypto";
import { and, desc, eq } from "drizzle-orm";
import { Hono } from "hono";
import { ulid } from "ulid";
import { z } from "zod";
import { db, sqlite } from "../../db/client";
import { devices, users } from "../../db/schema/index";
import {
  type AppVariables,
  authMiddleware,
  sha256Hex,
  signAccessToken,
  signRefreshToken,
  verifyRefreshToken,
} from "../../middleware/auth";

const usernameSchema = z
  .string()
  .trim()
  .toLowerCase()
  .min(3)
  .max(32)
  .regex(/^[a-z0-9._]+$/, "username may contain lowercase letters, numbers, dots, and underscores");

const registerSchema = z.object({
  username: usernameSchema,
  displayName: z.string().trim().min(1).max(64),
  password: z.string().min(8).max(128),
  email: z.string().trim().toLowerCase().email().max(120).optional(),
  identityPubKey: z.string().trim().min(16).max(512),
  signedPrekeyPub: z.string().trim().min(16).max(512),
  signedPrekeySig: z.string().trim().min(16).max(512),
  oneTimePrekeys: z.array(z.string().trim().min(16).max(512)).max(200).optional(),
  deviceName: z.string().trim().min(1).max(64).optional(),
  encryptedKeyBackup: z.string().min(1).max(16384).optional(),
});

const loginSchema = z.object({
  username: usernameSchema,
  password: z.string().min(1).max(128),
  deviceId: z.string().trim().min(1).max(64).optional(),
  deviceName: z.string().trim().min(1).max(64).optional(),
  identityPubKey: z.string().trim().min(16).max(512).optional(),
  signedPrekeyPub: z.string().trim().min(16).max(512).optional(),
  signedPrekeySig: z.string().trim().min(16).max(512).optional(),
  oneTimePrekeys: z.array(z.string().trim().min(16).max(512)).max(200).optional(),
});

const refreshSchema = z.object({
  refreshToken: z.string().trim().min(16),
});

const recoverSchema = z.object({
  username: usernameSchema,
  recoveryKey: z.string().trim().min(32).max(128),
  newPassword: z.string().min(8).max(128),
});

const updateKeysSchema = z.object({
  identityPubKey: z.string().trim().min(16).max(512).optional(),
  signedPrekeyPub: z.string().trim().min(16).max(512),
  signedPrekeySig: z.string().trim().min(16).max(512),
  oneTimePrekeys: z.array(z.string().trim().min(16).max(512)).max(200).optional(),
});

const keyBackupSchema = z.object({
  encryptedKeyBackup: z.string().min(1).max(16384),
});

function publicUser(user: typeof users.$inferSelect) {
  return {
    id: user.id,
    username: user.username,
    displayName: user.displayName,
    bio: user.bio,
    avatarUrl: user.avatarUrl,
    email: user.email,
    identityPubKey: user.identityPubKey,
    lastSeenAt: user.lastSeenAt ?? null,
    hideLastSeen: Boolean(user.hideLastSeen),
    createdAt: user.createdAt,
  };
}

function safeHexEqual(a: string, b: string): boolean {
  const bufA = Buffer.from(a, "hex");
  const bufB = Buffer.from(b, "hex");
  if (bufA.length === 0 || bufA.length !== bufB.length) return false;
  return timingSafeEqual(bufA, bufB);
}

function parsePrekeys(raw: string): string[] {
  try {
    const parsed: unknown = JSON.parse(raw);
    if (!Array.isArray(parsed)) return [];
    return parsed.filter((v): v is string => typeof v === "string" && v.length > 0);
  } catch {
    return [];
  }
}

function issueTokenPair(userId: string, deviceId: string) {
  const accessToken = signAccessToken(userId, deviceId);
  const refreshToken = signRefreshToken(userId, deviceId, ulid());
  const refreshTokenHash = sha256Hex(refreshToken);
  return { accessToken, refreshToken, refreshTokenHash };
}

export const authRoutes = new Hono<{ Variables: AppVariables }>();

authRoutes.post("/register", async (c) => {
  const body = await c.req.json().catch(() => null);
  const parsed = registerSchema.safeParse(body);
  if (!parsed.success) {
    return c.json({ error: "Invalid request payload", details: parsed.error.flatten() }, 400);
  }

  const input = parsed.data;

  const existingUsername = db
    .select({ id: users.id })
    .from(users)
    .where(eq(users.username, input.username))
    .get();
  if (existingUsername) {
    return c.json({ error: "Username is already taken" }, 409);
  }

  if (input.email) {
    const existingEmail = db
      .select({ id: users.id })
      .from(users)
      .where(eq(users.email, input.email))
      .get();
    if (existingEmail) {
      return c.json({ error: "Email is already registered" }, 409);
    }
  }

  const now = Date.now();
  const userId = ulid();
  const deviceId = ulid();
  const recoveryKey = randomBytes(32).toString("hex");
  const recoveryHash = sha256Hex(recoveryKey);
  const passwordHash = await Bun.password.hash(input.password, {
    algorithm: "argon2id",
    memoryCost: 65536,
    timeCost: 2,
  });

  const { accessToken, refreshToken, refreshTokenHash } = issueTokenPair(userId, deviceId);
  const otps = input.oneTimePrekeys ?? [];

  sqlite.transaction(() => {
    db.insert(users)
      .values({
        id: userId,
        username: input.username,
        displayName: input.displayName,
        bio: "",
        avatarUrl: null,
        passwordHash,
        email: input.email ?? null,
        recoveryHash,
        identityPubKey: input.identityPubKey,
        encryptedKeyBackup: input.encryptedKeyBackup ?? null,
        createdAt: now,
      })
      .run();

    db.insert(devices)
      .values({
        id: deviceId,
        userId,
        deviceName: input.deviceName ?? "primary",
        signedPrekeyPub: input.signedPrekeyPub,
        signedPrekeySig: input.signedPrekeySig,
        oneTimePrekeysJson: JSON.stringify(otps),
        refreshTokenHash,
        pushToken: null,
        lastSeenAt: now,
        createdAt: now,
      })
      .run();
  })();

  const createdUser = db.select().from(users).where(eq(users.id, userId)).get();
  if (!createdUser) {
    return c.json({ error: "Failed to create user" }, 500);
  }

  return c.json(
    {
      user: publicUser(createdUser),
      deviceId,
      accessToken,
      refreshToken,
      recoveryKey,
    },
    201,
  );
});

authRoutes.post("/login", async (c) => {
  const body = await c.req.json().catch(() => null);
  const parsed = loginSchema.safeParse(body);
  if (!parsed.success) {
    return c.json({ error: "Invalid request payload", details: parsed.error.flatten() }, 400);
  }

  const input = parsed.data;
  const user = db.select().from(users).where(eq(users.username, input.username)).get();
  if (!user) {
    return c.json({ error: "Invalid credentials" }, 401);
  }

  const passwordValid = await Bun.password.verify(input.password, user.passwordHash);
  if (!passwordValid) {
    return c.json({ error: "Invalid credentials" }, 401);
  }

  const now = Date.now();
  const shouldRotateIdentity = Boolean(
    input.identityPubKey && input.signedPrekeyPub && input.signedPrekeySig,
  );
  let activeIdentityPubKey = user.identityPubKey;
  let device = input.deviceId
    ? db
        .select()
        .from(devices)
        .where(and(eq(devices.id, input.deviceId), eq(devices.userId, user.id)))
        .get()
    : db
        .select()
        .from(devices)
        .where(eq(devices.userId, user.id))
        .orderBy(desc(devices.lastSeenAt))
        .get();

  let deviceId: string;
  let tokens: ReturnType<typeof issueTokenPair>;

  if (device) {
    deviceId = device.id;
    tokens = issueTokenPair(user.id, deviceId);
    const mergedPrekeys = input.oneTimePrekeys
      ? [...parsePrekeys(device.oneTimePrekeysJson), ...input.oneTimePrekeys].slice(-200)
      : parsePrekeys(device.oneTimePrekeysJson);

    sqlite.transaction(() => {
      if (shouldRotateIdentity && input.identityPubKey) {
        db.update(users)
          .set({ identityPubKey: input.identityPubKey })
          .where(eq(users.id, user.id))
          .run();
        activeIdentityPubKey = input.identityPubKey;
      }

      db.update(devices)
        .set({
          deviceName: input.deviceName ?? device.deviceName,
          signedPrekeyPub: input.signedPrekeyPub ?? device.signedPrekeyPub,
          signedPrekeySig: input.signedPrekeySig ?? device.signedPrekeySig,
          oneTimePrekeysJson: JSON.stringify(mergedPrekeys),
          refreshTokenHash: tokens.refreshTokenHash,
          lastSeenAt: now,
        })
        .where(eq(devices.id, deviceId))
        .run();
    })();
  } else {
    if (!input.signedPrekeyPub || !input.signedPrekeySig) {
      return c.json({ error: "New device login requires signedPrekeyPub and signedPrekeySig" }, 400);
    }
    deviceId = ulid();
    tokens = issueTokenPair(user.id, deviceId);
    sqlite.transaction(() => {
      if (shouldRotateIdentity && input.identityPubKey) {
        db.update(users)
          .set({ identityPubKey: input.identityPubKey })
          .where(eq(users.id, user.id))
          .run();
        activeIdentityPubKey = input.identityPubKey;
      }

      db.insert(devices)
        .values({
          id: deviceId,
          userId: user.id,
          deviceName: input.deviceName ?? "device",
          signedPrekeyPub: input.signedPrekeyPub!,
          signedPrekeySig: input.signedPrekeySig!,
          oneTimePrekeysJson: JSON.stringify(input.oneTimePrekeys ?? []),
          refreshTokenHash: tokens.refreshTokenHash,
          pushToken: null,
          lastSeenAt: now,
          createdAt: now,
        })
        .run();
    })();
  }

  return c.json({
    user: publicUser({ ...user, identityPubKey: activeIdentityPubKey }),
    deviceId,
    accessToken: tokens.accessToken,
    refreshToken: tokens.refreshToken,
    encryptedKeyBackup: user.encryptedKeyBackup ?? null,
  });
});

authRoutes.post("/refresh", async (c) => {
  const body = await c.req.json().catch(() => null);
  const parsed = refreshSchema.safeParse(body);
  if (!parsed.success) {
    return c.json({ error: "Invalid request payload" }, 400);
  }

  const decoded = verifyRefreshToken(parsed.data.refreshToken);
  if (!decoded) {
    return c.json({ error: "Invalid or expired refresh token" }, 401);
  }

  const device = db
    .select()
    .from(devices)
    .where(and(eq(devices.id, decoded.deviceId), eq(devices.userId, decoded.userId)))
    .get();
  if (!device || !device.refreshTokenHash) {
    return c.json({ error: "Refresh token revoked" }, 401);
  }

  const presentedHash = sha256Hex(parsed.data.refreshToken);
  if (!safeHexEqual(presentedHash, device.refreshTokenHash)) {
    // Reuse detected — revoke this device's refresh token immediately.
    db.update(devices)
      .set({ refreshTokenHash: null })
      .where(eq(devices.id, device.id))
      .run();
    return c.json({ error: "Refresh token reuse detected; session revoked" }, 401);
  }

  const tokens = issueTokenPair(decoded.userId, decoded.deviceId);
  db.update(devices)
    .set({
      refreshTokenHash: tokens.refreshTokenHash,
      lastSeenAt: Date.now(),
    })
    .where(eq(devices.id, device.id))
    .run();

  return c.json({
    deviceId: device.id,
    accessToken: tokens.accessToken,
    refreshToken: tokens.refreshToken,
  });
});

authRoutes.post("/recover", async (c) => {
  const body = await c.req.json().catch(() => null);
  const parsed = recoverSchema.safeParse(body);
  if (!parsed.success) {
    return c.json({ error: "Invalid request payload", details: parsed.error.flatten() }, 400);
  }

  const input = parsed.data;
  const user = db.select().from(users).where(eq(users.username, input.username)).get();
  if (!user) {
    return c.json({ error: "Invalid recovery credentials" }, 401);
  }

  const presentedHash = sha256Hex(input.recoveryKey.toLowerCase());
  if (!safeHexEqual(presentedHash, user.recoveryHash)) {
    return c.json({ error: "Invalid recovery credentials" }, 401);
  }

  const newPasswordHash = await Bun.password.hash(input.newPassword, {
    algorithm: "argon2id",
    memoryCost: 65536,
    timeCost: 2,
  });

  sqlite.transaction(() => {
    db.update(users)
      .set({ passwordHash: newPasswordHash })
      .where(eq(users.id, user.id))
      .run();

    db.update(devices)
      .set({ refreshTokenHash: null })
      .where(eq(devices.userId, user.id))
      .run();
  })();

  return c.json({ recovered: true });
});

authRoutes.get("/me", authMiddleware, (c) => {
  const auth = c.get("auth");
  const user = db.select().from(users).where(eq(users.id, auth.userId)).get();
  if (!user) {
    return c.json({ error: "User not found" }, 404);
  }
  return c.json({
    user: publicUser(user),
    deviceId: auth.deviceId,
  });
});

authRoutes.put("/key-backup", authMiddleware, async (c) => {
  const auth = c.get("auth");
  const body = await c.req.json().catch(() => null);
  const parsed = keyBackupSchema.safeParse(body);
  if (!parsed.success) {
    return c.json({ error: "Invalid request payload", details: parsed.error.flatten() }, 400);
  }

  db.update(users)
    .set({ encryptedKeyBackup: parsed.data.encryptedKeyBackup })
    .where(eq(users.id, auth.userId))
    .run();

  return c.json({ ok: true });
});

authRoutes.get("/key-backup", authMiddleware, (c) => {
  const auth = c.get("auth");
  const user = db
    .select({ encryptedKeyBackup: users.encryptedKeyBackup })
    .from(users)
    .where(eq(users.id, auth.userId))
    .get();
  if (!user) {
    return c.json({ error: "User not found" }, 404);
  }

  return c.json({ encryptedKeyBackup: user.encryptedKeyBackup ?? null });
});

authRoutes.put("/keys/bundle", authMiddleware, async (c) => {
  const auth = c.get("auth");
  const body = await c.req.json().catch(() => null);
  const parsed = updateKeysSchema.safeParse(body);
  if (!parsed.success) {
    return c.json({ error: "Invalid request payload", details: parsed.error.flatten() }, 400);
  }

  const device = db
    .select()
    .from(devices)
    .where(and(eq(devices.id, auth.deviceId), eq(devices.userId, auth.userId)))
    .get();
  if (!device) {
    return c.json({ error: "Device not found" }, 404);
  }

  const existing = parsePrekeys(device.oneTimePrekeysJson);
  const updatedPrekeys = parsed.data.oneTimePrekeys
    ? [...existing, ...parsed.data.oneTimePrekeys].slice(-200)
    : existing;

  sqlite.transaction(() => {
    if (parsed.data.identityPubKey) {
      db.update(users)
        .set({ identityPubKey: parsed.data.identityPubKey })
        .where(eq(users.id, auth.userId))
        .run();
    }

    db.update(devices)
      .set({
        signedPrekeyPub: parsed.data.signedPrekeyPub,
        signedPrekeySig: parsed.data.signedPrekeySig,
        oneTimePrekeysJson: JSON.stringify(updatedPrekeys),
        lastSeenAt: Date.now(),
      })
      .where(eq(devices.id, device.id))
      .run();
  })();

  return c.json({
    deviceId: device.id,
    oneTimePrekeyCount: updatedPrekeys.length,
  });
});

authRoutes.get("/keys/:userId", authMiddleware, (c) => {
  const targetUserId = c.req.param("userId");
  const targetUser = db
    .select({ id: users.id, identityPubKey: users.identityPubKey })
    .from(users)
    .where(eq(users.id, targetUserId))
    .get();
  if (!targetUser) {
    return c.json({ error: "User not found" }, 404);
  }

  const bundle = sqlite.transaction(() => {
    const device = db
      .select()
      .from(devices)
      .where(eq(devices.userId, targetUserId))
      .orderBy(desc(devices.lastSeenAt))
      .get();
    if (!device) return null;

    const prekeys = parsePrekeys(device.oneTimePrekeysJson);
    const popped = prekeys.length > 0 ? prekeys.shift() ?? null : null;

    if (popped !== null) {
      db.update(devices)
        .set({ oneTimePrekeysJson: JSON.stringify(prekeys) })
        .where(eq(devices.id, device.id))
        .run();
    }

    return {
      userId: targetUser.id,
      deviceId: device.id,
      identityPubKey: targetUser.identityPubKey,
      signedPrekeyPub: device.signedPrekeyPub,
      signedPrekeySig: device.signedPrekeySig,
      oneTimePrekey: popped,
      remainingOneTimePrekeys: prekeys.length,
    };
  })();

  if (!bundle) {
    return c.json({ error: "No active device prekey bundle found" }, 404);
  }

  return c.json(bundle);
});
