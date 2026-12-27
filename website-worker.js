// Sends old and alternate addresses to lelvo.app, keeping the path. Older app builds link to the workers.dev address,
// so that redirect has to stay. Exact hostnames only: pull request previews live on *-lelvo.mshahilkv.workers.dev.
const REDIRECT_HOSTS = new Set(["www.lelvo.app", "lelvo.mshahilkv.workers.dev"]);

// Lets iPhones save a library's passphrase in the Passwords app for the Lelvo app (Associated Domains). Apple fetches it
// from lelvo.app over HTTPS with no redirect; served here so it's always JSON. The prefix is the Apple team that signs
// the app.
const APPLE_APP_SITE_ASSOCIATION = JSON.stringify({ webcredentials: { apps: ["47PTVGK8BJ.app.lelvo.ios"] } });

const DRIVE_FILE_ID_RE = /^[A-Za-z0-9_-]{10,128}$/;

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
          "X-Content-Type-Options": "nosniff",
        },
      });
    }

    // Serve the static encrypted share viewer for /s/d/<manifestId> paths.
    if (url.pathname.startsWith("/s/d/")) {
      const viewerUrl = new URL("/s/index.html", url.origin);
      return env.ASSETS.fetch(new Request(viewerUrl, request));
    }

    return env.ASSETS.fetch(request);
  },
};
