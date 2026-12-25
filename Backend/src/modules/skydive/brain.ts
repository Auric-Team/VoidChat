const SKYDIVE_MEDIA_HEADER_BYTES = 13;
const SKYDIVE_MEDIA_SCREEN_FRAME = 1;
const CMD_RESULT_TIMEOUT_MS = 15_000;
const AX_REFRESH_TIMEOUT_MS = 1_500;
const LLM_MAX_STEPS = 16;
const LLM_TIMEOUT_MS = 35_000;

export type SkydiveBrainProvider = "gemini" | "openai" | "builtin-planner";
export type SkydiveBrainMode = "builtin-llm" | "builtin-planner";

export interface SkydiveBrainConfig {
  llmApiKey?: string;
  llmProvider?: "gemini" | "openai";
  llmModel?: string;
  fetchImpl?: typeof fetch;
}

export interface SkydiveBrainSink {
  sendText(payload: string): void;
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
  /^(?:open|launch|start|switch(?:\s+to)?|go(?:\s+to|\s+home|\s+back)?|navigate(?:\s+to)?|search(?:\s+for)?|google|look\s+up|find|show|close|kill|exit|quit|dismiss|tap(?:\s+on)?|click(?:\s+on)?|press|hit|type|enter|write|send|dm|message|msg|reply|call|play|scroll|swipe|wait|home|back|recents|overview)\b/i;

const IMPLICIT_SPLIT_RE =
  /\s+(?=(?:search(?:\s+for)?|google|look\s+up|find|show|close|kill|exit|quit|dismiss|tap(?:\s+on)?|click(?:\s+on)?|press|hit|type|send|dm|message|msg|reply|call|play|scroll|swipe|wait|go\s+home|go\s+back|navigate(?:\s+to)?|open|launch|switch(?:\s+to)?)\b)/i;

const SEARCH_FIELD_ID_HINT_RE =
  /url_bar|search_box|search_src_text|search_bar|search_edit|omnibox|address|location_bar|search_plate|query|q_input/i;

const SEARCH_FIELD_TEXT_HINT_RE =
  /search|type\s+url|web\s+address|ask\s+anything|find|url/i;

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

function normalizeText(value: string): string {
  return value.toLowerCase().replace(/[^a-z0-9\s]/g, " ").replace(/\s+/g, " ").trim();
}

export function resolveAppDisplayName(raw: string): string {
  const cleaned = raw.trim().replace(/^["']|["']$/g, "");
  if (!cleaned) return "";
  const lower = cleaned.toLowerCase().replace(/\s+/g, " ");
  const alias = APP_ALIASES[lower];
  if (alias) return alias.display;
  // Pass package IDs straight through (e.g. com.android.chrome).
  if (/^[a-z][a-z0-9_]*(\.[a-z0-9_]+)+$/i.test(cleaned)) {
    return cleaned;
  }
  return cleaned.replace(/\b\w/g, (ch) => ch.toUpperCase());
}

/**
 * Resolves the configured LLM backend (if any) strictly from explicit options
 * or server environment variables. Falls back cleanly to the deterministic
 * multi-step intent + AX-tree planner when no key is set.
 */
export function resolveBrainConfig(overrides: SkydiveBrainConfig = {}): {
  mode: SkydiveBrainMode;
  provider: SkydiveBrainProvider;
  apiKey: string;
  model: string;
  fetchImpl: typeof fetch;
} {
  const fetchImpl = overrides.fetchImpl ?? fetch;
  const explicitKey = overrides.llmApiKey?.trim();
  const envSkydiveKey = process.env.SKYDIVE_LLM_API_KEY?.trim();
  const envGeminiKey = process.env.GEMINI_API_KEY?.trim();
  const envOpenAiKey = process.env.OPENAI_API_KEY?.trim();
  const envModel = process.env.SKYDIVE_LLM_MODEL?.trim();

  const apiKey = explicitKey || envSkydiveKey || envGeminiKey || envOpenAiKey || "";
  if (!apiKey) {
    return {
      mode: "builtin-planner",
      provider: "builtin-planner",
      apiKey: "",
      model: "deterministic-v1",
      fetchImpl,
    };
  }

  let provider: "gemini" | "openai";
  if (overrides.llmProvider) {
    provider = overrides.llmProvider;
  } else if (explicitKey) {
    provider = explicitKey.startsWith("sk-") ? "openai" : "gemini";
  } else if (envSkydiveKey) {
    provider = envSkydiveKey.startsWith("sk-") ? "openai" : "gemini";
  } else if (envGeminiKey) {
    provider = "gemini";
  } else {
    provider = "openai";
  }

  const model =
    overrides.llmModel?.trim() ||
    envModel ||
    (provider === "gemini" ? "gemini-2.5-flash" : "gpt-4o-mini");

  return { mode: "builtin-llm", provider, apiKey, model, fetchImpl };
}

function splitCompoundGoal(goal: string): string[] {
  const trimmed = goal.trim();
  if (!trimmed) return [];

  // Split on explicit delimiters first (commas, semicolons, newlines, "then", "after that").
  const coarse = trimmed
    .split(/\s*(?:,|;|\r?\n|\band\s+then\b|\bafter\s+that\b|\bthen\b)\s*/i)
    .map((part) => part.trim())
    .filter(Boolean);

  // Split on "and <verb>" while keeping phrases like "peanut butter and jelly" intact.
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

  // Handle implicit chaining without conjunctions (e.g. "open chrome search who is tony stark").
  const finalParts: string[] = [];
  for (const part of withAndSplit) {
    const openMatch = part.match(/^(?:open|launch|start|switch\s+to|go\s+to)\s+(.+)$/i);
    if (openMatch) {
      const tail = (openMatch[1] ?? "").trim();
      const splitIdx = tail.search(IMPLICIT_SPLIT_RE);
      if (splitIdx > 0) {
        const appPart = tail.slice(0, splitIdx).trim();
        const restPart = tail.slice(splitIdx).trim();
        // Verify appPart looks like a known app or short 1-2 word name.
        const appLower = appPart.toLowerCase();
        const isKnown = KNOWN_APP_KEYS.includes(appLower);
        if (isKnown || appPart.split(/\s+/).length <= 2) {
          finalParts.push(`open ${appPart}`);
          finalParts.push(...splitCompoundGoal(restPart));
          continue;
        }
      }
    }
    finalParts.push(part);
  }

  return finalParts.filter(Boolean);
}

/**
 * Parses a natural-language user goal (single or compound) into sequential
 * actionable steps suitable for the Open Skydive v1 command set.
 */
export function parseIntentSteps(goal: string): PlannedStep[] {
  const parts = splitCompoundGoal(goal);
  const steps: PlannedStep[] = [];

  for (const raw of parts) {
    const cleaned = raw.trim().replace(/[.!?]+$/g, "").trim();
    if (!cleaned) continue;

    // Wait
    const waitMatch = cleaned.match(/^wait(?:\s+for)?\s+(\d+(?:\.\d+)?)\s*(ms|s|sec|secs|seconds?)?$/i);
    if (waitMatch) {
      const num = Number.parseFloat(waitMatch[1] ?? "1");
      const unit = (waitMatch[2] ?? "s").toLowerCase();
      const ms = unit === "ms" ? num : num * 1000;
      steps.push({ kind: "wait", durationMs: Math.max(100, Math.min(10_000, Math.round(ms))), raw: cleaned });
      continue;
    }

    // Navigation shortcuts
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

    // Close app
    const closeMatch = cleaned.match(/^(?:close|kill|exit|quit|dismiss)(?:\s+(?:the\s+)?(.+?))?(?:\s+app)?$/i);
    if (closeMatch) {
      const appRaw = (closeMatch[1] ?? "").trim();
      const app = appRaw && !/^(?:it|this|app|current\s+app)$/i.test(appRaw)
        ? resolveAppDisplayName(appRaw)
        : undefined;
      steps.push({ kind: "close", app, raw: cleaned });
      continue;
    }

    // Scroll / swipe
    const scrollMatch = cleaned.match(/^(?:scroll|swipe)\s+(up|down|left|right)\b/i);
    if (scrollMatch) {
      steps.push({
        kind: "scroll",
        direction: (scrollMatch[1] ?? "down").toLowerCase() as "up" | "down" | "left" | "right",
        raw: cleaned,
      });
      continue;
    }

    // Search / Google / Look up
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

    // Open / launch app
    const openMatch = cleaned.match(/^(?:open|launch|start|switch\s+to|go\s+to)\s+(?:the\s+)?(.+?)(?:\s+app)?$/i);
    if (openMatch) {
      const appName = resolveAppDisplayName((openMatch[1] ?? "").trim());
      if (appName) {
        steps.push({ kind: "open", app: appName, raw: cleaned });
        continue;
      }
    }

    // Press key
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

    // Type text
    const typeMatch = cleaned.match(/^(?:type|enter|write)\s+(.+)$/i);
    if (typeMatch) {
      const text = (typeMatch[1] ?? "").trim().replace(/^["']|["']$/g, "");
      if (text) {
        steps.push({ kind: "type", text, raw: cleaned });
        continue;
      }
    }

    // Tap / click
    const tapMatch = cleaned.match(/^(?:tap|click)(?:\s+on)?\s+(?:the\s+)?(.+?)(?:\s+button)?$/i);
    if (tapMatch) {
      const target = (tapMatch[1] ?? "").trim().replace(/^["']|["']$/g, "");
      if (target) {
        steps.push({ kind: "tap", target, raw: cleaned });
        continue;
      }
    }

    // Open-ended multi-screen tasks that require an LLM vision loop (send DM, call, play, etc.)
    if (/^(?:send|dm|message|msg|reply|call|play|show|navigate)\b/i.test(cleaned)) {
      steps.push({ kind: "assist", raw: cleaned });
      continue;
    }

    // Bare known app name (e.g. "whatsapp")
    const alias = APP_ALIASES[cleaned.toLowerCase()];
    if (alias) {
      steps.push({ kind: "open", app: alias.display, raw: cleaned });
      continue;
    }

    // Fallback: treat unknown phrase as a screen element tap target.
    steps.push({ kind: "tap", target: cleaned, raw: cleaned });
  }

  return steps;
}

function elementTextCandidates(el: AxElement): string[] {
  return [el.title, el.label, el.placeholder, el.value, el.id]
    .filter((s): s is string => typeof s === "string" && s.trim().length > 0);
}

export function findSearchInputElement(elements: AxElement[]): AxElement | null {
  let best: AxElement | null = null;
  let bestScore = 0;

  for (const el of elements) {
    if (!el.enabled) continue;
    const role = el.role.toLowerCase();
    const id = (el.id ?? "").toLowerCase();
    const combinedText = [el.title, el.label, el.placeholder, el.value]
      .filter(Boolean)
      .join(" ");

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
    // Prefer Chrome's active editable url_bar over the fake NTP search_box_text.
    if (/url_bar|search_src_text/i.test(id)) {
      score += 20;
    }
    // Prefer upper half of screen for browser/search bars.
    if (el.y >= 0 && el.y < 1200) {
      score += 5;
    }

    if (score > bestScore && (score >= 40 || (role === "field" && score >= 40))) {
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
    // Hard safety guard: never match or swipe VoidChat's own Recents card.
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

    // Prefer a larger card surface when scores tie.
    if (score > bestScore || (score === bestScore && score > 0 && best && el.w * el.h > best.w * best.h)) {
      best = el;
      bestScore = score;
    }
  }

  return bestScore >= 65 ? best : null;
}

function formatAxTable(elements: AxElement[]): string {
  if (elements.length === 0) return "(no accessibility elements)";
  return elements
    .slice(0, 80)
    .map((el) => {
      const text = elementTextCandidates(el).slice(0, 2).join(" | ");
      return `#${el.n} [${el.role}] "${text}" (${el.x},${el.y},${el.w}x${el.h})`;
    })
    .join("\n");
}

function extractFirstJsonObject(raw: string): Record<string, unknown> | null {
  const trimmed = raw.trim();
  try {
    const parsed = JSON.parse(trimmed);
    if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
      return parsed as Record<string, unknown>;
    }
  } catch {
    // Try extracting fenced or embedded JSON object.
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

interface LlmPlanDecision {
  commands: string[];
  say?: string;
  done: boolean;
}

/**
 * In-process Open Skydive v1 Brain session.
 * Speaks the exact JSON envelopes consumed by `SkydiveInboundEvent.tryParseJson`
 * and executes real multi-step phone tasks via `computer.commands` +
 * `computer.command.results` + live `ax.elements` feedback.
 */
export class SkydiveBrainSession {
  private readonly sink: SkydiveBrainSink;
  private readonly config: ReturnType<typeof resolveBrainConfig>;
  private readonly sessionId: string;

  private mode: "dry-run" | "guide" | "drive" = "dry-run";
  private displayWidth = 1080;
  private displayHeight = 2400;
  private memory = "";

  private latestElements: AxElement[] = [];
  private latestTable = "";
  private latestFrameSeq = 0;
  private latestFrameW = 1080;
  private latestFrameH = 2400;
  private latestApp: string | null = null;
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

  constructor(sink: SkydiveBrainSink, configOverrides: SkydiveBrainConfig = {}) {
    this.sink = sink;
    this.config = resolveBrainConfig(configOverrides);
    this.sessionId = `vc_brain_${Date.now().toString(36)}_${Math.random().toString(36).slice(2, 7)}`;
  }

  get modeLabel(): SkydiveBrainMode {
    return this.config.mode;
  }

  get providerLabel(): SkydiveBrainProvider {
    return this.config.provider;
  }

  handleMessage(raw: string | Buffer | Uint8Array): void {
    if (this.closed) return;

    if (typeof raw !== "string") {
      const bytes = raw instanceof Uint8Array ? raw : new Uint8Array(raw);
      if (
        bytes.length > SKYDIVE_MEDIA_HEADER_BYTES &&
        bytes[0] === SKYDIVE_MEDIA_SCREEN_FRAME
      ) {
        this.latestJpeg = new Uint8Array(bytes.subarray(SKYDIVE_MEDIA_HEADER_BYTES));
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
    const data = (envelope.data && typeof envelope.data === "object"
      ? envelope.data
      : {}) as Record<string, unknown>;

    switch (type) {
      case "session.create":
        this.onSessionCreate(data);
        break;
      case "memory.set":
        this.memory = typeof data.text === "string" ? data.text.slice(0, 2000) : "";
        break;
      case "media.frame.meta":
        this.onFrameMeta(data);
        break;
      case "ax.elements":
        this.onAxElements(data);
        break;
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
      case "live.stop":
        break;
      case "live.start":
        this.sendEnvelope("live.state", {
          on: false,
          provider: this.config.provider,
          error: "Built-in Brain accepts text goals and screen snapshots; voice live stream requires external Brain or BYOK.",
        });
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
    this.resolveAllWaiters();
  }

  private onSessionCreate(data: Record<string, unknown>): void {
    const rawMode = typeof data.mode === "string" ? data.mode : "dry-run";
    this.mode = rawMode === "drive" || rawMode === "guide" ? rawMode : "dry-run";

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
      this.config.mode === "builtin-llm"
        ? `voidchat-builtin-llm/1.0 (${this.config.model})`
        : "voidchat-builtin-planner/1.0";

    this.sendEnvelope("session.created", {
      session: this.sessionId,
      brain: brainTag,
      provider: this.config.provider,
      decider: this.config.mode,
      voice_local: false,
    });
    this.sendLabel("Ready", this.config.mode === "builtin-llm" ? "LLM planner ready" : "Intent + AX planner ready");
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
    for (const [cmdId, resolve] of this.pendingCmdResolvers.entries()) {
      resolve({ cmd_id: cmdId, ok: false, error: "cancelled" });
    }
    this.pendingCmdResolvers.clear();
    const waiters = this.axWaiters;
    this.axWaiters = [];
    for (const resolve of waiters) resolve();
  }

  private async runGoal(goal: string): Promise<void> {
    const gen = ++this.runGeneration;
    this.resolveAllWaiters();

    const taskId = `task_${++this.taskSeq}`;
    this.activeTaskId = taskId;
    this.activeTaskTitle = goal;
    const isAborted = () => this.closed || this.runGeneration !== gen;

    this.sendTaskUpdate(taskId, "active", goal, []);
    this.sendLabel("Thinking", goal);

    try {
      if (this.config.mode === "builtin-llm") {
        await this.runLlmLoop(taskId, goal, isAborted);
        return;
      }
      await this.runDeterministicPlan(taskId, goal, isAborted);
    } catch (err) {
      if (isAborted()) return;
      const msg = err instanceof Error ? err.message : String(err);
      this.sendTaskUpdate(taskId, "stopped", goal, [msg]);
      this.sendLabel("Error", msg);
      this.sendSay(`Task failed: ${msg}`);
      this.activeTaskId = null;
    }
  }

  private async runDeterministicPlan(
    taskId: string,
    goal: string,
    isAborted: () => boolean,
  ): Promise<void> {
    const steps = parseIntentSteps(goal);
    if (steps.length === 0) {
      this.sendSay("No actionable steps found.");
      this.sendTaskUpdate(taskId, "done", goal, ["No steps"]);
      this.sendLabel("Ready");
      this.activeTaskId = null;
      return;
    }

    const notes: string[] = [];
    const total = steps.length;
    this.sendSay(`Plan (${total} step${total === 1 ? "" : "s"}): ${steps.map((s) => this.describeStep(s)).join(" -> ")}`);

    for (let i = 0; i < steps.length; i++) {
      if (isAborted()) return;
      const step = steps[i]!;
      const label = `Step ${i + 1}/${total}: ${this.describeStep(step)}`;
      this.sendLabel("Working", label);
      notes.push(label);

      const ok = await this.executeStep(step, isAborted);
      if (isAborted()) return;

      if (!ok) {
        const failNote = `Stopped at step ${i + 1}/${total} (${this.describeStep(step)})`;
        notes.push(failNote);
        this.sendTaskUpdate(taskId, "stopped", goal, notes);
        this.sendLabel("Ready", failNote);
        this.activeTaskId = null;
        return;
      }
    }

    const summary = `Completed ${total} step${total === 1 ? "" : "s"}: ${goal}`;
    notes.push("Done");
    this.sendSay(summary);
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
        return `LLM needed: "${step.raw}"`;
    }
  }

  private async executeStep(step: PlannedStep, isAborted: () => boolean): Promise<boolean> {
    switch (step.kind) {
      case "open": {
        if (!step.app) return false;
        this.sendSay(`Opening ${step.app}.`);
        const res = await this.dispatchCommand(`open "${escapeQuoted(step.app)}"`, isAborted);
        if (!res.ok) {
          this.sendSay(`Could not open ${step.app} (${res.error ?? "failed"}).`);
          return false;
        }
        this.lastOpenedApp = step.app;
        await sleepAbortable(1100, isAborted);
        await this.requestAxRefresh(isAborted, 1000);
        return true;
      }

      case "search": {
        const query = step.query ?? "";
        if (!query) return false;
        this.sendSay(`Searching "${query}".`);

        // In dry-run mode, emit clean preview sequence without waiting for real AX updates.
        if (this.mode === "dry-run") {
          await this.dispatchCommand(`type "${escapeQuoted(query)}"`, isAborted);
          await this.dispatchCommand("press enter", isAborted);
          return true;
        }

        const tryOpenUrlFallback = async (reason: string): Promise<boolean> => {
          const appHint = (this.latestApp ?? this.lastOpenedApp ?? "").toLowerCase();
          const isBrowserOrUnknown =
            appHint === "" || /chrome|browser|firefox|brave|edge/.test(appHint);
          if (!isBrowserOrUnknown) {
            this.sendSay(reason);
            return false;
          }
          const searchUrl = `https://www.google.com/search?q=${encodeURIComponent(query)}`;
          this.sendSay(`${reason} Falling back to Chrome search URL.`);
          const urlRes = await this.dispatchCommand(
            `open_url "${escapeQuoted(searchUrl)}"`,
            isAborted,
          );
          if (!urlRes.ok) {
            this.sendSay(`Search URL fallback failed (${urlRes.error ?? "failed"}).`);
            return false;
          }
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
          // Chrome's NTP fake search box expands into an editable `url_bar` after a tap.
          await this.dispatchCommand(`click #${input.n}`, isAborted, {
            element: this.elementRef(input),
            target: this.elementCenter(input),
          });
          await sleepAbortable(450, isAborted);
          await this.requestAxRefresh(isAborted, 1200);
          input = findSearchInputElement(this.latestElements) ?? input;
        }

        if (!input) {
          return tryOpenUrlFallback("No search field found on the current screen.");
        }

        const typeLine = `type #${input.n} "${escapeQuoted(query)}"`;
        const typeRes = await this.dispatchCommand(typeLine, isAborted, {
          element: this.elementRef(input),
          target: this.elementCenter(input),
        });
        if (!typeRes.ok) {
          return tryOpenUrlFallback(`Could not enter search query (${typeRes.error ?? "failed"}).`);
        }

        await sleepAbortable(250, isAborted);
        const enterRes = await this.dispatchCommand("press enter", isAborted);
        if (!enterRes.ok) {
          return tryOpenUrlFallback(`Typed query, but submit failed (${enterRes.error ?? "failed"}).`);
        }
        await sleepAbortable(700, isAborted);
        return true;
      }

      case "close": {
        const label = step.app ?? "current app";
        this.sendSay(`Closing ${label}.`);
        this.lastOpenedApp = null;

        if (this.mode === "dry-run") {
          await this.dispatchCommand("close_app", isAborted);
          return true;
        }

        // On Samsung One UI / Android Recents, the previous app (VoidChat) may be
        // centered while the target app sits to the right. Never blind-swipe center.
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
          this.sendSay(`Could not locate ${targetApp} card in Recents; returning home safely.`);
          const closeRes = await this.dispatchCommand("close_app", isAborted);
          await sleepAbortable(350, isAborted);
          return closeRes.ok;
        }

        const cx = Math.max(40, Math.min(w - 40, Math.round(card.x + card.w / 2)));
        const startY =
          card.h >= Math.round(h * 0.2)
            ? Math.round(card.y + card.h / 2)
            : Math.min(Math.round(h * 0.62), Math.max(Math.round(card.y + card.h + h * 0.18), Math.round(h * 0.45)));
        const endY = Math.round(h * 0.12);
        await this.dispatchCommand(`drag ${cx} ${startY} ${cx} ${endY}`, isAborted);
        await sleepAbortable(450, isAborted);
        await this.dispatchCommand("press home", isAborted);
        await sleepAbortable(400, isAborted);
        return true;
      }

      case "assist": {
        this.sendSay(
          `Step "${step.raw}" needs GEMINI_API_KEY / OPENAI_API_KEY on the server or Direct Model (BYOK) in Settings.`,
        );
        return true;
      }

      case "tap": {
        const target = step.target ?? "";
        if (!target) return false;
        if (this.mode === "dry-run") {
          this.sendSay(`Would tap "${target}".`);
          return true;
        }
        await this.requestAxRefresh(isAborted, 1200);
        const match = findElementByTarget(this.latestElements, target);
        if (!match) {
          this.sendSay(`Could not find "${target}" on screen.`);
          return false;
        }
        this.sendSay(`Tapping "${target}".`);
        const res = await this.dispatchCommand(`click #${match.n}`, isAborted, {
          element: this.elementRef(match),
          target: this.elementCenter(match),
        });
        if (res.ok) await sleepAbortable(400, isAborted);
        return res.ok;
      }

      case "type": {
        const text = step.text ?? "";
        if (!text) return false;
        this.sendSay(`Typing "${text}".`);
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
        const key = step.key ?? "enter";
        const res = await this.dispatchCommand(`press ${key}`, isAborted);
        if (res.ok) await sleepAbortable(350, isAborted);
        return res.ok;
      }

      case "scroll": {
        const dir = step.direction ?? "down";
        const res = await this.dispatchCommand(`scroll ${dir}`, isAborted);
        if (res.ok) await sleepAbortable(350, isAborted);
        return res.ok;
      }

      case "wait": {
        await sleepAbortable(step.durationMs ?? 1000, isAborted);
        return true;
      }
    }
  }

  private async runLlmLoop(
    taskId: string,
    goal: string,
    isAborted: () => boolean,
  ): Promise<void> {
    const history: string[] = [];
    for (let step = 1; step <= LLM_MAX_STEPS; step++) {
      if (isAborted()) return;
      this.sendLabel("Thinking", `Step ${step}/${LLM_MAX_STEPS}`);

      let decision: LlmPlanDecision | null;
      try {
        decision = await this.askLlm(goal, history);
      } catch (err) {
        if (step === 1 && !isAborted()) {
          const msg = err instanceof Error ? err.message : String(err);
          this.sendSay(`LLM unavailable (${msg}); falling back to built-in planner.`);
          await this.runDeterministicPlan(taskId, goal, isAborted);
          return;
        }
        throw err;
      }

      if (isAborted()) return;
      if (!decision) {
        this.sendSay("LLM returned an unreadable plan.");
        this.sendTaskUpdate(taskId, "stopped", goal, history);
        this.sendLabel("Ready");
        this.activeTaskId = null;
        return;
      }

      if (decision.say) this.sendSay(decision.say);

      if (decision.commands.length === 0 || decision.done) {
        if (decision.commands.length > 0) {
          this.sendLabel("Working", `Step ${step}`);
          for (const line of decision.commands) {
            if (isAborted()) return;
            const res = await this.dispatchCommand(line, isAborted);
            history.push(`${line} -> ${res.ok ? "ok" : res.error ?? "failed"}`);
          }
        }
        this.sendTaskUpdate(taskId, "done", goal, history);
        this.sendLabel("Ready", "Done");
        this.activeTaskId = null;
        return;
      }

      this.sendLabel("Working", `Step ${step}`);
      for (const line of decision.commands) {
        if (isAborted()) return;
        const res = await this.dispatchCommand(line, isAborted);
        history.push(`${line} -> ${res.ok ? "ok" : res.error ?? "failed"}`);
      }

      await sleepAbortable(600, isAborted);
      await this.requestAxRefresh(isAborted, 1200);
    }

    this.sendSay(`Reached ${LLM_MAX_STEPS}-step safety cap.`);
    this.sendTaskUpdate(taskId, "stopped", goal, history);
    this.sendLabel("Ready", "Step cap reached");
    this.activeTaskId = null;
  }

  private async askLlm(goal: string, history: string[]): Promise<LlmPlanDecision | null> {
    const systemPrompt = [
      "You are VoidChat's Android phone automation planner speaking Open Skydive v1.",
      "Reply with STRICT JSON only: {\"commands\": string[], \"say\": string, \"done\": boolean}.",
      "Allowed commands:",
      "- open \"AppName\" (e.g. open \"Chrome\", open \"WhatsApp\")",
      "- click #N or click x y",
      "- type #N \"text\" or type \"text\"",
      "- press enter|back|home|recents|notifications|backspace",
      "- scroll up|down|left|right",
      "- drag x1 y1 x2 y2",
      "To close an app: press recents, drag center up, press home.",
      "Keep each turn minimal (1-2 commands), verify via the next AX tree & screenshot before finishing.",
    ].join("\n");

    const userText = [
      `Goal: ${goal}`,
      `Mode: ${this.mode}`,
      `Screen: ${this.latestFrameW}x${this.latestFrameH}, frontmost: ${this.latestApp ?? "unknown"}`,
      this.memory ? `Memory: ${this.memory}` : "",
      `Recent steps:\n${history.slice(-12).join("\n") || "(none)"}`,
      `AX elements:\n${formatAxTable(this.latestElements)}`,
    ]
      .filter(Boolean)
      .join("\n\n");

    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), LLM_TIMEOUT_MS);
    timeout.unref?.();

    try {
      let rawText = "";
      if (this.config.provider === "gemini") {
        const parts: Array<Record<string, unknown>> = [{ text: `${systemPrompt}\n\n${userText}` }];
        if (this.latestJpeg && this.latestJpeg.length > 0) {
          parts.push({
            inlineData: {
              mimeType: "image/jpeg",
              data: bytesToBase64(this.latestJpeg),
            },
          });
        }
        const url = `https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(this.config.model)}:generateContent?key=${encodeURIComponent(this.config.apiKey)}`;
        const res = await this.config.fetchImpl(url, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          signal: controller.signal,
          body: JSON.stringify({
            contents: [{ role: "user", parts }],
            generationConfig: { responseMimeType: "application/json", temperature: 0.1 },
          }),
        });
        if (!res.ok) throw new Error(`Gemini HTTP ${res.status}`);
        const json = (await res.json()) as {
          candidates?: Array<{ content?: { parts?: Array<{ text?: string }> } }>;
        };
        rawText = json.candidates?.[0]?.content?.parts?.[0]?.text ?? "";
      } else {
        const content: Array<Record<string, unknown>> = [{ type: "text", text: userText }];
        if (this.latestJpeg && this.latestJpeg.length > 0) {
          content.push({
            type: "image_url",
            image_url: { url: `data:image/jpeg;base64,${bytesToBase64(this.latestJpeg)}` },
          });
        }
        const res = await this.config.fetchImpl("https://api.openai.com/v1/chat/completions", {
          method: "POST",
          headers: {
            "Content-Type": "application/json",
            Authorization: `Bearer ${this.config.apiKey}`,
          },
          signal: controller.signal,
          body: JSON.stringify({
            model: this.config.model,
            temperature: 0.1,
            response_format: { type: "json_object" },
            messages: [
              { role: "system", content: systemPrompt },
              { role: "user", content },
            ],
          }),
        });
        if (!res.ok) throw new Error(`OpenAI HTTP ${res.status}`);
        const json = (await res.json()) as {
          choices?: Array<{ message?: { content?: string } }>;
        };
        rawText = json.choices?.[0]?.message?.content ?? "";
      }

      const obj = extractFirstJsonObject(rawText);
      if (!obj) return null;
      const commands = Array.isArray(obj.commands)
        ? obj.commands.filter((c): c is string => typeof c === "string" && c.trim().length > 0)
        : [];
      return {
        commands,
        say: typeof obj.say === "string" && obj.say.trim() ? obj.say.trim() : undefined,
        done: obj.done === true,
      };
    } finally {
      clearTimeout(timeout);
    }
  }

  private async requestAxRefresh(isAborted: () => boolean, timeoutMs = AX_REFRESH_TIMEOUT_MS): Promise<void> {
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
