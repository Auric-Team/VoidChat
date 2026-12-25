import { Database } from "bun:sqlite";

const SKYDIVE_MEDIA_HEADER_BYTES = 13;
const SKYDIVE_MEDIA_SCREEN_FRAME = 1;
const SKYDIVE_MEDIA_AUDIO_IN = 2;
const SKYDIVE_MEDIA_VOICE_OUT = 3;
const SKYDIVE_AUDIO_SAMPLE_RATE = 24_000;
const MAX_RECORDED_AUDIO_BYTES = 4 * 1024 * 1024;
const DEFAULT_GEMINI_LIVE_MODEL = "models/gemini-4-live";
export const GEMINI_LIVE_FALLBACK_MODELS: readonly string[] = [
  "models/gemini-4-live",
  "models/gemini-3.8-live",
  "models/gemini-3.1-flash-live-preview",
  "models/gemini-2.5-flash-native-audio-latest",
  "models/gemini-2.5-flash-native-audio-preview-12-2025",
  "models/gemini-2.5-flash-native-audio-preview-09-2025",
];
const LIVE_SETUP_TIMEOUT_MS = 8_000;
const LIVE_TURN_TIMEOUT_MS = 30_000;
const CMD_RESULT_TIMEOUT_MS = 15_000;
const AX_REFRESH_TIMEOUT_MS = 1_600;
const LLM_MAX_STEPS = 30;
const LLM_TIMEOUT_MS = 45_000;
const GEMINI_ATTEMPT_TIMEOUT_MS = 12_000;
const MAX_COOLDOWN_WAIT_MS = 8_000;
const DEFAULT_429_COOLDOWN_MS = 60_000;
const DEFAULT_503_COOLDOWN_MS = 30_000;
const DEFAULT_404_COOLDOWN_MS = 300_000;
const WAIT_MIN_MS = 200;

export const GEMINI_FALLBACK_MODELS: readonly string[] = [
  "gemini-3-flash-preview",
  "gemini-3.5-flash-lite",
  "gemini-3.1-flash-lite",
  "gemini-flash-lite-latest",
  "gemini-3.8-flash",
];

// Process-wide per-model rate-limit cooldown timestamps (epoch ms).
const modelCooldownUntil = new Map<string, number>();

export function resetModelCooldowns(): void {
  modelCooldownUntil.clear();
}

export function getModelCooldownUntil(model: string): number {
  return modelCooldownUntil.get(model) ?? 0;
}

export class SkydiveRateLimitError extends Error {
  constructor(message = "Rate limit reached momentarily — try again in a few seconds.") {
    super(message);
    this.name = "SkydiveRateLimitError";
  }
}

export function parseRetryDelayMs(
  retryAfterHeader: string | null,
  bodyText: string,
  fallbackMs: number,
): number {
  const clamp = (ms: number) => Math.max(1_000, Math.min(300_000, Math.round(ms)));
  if (retryAfterHeader) {
    const trimmed = retryAfterHeader.trim();
    const numericSec = Number.parseFloat(trimmed);
    if (Number.isFinite(numericSec) && numericSec > 0) {
      return clamp(numericSec * 1_000);
    }
    const asDate = Date.parse(trimmed);
    if (Number.isFinite(asDate) && asDate > Date.now()) {
      return clamp(asDate - Date.now());
    }
  }
  const jsonDelayMatch = bodyText.match(/"retryDelay"\s*:\s*"(\d+(?:\.\d+)?)s"/i);
  if (jsonDelayMatch) {
    const sec = Number.parseFloat(jsonDelayMatch[1] ?? "");
    if (Number.isFinite(sec) && sec > 0) return clamp(sec * 1_000);
  }
  const textDelayMatch = bodyText.match(/retry\s+in\s+(\d+(?:\.\d+)?)\s*(ms|s)/i);
  if (textDelayMatch) {
    const val = Number.parseFloat(textDelayMatch[1] ?? "");
    const unit = (textDelayMatch[2] ?? "s").toLowerCase();
    if (Number.isFinite(val) && val > 0) {
      return clamp(unit === "ms" ? val : val * 1_000);
    }
  }
  return clamp(fallbackMs);
}
const WAIT_MAX_MS = 5_000;
const MAX_HISTORY_ITEMS = 24;
const MAX_CHAT_HISTORY_ENTRIES = 30;

export interface SkydiveMemoryTurn {
  role: "user" | "assistant";
  text: string;
  ts: number;
}

export interface UserSkydiveMemory {
  turns: SkydiveMemoryTurn[];
  lastTaskSummary: string;
}

const userMemoryStore = new Map<string, UserSkydiveMemory>();
const memoryDbs = new Map<string, Database>();

function getMemoryDb(dbPath: string | undefined): Database | null {
  if (!dbPath) return null;
  let db = memoryDbs.get(dbPath);
  if (!db) {
    db = new Database(dbPath);
    db.run(
      "CREATE TABLE IF NOT EXISTS skydive_memory (user_id TEXT PRIMARY KEY, turns_json TEXT NOT NULL, last_task_summary TEXT NOT NULL DEFAULT '', updated_at INTEGER NOT NULL)",
    );
    memoryDbs.set(dbPath, db);
  }
  return db;
}

function loadUserMemory(userId: string, dbPath?: string): UserSkydiveMemory {
  const cached = userMemoryStore.get(userId);
  if (cached) return cached;
  const db = getMemoryDb(dbPath);
  if (db) {
    try {
      const row = db
        .query("SELECT turns_json, last_task_summary FROM skydive_memory WHERE user_id = ?")
        .get(userId) as { turns_json?: string; last_task_summary?: string } | null;
      if (row?.turns_json) {
        const parsed = JSON.parse(row.turns_json) as SkydiveMemoryTurn[];
        if (Array.isArray(parsed)) {
          const loaded: UserSkydiveMemory = {
            turns: parsed.slice(-MAX_CHAT_HISTORY_ENTRIES),
            lastTaskSummary: typeof row.last_task_summary === "string" ? row.last_task_summary : "",
          };
          userMemoryStore.set(userId, loaded);
          return loaded;
        }
      }
    } catch {
      // Ignore corrupt row and start fresh.
    }
  }
  const fresh: UserSkydiveMemory = { turns: [], lastTaskSummary: "" };
  userMemoryStore.set(userId, fresh);
  return fresh;
}

function saveUserMemory(userId: string, mem: UserSkydiveMemory, dbPath?: string): void {
  userMemoryStore.set(userId, mem);
  const db = getMemoryDb(dbPath);
  if (!db) return;
  try {
    db.run(
      "INSERT INTO skydive_memory (user_id, turns_json, last_task_summary, updated_at) VALUES (?, ?, ?, ?) ON CONFLICT(user_id) DO UPDATE SET turns_json = excluded.turns_json, last_task_summary = excluded.last_task_summary, updated_at = excluded.updated_at",
      [userId, JSON.stringify(mem.turns.slice(-MAX_CHAT_HISTORY_ENTRIES)), mem.lastTaskSummary, Date.now()],
    );
  } catch {
    // Non-fatal persistence failure; in-memory store stays current.
  }
}

export function getUserSkydiveMemory(userId: string, dbPath?: string): UserSkydiveMemory {
  return loadUserMemory(userId, dbPath);
}

export function clearUserSkydiveMemory(userId: string, dbPath?: string): void {
  userMemoryStore.delete(userId);
  const db = getMemoryDb(dbPath);
  if (!db) return;
  try {
    db.run("DELETE FROM skydive_memory WHERE user_id = ?", [userId]);
  } catch {
    // Ignore delete errors.
  }
}

const PHONE_TASK_OR_SCREEN_RE =
  /\b(open|launch|start|close|kill|exit|quit|search|google|look\s+up|click|tap|long[_\s]?click|type|enter|write|press|hit|scroll|swipe|drag|dm|send|message|msg|call|dial|play|navigate|recents|overview|home\s+screen|go\s+home|go\s+back|screenshot|screen|looking\s+at|on\s+my\s+phone|what(?:'s|\s+is)\s+open|switch\s+to|turn\s+(?:on|off)|enable|disable|install|chrome|whatsapp|discord|youtube|instagram|telegram|spotify|gmail|maps|settings|camera|gallery|photos|reddit|twitter|play\s+store|messages|calculator|calendar|clock|alarm|files|voidchat)\b/i;

export function isLikelyPhoneTaskOrScreenQuery(text: string): boolean {
  const trimmed = text.trim();
  if (!trimmed) return false;
  return PHONE_TASK_OR_SCREEN_RE.test(trimmed);
}

export type SkydiveLlmProvider = "gemini" | "anthropic" | "openai" | "openrouter" | "custom";
export type SkydiveBrainProvider = SkydiveLlmProvider | "gemini-live" | "builtin-planner";
export type SkydiveBrainMode = "gemini-live" | "builtin-llm" | "builtin-planner";

export interface SkydiveBrainConfig {
  userId?: string;
  memoryDbPath?: string;
  llmApiKey?: string;
  llmProvider?: SkydiveLlmProvider;
  llmModel?: string;
  llmFallbackModels?: string[];
  llmBaseUrl?: string;
  liveModel?: string;
  liveFallbackModels?: string[];
  fetchImpl?: typeof fetch;
  liveWsFactory?: (url: string) => WebSocket;
}

export interface ResolvedBrainConfig {
  mode: SkydiveBrainMode;
  provider: SkydiveBrainProvider;
  apiKey: string;
  model: string;
  fallbackModels: string[];
  baseUrl: string;
  liveModel: string;
  liveFallbackModels: string[];
  fetchImpl: typeof fetch;
  liveWsFactory: (url: string) => WebSocket;
}

export interface SkydiveBrainSink {
  sendText(payload: string): void;
  sendBinary?(payload: Uint8Array): void;
  close?(code?: number, reason?: string): void;
}

export interface AxElement {
  n: number;
  role: string;
  enabled: boolean;
  x: number;
  y: number;
  w: number;
  h: number;
  title?: string;
  label?: string;
  placeholder?: string;
  id?: string;
  value?: string;
}

export interface CommandResult {
  cmd_id: string;
  ok: boolean;
  at?: number;
  error?: string;
  observed?: Record<string, unknown>;
}

export interface PlannedStep {
  kind: "open" | "search" | "close" | "tap" | "type" | "press" | "scroll" | "wait" | "assist";
  app?: string;
  query?: string;
  target?: string;
  text?: string;
  key?: string;
  direction?: "up" | "down" | "left" | "right";
  durationMs?: number;
  raw: string;
}

export interface LlmPlanDecision {
  thought: string;
  status: string;
  commands: string[];
  done: boolean;
  finalReply: string;
  askUser: string | null;
}

export interface ProviderRequestPayload {
  url: string;
  headers: Record<string, string>;
  body: Record<string, unknown>;
  extractText(json: unknown): string;
}

interface AppAlias {
  display: string;
  packageName: string;
}

const APP_ALIASES: Record<string, AppAlias> = {
  chrome: { display: "Chrome", packageName: "com.android.chrome" },
  "google chrome": { display: "Chrome", packageName: "com.android.chrome" },
  browser: { display: "Chrome", packageName: "com.android.chrome" },
  whatsapp: { display: "WhatsApp", packageName: "com.whatsapp" },
  wa: { display: "WhatsApp", packageName: "com.whatsapp" },
  youtube: { display: "YouTube", packageName: "com.google.android.youtube" },
  yt: { display: "YouTube", packageName: "com.google.android.youtube" },
  settings: { display: "Settings", packageName: "com.android.settings" },
  "system settings": { display: "Settings", packageName: "com.android.settings" },
  camera: { display: "Camera", packageName: "com.android.camera" },
  gallery: { display: "Gallery", packageName: "com.google.android.apps.photos" },
  photos: { display: "Photos", packageName: "com.google.android.apps.photos" },
  maps: { display: "Maps", packageName: "com.google.android.apps.maps" },
  "google maps": { display: "Maps", packageName: "com.google.android.apps.maps" },
  instagram: { display: "Instagram", packageName: "com.instagram.android" },
  insta: { display: "Instagram", packageName: "com.instagram.android" },
  telegram: { display: "Telegram", packageName: "org.telegram.messenger" },
  spotify: { display: "Spotify", packageName: "com.spotify.music" },
  gmail: { display: "Gmail", packageName: "com.google.android.gm" },
  mail: { display: "Gmail", packageName: "com.google.android.gm" },
  "play store": { display: "Play Store", packageName: "com.android.vending" },
  playstore: { display: "Play Store", packageName: "com.android.vending" },
  phone: { display: "Phone", packageName: "com.google.android.dialer" },
  dialer: { display: "Phone", packageName: "com.google.android.dialer" },
  messages: { display: "Messages", packageName: "com.google.android.apps.messaging" },
  sms: { display: "Messages", packageName: "com.google.android.apps.messaging" },
  clock: { display: "Clock", packageName: "com.google.android.deskclock" },
  alarm: { display: "Clock", packageName: "com.google.android.deskclock" },
  calculator: { display: "Calculator", packageName: "com.google.android.calculator" },
  calendar: { display: "Calendar", packageName: "com.google.android.calendar" },
  files: { display: "Files", packageName: "com.google.android.apps.nbu.files" },
  discord: { display: "Discord", packageName: "com.discord" },
  reddit: { display: "Reddit", packageName: "com.reddit.frontpage" },
  twitter: { display: "X", packageName: "com.twitter.android" },
  x: { display: "X", packageName: "com.twitter.android" },
  voidchat: { display: "VoidChat", packageName: "com.auric.voidchat" },
};

const KNOWN_APP_KEYS = Object.keys(APP_ALIASES).sort((a, b) => b.length - a.length);

const ACTION_VERB_RE =
  /^(?:open|launch|start|switch(?:\s+to)?|go(?:\s+to|\s+home|\s+back)?|navigate(?:\s+to)?|search(?:\s+for)?|google|look\s+up|find|show|close|kill|exit|quit|dismiss|tap(?:\s+on)?|click(?:\s+on)?|long[_\s]?click(?:\s+on)?|press|hit|type|enter|write|send|dm|message|msg|reply|call|play|scroll|swipe|wait|home|back|recents|overview)\b/i;

const IMPLICIT_SPLIT_RE =
  /\s+(?=(?:search(?:\s+for)?|google|look\s+up|find|show|close|kill|exit|quit|dismiss|tap(?:\s+on)?|click(?:\s+on)?|long[_\s]?click(?:\s+on)?|press|hit|type|send|dm|message|msg|reply|call|play|scroll|swipe|wait|go\s+home|go\s+back|navigate(?:\s+to)?|open|launch|switch(?:\s+to)?)\b)/i;

const SEARCH_FIELD_ID_HINT_RE =
  /url_bar|search_box|search_src_text|search_bar|search_edit|omnibox|address|location_bar|search_plate|query|q_input/i;

const SEARCH_FIELD_TEXT_HINT_RE =
  /search|type\s+url|web\s+address|ask\s+anything|find|url/i;

const LLM_REQUIRED_HINT =
  "Connect a Gemini / OpenAI / Anthropic / OpenRouter key in Settings to enable full autonomous thinking across apps.";

const DEFAULT_MODELS: Record<SkydiveLlmProvider, string> = {
  gemini: "gemini-3-flash-preview",
  anthropic: "claude-sonnet-4-20250514",
  openai: "gpt-4o",
  openrouter: "google/gemini-2.5-flash",
  custom: "gpt-4o-mini",
};

const AUTONOMOUS_SYSTEM_PROMPT = [
  "You are Void Agent — VoidChat's intelligent conversational assistant AND autonomous Android phone agent (Open Skydive v1, ReAct Vision + AX loop).",
  "Reply with STRICT JSON ONLY (no markdown fences, no prose outside JSON):",
  '{"thought":"short internal reasoning","status":"concise 3-6 word UI status","commands":["..."],"done":false,"finalReply":"","askUser":null}',
  "FIRST decide: is the user chatting/asking a general question, OR asking you to do something on their phone?",
  '- If chatting, greeting, thanking, or asking a general question (e.g. "Hey", "how are you", "what is quantum computing", "tell me a joke"): set "done": true, "commands": [], "status": "Ready", "finalReply": "<crisp, natural, friendly answer>". Take ZERO phone actions!',
  '- If asking you to DO anything on the phone (e.g. "open chrome", "open chrome search who is tony stark close chrome open whatsapp", "open discord and send someone dm hi"): inspect the live JPEG screenshot (with #N badges when present) + AX elements table and autonomously drive real Android actions step-by-step until complete.',
  "Supported commands:",
  '- open "AppName" (e.g. open "Discord", open "Chrome", open "WhatsApp")',
  '- open_url "https://..." (opens URL directly in Chrome/browser)',
  "- click #N  OR  click x y (pixel fallback for Canvas/WebView/icon buttons)",
  "- long_click #N  OR  long_click x y",
  '- type #N "text"  OR  type #N "text" submit (presses IME enter/send right after typing)',
  "- press back|home|enter|recents|search|notifications|backspace|ctrl+a",
  "- scroll up|down|left|right  OR  scroll up|down|left|right x y",
  "- drag x1 y1 x2 y2",
  "- close_app (safely returns home without killing VoidChat)",
  "- wait 800 (server-side pause in ms, 200..5000)",
  "Rules:",
  "- Execute 1 to 3 minimal safe sequential commands per turn (e.g. click then type submit), then observe the updated AX tree + screenshot before deciding the next step.",,
  "- Never invent #N IDs not listed in the current AX elements table. For unlabeled icons/canvas items, use click x y from the screenshot.",
  "- To close another app on Android Recents safely: press recents, read the updated AX tree, and swipe ONLY that app's card column (never VoidChat!). If unsure, use close_app.",
  "- If a previous command returned FAILED, adapt immediately (scroll, try alternate #N, pixel click, press back, or open_url).",
  "- If you receive a STAGNATION WARNING, do NOT repeat the same action.",
  '- If a phone action is genuinely ambiguous (e.g. "send someone dm hi" when multiple chats are shown and no recipient was named), ask concisely via "askUser" after opening the app instead of guessing a stranger!',
  "- Never enter passwords, 2FA codes, or make payments without asking via askUser.",
  "- Set done=true and provide a single crisp finalReply only after verifying on screen that the entire user goal is complete.",
].join("\n");

function nowSec(): number {
  return Date.now() / 1000;
}

function escapeQuoted(value: string): string {
  return value.replace(/\\/g, "\\\\").replace(/"/g, '\\"').replace(/\r?\n/g, " ");
}

function sleepAbortable(ms: number, isAborted: () => boolean): Promise<void> {
  if (ms <= 0 || isAborted()) return Promise.resolve();
  return new Promise((resolve) => {
    const step = 50;
    let remaining = ms;
    const tick = () => {
      if (isAborted() || remaining <= 0) {
        resolve();
        return;
      }
      const wait = Math.min(step, remaining);
      remaining -= wait;
      const timer = setTimeout(tick, wait);
      timer.unref?.();
    };
    tick();
  });
}

function bytesToBase64(bytes: Uint8Array): string {
  return Buffer.from(bytes.buffer, bytes.byteOffset, bytes.byteLength).toString("base64");
}

function encodeMediaFrame(kind: number, tsSeconds: number, seq: number, payload: Uint8Array): Uint8Array {
  const out = new Uint8Array(SKYDIVE_MEDIA_HEADER_BYTES + payload.length);
  const view = new DataView(out.buffer, out.byteOffset, SKYDIVE_MEDIA_HEADER_BYTES);
  view.setUint8(0, kind & 0xff);
  view.setFloat64(1, tsSeconds, false);
  view.setUint32(9, seq >>> 0, false);
  out.set(payload, SKYDIVE_MEDIA_HEADER_BYTES);
  return out;
}

export function wrapPcm16AsWav(
  pcmBytes: Uint8Array,
  sampleRate = SKYDIVE_AUDIO_SAMPLE_RATE,
  channels = 1,
): Uint8Array {
  const bitsPerSample = 16;
  const byteRate = sampleRate * channels * (bitsPerSample / 8);
  const blockAlign = channels * (bitsPerSample / 8);
  const dataSize = pcmBytes.byteLength;
  const out = new Uint8Array(44 + dataSize);
  const view = new DataView(out.buffer, out.byteOffset, 44);
  const writeAscii = (offset: number, s: string) => {
    for (let i = 0; i < s.length; i++) out[offset + i] = s.charCodeAt(i);
  };
  writeAscii(0, "RIFF");
  view.setUint32(4, 36 + dataSize, true);
  writeAscii(8, "WAVE");
  writeAscii(12, "fmt ");
  view.setUint32(16, 16, true);
  view.setUint16(20, 1, true);
  view.setUint16(22, channels, true);
  view.setUint32(24, sampleRate, true);
  view.setUint32(28, byteRate, true);
  view.setUint16(32, blockAlign, true);
  view.setUint16(34, bitsPerSample, true);
  writeAscii(36, "data");
  view.setUint32(40, dataSize, true);
  out.set(pcmBytes, 44);
  return out;
}

function normalizeText(value: string): string {
  return value.toLowerCase().replace(/[^a-z0-9\s]/g, " ").replace(/\s+/g, " ").trim();
}

function normalizeLlmProvider(raw: string | undefined): SkydiveLlmProvider | undefined {
  const value = raw?.trim().toLowerCase();
  if (
    value === "gemini" ||
    value === "anthropic" ||
    value === "openai" ||
    value === "openrouter" ||
    value === "custom"
  ) {
    return value;
  }
  return undefined;
}

function inferProviderFromKey(apiKey: string): SkydiveLlmProvider {
  if (apiKey.startsWith("sk-or-")) return "openrouter";
  if (apiKey.startsWith("sk-ant-")) return "anthropic";
  if (apiKey.startsWith("sk-")) return "openai";
  return "gemini";
}

function sanitizeClientBaseUrl(raw: string | undefined): string {
  const trimmed = raw?.trim() ?? "";
  if (!trimmed) return "";
  try {
    const parsed = new URL(trimmed);
    if (parsed.protocol !== "https:") return "";
    const host = parsed.hostname.toLowerCase();
    if (
      host === "localhost" ||
      host === "127.0.0.1" ||
      host === "::1" ||
      host.startsWith("10.") ||
      host.startsWith("192.168.") ||
      host.startsWith("169.254.") ||
      /^172\.(1[6-9]|2\d|3[01])\./.test(host)
    ) {
      return "";
    }
    return trimmed.replace(/\/+$/, "");
  } catch {
    return "";
  }
}

export function resolveAppDisplayName(raw: string): string {
  const cleaned = raw.trim().replace(/^["']|["']$/g, "");
  if (!cleaned) return "";
  const lower = cleaned.toLowerCase().replace(/\s+/g, " ");
  const alias = APP_ALIASES[lower];
  if (alias) return alias.display;
  if (/^[a-z][a-z0-9_]*(\.[a-z0-9_]+)+$/i.test(cleaned)) {
    return cleaned;
  }
  return cleaned.replace(/\b\w/g, (ch) => ch.toUpperCase());
}

/**
 * Resolves LLM config from explicit overrides (including in-memory per-session
 * BYOK) or server env vars (`SKYDIVE_LLM_API_KEY`, `GEMINI_API_KEY`,
 * `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `OPENROUTER_API_KEY`).
 */
export function resolveBrainConfig(overrides: SkydiveBrainConfig = {}): ResolvedBrainConfig {
  const fetchImpl = overrides.fetchImpl ?? fetch;
  const liveWsFactory = overrides.liveWsFactory ?? ((url: string) => new WebSocket(url));
  const liveModel =
    overrides.liveModel?.trim() ||
    process.env.SKYDIVE_LIVE_MODEL?.trim() ||
    DEFAULT_GEMINI_LIVE_MODEL;

  const explicitKey = overrides.llmApiKey?.trim() ?? "";
  const explicitProvider = normalizeLlmProvider(overrides.llmProvider);
  const explicitModel = overrides.llmModel?.trim() ?? "";
  const explicitBaseUrl = overrides.llmBaseUrl?.trim().replace(/\/+$/, "") ?? "";

  const envSkydiveKey = process.env.SKYDIVE_LLM_API_KEY?.trim() ?? "";
  const envSkydiveProvider = normalizeLlmProvider(process.env.SKYDIVE_LLM_PROVIDER);
  const envSkydiveModel = process.env.SKYDIVE_LLM_MODEL?.trim() ?? "";
  const envSkydiveBaseUrl = process.env.SKYDIVE_LLM_BASE_URL?.trim().replace(/\/+$/, "") ?? "";

  const envGeminiKey = process.env.GEMINI_API_KEY?.trim() ?? "";
  const envAnthropicKey = process.env.ANTHROPIC_API_KEY?.trim() ?? "";
  const envOpenAiKey = process.env.OPENAI_API_KEY?.trim() ?? "";
  const envOpenRouterKey = process.env.OPENROUTER_API_KEY?.trim() ?? "";

  let apiKey = "";
  let provider: SkydiveLlmProvider | null = null;
  let baseUrl = explicitBaseUrl || envSkydiveBaseUrl;

  if (explicitKey) {
    apiKey = explicitKey;
    provider = explicitProvider ?? inferProviderFromKey(explicitKey);
  } else if (envSkydiveKey) {
    apiKey = envSkydiveKey;
    provider = envSkydiveProvider ?? inferProviderFromKey(envSkydiveKey);
  } else if (envGeminiKey) {
    apiKey = envGeminiKey;
    provider = "gemini";
    baseUrl = explicitBaseUrl;
  } else if (envAnthropicKey) {
    apiKey = envAnthropicKey;
    provider = "anthropic";
    baseUrl = explicitBaseUrl;
  } else if (envOpenAiKey) {
    apiKey = envOpenAiKey;
    provider = "openai";
    baseUrl = explicitBaseUrl;
  } else if (envOpenRouterKey) {
    apiKey = envOpenRouterKey;
    provider = "openrouter";
    baseUrl = explicitBaseUrl;
  }

  const liveEnvFallbacks = (process.env.SKYDIVE_LIVE_FALLBACK_MODELS ?? "")
    .split(",")
    .map((m) => m.trim())
    .filter(Boolean);
  const rawLiveFallbacks =
    overrides.liveFallbackModels && overrides.liveFallbackModels.length > 0
      ? overrides.liveFallbackModels
      : liveEnvFallbacks.length > 0
        ? liveEnvFallbacks
        : [...GEMINI_LIVE_FALLBACK_MODELS];
  const normalizedLiveModel = liveModel.startsWith("models/") ? liveModel : `models/${liveModel}`;
  const liveFallbackModels = Array.from(
    new Set(
      [normalizedLiveModel, ...rawLiveFallbacks]
        .filter(Boolean)
        .map((m) => (m.startsWith("models/") ? m : `models/${m}`)),
    ),
  );

  if (!apiKey || !provider) {
    return {
      mode: "builtin-planner",
      provider: "builtin-planner",
      apiKey: "",
      model: "deterministic-v1",
      fallbackModels: [],
      baseUrl: "",
      liveModel: normalizedLiveModel,
      liveFallbackModels: [],
      fetchImpl,
      liveWsFactory,
    };
  }

  // Gemini runs exclusively over Gemini Live (`BidiGenerateContent` WebSocket).
  if (provider === "gemini") {
    return {
      mode: "gemini-live",
      provider: "gemini-live",
      apiKey,
      model: normalizedLiveModel,
      fallbackModels: [],
      baseUrl,
      liveModel: normalizedLiveModel,
      liveFallbackModels,
      fetchImpl,
      liveWsFactory,
    };
  }

  const model = explicitModel || envSkydiveModel || DEFAULT_MODELS[provider];
  const envFallbacks = (process.env.SKYDIVE_LLM_FALLBACK_MODELS ?? "")
    .split(",")
    .map((m) => m.trim())
    .filter(Boolean);
  const baseFallbacks =
    overrides.llmFallbackModels && overrides.llmFallbackModels.length > 0
      ? overrides.llmFallbackModels
      : envFallbacks;
  const fallbackModels = Array.from(new Set([model, ...baseFallbacks].filter(Boolean)));

  return {
    mode: "builtin-llm",
    provider,
    apiKey,
    model,
    fallbackModels,
    baseUrl,
    liveModel: normalizedLiveModel,
    liveFallbackModels: [],
    fetchImpl,
    liveWsFactory,
  };
}

/**
 * Pure request builder for Gemini, Anthropic, OpenAI, OpenRouter, and custom
 * OpenAI-compatible vision endpoints.
 */
export function buildProviderRequest(params: {
  provider: SkydiveLlmProvider;
  apiKey: string;
  model: string;
  baseUrl?: string;
  systemPrompt: string;
  userText: string;
  jpegBase64?: string | null;
  audioWavBase64?: string | null;
}): ProviderRequestPayload {
  const { provider, apiKey, model, systemPrompt, userText, jpegBase64, audioWavBase64 } = params;
  const trimmedBase = params.baseUrl?.trim().replace(/\/+$/, "") ?? "";

  if (provider === "gemini") {
    const parts: Array<Record<string, unknown>> = [{ text: `${systemPrompt}\n\n${userText}` }];
    if (jpegBase64) {
      parts.push({
        inlineData: {
          mimeType: "image/jpeg",
          data: jpegBase64,
        },
      });
    }
    if (audioWavBase64) {
      parts.push({
        inlineData: {
          mimeType: "audio/wav",
          data: audioWavBase64,
        },
      });
    }
    const base = trimmedBase || "https://generativelanguage.googleapis.com";
    const isVertex = base.includes("aiplatform.googleapis.com");
    const path = isVertex
      ? `/v1/publishers/google/models/${encodeURIComponent(model)}:generateContent?key=${encodeURIComponent(apiKey)}`
      : `/v1beta/models/${encodeURIComponent(model)}:generateContent?key=${encodeURIComponent(apiKey)}`;
    return {
      url: `${base}${path}`,
      headers: { "Content-Type": "application/json" },
      body: {
        contents: [{ role: "user", parts }],
        generationConfig: {
          responseMimeType: "application/json",
          temperature: 0.1,
        },
      },
      extractText(json: unknown): string {
        const obj = json as {
          candidates?: Array<{ content?: { parts?: Array<{ text?: string }> } }>;
        };
        return obj?.candidates?.[0]?.content?.parts?.[0]?.text ?? "";
      },
    };
  }

  if (provider === "anthropic") {
    const content: Array<Record<string, unknown>> = [];
    if (jpegBase64) {
      content.push({
        type: "image",
        source: {
          type: "base64",
          media_type: "image/jpeg",
          data: jpegBase64,
        },
      });
    }
    content.push({ type: "text", text: userText });
    const base = trimmedBase || "https://api.anthropic.com";
    return {
      url: `${base}/v1/messages`,
      headers: {
        "Content-Type": "application/json",
        "x-api-key": apiKey,
        "anthropic-version": "2023-06-01",
      },
      body: {
        model,
        max_tokens: 1024,
        temperature: 0.1,
        system: systemPrompt,
        messages: [{ role: "user", content }],
      },
      extractText(json: unknown): string {
        const obj = json as {
          content?: Array<{ type?: string; text?: string }>;
        };
        const block = obj?.content?.find((b) => b.type === "text" && typeof b.text === "string");
        return block?.text ?? "";
      },
    };
  }

  // OpenAI, OpenRouter, or custom OpenAI-compatible chat completions.
  const userContent: Array<Record<string, unknown>> = [{ type: "text", text: userText }];
  if (jpegBase64) {
    userContent.push({
      type: "image_url",
      image_url: { url: `data:image/jpeg;base64,${jpegBase64}` },
    });
  }

  const defaultBase =
    provider === "openrouter" ? "https://openrouter.ai/api/v1" : "https://api.openai.com/v1";
  const base = trimmedBase || defaultBase;
  const headers: Record<string, string> = {
    "Content-Type": "application/json",
    Authorization: `Bearer ${apiKey}`,
  };
  if (provider === "openrouter") {
    headers["HTTP-Referer"] = "https://github.com/Auric-Team/VoidChat";
    headers["X-Title"] = "VoidChat Skydive";
  }

  return {
    url: base.endsWith("/chat/completions") ? base : `${base}/chat/completions`,
    headers,
    body: {
      model,
      temperature: 0.1,
      response_format: { type: "json_object" },
      messages: [
        { role: "system", content: systemPrompt },
        { role: "user", content: userContent },
      ],
    },
    extractText(json: unknown): string {
      const obj = json as {
        choices?: Array<{ message?: { content?: string | Array<{ text?: string }> } }>;
      };
      const content = obj?.choices?.[0]?.message?.content;
      if (typeof content === "string") return content;
      if (Array.isArray(content)) {
        return content.map((part) => (typeof part.text === "string" ? part.text : "")).join("");
      }
      return "";
    },
  };
}

function splitCompoundGoal(goal: string): string[] {
  const trimmed = goal.trim();
  if (!trimmed) return [];

  const coarse = trimmed
    .split(/\s*(?:,|;|\r?\n|\band\s+then\b|\bafter\s+that\b|\bthen\b)\s*/i)
    .map((part) => part.trim())
    .filter(Boolean);

  // Split on "and <verb>" while preserving phrases like "peanut butter and jelly".
  const withAndSplit: string[] = [];
  for (const part of coarse) {
    const pieces = part.split(/\s+\band\b\s+/i);
    let current = pieces[0] ?? "";
    for (let i = 1; i < pieces.length; i++) {
      const next = (pieces[i] ?? "").trim();
      if (ACTION_VERB_RE.test(next)) {
        if (current.trim()) withAndSplit.push(current.trim());
        current = next;
      } else if (next) {
        current = `${current} and ${next}`;
      }
    }
    if (current.trim()) withAndSplit.push(current.trim());
  }

  // Handle implicit chaining without conjunctions (e.g. "open discord send dm to someone").
  const finalParts: string[] = [];
  for (const part of withAndSplit) {
    const openMatch = part.match(/^(?:open|launch|start|switch\s+to|go\s+to)\s+(.+)$/i);
    if (openMatch) {
      const tail = (openMatch[1] ?? "").trim();
      const splitIdx = tail.search(IMPLICIT_SPLIT_RE);
      if (splitIdx > 0) {
        const appPart = tail.slice(0, splitIdx).trim();
        const restPart = tail.slice(splitIdx).trim();
        const appLower = appPart.toLowerCase();
        const isKnown = KNOWN_APP_KEYS.includes(appLower);
        if (isKnown || appPart.split(/\s+/).length <= 2) {
          finalParts.push(`open ${appPart}`);
          finalParts.push(...splitCompoundGoal(restPart));
          continue;
        }
      }
    }

    // Handle bare known app prefix followed by an action verb (e.g. "discord send dm hi").
    const bareMatch = KNOWN_APP_KEYS.find((key) => {
      const lower = part.toLowerCase();
      return lower.startsWith(`${key} `) && ACTION_VERB_RE.test(part.slice(key.length).trim());
    });
    if (bareMatch) {
      const appPart = part.slice(0, bareMatch.length).trim();
      const restPart = part.slice(bareMatch.length).trim();
      finalParts.push(`open ${appPart}`);
      finalParts.push(...splitCompoundGoal(restPart));
      continue;
    }

    finalParts.push(part);
  }

  return finalParts.filter(Boolean);
}

/**
 * Parses a natural-language goal (single or compound) into sequential
 * actionable steps suitable for the Open Skydive v1 command set.
 */
export function parseIntentSteps(goal: string): PlannedStep[] {
  const parts = splitCompoundGoal(goal);
  const steps: PlannedStep[] = [];

  for (const raw of parts) {
    const cleaned = raw.trim().replace(/[.!?]+$/g, "").trim();
    if (!cleaned) continue;

    const waitMatch = cleaned.match(/^wait(?:\s+for)?\s+(\d+(?:\.\d+)?)\s*(ms|s|sec|secs|seconds?)?$/i);
    if (waitMatch) {
      const num = Number.parseFloat(waitMatch[1] ?? "1");
      const unit = (waitMatch[2] ?? "s").toLowerCase();
      const ms = unit === "ms" ? num : num * 1000;
      steps.push({
        kind: "wait",
        durationMs: Math.max(WAIT_MIN_MS, Math.min(WAIT_MAX_MS, Math.round(ms))),
        raw: cleaned,
      });
      continue;
    }

    if (/^(?:go\s+)?home(?:\s+screen)?$/i.test(cleaned)) {
      steps.push({ kind: "press", key: "home", raw: cleaned });
      continue;
    }
    if (/^(?:go\s+)?back$/i.test(cleaned)) {
      steps.push({ kind: "press", key: "back", raw: cleaned });
      continue;
    }
    if (/^(?:open\s+)?(?:recents|overview|app\s+switcher)$/i.test(cleaned)) {
      steps.push({ kind: "press", key: "recents", raw: cleaned });
      continue;
    }

    const closeMatch = cleaned.match(/^(?:close|kill|exit|quit|dismiss)(?:\s+(?:the\s+)?(.+?))?(?:\s+app)?$/i);
    if (closeMatch) {
      const appRaw = (closeMatch[1] ?? "").trim();
      const app =
        appRaw && !/^(?:it|this|app|current\s+app)$/i.test(appRaw)
          ? resolveAppDisplayName(appRaw)
          : undefined;
      steps.push({ kind: "close", app, raw: cleaned });
      continue;
    }

    const scrollMatch = cleaned.match(/^(?:scroll|swipe)\s+(up|down|left|right)\b/i);
    if (scrollMatch) {
      steps.push({
        kind: "scroll",
        direction: (scrollMatch[1] ?? "down").toLowerCase() as "up" | "down" | "left" | "right",
        raw: cleaned,
      });
      continue;
    }

    const searchMatch = cleaned.match(
      /^(?:search(?:\s+(?:for|on\s+\w+))?|google|look\s+up|find\s+(?:out\s+)?(?:about\s+)?)\s+(.+)$/i,
    );
    if (searchMatch) {
      const query = (searchMatch[1] ?? "").trim().replace(/^["']|["']$/g, "");
      if (query) {
        steps.push({ kind: "search", query, raw: cleaned });
        continue;
      }
    }

    const openMatch = cleaned.match(/^(?:open|launch|start|switch\s+to|go\s+to)\s+(?:the\s+)?(.+?)(?:\s+app)?$/i);
    if (openMatch) {
      const appName = resolveAppDisplayName((openMatch[1] ?? "").trim());
      if (appName) {
        steps.push({ kind: "open", app: appName, raw: cleaned });
        continue;
      }
    }

    const pressMatch = cleaned.match(/^(?:press|hit)\s+(?:the\s+)?(.+?)(?:\s+key|\s+button)?$/i);
    if (pressMatch) {
      const rawKey = (pressMatch[1] ?? "").trim().toLowerCase().replace(/\s+/g, "_");
      const key =
        rawKey === "return" || rawKey === "submit" || rawKey === "go" || rawKey === "done"
          ? "enter"
          : rawKey === "esc" || rawKey === "escape"
            ? "back"
            : rawKey;
      steps.push({ kind: "press", key, raw: cleaned });
      continue;
    }

    const typeMatch = cleaned.match(/^(?:type|enter|write)\s+(.+)$/i);
    if (typeMatch) {
      const text = (typeMatch[1] ?? "").trim().replace(/^["']|["']$/g, "");
      if (text) {
        steps.push({ kind: "type", text, raw: cleaned });
        continue;
      }
    }

    const tapMatch = cleaned.match(/^(?:tap|click)(?:\s+on)?\s+(?:the\s+)?(.+?)(?:\s+button)?$/i);
    if (tapMatch) {
      const target = (tapMatch[1] ?? "").trim().replace(/^["']|["']$/g, "");
      if (target) {
        steps.push({ kind: "tap", target, raw: cleaned });
        continue;
      }
    }

    if (/^(?:send|dm|message|msg|reply|call|play|show|navigate|find)\b/i.test(cleaned)) {
      steps.push({ kind: "assist", raw: cleaned });
      continue;
    }

    const alias = APP_ALIASES[cleaned.toLowerCase()];
    if (alias) {
      steps.push({ kind: "open", app: alias.display, raw: cleaned });
      continue;
    }

    steps.push({ kind: "tap", target: cleaned, raw: cleaned });
  }

  return steps;
}

function elementTextCandidates(el: AxElement): string[] {
  return [el.title, el.label, el.placeholder, el.value, el.id].filter(
    (s): s is string => typeof s === "string" && s.trim().length > 0,
  );
}

export function computeAxSignature(app: string | null, elements: AxElement[]): string {
  const sample = elements
    .slice(0, 30)
    .map((e) => `${e.n}:${e.role}:${e.title ?? e.label ?? e.placeholder ?? ""}:${e.x},${e.y},${e.w}x${e.h}`)
    .join("|");
  return `${app ?? ""}#${elements.length}#${sample}`;
}

export function findSearchInputElement(elements: AxElement[]): AxElement | null {
  let best: AxElement | null = null;
  let bestScore = 0;

  for (const el of elements) {
    if (!el.enabled) continue;
    const role = el.role.toLowerCase();
    const id = (el.id ?? "").toLowerCase();
    const combinedText = [el.title, el.label, el.placeholder, el.value].filter(Boolean).join(" ");

    let score = 0;
    if (role === "field" || role === "input" || role === "textbox" || role === "searchbox") {
      score += 40;
    }
    if (SEARCH_FIELD_ID_HINT_RE.test(id)) {
      score += 55;
    }
    if (SEARCH_FIELD_TEXT_HINT_RE.test(combinedText)) {
      score += 35;
    }
    if (/url_bar|search_src_text/i.test(id)) {
      score += 20;
    }
    if (el.y >= 0 && el.y < 1200) {
      score += 5;
    }

    if (score > bestScore && score >= 40) {
      best = el;
      bestScore = score;
    }
  }

  return best;
}

export function findSearchTriggerElement(elements: AxElement[]): AxElement | null {
  for (const el of elements) {
    if (!el.enabled) continue;
    const id = (el.id ?? "").toLowerCase();
    const text = normalizeText(elementTextCandidates(el).join(" "));
    if (
      SEARCH_FIELD_ID_HINT_RE.test(id) ||
      text === "search" ||
      text.includes("search or type") ||
      text.includes("search google") ||
      text.includes("type web address")
    ) {
      return el;
    }
  }
  return null;
}

export function findElementByTarget(elements: AxElement[], target: string): AxElement | null {
  const normTarget = normalizeText(target);
  if (!normTarget) return null;
  const targetTokens = normTarget.split(" ").filter(Boolean);

  let best: AxElement | null = null;
  let bestScore = 0;

  for (const el of elements) {
    if (!el.enabled) continue;
    const candidates = elementTextCandidates(el);
    let score = 0;

    for (const raw of candidates) {
      const norm = normalizeText(raw);
      if (!norm) continue;
      if (norm === normTarget) {
        score = Math.max(score, 100);
      } else if (norm.startsWith(normTarget) || normTarget.startsWith(norm)) {
        score = Math.max(score, 75);
      } else if (norm.includes(normTarget)) {
        score = Math.max(score, 60);
      } else {
        const elTokens = new Set(norm.split(" ").filter(Boolean));
        const overlap = targetTokens.filter((t) => elTokens.has(t)).length;
        if (overlap > 0) {
          score = Math.max(score, Math.round((overlap / targetTokens.length) * 50));
        }
      }
    }

    if (score > bestScore) {
      best = el;
      bestScore = score;
    }
  }

  return bestScore >= 40 ? best : null;
}

/**
 * Locates the target app card/label in Android Recents while strictly
 * excluding VoidChat itself so closing another app never kills VoidChat.
 */
export function findRecentsCardElement(
  elements: AxElement[],
  targetApp: string,
  frameWidth = 1080,
  frameHeight = 2400,
): AxElement | null {
  const normTarget = normalizeText(targetApp);
  if (!normTarget || normTarget.includes("voidchat")) return null;
  const aliasPkg = APP_ALIASES[normTarget]?.packageName?.toLowerCase();
  const targetTokens = normTarget.split(" ").filter(Boolean);

  let best: AxElement | null = null;
  let bestScore = 0;

  for (const el of elements) {
    if (el.w < 20 || el.h < 20) continue;
    const cx = el.x + el.w / 2;
    const cy = el.y + el.h / 2;
    if (cx < 0 || cx > frameWidth || cy < 0 || cy > frameHeight) continue;

    const candidates = elementTextCandidates(el);
    if (candidates.length === 0) continue;

    const combinedRaw = candidates.join(" ").toLowerCase();
    if (combinedRaw.includes("voidchat") || combinedRaw.includes("com.auric.voidchat")) {
      continue;
    }

    let score = 0;
    for (const raw of candidates) {
      const lower = raw.toLowerCase();
      if (aliasPkg && lower.includes(aliasPkg)) {
        score = Math.max(score, 95);
        continue;
      }
      const norm = normalizeText(raw);
      if (!norm) continue;
      if (norm === normTarget) {
        score = Math.max(score, 100);
      } else if (norm.includes(normTarget)) {
        score = Math.max(score, 80);
      } else if (targetTokens.length > 0 && targetTokens.every((t) => norm.includes(t))) {
        score = Math.max(score, 65);
      }
    }

    if (score > bestScore || (score === bestScore && score > 0 && best && el.w * el.h > best.w * best.h)) {
      best = el;
      bestScore = score;
    }
  }

  return bestScore >= 65 ? best : null;
}

export function formatAxTable(
  elements: AxElement[],
  meta?: { app?: string | null; pkg?: string | null; width?: number; height?: number },
): string {
  const header = meta
    ? `APP: ${meta.app || "unknown"}${meta.pkg ? ` (${meta.pkg})` : ""} | SCREEN: ${meta.width ?? 1080}x${meta.height ?? 2400}\n`
    : "";
  if (elements.length === 0) return `${header}(no accessibility elements)`;
  const rows = elements
    .slice(0, 65)
    .map((el) => {
      const label = elementTextCandidates(el).slice(0, 1)[0] ?? "";
      const cx = Math.round(el.x + el.w / 2);
      const cy = Math.round(el.y + el.h / 2);
      const role = el.role.toLowerCase();
      const editableTag =
        role === "field" || role === "input" || role === "textbox" || role === "searchbox"
          ? " editable"
          : "";
      return `#${el.n} [${el.role}] "${label.slice(0, 48)}" (${cx},${cy})${editableTag}`;
    })
    .join("\n");
  return `${header}${rows}`;
}

function extractFirstJsonObject(raw: string): Record<string, unknown> | null {
  const trimmed = raw.trim();
  try {
    const parsed = JSON.parse(trimmed);
    if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
      return parsed as Record<string, unknown>;
    }
  } catch {
    // Extract embedded JSON object if wrapped in markdown fences or prose.
  }

  const start = trimmed.indexOf("{");
  const end = trimmed.lastIndexOf("}");
  if (start === -1 || end <= start) return null;
  try {
    const parsed = JSON.parse(trimmed.slice(start, end + 1));
    if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
      return parsed as Record<string, unknown>;
    }
  } catch {
    return null;
  }
  return null;
}

function parseWaitCommandMs(line: string): number | null {
  const match = line.trim().match(/^wait(?:\s+(\d+(?:\.\d+)?)\s*(ms|s)?)?$/i);
  if (!match) return null;
  const num = Number.parseFloat(match[1] ?? "800");
  const unit = (match[2] ?? "ms").toLowerCase();
  const ms = unit === "s" ? num * 1000 : num;
  return Math.max(WAIT_MIN_MS, Math.min(WAIT_MAX_MS, Math.round(ms)));
}

/**
 * In-process Open Skydive v1 Brain session.
 * - Uses the autonomous 30-step Multimodal Vision + AX-Tree ReAct loop when
 *   any LLM API key is configured (via server env or in-memory per-session BYOK).
 * - Falls back cleanly to the deterministic compound intent + AX-tree planner
 *   when zero LLM key is configured.
 */
export class SkydiveBrainSession {
  private readonly sink: SkydiveBrainSink;
  private readonly baseOverrides: SkydiveBrainConfig;
  private readonly userId: string;
  private readonly memoryDbPath?: string;
  private activeConfig: ResolvedBrainConfig;
  private readonly sessionId: string;

  private mode: "dry-run" | "guide" | "drive" = "drive";
  private displayWidth = 1080;
  private displayHeight = 2400;
  private memory = "";

  private latestElements: AxElement[] = [];
  private latestTable = "";
  private latestFrameSeq = 0;
  private latestFrameW = 1080;
  private latestFrameH = 2400;
  private latestApp: string | null = null;
  private latestPackage: string | null = null;
  private lastOpenedApp: string | null = null;
  private latestJpeg: Uint8Array | null = null;

  private msgSeq = 0;
  private cmdSeq = 0;
  private turnSeq = 0;
  private taskSeq = 0;
  private querySeq = 0;

  private runGeneration = 0;
  private closed = false;
  private activeTaskId: string | null = null;
  private activeTaskTitle = "";

  private readonly pendingCmdResolvers = new Map<string, (res: CommandResult) => void>();
  private axWaiters: Array<() => void> = [];
  private liveUserTranscriptBuf = "";
  private liveAssistantTranscriptBuf = "";

  private recordedAudioChunks: Uint8Array[] = [];
  private recordedAudioBytes = 0;
  private voiceOutSeq = 0;
  private liveWs: WebSocket | null = null;
  private liveReady = false;
  private liveVoiceActive = false;
  private liveCurrentModel = "";
  private liveSetupPromise: Promise<void> | null = null;
  private livePendingPcm: string[] = [];
  private activeLiveTurn: {
    gen: number;
    taskId: string;
    goal: string;
    steps: number;
    transcript: string;
    history: string[];
    recentSignatures: string[];
    resolve: () => void;
    reject: (err: Error) => void;
    timer: ReturnType<typeof setTimeout> | null;
  } | null = null;

  constructor(sink: SkydiveBrainSink, configOverrides: SkydiveBrainConfig = {}) {
    this.sink = sink;
    this.baseOverrides = configOverrides;
    this.memoryDbPath = configOverrides.memoryDbPath;
    this.activeConfig = resolveBrainConfig(configOverrides);
    this.sessionId = `vc_brain_${Date.now().toString(36)}_${Math.random().toString(36).slice(2, 7)}`;
    this.userId = configOverrides.userId?.trim() || `anon_${this.sessionId}`;
    loadUserMemory(this.userId, this.memoryDbPath);
  }

  get modeLabel(): SkydiveBrainMode {
    return this.activeConfig.mode;
  }

  get providerLabel(): SkydiveBrainProvider {
    return this.activeConfig.provider;
  }

  handleMessage(raw: string | Buffer | Uint8Array): void {
    if (this.closed) return;

    if (typeof raw !== "string") {
      const bytes = raw instanceof Uint8Array ? raw : new Uint8Array(raw);
      if (bytes.length > SKYDIVE_MEDIA_HEADER_BYTES && bytes[0] === SKYDIVE_MEDIA_SCREEN_FRAME) {
        this.latestJpeg = new Uint8Array(bytes.subarray(SKYDIVE_MEDIA_HEADER_BYTES));
      } else if (bytes.length > SKYDIVE_MEDIA_HEADER_BYTES && bytes[0] === SKYDIVE_MEDIA_AUDIO_IN) {
        this.handleAudioChunk(new Uint8Array(bytes.subarray(SKYDIVE_MEDIA_HEADER_BYTES)));
      }
      return;
    }

    let envelope: { type?: string; data?: Record<string, unknown> };
    try {
      const parsed = JSON.parse(raw);
      if (!parsed || typeof parsed !== "object") return;
      envelope = parsed as { type?: string; data?: Record<string, unknown> };
    } catch {
      this.sendError("bad_json", "Invalid JSON envelope");
      return;
    }

    const type = envelope.type ?? "";
    const data = (
      envelope.data && typeof envelope.data === "object" ? envelope.data : {}
    ) as Record<string, unknown>;

    switch (type) {
      case "session.create":
        this.onSessionCreate(data);
        break;
      case "memory.set":
        this.memory = typeof data.text === "string" ? data.text.slice(0, 2000) : "";
        break;
      case "memory.clear":
        this.clearMemory();
        break;
      case "media.frame.meta":
        this.onFrameMeta(data);
        break;
      case "ax.elements":
      case "ax.result":
        this.onAxElements(data);
        break;
      case "computer.command.results":
        this.onCommandResults(data);
        break;
      case "computer.input.nack":
        this.cancelActiveRun("Stopped by user");
        break;
      case "task.cancel":
      case "task.stop":
        this.cancelActiveRun("Task cancelled");
        break;
      case "input.text.append": {
        const text = typeof data.text === "string" ? data.text.trim() : "";
        if (text) {
          void this.runGoal(text);
        }
        break;
      }
      case "input.audio.end":
        this.handleAudioEnd();
        break;
      case "live.stop":
        this.stopLiveSession();
        break;
      case "live.start":
        this.startLiveSession();
        break;
      case "confirm.reply":
        break;
      default:
        break;
    }
  }

  close(): void {
    if (this.closed) return;
    this.closed = true;
    this.runGeneration += 1;
    this.stopLiveSession(false);
    this.recordedAudioChunks = [];
    this.recordedAudioBytes = 0;
    this.resolveAllWaiters();
  }

  private pushChatHistory(role: "user" | "assistant", text: string): void {
    const clean = text.trim();
    if (!clean) return;
    const mem = loadUserMemory(this.userId, this.memoryDbPath);
    mem.turns.push({ role, text: clean.slice(0, 1200), ts: Date.now() });
    if (mem.turns.length > MAX_CHAT_HISTORY_ENTRIES) {
      mem.turns.splice(0, mem.turns.length - MAX_CHAT_HISTORY_ENTRIES);
    }
    saveUserMemory(this.userId, mem, this.memoryDbPath);
  }

  private setLastTaskSummary(summary: string): void {
    const clean = summary.trim();
    if (!clean) return;
    const mem = loadUserMemory(this.userId, this.memoryDbPath);
    mem.lastTaskSummary = clean.slice(0, 500);
    saveUserMemory(this.userId, mem, this.memoryDbPath);
  }

  private clearMemory(): void {
    clearUserSkydiveMemory(this.userId, this.memoryDbPath);
    this.liveUserTranscriptBuf = "";
    this.liveAssistantTranscriptBuf = "";
    this.memory = "";
    // Force fresh Gemini Live setup on next turn so prior memory leaves systemInstruction.
    this.teardownLiveWs();
  }

  private formatChatHistory(): string {
    const mem = loadUserMemory(this.userId, this.memoryDbPath);
    if (mem.turns.length === 0) return "(none)";
    return mem.turns
      .map((m) => `${m.role === "user" ? "User" : "Void Agent"}: ${m.text}`)
      .join("\n");
  }

  private handleAudioChunk(pcm: Uint8Array): void {
    if (pcm.byteLength === 0) return;
    if (this.activeConfig.mode === "gemini-live" && this.liveVoiceActive) {
      const b64 = bytesToBase64(pcm);
      if (this.liveWs && this.liveReady && this.liveWs.readyState === WebSocket.OPEN) {
        try {
          this.liveWs.send(
            JSON.stringify({
              realtimeInput: {
                mediaChunks: [
                  { mimeType: `audio/pcm;rate=${SKYDIVE_AUDIO_SAMPLE_RATE}`, data: b64 },
                ],
              },
            }),
          );
        } catch {
          this.stopLiveSession(true, "Gemini Live send failed");
        }
      } else if (this.livePendingPcm.length < 40) {
        this.livePendingPcm.push(b64);
      }
      return;
    }

    if (this.recordedAudioBytes + pcm.byteLength <= MAX_RECORDED_AUDIO_BYTES) {
      this.recordedAudioChunks.push(pcm);
      this.recordedAudioBytes += pcm.byteLength;
    }
  }

  private handleAudioEnd(): void {
    if (this.liveVoiceActive && this.liveWs) {
      if (this.liveReady && this.liveWs.readyState === WebSocket.OPEN) {
        try {
          this.liveWs.send(JSON.stringify({ realtimeInput: { audioStreamEnd: true } }));
        } catch {
          this.stopLiveSession(true, "Gemini Live send failed");
        }
      }
      return;
    }

    if (this.recordedAudioChunks.length === 0) return;
    const merged = new Uint8Array(this.recordedAudioBytes);
    let offset = 0;
    for (const chunk of this.recordedAudioChunks) {
      merged.set(chunk, offset);
      offset += chunk.byteLength;
    }
    this.recordedAudioChunks = [];
    this.recordedAudioBytes = 0;

    if (this.activeConfig.mode === "gemini-live") {
      // Stream recorded PCM16 directly into Gemini Live WS (zero REST calls).
      void this.runGeminiLiveAudioTurn(merged);
      return;
    }

    this.sendSay("Voice commands need Gemini Live configured on the server or in Settings.");
  }

  private buildLiveSystemInstruction(): string {
    const mem = loadUserMemory(this.userId, this.memoryDbPath);
    const historyBlock =
      mem.turns.length > 0 ? `\n\nRECENT CONVERSATION MEMORY:\n${this.formatChatHistory()}` : "";
    const lastTaskBlock = mem.lastTaskSummary
      ? `\n\nLAST TASK SUMMARY:\n${mem.lastTaskSummary}`
      : "";
    const memoryBlock = this.memory ? `\n\nUSER NOTES:\n${this.memory}` : "";
    return (
      "You are Void Agent — VoidChat's intelligent conversational AI and autonomous Android phone assistant. " +
      "FIRST decide: if the user is just chatting, greeting, thanking, or asking a general question (e.g. 'Hey', 'how are you', 'what is quantum computing'), reply naturally and concisely in 1-2 sentences with ZERO tool calls. " +
      "If the user wants to control their phone (e.g. 'open flipcart', 'open chrome search who is tony stark close chrome open whatsapp', 'open discord and send someone dm hi'), immediately call run_android_commands (autocorrect typos like flipcart -> Flipkart). " +
      "Execute 1-3 safe sequential commands per tool call: open \"AppName\", open_url \"https://...\", click #N or click x y, long_click #N or long_click x y, type #N \"text\" [submit], press back|home|enter|recents|search|notifications|backspace, scroll up|down|left|right, drag x1 y1 x2 y2, close_app, wait <ms>. " +
      "Prefer `type #N \"query\" submit` for search bars & message boxes. " +
      "ALWAYS verify the post-action screen state (AX tree + screenshot) returned by toolResponse before declaring done — never assume a search or sent message succeeded without seeing the result! " +
      "Never invent #N IDs not in the AX elements table. For unlabeled icons/canvas items use click x y from the screenshot. " +
      "To close another app on Android Recents safely: press recents, inspect the returned AX elements, and swipe ONLY that app's card column (never VoidChat!). If unsure, use close_app. " +
      "If a command fails or you receive a STAGNATION WARNING, adapt immediately. " +
      "If a phone action is genuinely ambiguous (e.g. multiple chats shown with no recipient named), call ask_user with a short question instead of guessing. " +
      "Never enter passwords, 2FA codes, or make payments without calling ask_user first." +
      memoryBlock +
      lastTaskBlock +
      historyBlock
    );
  }

  private async ensureLiveSocket(
    isAborted: () => boolean = () => this.closed,
    preferredModel?: string,
  ): Promise<WebSocket> {
    if (this.liveWs && this.liveReady && this.liveWs.readyState === WebSocket.OPEN) {
      return this.liveWs;
    }
    if (this.liveSetupPromise) {
      await this.liveSetupPromise;
      if (this.liveWs && this.liveReady && this.liveWs.readyState === WebSocket.OPEN) {
        return this.liveWs;
      }
    }

    const chain =
      this.activeConfig.liveFallbackModels.length > 0
        ? this.activeConfig.liveFallbackModels
        : [this.activeConfig.liveModel];
    const now = Date.now();
    const candidates = preferredModel
      ? [preferredModel]
      : chain.filter((m) => (modelCooldownUntil.get(m) ?? 0) <= now);
    const modelsToTry = candidates.length > 0 ? candidates : chain;

    let lastErr: Error | null = null;
    for (const model of modelsToTry) {
      if (isAborted()) throw new Error("cancelled");
      try {
        const ws = await this.connectLiveModel(model);
        modelCooldownUntil.delete(model);
        return ws;
      } catch (err) {
        lastErr = err instanceof Error ? err : new Error(String(err));
        const cooldownMs = /429|quota|resource_exhausted/i.test(lastErr.message)
          ? DEFAULT_429_COOLDOWN_MS
          : DEFAULT_503_COOLDOWN_MS;
        modelCooldownUntil.set(model, Date.now() + cooldownMs);
      }
    }

    throw new SkydiveRateLimitError(
      lastErr?.message && !/quota|429|resource_exhausted/i.test(lastErr.message)
        ? `Gemini Live unavailable right now (${lastErr.message}).`
        : "Rate limit reached momentarily — try again in a few seconds.",
    );
  }

  private connectLiveModel(model: string): Promise<WebSocket> {
    this.teardownLiveWs();
    const liveUrl = `wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent?key=${encodeURIComponent(this.activeConfig.apiKey)}`;
    const setupPromise = new Promise<WebSocket>((resolve, reject) => {
      let settled = false;
      let ws: WebSocket;
      try {
        ws = this.activeConfig.liveWsFactory(liveUrl);
        ws.binaryType = "arraybuffer";
      } catch (err) {
        reject(err instanceof Error ? err : new Error("Failed to open Gemini Live stream."));
        return;
      }

      const setupTimer = setTimeout(() => {
        if (!settled) {
          settled = true;
          if (this.liveWs === ws) this.teardownLiveWs();
          reject(new Error(`Gemini Live setup timeout (${model})`));
        }
      }, LIVE_SETUP_TIMEOUT_MS);
      setupTimer.unref?.();

      this.liveWs = ws;
      this.liveReady = false;
      this.liveCurrentModel = model;

      ws.onopen = () => {
        if (this.liveWs !== ws) return;
        ws.send(
          JSON.stringify({
            setup: {
              model,
              generationConfig: {
                responseModalities: ["AUDIO"],
                speechConfig: {
                  voiceConfig: { prebuiltVoiceConfig: { voiceName: "Aoede" } },
                },
              },
              systemInstruction: {
                parts: [{ text: this.buildLiveSystemInstruction() }],
              },
              tools: [
                {
                  functionDeclarations: [
                    {
                      name: "run_android_commands",
                      description:
                        'Execute 1-3 Android commands via Open Skydive: open "AppName", open_url "https://...", click #N or click x y, long_click #N or long_click x y, type #N "text" [submit], press back|home|enter|recents|search|notifications|backspace, scroll up|down|left|right, drag x1 y1 x2 y2, close_app, wait <ms>.',
                      parameters: {
                        type: "OBJECT",
                        properties: {
                          commands: { type: "ARRAY", items: { type: "STRING" } },
                          status: { type: "STRING" },
                        },
                        required: ["commands"],
                      },
                    },
                    {
                      name: "ask_user",
                      description:
                        "Ask the user a brief clarifying question when blocked on missing info (e.g. which contact to message, password, 2FA, payment).",
                      parameters: {
                        type: "OBJECT",
                        properties: {
                          question: { type: "STRING" },
                        },
                        required: ["question"],
                      },
                    },
                  ],
                },
              ],
              inputAudioTranscription: {},
              outputAudioTranscription: {},
            },
          }),
        );
      };

      ws.onmessage = async (ev) => {
        if (this.liveWs !== ws || this.closed) return;
        const rawText = await this.decodeLiveMessage(ev.data);
        if (!rawText) return;
        let msg: Record<string, unknown>;
        try {
          msg = JSON.parse(rawText) as Record<string, unknown>;
        } catch {
          return;
        }

        if ("setupComplete" in msg && !settled) {
          clearTimeout(setupTimer);
          settled = true;
          this.liveReady = true;
          this.flushLivePendingPcm(ws);
          resolve(ws);
          return;
        }

        await this.onLiveServerMessage(ws, msg);
      };

      ws.onerror = () => {
        clearTimeout(setupTimer);
        if (!settled) {
          settled = true;
          if (this.liveWs === ws) this.teardownLiveWs();
          reject(new Error(`Gemini Live connection error (${model})`));
          return;
        }
        if (this.liveWs === ws) {
          const active = this.activeLiveTurn;
          this.teardownLiveWs();
          if (active) {
            if (active.timer) clearTimeout(active.timer);
            this.activeLiveTurn = null;
            active.reject(new Error(`Gemini Live dropped (${model})`));
          } else if (this.liveVoiceActive && !this.closed) {
            this.liveVoiceActive = false;
            this.sendEnvelope("live.state", {
              on: false,
              provider: "gemini-live",
              error: "Gemini Live connection error",
            });
          }
        }
      };

      ws.onclose = (ev) => {
        clearTimeout(setupTimer);
        const reason = ev.reason || `code ${ev.code}`;
        if (!settled) {
          settled = true;
          if (this.liveWs === ws) this.teardownLiveWs();
          reject(new Error(`Gemini Live closed (${model}): ${reason}`));
          return;
        }
        if (this.liveWs === ws) {
          const active = this.activeLiveTurn;
          this.teardownLiveWs();
          if (active) {
            if (active.timer) clearTimeout(active.timer);
            this.activeLiveTurn = null;
            active.reject(new Error(`Gemini Live closed (${model}): ${reason}`));
          } else if (this.liveVoiceActive && !this.closed) {
            this.liveVoiceActive = false;
            this.sendEnvelope("live.state", { on: false, provider: "gemini-live" });
          }
        }
      };
    });

    this.liveSetupPromise = setupPromise.then(
      () => undefined,
      () => undefined,
    );
    return setupPromise;
  }

  private async decodeLiveMessage(data: unknown): Promise<string> {
    if (typeof data === "string") return data;
    if (data instanceof ArrayBuffer) return new TextDecoder().decode(new Uint8Array(data));
    if (ArrayBuffer.isView(data)) {
      return new TextDecoder().decode(
        new Uint8Array(data.buffer, data.byteOffset, data.byteLength),
      );
    }
    if (typeof Blob !== "undefined" && data instanceof Blob) {
      return data.text();
    }
    return "";
  }

  private flushLivePendingPcm(ws: WebSocket): void {
    while (this.livePendingPcm.length > 0 && ws.readyState === WebSocket.OPEN) {
      const b64 = this.livePendingPcm.shift()!;
      ws.send(
        JSON.stringify({
          realtimeInput: {
            mediaChunks: [{ mimeType: `audio/pcm;rate=${SKYDIVE_AUDIO_SAMPLE_RATE}`, data: b64 }],
          },
        }),
      );
    }
  }

  private teardownLiveWs(): void {
    const ws = this.liveWs;
    this.liveWs = null;
    this.liveReady = false;
    this.liveSetupPromise = null;
    this.livePendingPcm = [];
    if (ws) {
      try {
        if (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING) {
          ws.close(1000, "live closed");
        }
      } catch {
        // Ignore teardown errors.
      }
    }
  }

  private startLiveSession(): void {
    if (this.activeConfig.mode !== "gemini-live") {
      this.sendEnvelope("live.state", {
        on: false,
        provider: this.activeConfig.provider,
        error: "Live voice requires Gemini API key configured on the server or in Settings.",
      });
      return;
    }

    this.liveVoiceActive = true;
    void this.ensureLiveSocket(() => this.closed)
      .then(() => {
        if (!this.closed && this.liveVoiceActive) {
          this.sendEnvelope("live.state", {
            on: true,
            provider: "gemini-live",
            audioRate: SKYDIVE_AUDIO_SAMPLE_RATE,
          });
        }
      })
      .catch((err) => {
        this.liveVoiceActive = false;
        if (!this.closed) {
          this.sendEnvelope("live.state", {
            on: false,
            provider: "gemini-live",
            error: err instanceof Error ? err.message : String(err),
          });
        }
      });
  }

  private stopLiveSession(emitState = true, error?: string): void {
    this.liveVoiceActive = false;
    this.livePendingPcm = [];
    if (!emitState) {
      this.teardownLiveWs();
      return;
    }
    if (!this.closed) {
      this.sendEnvelope("live.state", {
        on: false,
        provider: this.activeConfig.provider,
        ...(error ? { error } : {}),
      });
    }
  }

  private resetLiveTurnTimer(): void {
    const active = this.activeLiveTurn;
    if (!active) return;
    if (active.timer) clearTimeout(active.timer);
    active.timer = setTimeout(() => {
      if (this.activeLiveTurn !== active) return;
      this.activeLiveTurn = null;
      active.reject(new Error(`Gemini Live turn timeout (${this.liveCurrentModel})`));
    }, LIVE_TURN_TIMEOUT_MS);
    active.timer.unref?.();
  }

  private async onLiveServerMessage(ws: WebSocket, msg: Record<string, unknown>): Promise<void> {
    const serverContent = msg.serverContent as Record<string, unknown> | undefined;
    if (serverContent) {
      if (serverContent.interrupted) {
        this.liveAssistantTranscriptBuf = "";
        this.sendEnvelope("live.interrupted", { interrupted: true });
        this.sendEnvelope("live.activity", {
          who: "agent",
          active: false,
          interrupted: true,
        });
      }

      const inputTx = serverContent.inputTranscription as { text?: string } | undefined;
      if (inputTx?.text) {
        this.liveUserTranscriptBuf += inputTx.text;
        const text = this.liveUserTranscriptBuf.trim();
        if (this.liveVoiceActive && text) {
          this.sendEnvelope("live.transcript", {
            role: "user",
            text,
            final: false,
          });
        }
      }

      const outputTx = serverContent.outputTranscription as { text?: string } | undefined;
      if (outputTx?.text) {
        if (this.activeLiveTurn) {
          this.activeLiveTurn.transcript += outputTx.text;
          this.resetLiveTurnTimer();
        }
        this.liveAssistantTranscriptBuf += outputTx.text;
        const text = this.liveAssistantTranscriptBuf.trim();
        if (this.liveVoiceActive && text) {
          this.sendEnvelope("live.transcript", {
            role: "assistant",
            text,
            final: false,
          });
        }
      }

      const modelTurn = serverContent.modelTurn as { parts?: Array<Record<string, unknown>> } | undefined;
      for (const part of modelTurn?.parts ?? []) {
        if (typeof part.text === "string" && part.text && this.activeLiveTurn) {
          this.activeLiveTurn.transcript += part.text;
          this.resetLiveTurnTimer();
        }
        const inline = part.inlineData as { mimeType?: string; data?: string } | undefined;
        // Stream voice audio ONLY when voice mode is active so silent text chat stays quiet!
        if (
          this.liveVoiceActive &&
          inline?.data &&
          (inline.mimeType ?? "").startsWith("audio/pcm") &&
          this.sink.sendBinary
        ) {
          const rawAudio = new Uint8Array(Buffer.from(inline.data, "base64"));
          if (rawAudio.byteLength > 0) {
            this.sink.sendBinary(
              encodeMediaFrame(SKYDIVE_MEDIA_VOICE_OUT, nowSec(), ++this.voiceOutSeq, rawAudio),
            );
          }
        }
      }
    }

    const toolCall = msg.toolCall as
      | { functionCalls?: Array<{ id?: string; name?: string; args?: Record<string, unknown> }> }
      | undefined;
    if (toolCall?.functionCalls?.length) {
      await this.handleLiveToolCalls(ws, toolCall.functionCalls);
      return;
    }

    if (serverContent?.turnComplete) {
      const userUtterance = this.liveUserTranscriptBuf.trim();
      const assistantUtterance = this.liveAssistantTranscriptBuf.trim();
      this.liveUserTranscriptBuf = "";
      this.liveAssistantTranscriptBuf = "";

      if (this.activeLiveTurn) {
        const active = this.activeLiveTurn;
        this.activeLiveTurn = null;
        if (active.timer) clearTimeout(active.timer);
        const reply = active.transcript.trim() || assistantUtterance || "Done.";
        this.pushChatHistory("assistant", reply);
        if (active.history.length > 0) {
          this.setLastTaskSummary(`${active.goal} -> ${active.history.slice(-3).join("; ")}`);
        }
        this.sendSay(reply);
        this.sendTaskUpdate(active.taskId, "done", active.goal, active.history.slice(-MAX_HISTORY_ITEMS));
        this.sendLabel("Ready", "Done");
        this.activeTaskId = null;
        active.resolve();
        return;
      }

      if (this.liveVoiceActive) {
        if (userUtterance) {
          this.pushChatHistory("user", userUtterance);
          this.sendEnvelope("live.transcript", {
            role: "user",
            text: userUtterance,
            final: true,
          });
        }
        if (assistantUtterance) {
          this.pushChatHistory("assistant", assistantUtterance);
          this.sendEnvelope("live.transcript", {
            role: "assistant",
            text: assistantUtterance,
            final: true,
          });
        }
      }
    }
  }

  private async handleLiveToolCalls(
    ws: WebSocket,
    calls: Array<{ id?: string; name?: string; args?: Record<string, unknown> }>,
  ): Promise<void> {
    const active = this.activeLiveTurn;
    const gen = active ? active.gen : this.runGeneration;
    const isAborted = () => this.closed || this.runGeneration !== gen || this.liveWs !== ws;
    const responses: Array<Record<string, unknown>> = [];

    for (const call of calls) {
      if (call.name === "ask_user") {
        const question =
          typeof call.args?.question === "string" && call.args.question.trim()
            ? call.args.question.trim()
            : "Which option should I pick?";
        responses.push({
          id: call.id ?? "ask_1",
          name: "ask_user",
          response: { status: "asked_user", question },
        });
        if (ws.readyState === WebSocket.OPEN) {
          ws.send(JSON.stringify({ toolResponse: { functionResponses: responses } }));
        }
        if (active && this.activeLiveTurn === active) {
          if (active.timer) clearTimeout(active.timer);
          this.activeLiveTurn = null;
          this.pushChatHistory("assistant", question);
          this.sendSay(question);
          this.sendTaskUpdate(active.taskId, "stopped", active.goal, [
            ...active.history,
            `ask_user: ${question}`,
          ]);
          this.sendLabel("Ready", "Waiting for you");
          this.activeTaskId = null;
          active.resolve();
        }
        return;
      }

      if (call.name !== "run_android_commands") continue;

      if (active) {
        active.steps += 1;
        this.resetLiveTurnTimer();
        if (active.steps > LLM_MAX_STEPS) {
          const limitMsg = `Stopped after reaching the ${LLM_MAX_STEPS}-step safety limit.`;
          if (active.timer) clearTimeout(active.timer);
          this.activeLiveTurn = null;
          this.pushChatHistory("assistant", limitMsg);
          this.sendSay(limitMsg);
          this.sendTaskUpdate(active.taskId, "stopped", active.goal, active.history);
          this.sendLabel("Ready", "Step limit reached");
          this.activeTaskId = null;
          active.resolve();
          return;
        }
      }

      const cmds = Array.isArray(call.args?.commands)
        ? (call.args.commands as unknown[]).filter(
            (c): c is string => typeof c === "string" && c.trim().length > 0,
          )
        : [];
      const status =
        typeof call.args?.status === "string" && call.args.status.trim()
          ? call.args.status.trim()
          : `Step ${active?.steps ?? 1}`;
      this.sendLabel("Working", status);

      const outcomes: string[] = [];
      for (const rawLine of cmds.slice(0, 3)) {
        if (isAborted()) return;
        const waitMs = parseWaitCommandMs(rawLine);
        if (waitMs !== null) {
          await sleepAbortable(waitMs, isAborted);
          outcomes.push(`wait ${waitMs}: ok`);
          active?.history.push(`wait ${waitMs} -> ok`);
          continue;
        }
        const res = await this.dispatchCommand(rawLine, isAborted);
        const lineOutcome = res.ok
          ? `${rawLine} -> ok`
          : `${rawLine} -> FAILED: ${res.error ?? "action_failed"}`;
        outcomes.push(lineOutcome);
        active?.history.push(lineOutcome);
      }

      // Refresh live AX tree + JPEG snapshot right after acting so Gemini Live sees the real screen!
      let stagnationWarning = "";
      if (this.mode !== "dry-run" && !isAborted()) {
        await sleepAbortable(280, isAborted);
        await this.requestAxRefresh(isAborted, AX_REFRESH_TIMEOUT_MS);
        const sig = computeAxSignature(this.latestApp, this.latestElements);
        if (active) {
          if (
            active.recentSignatures.length >= 2 &&
            active.recentSignatures[active.recentSignatures.length - 1] === sig &&
            active.recentSignatures[active.recentSignatures.length - 2] === sig
          ) {
            stagnationWarning =
              "STAGNATION WARNING: Last 2 actions produced an identical AX tree. Try scrolling, pixel click (click x y), press back, or open_url.";
          }
          active.recentSignatures.push(sig);
          if (active.recentSignatures.length > 4) active.recentSignatures.shift();
        }
        if (this.latestJpeg && this.latestJpeg.length > 0 && ws.readyState === WebSocket.OPEN) {
          ws.send(
            JSON.stringify({
              realtimeInput: {
                mediaChunks: [{ mimeType: "image/jpeg", data: bytesToBase64(this.latestJpeg) }],
              },
            }),
          );
        }
      }

      responses.push({
        id: call.id ?? `call_${active?.steps ?? 1}`,
        name: "run_android_commands",
        response: {
          results: outcomes,
          axElements: formatAxTable(this.latestElements, {
            app: this.latestApp,
            pkg: this.latestPackage,
            width: this.latestFrameW,
            height: this.latestFrameH,
          }),
          ...(stagnationWarning ? { warning: stagnationWarning } : {}),
        },
      });
    }

    if (responses.length > 0 && ws.readyState === WebSocket.OPEN && !isAborted()) {
      ws.send(JSON.stringify({ toolResponse: { functionResponses: responses } }));
      if (active) this.resetLiveTurnTimer();
    } else if (!active && !this.closed) {
      this.sendLabel("Ready", this.liveVoiceActive ? "Listening" : "Done");
    }
  }

  private async runGeminiLiveTextTurn(
    taskId: string,
    goal: string,
    isAborted: () => boolean,
  ): Promise<void> {
    const needsScreen = isLikelyPhoneTaskOrScreenQuery(goal);
    if (needsScreen && this.mode !== "dry-run") {
      await this.requestAxRefresh(isAborted, AX_REFRESH_TIMEOUT_MS);
      if (isAborted()) return;
    }

    const userText = needsScreen
      ? [
          goal,
          formatAxTable(this.latestElements, {
            app: this.latestApp,
            pkg: this.latestPackage,
            width: this.latestFrameW,
            height: this.latestFrameH,
          }),
        ].join("\n\n")
      : goal;

    const chain =
      this.activeConfig.liveFallbackModels.length > 0
        ? this.activeConfig.liveFallbackModels
        : [this.activeConfig.liveModel];

    let lastErr: Error | null = null;
    for (let attempt = 0; attempt < Math.min(3, chain.length); attempt++) {
      if (isAborted()) return;
      let ws: WebSocket;
      try {
        ws = await this.ensureLiveSocket(isAborted);
      } catch (err) {
        lastErr = err instanceof Error ? err : new Error(String(err));
        break;
      }

      if (needsScreen && this.latestJpeg && this.latestJpeg.length > 0 && ws.readyState === WebSocket.OPEN) {
        ws.send(
          JSON.stringify({
            realtimeInput: {
              mediaChunks: [{ mimeType: "image/jpeg", data: bytesToBase64(this.latestJpeg) }],
            },
          }),
        );
      }

      try {
        await new Promise<void>((resolve, reject) => {
          const timer = setTimeout(() => {
            if (this.activeLiveTurn?.taskId === taskId) {
              this.activeLiveTurn = null;
              reject(new Error(`Gemini Live turn timeout (${this.liveCurrentModel})`));
            }
          }, LIVE_TURN_TIMEOUT_MS);
          timer.unref?.();

          this.activeLiveTurn = {
            gen: this.runGeneration,
            taskId,
            goal,
            steps: 0,
            transcript: "",
            history: [],
            recentSignatures: needsScreen ? [computeAxSignature(this.latestApp, this.latestElements)] : [],
            resolve,
            reject,
            timer,
          };

          ws.send(
            JSON.stringify({
              clientContent: {
                turns: [{ role: "user", parts: [{ text: userText }] }],
                turnComplete: true,
              },
            }),
          );
        });
        return;
      } catch (err) {
        lastErr = err instanceof Error ? err : new Error(String(err));
        if (isAborted()) return;
        const failedModel = this.liveCurrentModel;
        if (failedModel) {
          const cooldownMs = /429|quota|resource_exhausted/i.test(lastErr.message)
            ? DEFAULT_429_COOLDOWN_MS
            : DEFAULT_503_COOLDOWN_MS;
          modelCooldownUntil.set(failedModel, Date.now() + cooldownMs);
        }
        this.teardownLiveWs();
      }
    }

    if (needsScreen && !isAborted()) {
      await this.runDeterministicPlan(
        taskId,
        goal,
        isAborted,
        "Gemini Live rate limit reached momentarily — ran built-in planner instead.",
      );
      return;
    }
    throw new SkydiveRateLimitError(
      lastErr?.message && !/quota|429|resource_exhausted/i.test(lastErr.message)
        ? "Gemini Live connection was interrupted — try sending again."
        : "Rate limit reached momentarily — try again in a few seconds.",
    );
  }

  private async runGeminiLiveAudioTurn(pcmBytes: Uint8Array): Promise<void> {
    const gen = ++this.runGeneration;
    const isAborted = () => this.closed || this.runGeneration !== gen;
    try {
      const ws = await this.ensureLiveSocket(isAborted);
      if (isAborted() || ws.readyState !== WebSocket.OPEN) return;
      ws.send(
        JSON.stringify({
          realtimeInput: {
            mediaChunks: [
              {
                mimeType: `audio/pcm;rate=${SKYDIVE_AUDIO_SAMPLE_RATE}`,
                data: bytesToBase64(pcmBytes),
              },
            ],
          },
        }),
      );
      ws.send(JSON.stringify({ realtimeInput: { audioStreamEnd: true } }));
    } catch (err) {
      if (!this.closed) {
        this.sendSay(err instanceof Error ? err.message : "Gemini Live audio failed.");
      }
    }
  }

  private onSessionCreate(data: Record<string, unknown>): void {
    const rawMode = typeof data.mode === "string" ? data.mode : "drive";
    this.mode = rawMode === "drive" || rawMode === "guide" ? rawMode : "dry-run";

    // Optional in-memory per-session BYOK override (never persisted or logged).
    const sessionKey = typeof data.llm_api_key === "string" ? data.llm_api_key.trim() : "";
    const sessionProvider = normalizeLlmProvider(
      typeof data.llm_provider === "string" ? data.llm_provider : undefined,
    );
    const sessionModel = typeof data.llm_model === "string" ? data.llm_model.trim() : "";
    const sessionBaseUrl = sanitizeClientBaseUrl(
      typeof data.llm_base_url === "string" ? data.llm_base_url : undefined,
    );

    if (sessionKey) {
      this.activeConfig = resolveBrainConfig({
        ...this.baseOverrides,
        llmApiKey: sessionKey,
        llmProvider: sessionProvider,
        llmModel: sessionModel || undefined,
        llmBaseUrl: sessionBaseUrl || undefined,
      });
    } else {
      this.activeConfig = resolveBrainConfig(this.baseOverrides);
    }

    const displays = Array.isArray(data.displays) ? data.displays : [];
    const primary = displays[0] as Record<string, unknown> | undefined;
    if (primary) {
      const w = Number(primary.width_pt);
      const h = Number(primary.height_pt);
      if (Number.isFinite(w) && w >= 200) {
        this.displayWidth = Math.round(w);
        this.latestFrameW = this.displayWidth;
      }
      if (Number.isFinite(h) && h >= 200) {
        this.displayHeight = Math.round(h);
        this.latestFrameH = this.displayHeight;
      }
    }

    const brainTag =
      this.activeConfig.mode === "gemini-live"
        ? `gemini-live (${this.activeConfig.liveModel})`
        : this.activeConfig.mode === "builtin-llm"
          ? `voidchat-builtin-llm/1.0 (${this.activeConfig.model})`
          : "voidchat-builtin-planner/1.0";

    this.sendEnvelope("session.created", {
      session: this.sessionId,
      brain: brainTag,
      provider: this.activeConfig.provider,
      decider: this.activeConfig.mode,
      voice_local: false,
    });
    this.sendLabel(
      "Ready",
      this.activeConfig.mode === "gemini-live"
        ? "Gemini Live ready"
        : this.activeConfig.mode === "builtin-llm"
          ? `${this.activeConfig.provider} vision agent ready`
          : "Planner ready",
    );
  }

  private onFrameMeta(data: Record<string, unknown>): void {
    const seq = Number(data.seq);
    const w = Number(data.width);
    const h = Number(data.height);
    if (Number.isFinite(seq) && seq >= 0) this.latestFrameSeq = Math.round(seq);
    if (Number.isFinite(w) && w > 0) this.latestFrameW = Math.round(w);
    if (Number.isFinite(h) && h > 0) this.latestFrameH = Math.round(h);
  }

  private onAxElements(data: Record<string, unknown>): void {
    if (typeof data.table === "string" && data.table.length > 0) {
      this.latestTable = data.table;
    }
    if (typeof data.app === "string" && data.app.trim().length > 0) {
      this.latestApp = data.app.trim();
    }
    if (typeof data.package === "string" && data.package.trim().length > 0) {
      this.latestPackage = data.package.trim();
    }
    const frame = Array.isArray(data.frame) ? data.frame : null;
    if (frame && frame.length >= 2) {
      const fw = Number(frame[0]);
      const fh = Number(frame[1]);
      if (Number.isFinite(fw) && fw > 0) this.latestFrameW = Math.round(fw);
      if (Number.isFinite(fh) && fh > 0) this.latestFrameH = Math.round(fh);
    }
    const frameSeq = Number(data.frame_seq);
    if (Number.isFinite(frameSeq) && frameSeq >= 0) {
      this.latestFrameSeq = Math.round(frameSeq);
    }

    const rawEls = Array.isArray(data.elements) ? data.elements : [];
    const parsed: AxElement[] = [];
    for (const item of rawEls) {
      if (!item || typeof item !== "object") continue;
      const e = item as Record<string, unknown>;
      const n = Number(e.n);
      if (!Number.isFinite(n) || n < 1) continue;
      parsed.push({
        n: Math.round(n),
        role: typeof e.role === "string" ? e.role : "view",
        enabled: e.enabled !== false,
        x: Math.round(Number(e.x) || 0),
        y: Math.round(Number(e.y) || 0),
        w: Math.max(1, Math.round(Number(e.w) || 1)),
        h: Math.max(1, Math.round(Number(e.h) || 1)),
        title: typeof e.title === "string" ? e.title : undefined,
        label: typeof e.label === "string" ? e.label : undefined,
        placeholder: typeof e.placeholder === "string" ? e.placeholder : undefined,
        id: typeof e.id === "string" ? e.id : undefined,
        value: typeof e.value === "string" ? e.value : undefined,
      });
    }
    this.latestElements = parsed;

    const waiters = this.axWaiters;
    this.axWaiters = [];
    for (const resolve of waiters) resolve();
  }

  private onCommandResults(data: Record<string, unknown>): void {
    const results = Array.isArray(data.results) ? data.results : [];
    for (const item of results) {
      if (!item || typeof item !== "object") continue;
      const r = item as Record<string, unknown>;
      const cmdId = typeof r.cmd_id === "string" ? r.cmd_id : "";
      const resolver = this.pendingCmdResolvers.get(cmdId);
      if (!resolver) continue;
      this.pendingCmdResolvers.delete(cmdId);
      resolver({
        cmd_id: cmdId,
        ok: r.ok === true,
        at: typeof r.at === "number" ? r.at : undefined,
        error: typeof r.error === "string" ? r.error : undefined,
        observed:
          r.observed && typeof r.observed === "object"
            ? (r.observed as Record<string, unknown>)
            : undefined,
      });
    }
  }

  private cancelActiveRun(reason: string): void {
    this.runGeneration += 1;
    this.resolveAllWaiters();
    if (this.activeTaskId) {
      this.sendTaskUpdate(this.activeTaskId, "stopped", this.activeTaskTitle, [reason]);
      this.activeTaskId = null;
    }
    this.sendLabel("Stopped", reason);
  }

  private resolveAllWaiters(): void {
    if (this.activeLiveTurn) {
      const active = this.activeLiveTurn;
      this.activeLiveTurn = null;
      if (active.timer) clearTimeout(active.timer);
      active.resolve();
    }
    for (const [cmdId, resolve] of this.pendingCmdResolvers.entries()) {
      resolve({ cmd_id: cmdId, ok: false, error: "cancelled" });
    }
    this.pendingCmdResolvers.clear();
    const waiters = this.axWaiters;
    this.axWaiters = [];
    for (const resolve of waiters) resolve();
  }

  private async runGoal(goal: string, audioWavBase64?: string): Promise<void> {
    const gen = ++this.runGeneration;
    this.resolveAllWaiters();

    const taskId = `task_${++this.taskSeq}`;
    this.activeTaskId = taskId;
    this.activeTaskTitle = audioWavBase64 ? "Voice request" : goal;
    const isAborted = () => this.closed || this.runGeneration !== gen;

    if (!audioWavBase64) {
      this.pushChatHistory("user", goal);
    } else {
      this.pushChatHistory("user", "[voice message]");
    }

    this.sendTaskUpdate(taskId, "active", this.activeTaskTitle, []);
    this.sendLabel("Thinking", this.activeTaskTitle);

    try {
      if (this.activeConfig.mode === "gemini-live") {
        await this.runGeminiLiveTextTurn(taskId, goal, isAborted);
        return;
      }
      if (this.activeConfig.mode === "builtin-llm") {
        await this.runAutonomousLlmLoop(taskId, goal, isAborted, audioWavBase64);
        return;
      }
      await this.runDeterministicPlan(taskId, goal, isAborted);
    } catch (err) {
      if (isAborted()) return;
      if (err instanceof SkydiveRateLimitError) {
        const msg = err.message;
        this.pushChatHistory("assistant", msg);
        this.sendTaskUpdate(taskId, "stopped", this.activeTaskTitle, [msg]);
        this.sendLabel("Ready", "Rate limited");
        this.sendSay(msg);
        this.activeTaskId = null;
        return;
      }
      const msg = err instanceof Error ? err.message : String(err);
      this.sendTaskUpdate(taskId, "stopped", this.activeTaskTitle, [msg]);
      this.sendLabel("Error", msg);
      this.sendSay(`Task failed: ${msg}`);
      this.activeTaskId = null;
    }
  }

  private async runAutonomousLlmLoop(
    taskId: string,
    goal: string,
    isAborted: () => boolean,
    audioWavBase64?: string,
  ): Promise<void> {
    const history: string[] = [];
    const recentSignatures: string[] = [];
    const needsScreenOnFirstTurn = Boolean(audioWavBase64) || isLikelyPhoneTaskOrScreenQuery(goal);

    for (let step = 1; step <= LLM_MAX_STEPS; step++) {
      if (isAborted()) return;

      const includeScreen = step > 1 || needsScreenOnFirstTurn;
      // Refresh live AX tree + companion JPEG only when a task/screen query needs it (fast chat stays snappy!).
      if (includeScreen && this.mode !== "dry-run") {
        await this.requestAxRefresh(isAborted, AX_REFRESH_TIMEOUT_MS);
        if (isAborted()) return;
      }

      const currentSig = includeScreen ? computeAxSignature(this.latestApp, this.latestElements) : "chat";
      const isStagnated =
        includeScreen &&
        recentSignatures.length >= 2 &&
        recentSignatures[recentSignatures.length - 1] === currentSig &&
        recentSignatures[recentSignatures.length - 2] === currentSig;

      this.sendLabel("Thinking", includeScreen ? `Step ${step}/${LLM_MAX_STEPS}` : "Thinking...");

      let decision: LlmPlanDecision | null;
      try {
        decision = await this.askLlm(
          goal,
          history,
          step,
          isStagnated,
          includeScreen,
          step === 1 ? audioWavBase64 : undefined,
          isAborted,
        );
      } catch (err) {
        if (err instanceof SkydiveRateLimitError && !isAborted()) {
          if (step === 1 && !audioWavBase64 && isLikelyPhoneTaskOrScreenQuery(goal)) {
            await this.runDeterministicPlan(
              taskId,
              goal,
              isAborted,
              "AI rate limit reached momentarily — ran built-in planner instead.",
            );
            return;
          }
          throw err;
        }
        if (step === 1 && !audioWavBase64 && !isAborted()) {
          const msg = err instanceof Error ? err.message : String(err);
          await this.runDeterministicPlan(
            taskId,
            goal,
            isAborted,
            `AI model unavailable (${msg}); ran built-in planner instead.`,
          );
          return;
        }
        throw err;
      }

      if (isAborted()) return;
      if (!decision) {
        this.sendSay("Could not read a valid next step from the model.");
        this.sendTaskUpdate(taskId, "stopped", this.activeTaskTitle, history);
        this.sendLabel("Ready", "Invalid model output");
        this.activeTaskId = null;
        return;
      }

      const stepStatus = decision.status || decision.thought.slice(0, 72) || `Step ${step}`;
      if (decision.thought) {
        history.push(`[${step}] thought: ${decision.thought}`);
      }

      if (decision.askUser) {
        this.pushChatHistory("assistant", decision.askUser);
        this.sendSay(decision.askUser);
        this.sendTaskUpdate(taskId, "stopped", this.activeTaskTitle, [...history, `askUser: ${decision.askUser}`]);
        this.sendLabel("Ready", "Waiting for you");
        this.activeTaskId = null;
        return;
      }

      if (decision.commands.length > 0) {
        this.sendLabel("Working", stepStatus);
        for (const rawLine of decision.commands.slice(0, 3)) {
          if (isAborted()) return;
          const waitMs = parseWaitCommandMs(rawLine);
          if (waitMs !== null) {
            await sleepAbortable(waitMs, isAborted);
            history.push(`wait ${waitMs} -> ok`);
            continue;
          }
          const res = await this.dispatchCommand(rawLine, isAborted);
          history.push(
            res.ok
              ? `${rawLine} -> ok`
              : `${rawLine} -> FAILED: ${res.error ?? "action_failed"}`,
          );
        }
      }

      if (includeScreen) {
        recentSignatures.push(currentSig);
        if (recentSignatures.length > 4) recentSignatures.shift();
      }

      if (decision.done || decision.commands.length === 0) {
        const finalText = decision.finalReply || decision.status || `Done: ${goal}`;
        this.pushChatHistory("assistant", finalText);
        this.sendSay(finalText);
        this.sendTaskUpdate(taskId, "done", this.activeTaskTitle, history.slice(-MAX_HISTORY_ITEMS));
        this.sendLabel("Ready", "Done");
        this.activeTaskId = null;
        return;
      }

      await sleepAbortable(550, isAborted);
    }

    const limitText = `Stopped after reaching the ${LLM_MAX_STEPS}-step safety limit.`;
    this.pushChatHistory("assistant", limitText);
    this.sendSay(limitText);
    this.sendTaskUpdate(taskId, "stopped", this.activeTaskTitle, history.slice(-MAX_HISTORY_ITEMS));
    this.sendLabel("Ready", "Step limit reached");
    this.activeTaskId = null;
  }

  private async askLlm(
    goal: string,
    history: string[],
    step: number,
    isStagnated: boolean,
    includeScreen: boolean,
    audioWavBase64: string | undefined,
    isAborted: () => boolean,
  ): Promise<LlmPlanDecision | null> {
    const stagnationNotice = isStagnated
      ? "STAGNATION WARNING: The last 2 actions produced an identical AX tree (screen did not change). Do NOT repeat the same action. Try scrolling, clicking a different #N, using pixel coordinates (click x y), pressing back, or open_url."
      : "";

    const userText = [
      `Conversation so far:\n${this.formatChatHistory()}`,
      audioWavBase64 ? "Latest user message is attached as WAV audio." : `Latest user message / goal: ${goal}`,
      `Step: ${step}/${LLM_MAX_STEPS}`,
      `Mode: ${this.mode}`,
      this.memory ? `Memory: ${this.memory}` : "",
      includeScreen
        ? `Screen: ${this.latestFrameW}x${this.latestFrameH}, frontmost: ${this.latestApp ?? "unknown"}`
        : "Screen snapshot skipped for fast chat reply (emit commands only if the user asks to control the phone).",
      stagnationNotice,
      history.length > 0 ? `Current task history:\n${history.slice(-MAX_HISTORY_ITEMS).join("\n")}` : "",
      includeScreen
        ? formatAxTable(this.latestElements, {
            app: this.latestApp,
            pkg: this.latestPackage,
            width: this.latestFrameW,
            height: this.latestFrameH,
          })
        : "",
    ]
      .filter(Boolean)
      .join("\n\n");

    const jpegBase64 =
      includeScreen && this.latestJpeg && this.latestJpeg.length > 0
        ? bytesToBase64(this.latestJpeg)
        : null;

    const provider: SkydiveLlmProvider =
      this.activeConfig.provider === "builtin-planner" ||
      this.activeConfig.provider === "gemini-live"
        ? "openai"
        : this.activeConfig.provider;
    const modelChain =
      this.activeConfig.fallbackModels.length > 0
        ? this.activeConfig.fallbackModels
        : [this.activeConfig.model];

    const callModel = async (
      model: string,
    ): Promise<
      | { ok: true; decision: LlmPlanDecision | null }
      | { ok: false; retriable: boolean; status: number; message: string; cooldownMs: number }
    > => {
      const req = buildProviderRequest({
        provider,
        apiKey: this.activeConfig.apiKey,
        model,
        baseUrl: this.activeConfig.baseUrl,
        systemPrompt: AUTONOMOUS_SYSTEM_PROMPT,
        userText,
        jpegBase64,
        audioWavBase64,
      });

      const timeoutMs =
        provider === "gemini" && modelChain.length > 1 ? GEMINI_ATTEMPT_TIMEOUT_MS : LLM_TIMEOUT_MS;
      const controller = new AbortController();
      const timeout = setTimeout(() => controller.abort(), timeoutMs);
      timeout.unref?.();

      try {
        const res = await this.activeConfig.fetchImpl(req.url, {
          method: "POST",
          headers: req.headers,
          signal: controller.signal,
          body: JSON.stringify(req.body),
        });
        if (!res.ok) {
          const bodyText = await res.text().catch(() => "");
          const isRateOrOverload =
            res.status === 429 ||
            res.status === 503 ||
            /RESOURCE_EXHAUSTED/i.test(bodyText);
          if (isRateOrOverload) {
            const fallbackMs =
              res.status === 503 ? DEFAULT_503_COOLDOWN_MS : DEFAULT_429_COOLDOWN_MS;
            return {
              ok: false,
              retriable: true,
              status: res.status,
              message: `${provider} HTTP ${res.status}`,
              cooldownMs: parseRetryDelayMs(res.headers.get("retry-after"), bodyText, fallbackMs),
            };
          }
          if (res.status === 404 && provider === "gemini" && modelChain.length > 1) {
            return {
              ok: false,
              retriable: true,
              status: res.status,
              message: `${provider} HTTP 404`,
              cooldownMs: DEFAULT_404_COOLDOWN_MS,
            };
          }
          return {
            ok: false,
            retriable: false,
            status: res.status,
            message: `${provider} HTTP ${res.status}`,
            cooldownMs: 0,
          };
        }

        const json = await res.json();
        const rawText = req.extractText(json);
        const obj = extractFirstJsonObject(rawText);
        if (!obj) {
          return { ok: true, decision: null };
        }

        const commands = Array.isArray(obj.commands)
          ? obj.commands.filter((c): c is string => typeof c === "string" && c.trim().length > 0)
          : [];
        const thought = typeof obj.thought === "string" ? obj.thought.trim() : "";
        const status = typeof obj.status === "string" ? obj.status.trim() : "";
        const finalReply =
          typeof obj.finalReply === "string" && obj.finalReply.trim()
            ? obj.finalReply.trim()
            : typeof obj.say === "string" && obj.say.trim()
              ? obj.say.trim()
              : "";
        const askUser =
          typeof obj.askUser === "string" && obj.askUser.trim() ? obj.askUser.trim() : null;

        return {
          ok: true,
          decision: {
            thought,
            status,
            commands,
            done: obj.done === true,
            finalReply,
            askUser,
          },
        };
      } catch (err) {
        if (provider === "gemini" && modelChain.length > 1) {
          const msg = err instanceof Error ? err.message : String(err);
          return {
            ok: false,
            retriable: true,
            status: 504,
            message: msg,
            cooldownMs: DEFAULT_503_COOLDOWN_MS,
          };
        }
        throw err;
      } finally {
        clearTimeout(timeout);
      }
    };

    const now = Date.now();
    const readyModels = modelChain.filter((m) => (modelCooldownUntil.get(m) ?? 0) <= now);
    let sawRateLimit = false;
    let lastErrorMessage = "";

    for (const model of readyModels) {
      if (isAborted()) return null;
      const attempt = await callModel(model);
      if (attempt.ok) {
        modelCooldownUntil.delete(model);
        return attempt.decision;
      }
      if (!attempt.retriable) {
        throw new Error(attempt.message);
      }
      sawRateLimit = true;
      lastErrorMessage = attempt.message;
      modelCooldownUntil.set(model, Date.now() + attempt.cooldownMs);
    }

    // All models are currently cooled down: wait once if the soonest expires within 8s.
    if (provider === "gemini" && modelChain.length > 0 && !isAborted()) {
      let soonestModel = modelChain[0]!;
      let soonestUntil = modelCooldownUntil.get(soonestModel) ?? 0;
      for (const m of modelChain) {
        const until = modelCooldownUntil.get(m) ?? 0;
        if (until < soonestUntil) {
          soonestUntil = until;
          soonestModel = m;
        }
      }
      const waitMs = Math.max(0, soonestUntil - Date.now());
      if (waitMs > 0 && waitMs <= MAX_COOLDOWN_WAIT_MS) {
        await sleepAbortable(waitMs + 250, isAborted);
        if (!isAborted()) {
          const retryAttempt = await callModel(soonestModel);
          if (retryAttempt.ok) {
            modelCooldownUntil.delete(soonestModel);
            return retryAttempt.decision;
          }
          if (!retryAttempt.retriable) {
            throw new Error(retryAttempt.message);
          }
          modelCooldownUntil.set(soonestModel, Date.now() + retryAttempt.cooldownMs);
        }
      }
      throw new SkydiveRateLimitError(
        "Rate limit reached momentarily — try again in a few seconds.",
      );
    }

    if (sawRateLimit) {
      throw new SkydiveRateLimitError(
        "Rate limit reached momentarily — try again in a few seconds.",
      );
    }
    throw new Error(lastErrorMessage || `${provider} request failed`);
  }

  private async runDeterministicPlan(
    taskId: string,
    goal: string,
    isAborted: () => boolean,
    prefixNote?: string,
  ): Promise<void> {
    const steps = parseIntentSteps(goal);
    if (steps.length === 0) {
      this.sendSay(prefixNote ? `${prefixNote} No actionable steps found.` : "No actionable steps found.");
      this.sendTaskUpdate(taskId, "done", goal, ["No steps"]);
      this.sendLabel("Ready");
      this.activeTaskId = null;
      return;
    }

    const completed: string[] = [];
    const assistedPending: string[] = [];
    const notes: string[] = [];
    const total = steps.length;

    for (let i = 0; i < steps.length; i++) {
      if (isAborted()) return;
      const step = steps[i]!;
      const label = `Step ${i + 1}/${total}: ${this.describeStep(step)}`;
      this.sendLabel("Working", label);
      notes.push(label);

      if (step.kind === "assist") {
        assistedPending.push(step.raw);
        continue;
      }

      const ok = await this.executeStep(step, isAborted);
      if (isAborted()) return;

      if (!ok) {
        const failMsg = `Stopped at step ${i + 1}/${total} (${this.describeStep(step)}).`;
        notes.push(failMsg);
        this.sendSay(prefixNote ? `${prefixNote} ${failMsg}` : failMsg);
        this.sendTaskUpdate(taskId, "stopped", goal, notes);
        this.sendLabel("Ready", failMsg);
        this.activeTaskId = null;
        return;
      }
      completed.push(this.describeStep(step));
    }

    const parts: string[] = [];
    if (prefixNote) parts.push(prefixNote);
    if (completed.length > 0) {
      parts.push(`Done: ${completed.join(" -> ")}.`);
    }
    if (assistedPending.length > 0) {
      parts.push(
        `Skipped "${assistedPending.join("; ")}" — ${LLM_REQUIRED_HINT}`,
      );
    }
    this.sendSay(parts.join(" ") || `Completed ${total} step${total === 1 ? "" : "s"}.`);
    notes.push("Done");
    this.sendTaskUpdate(taskId, "done", goal, notes);
    this.sendLabel("Ready", "Done");
    this.activeTaskId = null;
  }

  private describeStep(step: PlannedStep): string {
    switch (step.kind) {
      case "open":
        return `Open ${step.app}`;
      case "search":
        return `Search "${step.query}"`;
      case "close":
        return step.app ? `Close ${step.app}` : "Close app";
      case "tap":
        return `Tap "${step.target}"`;
      case "type":
        return `Type "${step.text}"`;
      case "press":
        return `Press ${step.key}`;
      case "scroll":
        return `Scroll ${step.direction}`;
      case "wait":
        return `Wait ${step.durationMs}ms`;
      case "assist":
        return `Needs AI model: "${step.raw}"`;
    }
  }

  private async executeStep(step: PlannedStep, isAborted: () => boolean): Promise<boolean> {
    switch (step.kind) {
      case "open": {
        if (!step.app) return false;
        const res = await this.dispatchCommand(`open "${escapeQuoted(step.app)}"`, isAborted);
        if (!res.ok) return false;
        this.lastOpenedApp = step.app;
        await sleepAbortable(850, isAborted);
        await this.requestAxRefresh(isAborted, 1000);
        return true;
      }

      case "search": {
        const query = step.query ?? "";
        if (!query) return false;

        if (this.mode === "dry-run") {
          await this.dispatchCommand(`type "${escapeQuoted(query)}"`, isAborted);
          await this.dispatchCommand("press enter", isAborted);
          return true;
        }

        const tryOpenUrlFallback = async (): Promise<boolean> => {
          const appHint = (this.latestApp ?? this.lastOpenedApp ?? "").toLowerCase();
          const isBrowserOrUnknown =
            appHint === "" || /chrome|browser|firefox|brave|edge/.test(appHint);
          if (!isBrowserOrUnknown) return false;
          const searchUrl = `https://www.google.com/search?q=${encodeURIComponent(query)}`;
          const urlRes = await this.dispatchCommand(
            `open_url "${escapeQuoted(searchUrl)}"`,
            isAborted,
          );
          if (!urlRes.ok) return false;
          await sleepAbortable(1000, isAborted);
          return true;
        };

        await this.requestAxRefresh(isAborted, 1200);
        if (isAborted()) return false;

        let input = findSearchInputElement(this.latestElements);
        if (!input) {
          const trigger = findSearchTriggerElement(this.latestElements);
          if (trigger) {
            await this.dispatchCommand(`click #${trigger.n}`, isAborted, {
              element: this.elementRef(trigger),
              target: this.elementCenter(trigger),
            });
            await sleepAbortable(450, isAborted);
            await this.requestAxRefresh(isAborted, 1200);
            input = findSearchInputElement(this.latestElements);
          }
        } else if (input.role !== "field" || /search_box/i.test(input.id ?? "")) {
          await this.dispatchCommand(`click #${input.n}`, isAborted, {
            element: this.elementRef(input),
            target: this.elementCenter(input),
          });
          await sleepAbortable(450, isAborted);
          await this.requestAxRefresh(isAborted, 1200);
          input = findSearchInputElement(this.latestElements) ?? input;
        }

        if (!input) return tryOpenUrlFallback();

        const typeRes = await this.dispatchCommand(
          `type #${input.n} "${escapeQuoted(query)}"`,
          isAborted,
          { element: this.elementRef(input), target: this.elementCenter(input) },
        );
        if (!typeRes.ok) return tryOpenUrlFallback();

        await sleepAbortable(250, isAborted);
        const enterRes = await this.dispatchCommand("press enter", isAborted);
        if (!enterRes.ok) return tryOpenUrlFallback();

        await sleepAbortable(280, isAborted);
        return true;
      }

      case "close": {
        this.lastOpenedApp = null;
        if (this.mode === "dry-run") {
          await this.dispatchCommand("close_app", isAborted);
          return true;
        }

        const targetApp = step.app?.trim();
        if (!targetApp || /voidchat/i.test(targetApp)) {
          const closeRes = await this.dispatchCommand("close_app", isAborted);
          await sleepAbortable(350, isAborted);
          return closeRes.ok;
        }

        const recentsRes = await this.dispatchCommand("press recents", isAborted);
        if (!recentsRes.ok) {
          const closeRes = await this.dispatchCommand("close_app", isAborted);
          return closeRes.ok;
        }

        await sleepAbortable(450, isAborted);
        await this.requestAxRefresh(isAborted, 1200);
        if (isAborted()) return false;

        const w = this.latestFrameW > 0 ? this.latestFrameW : this.displayWidth;
        const h = this.latestFrameH > 0 ? this.latestFrameH : this.displayHeight;
        const card = findRecentsCardElement(this.latestElements, targetApp, w, h);
        if (!card) {
          const closeRes = await this.dispatchCommand("close_app", isAborted);
          await sleepAbortable(350, isAborted);
          return closeRes.ok;
        }

        const cx = Math.max(40, Math.min(w - 40, Math.round(card.x + card.w / 2)));
        const startY =
          card.h >= Math.round(h * 0.2)
            ? Math.round(card.y + card.h / 2)
            : Math.min(
                Math.round(h * 0.62),
                Math.max(Math.round(card.y + card.h + h * 0.18), Math.round(h * 0.45)),
              );
        const endY = Math.round(h * 0.12);
        await this.dispatchCommand(`drag ${cx} ${startY} ${cx} ${endY}`, isAborted);
        await sleepAbortable(450, isAborted);
        await this.dispatchCommand("press home", isAborted);
        await sleepAbortable(400, isAborted);
        return true;
      }

      case "tap": {
        const target = step.target ?? "";
        if (!target) return false;
        if (this.mode === "dry-run") return true;
        await this.requestAxRefresh(isAborted, 1200);
        const match = findElementByTarget(this.latestElements, target);
        if (!match) return false;
        const res = await this.dispatchCommand(`click #${match.n}`, isAborted, {
          element: this.elementRef(match),
          target: this.elementCenter(match),
        });
        if (res.ok) await sleepAbortable(280, isAborted);
        return res.ok;
      }

      case "type": {
        const text = step.text ?? "";
        if (!text) return false;
        if (this.mode !== "dry-run") {
          await this.requestAxRefresh(isAborted, 800);
        }
        const field = this.latestElements.find((e) => e.enabled && e.role === "field");
        const line = field
          ? `type #${field.n} "${escapeQuoted(text)}"`
          : `type "${escapeQuoted(text)}"`;
        const res = await this.dispatchCommand(
          line,
          isAborted,
          field
            ? { element: this.elementRef(field), target: this.elementCenter(field) }
            : undefined,
        );
        return res.ok;
      }

      case "press": {
        const res = await this.dispatchCommand(`press ${step.key ?? "enter"}`, isAborted);
        if (res.ok) await sleepAbortable(350, isAborted);
        return res.ok;
      }

      case "scroll": {
        const res = await this.dispatchCommand(`scroll ${step.direction ?? "down"}`, isAborted);
        if (res.ok) await sleepAbortable(350, isAborted);
        return res.ok;
      }

      case "wait": {
        await sleepAbortable(step.durationMs ?? 1000, isAborted);
        return true;
      }

      case "assist":
        return true;
    }
  }

  private async requestAxRefresh(
    isAborted: () => boolean,
    timeoutMs = AX_REFRESH_TIMEOUT_MS,
  ): Promise<void> {
    if (isAborted()) return;
    const waitPromise = new Promise<void>((resolve) => {
      const timer = setTimeout(() => {
        this.axWaiters = this.axWaiters.filter((fn) => fn !== onAx);
        resolve();
      }, timeoutMs);
      timer.unref?.();
      const onAx = () => {
        clearTimeout(timer);
        resolve();
      };
      this.axWaiters.push(onAx);
    });

    this.sendEnvelope("ax.query", { query_id: `axq_${++this.querySeq}` });
    await waitPromise;
  }

  private elementRef(el: AxElement): { table: string; n: number } {
    return {
      table: this.latestTable || `t_${this.latestFrameSeq}`,
      n: el.n,
    };
  }

  private elementCenter(el: AxElement): { x: number; y: number } {
    return {
      x: Math.round(el.x + el.w / 2),
      y: Math.round(el.y + el.h / 2),
    };
  }

  private async dispatchCommand(
    line: string,
    isAborted: () => boolean,
    extra?: { element?: { table: string; n: number }; target?: { x: number; y: number } },
  ): Promise<CommandResult> {
    if (isAborted()) return { cmd_id: "", ok: false, error: "cancelled" };

    const cmdId = `cmd_${++this.cmdSeq}`;
    const seq = this.cmdSeq;
    const turn = `turn_${++this.turnSeq}`;

    const resultPromise = new Promise<CommandResult>((resolve) => {
      const timer = setTimeout(() => {
        if (this.pendingCmdResolvers.delete(cmdId)) {
          resolve({ cmd_id: cmdId, ok: false, error: "timeout" });
        }
      }, CMD_RESULT_TIMEOUT_MS);
      timer.unref?.();
      this.pendingCmdResolvers.set(cmdId, (res) => {
        clearTimeout(timer);
        resolve(res);
      });
    });

    this.sendEnvelope("computer.commands", {
      turn,
      frame_seq: this.latestFrameSeq,
      cmds: [
        {
          cmd_id: cmdId,
          line,
          seq,
          frame_seq: this.latestFrameSeq,
          mode: this.mode,
          ...(extra?.element ? { element: extra.element } : {}),
          ...(extra?.target ? { target: extra.target } : {}),
        },
      ],
    });

    return resultPromise;
  }

  private sendLabel(label: string, detail?: string): void {
    this.sendEnvelope("computer.label.updated", detail ? { label, detail } : { label });
  }

  private sendSay(text: string): void {
    this.sendEnvelope("say", { text });
  }

  private sendTaskUpdate(
    taskId: string,
    state: "active" | "done" | "stopped",
    title: string,
    notes: string[],
  ): void {
    this.sendEnvelope("task.updated", {
      task_id: taskId,
      state,
      title,
      notes,
      origin: "user",
    });
  }

  private sendError(code: string, message: string): void {
    this.sendEnvelope("error", { code, message });
  }

  private sendEnvelope(type: string, data: Record<string, unknown>): void {
    if (this.closed) return;
    try {
      this.sink.sendText(
        JSON.stringify({
          type,
          id: `br_${++this.msgSeq}`,
          session: this.sessionId,
          ts: nowSec(),
          data,
        }),
      );
    } catch {
      this.close();
    }
  }
}
