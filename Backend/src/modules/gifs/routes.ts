import { Hono } from "hono";
import { env } from "../../config/env";
import { type AppVariables, authMiddleware } from "../../middleware/auth";

export interface NormalizedGif {
  id: string;
  title: string;
  previewUrl: string;
  url: string;
  width: number;
  height: number;
}

export interface GifsRouteOptions {
  fetchFn?: typeof fetch;
  klipyApiKey?: string;
  tenorApiKey?: string;
}

const DEFAULT_TENOR_PUBLIC_KEY = "LIVDSRZULELA";

function parseLimit(raw: string | undefined): number {
  if (!raw) return 24;
  const parsed = Number.parseInt(raw, 10);
  if (!Number.isFinite(parsed) || parsed < 1) return 24;
  return Math.min(parsed, 50);
}

function asRecord(value: unknown): Record<string, unknown> | null {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : null;
}

function asNumber(value: unknown, fallback = 0): number {
  return typeof value === "number" && Number.isFinite(value) ? value : fallback;
}

function asString(value: unknown): string {
  return typeof value === "string" ? value : "";
}

function normalizeKlipy(json: unknown): NormalizedGif[] {
  const root = asRecord(json);
  const dataObj = asRecord(root?.data);
  const rawItems = Array.isArray(dataObj?.data)
    ? dataObj.data
    : Array.isArray(root?.data)
      ? root.data
      : [];

  const gifs: NormalizedGif[] = [];
  for (const item of rawItems) {
    const rec = asRecord(item);
    if (!rec) continue;
    const file = asRecord(rec.file);
    const md = asRecord(file?.md);
    const hd = asRecord(file?.hd);
    const sm = asRecord(file?.sm);
    const mdGif = asRecord(md?.gif) ?? asRecord(md?.webp);
    const hdGif = asRecord(hd?.gif) ?? asRecord(hd?.webp) ?? mdGif;
    const smGif = asRecord(sm?.gif) ?? asRecord(sm?.webp) ?? mdGif;

    const previewUrl = asString(smGif?.url) || asString(mdGif?.url) || asString(rec.preview_url);
    const url = asString(hdGif?.url) || asString(mdGif?.url) || asString(rec.url) || previewUrl;
    if (!previewUrl && !url) continue;

    const id = asString(rec.id) || String(rec.slug ?? rec.id ?? "");
    if (!id) continue;

    gifs.push({
      id,
      title: asString(rec.title),
      previewUrl: previewUrl || url,
      url: url || previewUrl,
      width: asNumber(hdGif?.width, asNumber(mdGif?.width, 320)),
      height: asNumber(hdGif?.height, asNumber(mdGif?.height, 240)),
    });
  }
  return gifs;
}

function normalizeTenor(json: unknown): NormalizedGif[] {
  const root = asRecord(json);
  const rawResults = Array.isArray(root?.results) ? root.results : [];

  const gifs: NormalizedGif[] = [];
  for (const item of rawResults) {
    const rec = asRecord(item);
    if (!rec) continue;

    const id = asString(rec.id);
    if (!id) continue;

    const mediaFormats = asRecord(rec.media_formats);
    const mediaArr = Array.isArray(rec.media) ? asRecord(rec.media[0]) : null;

    const fullObj =
      asRecord(mediaFormats?.gif) ??
      asRecord(mediaFormats?.mediumgif) ??
      asRecord(mediaArr?.gif) ??
      asRecord(mediaArr?.mediumgif);
    const previewObj =
      asRecord(mediaFormats?.tinygif) ??
      asRecord(mediaFormats?.nanogif) ??
      asRecord(mediaArr?.tinygif) ??
      asRecord(mediaArr?.nanogif) ??
      fullObj;

    const url = asString(fullObj?.url);
    const previewUrl = asString(previewObj?.url) || url;
    if (!url && !previewUrl) continue;

    const fullDims = Array.isArray(fullObj?.dims) ? fullObj.dims : [];
    const previewDims = Array.isArray(previewObj?.dims) ? previewObj.dims : [];

    gifs.push({
      id,
      title: asString(rec.content_description) || asString(rec.title),
      previewUrl: previewUrl || url,
      url: url || previewUrl,
      width: asNumber(fullDims[0], asNumber(previewDims[0], 320)),
      height: asNumber(fullDims[1], asNumber(previewDims[1], 240)),
    });
  }
  return gifs;
}

export function createGifsRoutes(options: GifsRouteOptions = {}) {
  const router = new Hono<{ Variables: AppVariables }>();
  router.use("*", authMiddleware);

  const fetchImpl = options.fetchFn ?? fetch;

  async function queryGifs(kind: "trending" | "search", query: string, limit: number) {
    const klipyKey = (options.klipyApiKey ?? env.KLIPY_API_KEY).trim();
    const tenorKey = (options.tenorApiKey ?? env.TENOR_API_KEY).trim() || DEFAULT_TENOR_PUBLIC_KEY;

    if (klipyKey.length > 0) {
      const encodedKey = encodeURIComponent(klipyKey);
      const endpoint =
        kind === "trending"
          ? `https://api.klipy.com/api/v1/${encodedKey}/gifs/trending?per_page=${limit}&page=1`
          : `https://api.klipy.com/api/v1/${encodedKey}/gifs/search?q=${encodeURIComponent(query)}&per_page=${limit}&page=1`;
      try {
        const res = await fetchImpl(endpoint, { signal: AbortSignal.timeout(6000) });
        if (res.ok) {
          const payload = await res.json();
          return { gifs: normalizeKlipy(payload), provider: "klipy" as const };
        }
      } catch {
        // Fall through to Tenor fallback.
      }
    }

    const tenorEndpoint =
      kind === "trending"
        ? `https://g.tenor.com/v1/trending?key=${encodeURIComponent(tenorKey)}&limit=${limit}`
        : `https://g.tenor.com/v1/search?q=${encodeURIComponent(query)}&key=${encodeURIComponent(tenorKey)}&limit=${limit}`;

    try {
      const res = await fetchImpl(tenorEndpoint, { signal: AbortSignal.timeout(6000) });
      if (!res.ok) {
        return { gifs: [] as NormalizedGif[], provider: "tenor" as const };
      }
      const payload = await res.json();
      return { gifs: normalizeTenor(payload), provider: "tenor" as const };
    } catch {
      return { gifs: [] as NormalizedGif[], provider: "tenor" as const };
    }
  }

  router.get("/trending", async (c) => {
    const limit = parseLimit(c.req.query("limit"));
    const result = await queryGifs("trending", "", limit);
    return c.json(result);
  });

  router.get("/search", async (c) => {
    const query = (c.req.query("q") ?? "").trim();
    const limit = parseLimit(c.req.query("limit"));
    if (!query) {
      const result = await queryGifs("trending", "", limit);
      return c.json(result);
    }
    const result = await queryGifs("search", query, limit);
    return c.json(result);
  });

  return router;
}

export const gifsRoutes = createGifsRoutes();
