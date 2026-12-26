// Sends old and alternate addresses to lelvo.app, keeping the path. Older app builds link to the workers.dev address,
// so that redirect has to stay. Exact hostnames only: pull request previews live on *-lelvo.mshahilkv.workers.dev.
const REDIRECT_HOSTS = new Set(["www.lelvo.app", "lelvo.mshahilkv.workers.dev"]);

// Lets iPhones save a library's passphrase in the Passwords app for the Lelvo app (Associated Domains). Apple fetches it
// from lelvo.app over HTTPS with no redirect; served here so it's always JSON. The prefix is the Apple team that signs
// the app.
const APPLE_APP_SITE_ASSOCIATION = JSON.stringify({ webcredentials: { apps: ["47PTVGK8BJ.app.lelvo.ios"] } });

const REPO = "shahil-kv/Lelvo";
const RELEASES_LATEST_PAGE = `https://github.com/${REPO}/releases/latest`;
const MAC_FALLBACK = `${RELEASES_LATEST_PAGE}/download/Lelvo.dmg`;
const RELEASE_CACHE_TTL = 300; // 5 minutes at Cloudflare's edge

async function getLatestRelease() {
  const cache = caches.default;
  const cacheKey = new Request("https://lelvo.app/__cache/github-latest-release");
  const cached = await cache.match(cacheKey);
  if (cached) return cached.json();

  const res = await fetch(`https://api.github.com/repos/${REPO}/releases/latest`, {
    headers: {
      "User-Agent": "lelvo-website-worker",
      Accept: "application/vnd.github+json",
    },
  });
  if (!res.ok) return null;

  const data = await res.json();
  const assets = Array.isArray(data.assets) ? data.assets : [];
  const dmg = assets.find((a) => typeof a.name === "string" && a.name.endsWith(".dmg"));
  const apk = assets.find((a) => typeof a.name === "string" && a.name.endsWith(".apk"));
  const tag = typeof data.tag_name === "string" ? data.tag_name : "";
  const version = tag.replace(/^v/, "");

  const payload = {
    version,
    tag,
    url: typeof data.html_url === "string" ? data.html_url : RELEASES_LATEST_PAGE,
    mac: dmg?.browser_download_url || MAC_FALLBACK,
    android: apk?.browser_download_url || RELEASES_LATEST_PAGE,
  };

  await cache.put(
    cacheKey,
    new Response(JSON.stringify(payload), {
      headers: {
        "Content-Type": "application/json",
        "Cache-Control": `public, max-age=${RELEASE_CACHE_TTL}`,
      },
    })
  );
  return payload;
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname === "/.well-known/apple-app-site-association" || url.pathname === "/apple-app-site-association") {
      return new Response(APPLE_APP_SITE_ASSOCIATION, {
        headers: { "Content-Type": "application/json", "Cache-Control": "public, max-age=3600" },
      });
    }
    // Google indexed http://lelvo.app/changelog; plain HTTP gets the same permanent redirect. Not for localhost (wrangler dev).
    if (url.protocol === "http:" && url.hostname === "lelvo.app") {
      return Response.redirect(`https://lelvo.app${url.pathname}${url.search}`, 301);
    }
    if (REDIRECT_HOSTS.has(url.hostname)) {
      return Response.redirect(`https://lelvo.app${url.pathname}${url.search}`, 301);
    }

    // Dynamic latest GitHub Release downloads & metadata (cached at Cloudflare's edge, zero third-party browser requests).
    if (url.pathname === "/download/mac") {
      const latest = await getLatestRelease().catch(() => null);
      return Response.redirect(latest?.mac || MAC_FALLBACK, 302);
    }
    if (url.pathname === "/download/android") {
      const latest = await getLatestRelease().catch(() => null);
      return Response.redirect(latest?.android || RELEASES_LATEST_PAGE, 302);
    }
    if (url.pathname === "/api/latest") {
      const latest = await getLatestRelease().catch(() => null);
      if (!latest) {
        return new Response(JSON.stringify({ error: "unavailable" }), {
          status: 503,
          headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
        });
      }
      return new Response(JSON.stringify(latest), {
        headers: {
          "Content-Type": "application/json",
          "Cache-Control": `public, max-age=${RELEASE_CACHE_TTL}`,
        },
      });
    }

    return env.ASSETS.fetch(request);
  },
};
