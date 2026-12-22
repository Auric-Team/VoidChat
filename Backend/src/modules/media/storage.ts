import { mkdir, unlink } from "node:fs/promises";
import { dirname, extname, isAbsolute, relative, resolve } from "node:path";

export const ALLOWED_MIME_TYPES = new Set<string>([
  "image/webp",
  "image/jpeg",
  "image/png",
  "image/gif",
  "video/mp4",
  "video/quicktime",
  "video/webm",
  "video/x-matroska",
  "audio/ogg",
  "audio/webm",
  "audio/mp4",
  "audio/m4a",
  "audio/x-m4a",
  "audio/aac",
  "audio/mpeg",
  "application/pdf",
  "application/zip",
  "application/x-zip-compressed",
  "application/x-rar-compressed",
  "application/x-7z-compressed",
  "application/msword",
  "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
  "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
  "application/vnd.openxmlformats-officedocument.presentationml.presentation",
  "text/plain",
  "text/csv",
  "application/json",
  "application/octet-stream",
]);

const MIME_EXTENSIONS: Record<string, string> = {
  "image/webp": ".webp",
  "image/jpeg": ".jpg",
  "image/png": ".png",
  "image/gif": ".gif",
  "video/mp4": ".mp4",
  "video/quicktime": ".mov",
  "video/webm": ".webm",
  "video/x-matroska": ".mkv",
  "audio/ogg": ".ogg",
  "audio/webm": ".webm",
  "audio/mp4": ".m4a",
  "audio/m4a": ".m4a",
  "audio/x-m4a": ".m4a",
  "audio/aac": ".aac",
  "audio/mpeg": ".mp3",
  "application/pdf": ".pdf",
  "application/zip": ".zip",
  "application/x-zip-compressed": ".zip",
  "application/x-rar-compressed": ".rar",
  "application/x-7z-compressed": ".7z",
  "application/msword": ".doc",
  "application/vnd.openxmlformats-officedocument.wordprocessingml.document": ".docx",
  "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": ".xlsx",
  "application/vnd.openxmlformats-officedocument.presentationml.presentation": ".pptx",
  "text/plain": ".txt",
  "text/csv": ".csv",
  "application/json": ".json",
  "application/octet-stream": ".bin",
};

export interface SavedMedia {
  storageKey: string;
  sha256: string;
  sizeBytes: number;
  mimeType: string;
}

export interface MediaStorage {
  save(
    data: Uint8Array | ArrayBuffer | Blob,
    mimeType: string,
    suggestedName?: string,
  ): Promise<SavedMedia>;
  readStream(storageKey: string): Promise<ReadableStream<Uint8Array> | null>;
  remove(storageKey: string): Promise<void>;
}

export function normalizeMimeType(mimeType: string): string {
  const normalized = mimeType.split(";")[0]?.trim().toLowerCase() ?? "";
  return normalized;
}

export function assertAllowedMimeType(mimeType: string): string {
  const normalized = normalizeMimeType(mimeType);
  if (!ALLOWED_MIME_TYPES.has(normalized)) {
    throw new UnsupportedMediaTypeError(
      `Unsupported media MIME type: ${normalized || "unknown"}`,
    );
  }
  return normalized;
}

export class UnsupportedMediaTypeError extends Error {
  readonly status = 415;
  constructor(message: string) {
    super(message);
    this.name = "UnsupportedMediaTypeError";
  }
}

export function computeSha256Hex(bytes: Uint8Array): string {
  const hasher = new Bun.CryptoHasher("sha256");
  hasher.update(bytes);
  return hasher.digest("hex");
}

function resolveExtension(mimeType: string, suggestedName?: string): string {
  const mapped = MIME_EXTENSIONS[mimeType];
  if (mapped) return mapped;
  if (suggestedName) {
    const ext = extname(suggestedName).toLowerCase();
    if (/^\.[a-z0-9]{1,8}$/.test(ext)) return ext;
  }
  return ".bin";
}

function generateStorageKey(sha256: string, ext: string): string {
  const shardA = sha256.slice(0, 2);
  const shardB = sha256.slice(2, 4);
  const nonce = crypto.randomUUID().replaceAll("-", "");
  return `${shardA}/${shardB}/${sha256.slice(0, 16)}-${nonce}${ext}`;
}

export class LocalDiskMediaStorage implements MediaStorage {
  readonly baseDir: string;

  constructor(baseDir: string = process.env.MEDIA_DIR ?? "./data/media") {
    this.baseDir = resolve(baseDir);
  }

  private resolveSafePath(storageKey: string): string {
    if (!storageKey || storageKey.includes("\0")) {
      throw new Error("Invalid storage key");
    }
    const target = resolve(this.baseDir, storageKey);
    const rel = relative(this.baseDir, target);
    if (!rel || rel.startsWith("..") || isAbsolute(rel)) {
      throw new Error("Storage key escapes base directory");
    }
    return target;
  }

  async save(
    data: Uint8Array | ArrayBuffer | Blob,
    mimeType: string,
    suggestedName?: string,
  ): Promise<SavedMedia> {
    const normalizedMime = assertAllowedMimeType(mimeType);
    const bytes =
      data instanceof Uint8Array
        ? data
        : data instanceof ArrayBuffer
          ? new Uint8Array(data)
          : new Uint8Array(await data.arrayBuffer());

    const sha256 = computeSha256Hex(bytes);
    const ext = resolveExtension(normalizedMime, suggestedName);
    const storageKey = generateStorageKey(sha256, ext);
    const fullPath = this.resolveSafePath(storageKey);

    await mkdir(dirname(fullPath), { recursive: true });
    await Bun.write(fullPath, bytes);

    return {
      storageKey,
      sha256,
      sizeBytes: bytes.byteLength,
      mimeType: normalizedMime,
    };
  }

  async readStream(storageKey: string): Promise<ReadableStream<Uint8Array> | null> {
    const fullPath = this.resolveSafePath(storageKey);
    const file = Bun.file(fullPath);
    if (!(await file.exists())) {
      return null;
    }
    return file.stream();
  }

  async remove(storageKey: string): Promise<void> {
    const fullPath = this.resolveSafePath(storageKey);
    try {
      await unlink(fullPath);
    } catch (err) {
      if ((err as NodeJS.ErrnoException).code !== "ENOENT") {
        throw err;
      }
    }
  }
}

export interface S3MediaStorageConfig {
  bucket: string;
  endpoint?: string;
  region?: string;
  prefix?: string;
}

export interface S3ObjectHandle {
  exists(): Promise<boolean>;
  stream(): ReadableStream<Uint8Array>;
  write(data: Uint8Array, options?: { type?: string }): Promise<number>;
  delete(): Promise<void>;
}

export interface S3ClientAdapter {
  file(key: string): S3ObjectHandle;
}

/**
 * Production S3-compatible MediaStorage adapter.
 * Accepts Bun.S3Client directly or any adapter implementing S3ClientAdapter.
 */
export class S3MediaStorage implements MediaStorage {
  private readonly prefix: string;

  constructor(
    private readonly client: S3ClientAdapter,
    readonly config: S3MediaStorageConfig,
  ) {
    this.prefix = config.prefix ? config.prefix.replace(/^\/+|\/+$/g, "") + "/" : "";
  }

  private fullKey(storageKey: string): string {
    const cleaned = storageKey.replace(/^\/+/, "");
    if (!cleaned || cleaned.includes("..") || cleaned.includes("\0")) {
      throw new Error("Invalid S3 storage key");
    }
    return `${this.prefix}${cleaned}`;
  }

  async save(
    data: Uint8Array | ArrayBuffer | Blob,
    mimeType: string,
    suggestedName?: string,
  ): Promise<SavedMedia> {
    const normalizedMime = assertAllowedMimeType(mimeType);
    const bytes =
      data instanceof Uint8Array
        ? data
        : data instanceof ArrayBuffer
          ? new Uint8Array(data)
          : new Uint8Array(await data.arrayBuffer());

    const sha256 = computeSha256Hex(bytes);
    const ext = resolveExtension(normalizedMime, suggestedName);
    const storageKey = generateStorageKey(sha256, ext);
    await this.client.file(this.fullKey(storageKey)).write(bytes, {
      type: normalizedMime,
    });

    return {
      storageKey,
      sha256,
      sizeBytes: bytes.byteLength,
      mimeType: normalizedMime,
    };
  }

  async readStream(storageKey: string): Promise<ReadableStream<Uint8Array> | null> {
    const handle = this.client.file(this.fullKey(storageKey));
    if (!(await handle.exists())) {
      return null;
    }
    return handle.stream();
  }

  async remove(storageKey: string): Promise<void> {
    await this.client.file(this.fullKey(storageKey)).delete();
  }
}
