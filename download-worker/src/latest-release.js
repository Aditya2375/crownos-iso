import { describeBucketFile, fetchFromBucket } from "./bucket.js";

const checksumsFile = "SHA256SUMS";
const freshForMilliseconds = 60 * 1000;
const checksumLine = /^([0-9a-f]{64})\s+\*?(\S+\.iso)$/m;

let cached;

async function readChecksums(env) {
  const response = await fetchFromBucket(env, checksumsFile);
  if (!response.ok) {
    await response.body?.cancel();
    return null;
  }
  const match = checksumLine.exec(await response.text());
  return match ? { sha256: match[1], name: match[2] } : null;
}

async function readLatestRelease(env) {
  const checksums = await readChecksums(env);
  if (!checksums) return null;
  const file = await describeBucketFile(env, checksums.name);
  if (file.status !== 200) return null;
  return { ...checksums, size: file.totalSize, lastModified: file.lastModified };
}

export async function latestRelease(env) {
  if (!cached || cached.expiresAt < Date.now()) {
    cached = { release: readLatestRelease(env), expiresAt: Date.now() + freshForMilliseconds };
    cached.release.catch(() => (cached = undefined));
  }
  return cached.release;
}
