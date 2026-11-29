import { latestRelease } from "./latest-release.js";

const shortCache = "public, max-age=60";

const notPublished = () =>
  new Response("No ISO is published yet\n", { status: 503, headers: { "Retry-After": "300" } });

function describe(release, origin) {
  const url = `${origin}/${release.name}`;
  return {
    name: release.name,
    size: release.size,
    sha256: release.sha256,
    published: release.lastModified ? new Date(release.lastModified).toISOString() : null,
    url,
    signature: `${url}.sig`,
    checksum: `${url}.sha256`,
  };
}

async function redirectToLatest(env, origin, suffix) {
  const release = await latestRelease(env);
  if (!release) return notPublished();
  return new Response(null, {
    status: 302,
    headers: { Location: `${origin}/${release.name}${suffix}`, "Cache-Control": shortCache },
  });
}

async function latestJson(env, origin) {
  const release = await latestRelease(env);
  if (!release) return notPublished();
  return Response.json(describe(release, origin), {
    headers: { "Access-Control-Allow-Origin": "*", "Cache-Control": shortCache },
  });
}

const latestRoutes = {
  latest: (env, origin) => redirectToLatest(env, origin, ""),
  "latest.sig": (env, origin) => redirectToLatest(env, origin, ".sig"),
  "latest.sha256": (env, origin) => redirectToLatest(env, origin, ".sha256"),
  "latest.json": latestJson,
};

export function latestRoute(fileName) {
  return Object.hasOwn(latestRoutes, fileName) ? latestRoutes[fileName] : null;
}
