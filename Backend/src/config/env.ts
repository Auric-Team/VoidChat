import { randomBytes } from "node:crypto";
import { resolve } from "node:path";

function parsePositiveInt(raw: string | undefined, fallback: number, name: string): number {
  if (raw === undefined || raw.trim() === "") return fallback;
  const parsed = Number.parseInt(raw, 10);
  if (!Number.isFinite(parsed) || parsed <= 0) {
    throw new Error(`Invalid environment variable ${name}: expected positive integer`);
  }
  return parsed;
}

const isProduction = process.env.NODE_ENV === "production";
const rawJwtSecret = process.env.JWT_SECRET?.trim();
const rawRefreshSecret = process.env.JWT_REFRESH_SECRET?.trim();

if (isProduction && (!rawJwtSecret || rawJwtSecret.length < 32)) {
  throw new Error("JWT_SECRET must be set to at least 32 characters in production");
}

const resolvedJwtSecret = rawJwtSecret || randomBytes(32).toString("hex");
const resolvedRefreshSecret = rawRefreshSecret || resolvedJwtSecret;

export interface EnvConfig {
  PORT: number;
  DB_PATH: string;
  JWT_SECRET: string;
  JWT_REFRESH_SECRET: string;
  ACCESS_TOKEN_TTL_SECONDS: number;
  REFRESH_TOKEN_TTL_SECONDS: number;
  MEDIA_DIR: string;
  MAX_MEDIA_MB: number;
  MAX_MEDIA_BYTES: number;
  CORS_ORIGIN: string;
  NODE_ENV: string;
  TURN_HOST: string;
  TURN_PORT: number;
  TURN_SECRET: string;
  TURN_TTL_SECONDS: number;
  KLIPY_API_KEY: string;
  GIPHY_API_KEY: string;
  TENOR_API_KEY: string;
  SKYDIVE_BRAIN_URL: string;
  SKYDIVE_ALLOWED_USER_IDS: string[];
  SKYDIVE_LLM_PROVIDER: string;
  SKYDIVE_LLM_MODEL: string;
  SKYDIVE_LLM_API_KEY: string;
  SKYDIVE_LLM_BASE_URL: string;
  SKYDIVE_LLM_FALLBACK_MODELS: string[];
  SKYDIVE_LIVE_MODEL: string;
  SKYDIVE_LIVE_FALLBACK_MODELS: string[];
  GEMINI_API_KEY: string;
  ANTHROPIC_API_KEY: string;
  OPENAI_API_KEY: string;
  OPENROUTER_API_KEY: string;
}

export const env: EnvConfig = {
  PORT: parsePositiveInt(process.env.PORT, 3000, "PORT"),
  DB_PATH: resolve(process.env.DB_PATH?.trim() || "./data/voidchat.sqlite"),
  JWT_SECRET: resolvedJwtSecret,
  JWT_REFRESH_SECRET: resolvedRefreshSecret,
  ACCESS_TOKEN_TTL_SECONDS: parsePositiveInt(
    process.env.ACCESS_TOKEN_TTL_SECONDS,
    15 * 60,
    "ACCESS_TOKEN_TTL_SECONDS",
  ),
  REFRESH_TOKEN_TTL_SECONDS: parsePositiveInt(
    process.env.REFRESH_TOKEN_TTL_SECONDS,
    30 * 24 * 60 * 60,
    "REFRESH_TOKEN_TTL_SECONDS",
  ),
  MEDIA_DIR: resolve(process.env.MEDIA_DIR?.trim() || "./data/media"),
  MAX_MEDIA_MB: parsePositiveInt(process.env.MAX_MEDIA_MB, 100, "MAX_MEDIA_MB"),
  MAX_MEDIA_BYTES: parsePositiveInt(process.env.MAX_MEDIA_MB, 100, "MAX_MEDIA_MB") * 1024 * 1024,
  CORS_ORIGIN: process.env.CORS_ORIGIN?.trim() || "*",
  NODE_ENV: process.env.NODE_ENV?.trim() || "development",
  TURN_HOST: process.env.TURN_HOST?.trim() || "82.41.67.10",
  TURN_PORT: parsePositiveInt(process.env.TURN_PORT, 3478, "TURN_PORT"),
  TURN_SECRET: process.env.TURN_SECRET?.trim() || "voidchat-dev-turn-secret-change-in-prod",
  TURN_TTL_SECONDS: parsePositiveInt(process.env.TURN_TTL_SECONDS, 43200, "TURN_TTL_SECONDS"),
  KLIPY_API_KEY: process.env.KLIPY_API_KEY?.trim() || "",
  GIPHY_API_KEY: process.env.GIPHY_API_KEY?.trim() || "",
  TENOR_API_KEY: process.env.TENOR_API_KEY?.trim() || "",
  SKYDIVE_BRAIN_URL: process.env.SKYDIVE_BRAIN_URL?.trim() || "",
  SKYDIVE_ALLOWED_USER_IDS: (process.env.SKYDIVE_ALLOWED_USER_IDS ?? "")
    .split(",")
    .map((id) => id.trim())
    .filter(Boolean),
  SKYDIVE_LLM_PROVIDER: process.env.SKYDIVE_LLM_PROVIDER?.trim().toLowerCase() || "",
  SKYDIVE_LLM_MODEL: process.env.SKYDIVE_LLM_MODEL?.trim() || "",
  SKYDIVE_LLM_API_KEY: process.env.SKYDIVE_LLM_API_KEY?.trim() || "",
  SKYDIVE_LLM_BASE_URL: process.env.SKYDIVE_LLM_BASE_URL?.trim() || "",
  SKYDIVE_LLM_FALLBACK_MODELS: (process.env.SKYDIVE_LLM_FALLBACK_MODELS ?? "")
    .split(",")
    .map((m) => m.trim())
    .filter(Boolean),
  SKYDIVE_LIVE_MODEL:
    process.env.SKYDIVE_LIVE_MODEL?.trim() || "models/gemini-3.1-flash-live-preview",
  SKYDIVE_LIVE_FALLBACK_MODELS: (process.env.SKYDIVE_LIVE_FALLBACK_MODELS ?? "")
    .split(",")
    .map((m) => m.trim())
    .filter(Boolean),
  GEMINI_API_KEY: process.env.GEMINI_API_KEY?.trim() || "",
  ANTHROPIC_API_KEY: process.env.ANTHROPIC_API_KEY?.trim() || "",
  OPENAI_API_KEY: process.env.OPENAI_API_KEY?.trim() || "",
  OPENROUTER_API_KEY: process.env.OPENROUTER_API_KEY?.trim() || "",
};
