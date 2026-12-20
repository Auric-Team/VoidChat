import { mkdir, readFile, rename, unlink, writeFile } from "node:fs/promises";
import { basename, dirname } from "node:path";
import { deflateRawSync } from "node:zlib";

const CRC32_TABLE = (() => {
  const table = new Uint32Array(256);
  for (let i = 0; i < 256; i++) {
    let c = i;
    for (let j = 0; j < 8; j++) {
      c = (c & 1) !== 0 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    }
    table[i] = c >>> 0;
  }
  return table;
})();

export function crc32(bytes: Uint8Array): number {
  let crc = 0xffffffff;
  for (let i = 0; i < bytes.byteLength; i++) {
    const byte = bytes[i]!;
    crc = CRC32_TABLE[(crc ^ byte) & 0xff]! ^ (crc >>> 8);
  }
  return (crc ^ 0xffffffff) >>> 0;
}

function toDosDateTime(timestampMs: number): { dosTime: number; dosDate: number } {
  const d = new Date(timestampMs);
  const year = Math.min(Math.max(d.getFullYear(), 1980), 2107);
  const month = d.getMonth() + 1;
  const day = d.getDate();
  const hours = d.getHours();
  const minutes = d.getMinutes();
  const seconds = Math.floor(d.getSeconds() / 2);

  const dosTime = ((hours & 0x1f) << 11) | ((minutes & 0x3f) << 5) | (seconds & 0x1f);
  const dosDate = (((year - 1980) & 0x7f) << 9) | ((month & 0x0f) << 5) | (day & 0x1f);
  return { dosTime, dosDate };
}

export function buildSingleFileZipBuffer(
  entryName: string,
  content: Uint8Array,
  mtimeMs: number = Date.now(),
): Uint8Array {
  const safeName = basename(entryName);
  if (!safeName || safeName === "." || safeName === "..") {
    throw new Error("Invalid ZIP entry filename");
  }

  const nameBytes = new TextEncoder().encode(safeName);
  const uncompressedSize = content.byteLength;
  const checksum = crc32(content);
  const { dosTime, dosDate } = toDosDateTime(mtimeMs);

  // Use raw DEFLATE when smaller; fall back to STORE for already-compressed payloads.
  const deflated = new Uint8Array(deflateRawSync(content, { level: 6 }));
  const useDeflate = deflated.byteLength < uncompressedSize;
  const payload = useDeflate ? deflated : content;
  const method = useDeflate ? 8 : 0;
  const compressedSize = payload.byteLength;

  if (uncompressedSize > 0xffffffff || compressedSize > 0xffffffff) {
    throw new Error("ZIP entry exceeds 4 GiB standard ZIP limit");
  }

  const localHeaderSize = 30 + nameBytes.byteLength;
  const centralHeaderSize = 46 + nameBytes.byteLength;
  const eocdSize = 22;
  const centralOffset = localHeaderSize + compressedSize;
  const totalSize = centralOffset + centralHeaderSize + eocdSize;

  const out = new Uint8Array(totalSize);
  const view = new DataView(out.buffer, out.byteOffset, out.byteLength);

  // Local file header (PK\x03\x04)
  view.setUint32(0, 0x04034b50, true);
  view.setUint16(4, 20, true); // version needed: 2.0
  view.setUint16(6, 0x0800, true); // UTF-8 filename flag
  view.setUint16(8, method, true);
  view.setUint16(10, dosTime, true);
  view.setUint16(12, dosDate, true);
  view.setUint32(14, checksum, true);
  view.setUint32(18, compressedSize, true);
  view.setUint32(22, uncompressedSize, true);
  view.setUint16(26, nameBytes.byteLength, true);
  view.setUint16(28, 0, true); // extra field length
  out.set(nameBytes, 30);

  // File data
  out.set(payload, localHeaderSize);

  // Central directory header (PK\x01\x02)
  let cd = centralOffset;
  view.setUint32(cd, 0x02014b50, true);
  view.setUint16(cd + 4, 20, true); // version made by
  view.setUint16(cd + 6, 20, true); // version needed
  view.setUint16(cd + 8, 0x0800, true); // UTF-8 flag
  view.setUint16(cd + 10, method, true);
  view.setUint16(cd + 12, dosTime, true);
  view.setUint16(cd + 14, dosDate, true);
  view.setUint32(cd + 16, checksum, true);
  view.setUint32(cd + 20, compressedSize, true);
  view.setUint32(cd + 24, uncompressedSize, true);
  view.setUint16(cd + 28, nameBytes.byteLength, true);
  view.setUint16(cd + 30, 0, true); // extra field length
  view.setUint16(cd + 32, 0, true); // file comment length
  view.setUint16(cd + 34, 0, true); // disk number start
  view.setUint16(cd + 36, 0, true); // internal file attributes
  view.setUint32(cd + 38, 0, true); // external file attributes
  view.setUint32(cd + 42, 0, true); // relative offset of local header
  out.set(nameBytes, cd + 46);

  // End of central directory record (PK\x05\x06)
  const eocd = centralOffset + centralHeaderSize;
  view.setUint32(eocd, 0x06054b50, true);
  view.setUint16(eocd + 4, 0, true); // disk number
  view.setUint16(eocd + 6, 0, true); // central dir disk
  view.setUint16(eocd + 8, 1, true); // entries on this disk
  view.setUint16(eocd + 10, 1, true); // total entries
  view.setUint32(eocd + 12, centralHeaderSize, true);
  view.setUint32(eocd + 16, centralOffset, true);
  view.setUint16(eocd + 20, 0, true); // comment length

  return out;
}

export async function buildApkZipFile(
  apkPath: string,
  entryName: string,
  outputZipPath: string,
  mtimeMs: number = Date.now(),
): Promise<{ zipSizeBytes: number; zipSha256: string }> {
  const apkBytes = new Uint8Array(await readFile(apkPath));
  const zipBytes = buildSingleFileZipBuffer(entryName, apkBytes, mtimeMs);

  const hasher = new Bun.CryptoHasher("sha256");
  hasher.update(zipBytes);
  const zipSha256 = hasher.digest("hex");

  await mkdir(dirname(outputZipPath), { recursive: true });
  const tempPath = `${outputZipPath}.${crypto.randomUUID()}.tmp`;
  try {
    await writeFile(tempPath, zipBytes);
    await rename(tempPath, outputZipPath);
  } catch (err) {
    await unlink(tempPath).catch(() => {});
    throw err;
  }

  return {
    zipSizeBytes: zipBytes.byteLength,
    zipSha256,
  };
}
