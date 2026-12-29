// Sends old and alternate addresses to lelvo.app, keeping the path. Older app builds link to the workers.dev address,
// so that redirect has to stay. Exact hostnames only: pull request previews live on *-lelvo.mshahilkv.workers.dev.
const REDIRECT_HOSTS = new Set(["www.lelvo.app", "lelvo.mshahilkv.workers.dev"]);

// Lets iPhones save a library's passphrase in the Passwords app for the Lelvo app (Associated Domains). Apple fetches it
// from lelvo.app over HTTPS with no redirect; served here so it's always JSON. The prefix is the Apple team that signs
// the app.
const APPLE_APP_SITE_ASSOCIATION = JSON.stringify({ webcredentials: { apps: ["47PTVGK8BJ.app.lelvo.ios"] } });

const DRIVE_FILE_ID_RE = /^[A-Za-z0-9_-]{10,128}$/;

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

    // Stateless zero-knowledge ciphertext byte-proxy for Google Drive encrypted share links (/s/blob/<driveFileId>).
    // The decryption key lives strictly in the browser's #fragment and never reaches this Worker.
    if (url.pathname.startsWith("/s/blob/")) {
      if (request.method !== "GET" && request.method !== "HEAD") {
        return new Response("Method Not Allowed", { status: 405 });
      }
      const fileId = url.pathname.slice("/s/blob/".length);
      if (!DRIVE_FILE_ID_RE.test(fileId)) {
        return new Response("Bad Request", { status: 400 });
      }
      const upstreamUrl = `https://drive.usercontent.google.com/download?id=${encodeURIComponent(fileId)}&export=download&confirm=t`;
      const upstream = await fetch(upstreamUrl, { method: request.method, redirect: "follow" });
      if (!upstream.ok) {
        return new Response("Not Found", { status: upstream.status === 404 ? 404 : 502 });
      }
      // Reject Google HTML error/sign-in pages so the viewer gets a clean revoked/missing error.
      const ct = (upstream.headers.get("content-type") || "").toLowerCase();
      if (ct.includes("text/html")) {
        return new Response("Not Found", { status: 404 });
      }
      return new Response(upstream.body, {
        status: 200,
        headers: {
          "Content-Type": "application/octet-stream",
          "Cache-Control": "no-store",
          "Referrer-Policy": "no-referrer",
          "Cross-Origin-Resource-Policy": "same-origin",
          "X-Content-Type-Options": "nosniff",
          "X-Robots-Tag": "noindex, nofollow",
        },
      });
    }

    // Serve the static encrypted share viewer for /s/d/<manifestId> paths with locked-down security headers.
    if (url.pathname.startsWith("/s/d/")) {
      const manifestId = url.pathname.slice("/s/d/".length);
      if (!DRIVE_FILE_ID_RE.test(manifestId)) {
        return new Response("Not Found", { status: 404 });
      }
      const viewerUrl = new URL("/s/index.html", url.origin);
      const assetRes = await env.ASSETS.fetch(new Request(viewerUrl, request));
      const headers = new Headers(assetRes.headers);
      headers.set("Cache-Control", "no-store");
      headers.set("Referrer-Policy", "no-referrer");
      headers.set("X-Frame-Options", "DENY");
      headers.set("X-Content-Type-Options", "nosniff");
      headers.set("X-Robots-Tag", "noindex, nofollow");
      headers.set(
        "Content-Security-Policy",
        "default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src blob: data:; media-src blob:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
      );
      return new Response(assetRes.body, { status: assetRes.status, headers });
    }

    return env.ASSETS.fetch(request);
  },
};
