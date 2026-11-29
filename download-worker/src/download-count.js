import { requestedByteRange } from "./byte-range.js";

const source = "cloudflare";

// A download starts at byte 0. Resumed downloads and the later parts of a
// segmented download ask for a later byte, so each download is counted once.
function startsDownload(request, fileName, totalSize) {
  if (request.method !== "GET" || !fileName.endsWith(".iso")) return false;
  const range = requestedByteRange(request.headers.get("Range"), totalSize);
  return range === null || range.start === 0;
}

export function countDownload(request, env, context, fileName, totalSize) {
  if (!env.DOWNLOAD_LEDGER || !startsDownload(request, fileName, totalSize)) return;
  const download = {
    source,
    country: request.cf?.country ?? null,
    userAgent: request.headers.get("User-Agent"),
  };
  context.waitUntil(
    env.DOWNLOAD_LEDGER.record(download).catch((error) => console.error("download not counted", error)),
  );
}
