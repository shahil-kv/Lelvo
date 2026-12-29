// Sends old and alternate addresses to lelvo.app, keeping the path. Older app builds link to the workers.dev address,
// so that redirect has to stay. Exact hostnames only: pull request previews live on *-lelvo.mshahilkv.workers.dev.
const REDIRECT_HOSTS = new Set(["www.lelvo.app", "lelvo.mshahilkv.workers.dev"]);

// Lets iPhones save a library's passphrase in the Passwords app for the Lelvo app (Associated Domains). Apple fetches it
// from lelvo.app over HTTPS with no redirect; served here so it's always JSON. The prefix is the Apple team that signs
// the app.
const APPLE_APP_SITE_ASSOCIATION = JSON.stringify({ webcredentials: { apps: ["47PTVGK8BJ.app.lelvo.ios"] } });

const DRIVE_FILE_ID_RE = /^[A-Za-z0-9_-]{10,128}$/;
// Hard cap matching ShareLink.maxItemBytes (100 MiB) + encryption/framing overhead.
const MAX_SHARE_BLOB_BYTES = 110 * 1024 * 1024;
const MAX_SHARE_REDIRECTS = 3;

const REPO = "shahil-kv/Lelvo";
const RELEASES_LATEST_PAGE = `https://github.com/${REPO}/releases/latest`;
const MAC_FALLBACK = `${RELEASES_LATEST_PAGE}/download/Lelvo.dmg`;
const RELEASE_CACHE_TTL = 300; // 5 minutes at Cloudflare's edge

const SECURITY_HEADERS = {
  "Strict-Transport-Security": "max-age=31536000; includeSubDomains",
  "X-Content-Type-Options": "nosniff",
  "Referrer-Policy": "strict-origin-when-cross-origin",
};

function secureRedirect(location, status) {
  return new Response(null, {
    status,
    headers: { ...SECURITY_HEADERS, Location: location },
  });
}

function isAllowedDriveHost(hostname) {
  const host = (hostname || "").toLowerCase();
  return (
    host === "drive.google.com" ||
    host === "drive.usercontent.google.com" ||
    host.endsWith(".google.com") ||
    host.endsWith(".googleusercontent.com")
  );
}

function isSameOriginShareRequest(request, url) {
  const fetchSite = request.headers.get("Sec-Fetch-Site");
  if (fetchSite !== null) {
    return fetchSite === "same-origin";
  }
  const referer = request.headers.get("Referer");
  if (!referer) return false;
  try {
    return new URL(referer).origin === url.origin;
  } catch (_) {
    return false;
  }
}

async function fetchDriveBlob(fileId, method) {
  let currentUrl = `https://drive.usercontent.google.com/download?id=${encodeURIComponent(fileId)}&export=download&confirm=t`;
  for (let hop = 0; hop <= MAX_SHARE_REDIRECTS; hop++) {
    const res = await fetch(currentUrl, { method, redirect: "manual" });
    if (res.status >= 300 && res.status < 400) {
      const loc = res.headers.get("location");
      if (!loc || hop === MAX_SHARE_REDIRECTS) return null;
      let next;
      try {
        next = new URL(loc, currentUrl);
      } catch (_) {
        return null;
      }
      if (next.protocol !== "https:" || !isAllowedDriveHost(next.hostname)) {
        return null;
      }
      currentUrl = next.toString();
      continue;
    }
    return res;
  }
  return null;
}

function limitByteStream(body, maxBytes) {
  let total = 0;
  const counter = new TransformStream({
    transform(chunk, controller) {
      total += chunk.byteLength;
      if (total > maxBytes) {
        controller.error(new Error("Payload exceeds maximum allowed size"));
        return;
      }
      controller.enqueue(chunk);
    },
  });
  body.pipeTo(counter.writable).catch(() => {});
  return counter.readable;
}

async function resolveViaRedirect() {
  // Following the HTML /releases/latest redirect avoids GitHub's 60 req/hr unauthenticated API rate limit
  // on shared Cloudflare egress IPs.
  const res = await fetch(RELEASES_LATEST_PAGE, {
    method: "HEAD",
    redirect: "manual",
    headers: { "User-Agent": "lelvo-website-worker" },
  });
  const loc = res.headers.get("location") || "";
  const match = loc.match(/\/releases\/tag\/(v?([0-9]+\.[0-9]+\.[0-9]+[^/?#]*))$/);
  if (!match) return null;
  const tag = match[1];
  const version = match[2];
  return {
    version,
    tag,
    url: `https://github.com/${REPO}/releases/tag/${encodeURIComponent(tag)}`,
    mac: `https://github.com/${REPO}/releases/download/${encodeURIComponent(tag)}/Lelvo.dmg`,
    android: `https://github.com/${REPO}/releases/download/${encodeURIComponent(tag)}/Lelvo-${encodeURIComponent(version)}.apk`,
  };
}

async function getLatestRelease(env) {
  const cache = caches.default;
  const cacheKey = new Request("https://lelvo.app/__cache/github-latest-release");
  const cached = await cache.match(cacheKey);
  if (cached) return cached.json();

  let payload = null;
  const headers = {
    "User-Agent": "lelvo-website-worker",
    Accept: "application/vnd.github+json",
  };
  if (env?.GITHUB_TOKEN) {
    headers.Authorization = `Bearer ${env.GITHUB_TOKEN}`;
  }
  const res = await fetch(`https://api.github.com/repos/${REPO}/releases/latest`, { headers });
  if (res.ok) {
    const data = await res.json();
    const assets = Array.isArray(data.assets) ? data.assets : [];
    const dmg = assets.find((a) => typeof a.name === "string" && a.name.endsWith(".dmg"));
    const apk = assets.find((a) => typeof a.name === "string" && a.name.endsWith(".apk"));
    const tag = typeof data.tag_name === "string" ? data.tag_name : "";
    const version = tag.replace(/^v/, "");
    payload = {
      version,
      tag,
      url: typeof data.html_url === "string" ? data.html_url : RELEASES_LATEST_PAGE,
      mac: dmg?.browser_download_url || MAC_FALLBACK,
      android: apk?.browser_download_url || RELEASES_LATEST_PAGE,
    };
  } else {
    payload = await resolveViaRedirect();
  }
  if (!payload) return null;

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
        headers: {
          ...SECURITY_HEADERS,
          "Content-Type": "application/json",
          "Cache-Control": "public, max-age=3600",
        },
      });
    }
    // Google indexed http://lelvo.app/changelog; plain HTTP gets the same permanent redirect. Not for localhost (wrangler dev).
    if (url.protocol === "http:" && url.hostname === "lelvo.app") {
      return secureRedirect(`https://lelvo.app${url.pathname}${url.search}`, 301);
    }
    if (REDIRECT_HOSTS.has(url.hostname)) {
      return secureRedirect(`https://lelvo.app${url.pathname}${url.search}`, 301);
    }

    // Dynamic latest GitHub Release downloads & metadata (cached at Cloudflare's edge, zero third-party browser requests).
    if (url.pathname === "/download/mac") {
      const latest = await getLatestRelease(env).catch(() => null);
      return secureRedirect(latest?.mac || MAC_FALLBACK, 302);
    }
    if (url.pathname === "/download/android") {
      const latest = await getLatestRelease(env).catch(() => null);
      return secureRedirect(latest?.android || RELEASES_LATEST_PAGE, 302);
    }
    if (url.pathname === "/api/latest") {
      const latest = await getLatestRelease(env).catch(() => null);
      if (!latest) {
        return new Response(JSON.stringify({ error: "unavailable" }), {
          status: 503,
          headers: { ...SECURITY_HEADERS, "Content-Type": "application/json", "Cache-Control": "no-store" },
        });
      }
      return new Response(JSON.stringify(latest), {
        headers: {
          ...SECURITY_HEADERS,
          "Content-Type": "application/json",
          "Cache-Control": `public, max-age=${RELEASE_CACHE_TTL}`,
        },
      });
    }

    // Block direct access to /s/ and /s/index.html so callers cannot bypass /s/d/* security headers.
    if (url.pathname === "/s" || url.pathname === "/s/" || url.pathname === "/s/index.html") {
      return new Response("Not Found", { status: 404, headers: SECURITY_HEADERS });
    }

    // Stateless zero-knowledge ciphertext byte-proxy for Google Drive encrypted share links (/s/blob/<driveFileId>).
    // The decryption key lives strictly in the browser's #fragment and never reaches this Worker.
    if (url.pathname.startsWith("/s/blob/")) {
      if (request.method !== "GET" && request.method !== "HEAD") {
        return new Response("Method Not Allowed", { status: 405, headers: SECURITY_HEADERS });
      }
      if (!isSameOriginShareRequest(request, url)) {
        return new Response("Forbidden", { status: 403, headers: SECURITY_HEADERS });
      }
      const fileId = url.pathname.slice("/s/blob/".length);
      if (!DRIVE_FILE_ID_RE.test(fileId)) {
        return new Response("Bad Request", { status: 400, headers: SECURITY_HEADERS });
      }
      const upstream = await fetchDriveBlob(fileId, request.method);
      if (!upstream) {
        return new Response("Bad Gateway", { status: 502, headers: SECURITY_HEADERS });
      }
      if (!upstream.ok) {
        return new Response("Not Found", { status: upstream.status === 404 ? 404 : 502, headers: SECURITY_HEADERS });
      }
      // Reject Google HTML error/sign-in pages so the viewer gets a clean revoked/missing error.
      const ct = (upstream.headers.get("content-type") || "").toLowerCase();
      if (ct.includes("text/html")) {
        return new Response("Not Found", { status: 404, headers: SECURITY_HEADERS });
      }
      const contentLengthHeader = upstream.headers.get("content-length");
      if (contentLengthHeader !== null) {
        const declaredBytes = Number(contentLengthHeader);
        if (!Number.isFinite(declaredBytes) || declaredBytes < 0 || declaredBytes > MAX_SHARE_BLOB_BYTES) {
          return new Response("Payload Too Large", { status: 413, headers: SECURITY_HEADERS });
        }
      }
      const body =
        request.method === "HEAD" || !upstream.body
          ? null
          : limitByteStream(upstream.body, MAX_SHARE_BLOB_BYTES);
      return new Response(body, {
        status: 200,
        headers: {
          ...SECURITY_HEADERS,
          "Content-Type": "application/octet-stream",
          "Cache-Control": "no-store",
          "Referrer-Policy": "no-referrer",
          "Cross-Origin-Resource-Policy": "same-origin",
          "X-Robots-Tag": "noindex, nofollow",
        },
      });
    }

    // Serve the static encrypted share viewer for /s/d/<manifestId> paths with locked-down security headers.
    if (url.pathname.startsWith("/s/d/")) {
      const manifestId = url.pathname.slice("/s/d/".length);
      if (!DRIVE_FILE_ID_RE.test(manifestId)) {
        return new Response("Not Found", { status: 404, headers: SECURITY_HEADERS });
      }
      const viewerUrl = new URL("/s/index.html", url.origin);
      const assetRes = await env.ASSETS.fetch(new Request(viewerUrl, request));
      const headers = new Headers(assetRes.headers);
      headers.set("Strict-Transport-Security", SECURITY_HEADERS["Strict-Transport-Security"]);
      headers.set("Cache-Control", "no-store");
      headers.set("Referrer-Policy", "no-referrer");
      headers.set("X-Frame-Options", "DENY");
      headers.set("X-Content-Type-Options", "nosniff");
      headers.set("X-Robots-Tag", "noindex, nofollow");
      headers.set(
        "Content-Security-Policy",
        "default-src 'none'; script-src 'self'; style-src 'self'; img-src blob: data:; media-src blob:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
      );
      return new Response(assetRes.body, { status: assetRes.status, headers });
    }

    return env.ASSETS.fetch(request);
  },
};
