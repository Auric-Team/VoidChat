import { createHash, createHmac, timingSafeEqual } from "node:crypto";
import { createMiddleware } from "hono/factory";
import { env } from "../config/env";

export interface AuthContext {
  userId: string;
  deviceId: string;
  tokenType: "access" | "refresh";
}

export type AppVariables = {
  auth: AuthContext;
};

interface JwtPayload {
  sub: string;
  dev: string;
  typ: "access" | "refresh";
  iat: number;
  exp: number;
  jti?: string;
}

const JWT_HEADER_B64 = Buffer.from(
  JSON.stringify({ alg: "HS256", typ: "JWT" }),
  "utf8",
).toString("base64url");

function signHmac(data: string, secret: string): string {
  return createHmac("sha256", secret).update(data).digest("base64url");
}

function safeEqualString(a: string, b: string): boolean {
  const bufA = Buffer.from(a, "utf8");
  const bufB = Buffer.from(b, "utf8");
  if (bufA.length !== bufB.length) return false;
  return timingSafeEqual(bufA, bufB);
}

export function sha256Hex(value: string): string {
  return createHash("sha256").update(value, "utf8").digest("hex");
}

export function signAccessToken(userId: string, deviceId: string): string {
  const now = Math.floor(Date.now() / 1000);
  const payload: JwtPayload = {
    sub: userId,
    dev: deviceId,
    typ: "access",
    iat: now,
    exp: now + env.ACCESS_TOKEN_TTL_SECONDS,
  };
  const payloadB64 = Buffer.from(JSON.stringify(payload), "utf8").toString("base64url");
  const signingInput = `${JWT_HEADER_B64}.${payloadB64}`;
  const sig = signHmac(signingInput, env.JWT_SECRET);
  return `${signingInput}.${sig}`;
}

export function signRefreshToken(userId: string, deviceId: string, jti: string): string {
  const now = Math.floor(Date.now() / 1000);
  const payload: JwtPayload = {
    sub: userId,
    dev: deviceId,
    typ: "refresh",
    iat: now,
    exp: now + env.REFRESH_TOKEN_TTL_SECONDS,
    jti,
  };
  const payloadB64 = Buffer.from(JSON.stringify(payload), "utf8").toString("base64url");
  const signingInput = `${JWT_HEADER_B64}.${payloadB64}`;
  const sig = signHmac(signingInput, env.JWT_REFRESH_SECRET);
  return `${signingInput}.${sig}`;
}

function verifyJwt(
  token: string,
  expectedType: "access" | "refresh",
  secret: string,
): AuthContext | null {
  if (!token) return null;
  const parts = token.split(".");
  if (parts.length !== 3) return null;

  const [headerB64, payloadB64, sigB64] = parts;
  if (!headerB64 || !payloadB64 || !sigB64) return null;

  const signingInput = `${headerB64}.${payloadB64}`;
  const expectedSig = signHmac(signingInput, secret);
  if (!safeEqualString(sigB64, expectedSig)) return null;

  try {
    const header = JSON.parse(Buffer.from(headerB64, "base64url").toString("utf8")) as {
      alg?: string;
      typ?: string;
    };
    if (header.alg !== "HS256" || header.typ !== "JWT") return null;

    const payload = JSON.parse(Buffer.from(payloadB64, "base64url").toString("utf8")) as JwtPayload;
    const now = Math.floor(Date.now() / 1000);

    if (
      typeof payload.sub !== "string" ||
      payload.sub.length === 0 ||
      typeof payload.dev !== "string" ||
      payload.dev.length === 0 ||
      payload.typ !== expectedType ||
      typeof payload.exp !== "number" ||
      payload.exp <= now
    ) {
      return null;
    }

    return {
      userId: payload.sub,
      deviceId: payload.dev,
      tokenType: payload.typ,
    };
  } catch {
    return null;
  }
}

export function verifyAccessToken(token: string): AuthContext | null {
  return verifyJwt(token, "access", env.JWT_SECRET);
}

export function verifyRefreshToken(token: string): AuthContext | null {
  return verifyJwt(token, "refresh", env.JWT_REFRESH_SECRET);
}

export const authMiddleware = createMiddleware<{ Variables: AppVariables }>(async (c, next) => {
  const header = c.req.header("authorization") ?? "";
  if (!header.startsWith("Bearer ")) {
    return c.json({ error: "Missing or malformed Authorization header" }, 401);
  }

  const token = header.slice(7).trim();
  const auth = verifyAccessToken(token);
  if (!auth) {
    return c.json({ error: "Invalid or expired access token" }, 401);
  }

  c.set("auth", auth);
  await next();
});
