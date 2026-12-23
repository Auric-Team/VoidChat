import { mkdir, readdir, stat, unlink } from "node:fs/promises";
import { dirname, join, resolve } from "node:path";
import { type Context, Hono } from "hono";
import { env } from "../../config/env";
import { buildApkZipFile } from "./zip_builder";

const DEFAULT_UPDATE_DIR = resolve(import.meta.dir, "../../../update");
const DEFAULT_CACHE_DIR = resolve(dirname(env.DB_PATH), "update-cache");
const VERSION_ID_RE = /^\d+-[a-f0-9]{12}$/;

export interface UpdateMetadata {
  versionId: string;
  fileName: string;
  apkPath: string;
  uploadedAtMs: number;
  apkSizeBytes: number;
  apkSha256: string;
  zipSizeBytes: number;
  zipSha256: string;
  zipPath: string;
  downloadUrl: string;
}

export interface IosReleaseMetadata {
  fileName: string;
  ipaPath: string;
  uploadedAtMs: number;
  sizeBytes: number;
  sha256: string;
}

export interface UpdatesRouteOptions {
  updateDir?: string;
  cacheDir?: string;
}

interface CacheFingerprint {
  apkPath: string;
  apkSizeBytes: number;
  uploadedAtMs: number;
  metadata: UpdateMetadata;
}

interface IosCacheFingerprint {
  ipaPath: string;
  sizeBytes: number;
  uploadedAtMs: number;
  metadata: IosReleaseMetadata;
}

async function findNewestReleaseFile(
  dirs: string[],
  extension: string,
): Promise<{ fileName: string; filePath: string; mtimeMs: number; size: number } | null> {
  const candidates: Array<{ fileName: string; filePath: string; mtimeMs: number; size: number }> = [];
  const lowerExt = extension.toLowerCase();

  for (const dir of dirs) {
    const entries = await readdir(dir).catch((err: NodeJS.ErrnoException) => {
      if (err.code === "ENOENT") return [] as string[];
      throw err;
    });
    for (const name of entries) {
      if (!name.toLowerCase().endsWith(lowerExt)) continue;
      const fullPath = join(dir, name);
      const info = await stat(fullPath).catch(() => null);
      if (!info || !info.isFile()) continue;
      candidates.push({
        fileName: name,
        filePath: fullPath,
        mtimeMs: Math.floor(info.mtimeMs),
        size: info.size,
      });
    }
  }

  if (candidates.length === 0) return null;
  candidates.sort((a, b) => {
    if (b.mtimeMs !== a.mtimeMs) return b.mtimeMs - a.mtimeMs;
    return b.fileName.localeCompare(a.fileName);
  });
  return candidates[0] ?? null;
}

async function sha256File(filePath: string): Promise<string> {
  const hasher = new Bun.CryptoHasher("sha256");
  const reader = Bun.file(filePath).stream().getReader();
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      if (value) hasher.update(value);
    }
  } finally {
    reader.releaseLock();
  }
  return hasher.digest("hex");
}

function parseByteRange(
  header: string,
  totalSize: number,
): { start: number; end: number } | null {
  if (!header.startsWith("bytes=")) return null;
  const spec = header.slice(6).trim();
  // Single range only.
  if (!spec || spec.includes(",")) return null;

  const dash = spec.indexOf("-");
  if (dash === -1) return null;

  const startRaw = spec.slice(0, dash).trim();
  const endRaw = spec.slice(dash + 1).trim();

  if (totalSize <= 0) return null;

  if (startRaw === "" && endRaw === "") return null;

  if (startRaw === "") {
    if (!/^\d+$/.test(endRaw)) return null;
    const suffix = Number.parseInt(endRaw, 10);
    if (!Number.isFinite(suffix) || suffix <= 0) return null;
    const len = Math.min(suffix, totalSize);
    return { start: totalSize - len, end: totalSize - 1 };
  }

  if (!/^\d+$/.test(startRaw)) return null;
  const start = Number.parseInt(startRaw, 10);
  if (!Number.isFinite(start) || start < 0 || start >= totalSize) return null;

  if (endRaw === "") {
    return { start, end: totalSize - 1 };
  }

  if (!/^\d+$/.test(endRaw)) return null;
  const end = Number.parseInt(endRaw, 10);
  if (!Number.isFinite(end) || end < start) return null;

  return { start, end: Math.min(end, totalSize - 1) };
}

export function createUpdatesRoutes(options: UpdatesRouteOptions = {}) {
  const updateDir = resolve(
    options.updateDir ?? (process.env.UPDATE_DIR?.trim() || DEFAULT_UPDATE_DIR),
  );
  const cacheDir = resolve(
    options.cacheDir ??
      (process.env.UPDATE_CACHE_DIR?.trim() || DEFAULT_CACHE_DIR),
  );

  let cached: CacheFingerprint | null = null;
  let cachedIos: IosCacheFingerprint | null = null;
  let buildInFlight: Promise<UpdateMetadata | null> | null = null;

  async function cleanupStaleZips(keepFileName: string): Promise<void> {
    const entries = await readdir(cacheDir).catch(() => [] as string[]);
    for (const name of entries) {
      if (!name.endsWith(".zip") || name === keepFileName) continue;
      await unlink(join(cacheDir, name)).catch(() => {});
    }
  }

  async function resolveLatestIos(): Promise<IosReleaseMetadata | null> {
    const newest = await findNewestReleaseFile([join(updateDir, "ios"), updateDir], ".ipa");
    if (!newest) {
      cachedIos = null;
      return null;
    }

    if (
      cachedIos &&
      cachedIos.ipaPath === newest.filePath &&
      cachedIos.sizeBytes === newest.size &&
      cachedIos.uploadedAtMs === newest.mtimeMs
    ) {
      return cachedIos.metadata;
    }

    const sha256 = await sha256File(newest.filePath);
    const metadata: IosReleaseMetadata = {
      fileName: newest.fileName,
      ipaPath: newest.filePath,
      uploadedAtMs: newest.mtimeMs,
      sizeBytes: newest.size,
      sha256,
    };
    cachedIos = {
      ipaPath: newest.filePath,
      sizeBytes: newest.size,
      uploadedAtMs: newest.mtimeMs,
      metadata,
    };
    return metadata;
  }

  async function resolveLatest(): Promise<UpdateMetadata | null> {
    const newest = await findNewestReleaseFile([join(updateDir, "android"), updateDir], ".apk");
    if (!newest) {
      cached = null;
      return null;
    }

    const apkPath = newest.filePath;
    if (
      cached &&
      cached.apkPath === apkPath &&
      cached.apkSizeBytes === newest.size &&
      cached.uploadedAtMs === newest.mtimeMs &&
      (await Bun.file(cached.metadata.zipPath).exists())
    ) {
      return cached.metadata;
    }

    if (buildInFlight) {
      return buildInFlight;
    }

    buildInFlight = (async () => {
      try {
        await mkdir(cacheDir, { recursive: true });
        const apkSha256 = await sha256File(apkPath);
        const versionId = `${newest.mtimeMs}-${apkSha256.slice(0, 12)}`;
        const zipFileName = `${versionId}.zip`;
        const zipPath = join(cacheDir, zipFileName);

        let zipSizeBytes: number;
        let zipSha256: string;

        if (await Bun.file(zipPath).exists()) {
          const zipStat = await stat(zipPath);
          zipSizeBytes = zipStat.size;
          zipSha256 = await sha256File(zipPath);
        } else {
          const built = await buildApkZipFile(
            apkPath,
            newest.fileName,
            zipPath,
            newest.mtimeMs,
          );
          zipSizeBytes = built.zipSizeBytes;
          zipSha256 = built.zipSha256;
        }

        await cleanupStaleZips(zipFileName);

        const metadata: UpdateMetadata = {
          versionId,
          fileName: newest.fileName,
          apkPath,
          uploadedAtMs: newest.mtimeMs,
          apkSizeBytes: newest.size,
          apkSha256,
          zipSizeBytes,
          zipSha256,
          zipPath,
          downloadUrl: `/api/updates/download/${versionId}`,
        };

        cached = {
          apkPath,
          apkSizeBytes: newest.size,
          uploadedAtMs: newest.mtimeMs,
          metadata,
        };
        return metadata;
      } finally {
        buildInFlight = null;
      }
    })();

    return buildInFlight;
  }

  async function serveFileWithRange(
    c: Context,
    opts: {
      filePath: string;
      totalSize: number;
      sha256: string;
      contentType: string;
      dispositionFileName: string;
      cacheControl: string;
      missingMessage: string;
    },
  ): Promise<Response> {
    const file = Bun.file(opts.filePath);
    if (!(await file.exists())) {
      return c.json({ error: opts.missingMessage }, 404);
    }

    const safeFileName = opts.dispositionFileName.replace(/["\\\r\n]/g, "_");
    const etag = `"${opts.sha256}"`;
    const commonHeaders: Record<string, string> = {
      "Content-Type": opts.contentType,
      "Accept-Ranges": "bytes",
      ETag: etag,
      "X-Content-SHA256": opts.sha256,
      "Cache-Control": opts.cacheControl,
      "Content-Disposition": `attachment; filename="${safeFileName}"`,
      "X-Content-Type-Options": "nosniff",
    };

    const rangeHeader = c.req.header("range");
    if (!rangeHeader) {
      const ifNoneMatch = c.req.header("if-none-match");
      if (ifNoneMatch && ifNoneMatch === etag) {
        return c.body(null, 304, { ETag: etag });
      }

      return new Response(file.stream(), {
        status: 200,
        headers: {
          ...commonHeaders,
          "Content-Length": String(opts.totalSize),
        },
      });
    }

    const range = parseByteRange(rangeHeader, opts.totalSize);
    if (!range) {
      return new Response(null, {
        status: 416,
        headers: {
          "Content-Range": `bytes */${opts.totalSize}`,
          "Accept-Ranges": "bytes",
        },
      });
    }

    const chunkLength = range.end - range.start + 1;
    return new Response(file.slice(range.start, range.end + 1), {
      status: 206,
      headers: {
        ...commonHeaders,
        "Content-Range": `bytes ${range.start}-${range.end}/${opts.totalSize}`,
        "Content-Length": String(chunkLength),
      },
    });
  }

  const router = new Hono();

  router.get("/latest", async (c) => {
    const latest = await resolveLatest();
    if (!latest) {
      return c.json({ available: false });
    }
    return c.json({
      available: true,
      versionId: latest.versionId,
      fileName: latest.fileName,
      uploadedAtMs: latest.uploadedAtMs,
      apkSizeBytes: latest.apkSizeBytes,
      apkSha256: latest.apkSha256,
      zipSizeBytes: latest.zipSizeBytes,
      zipSha256: latest.zipSha256,
      downloadUrl: latest.downloadUrl,
    });
  });

  async function handleAndroidApk(c: Context): Promise<Response> {
    const latest = await resolveLatest();
    if (!latest) {
      return c.json({ error: "No APK available" }, 404);
    }

    return serveFileWithRange(c, {
      filePath: latest.apkPath,
      totalSize: latest.apkSizeBytes,
      sha256: latest.apkSha256,
      contentType: "application/vnd.android.package-archive",
      dispositionFileName: latest.fileName,
      cacheControl: "no-cache",
      missingMessage: "APK file missing",
    });
  }

  async function handleIosIpa(c: Context): Promise<Response> {
    const latest = await resolveLatestIos();
    if (!latest) {
      return c.json({ error: "No iOS release uploaded yet" }, 404);
    }

    return serveFileWithRange(c, {
      filePath: latest.ipaPath,
      totalSize: latest.sizeBytes,
      sha256: latest.sha256,
      contentType: "application/octet-stream",
      dispositionFileName: latest.fileName,
      cacheControl: "no-cache",
      missingMessage: "IPA file missing",
    });
  }

  router.get("/releases", async (c) => {
    const [android, ios] = await Promise.all([resolveLatest(), resolveLatestIos()]);
    return c.json({
      android: android
        ? {
            available: true,
            fileName: android.fileName,
            sizeBytes: android.apkSizeBytes,
            sha256: android.apkSha256,
            uploadedAtMs: android.uploadedAtMs,
            downloadUrl: "/api/updates/android",
          }
        : {
            available: false,
            downloadUrl: "/api/updates/android",
          },
      ios: ios
        ? {
            available: true,
            fileName: ios.fileName,
            sizeBytes: ios.sizeBytes,
            sha256: ios.sha256,
            uploadedAtMs: ios.uploadedAtMs,
            downloadUrl: "/api/updates/ios",
          }
        : {
            available: false,
            downloadUrl: "/api/updates/ios",
          },
    });
  });

  router.get("/apk", handleAndroidApk);
  router.get("/android", handleAndroidApk);
  router.get("/ios", handleIosIpa);
  router.get("/ipa", handleIosIpa);

  router.get("/download/:versionId", async (c) => {
    const versionId = c.req.param("versionId").trim();
    if (!VERSION_ID_RE.test(versionId)) {
      return c.json({ error: "Invalid update versionId" }, 400);
    }

    const latest = await resolveLatest();
    if (!latest || latest.versionId !== versionId) {
      return c.json({ error: "Update package not found" }, 404);
    }

    return serveFileWithRange(c, {
      filePath: latest.zipPath,
      totalSize: latest.zipSizeBytes,
      sha256: latest.zipSha256,
      contentType: "application/zip",
      dispositionFileName: `voidchat-${versionId}.zip`,
      cacheControl: "public, max-age=31536000, immutable",
      missingMessage: "Update archive missing",
    });
  });

  return router;
}

export const updatesRoutes = createUpdatesRoutes();
