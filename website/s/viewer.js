(async () => {
  const app = document.getElementById("app");
  const lightbox = document.getElementById("lightbox");
  const lightboxImg = document.getElementById("lightbox-img");
  const lightboxCaption = document.getElementById("lightbox-caption");
  const lightboxDownload = document.getElementById("lightbox-download");
  const lightboxPrev = document.getElementById("lightbox-prev");
  const lightboxNext = document.getElementById("lightbox-next");

  const SAFE_IMAGE_MIMES = new Set(["image/jpeg", "image/jpg", "image/png", "image/webp", "image/gif", "image/avif"]);
  const SAFE_VIDEO_MIMES = new Set(["video/mp4", "video/quicktime", "video/webm"]);
  const createdObjectUrls = [];
  const lightboxByIndex = new Map();
  let orderedSlides = [];
  let lightboxIndex = -1;

  window.addEventListener("pagehide", () => {
    for (const u of createdObjectUrls) URL.revokeObjectURL(u);
  });

  function trackUrl(blob) {
    const u = URL.createObjectURL(blob);
    createdObjectUrls.push(u);
    return u;
  }

  function normalizeMime(raw) {
    return (raw || "").split(";")[0].trim().toLowerCase();
  }

  function renderLightbox(idx) {
    if (idx < 0 || idx >= orderedSlides.length) return;
    lightboxIndex = idx;
    const slide = orderedSlides[idx];
    lightboxImg.src = slide.previewUrl;
    lightboxImg.alt = slide.name;
    const countText = orderedSlides.length > 1 ? `${idx + 1} / ${orderedSlides.length} · ` : "";
    lightboxCaption.textContent = `${countText}${slide.name}`;
    lightboxPrev.classList.toggle("hidden", orderedSlides.length <= 1 || idx === 0);
    lightboxNext.classList.toggle("hidden", orderedSlides.length <= 1 || idx === orderedSlides.length - 1);
    if (slide.onDownload) {
      lightboxDownload.classList.remove("hidden");
      lightboxDownload.onclick = slide.onDownload;
    } else {
      lightboxDownload.classList.add("hidden");
      lightboxDownload.onclick = null;
    }
    lightbox.classList.add("open");
  }

  function openLightboxForItem(itemIdx) {
    orderedSlides = Array.from(lightboxByIndex.entries())
      .sort((a, b) => a[0] - b[0])
      .map(([, slide]) => slide);
    const target = orderedSlides.findIndex((s) => s.itemIdx === itemIdx);
    if (target >= 0) renderLightbox(target);
  }

  const closeLightbox = () => {
    lightbox.classList.remove("open");
    lightboxImg.src = "";
    lightboxIndex = -1;
  };
  document.getElementById("lightbox-close").addEventListener("click", closeLightbox);
  lightboxPrev.addEventListener("click", () => renderLightbox(lightboxIndex - 1));
  lightboxNext.addEventListener("click", () => renderLightbox(lightboxIndex + 1));
  lightbox.addEventListener("click", (e) => { if (e.target === lightbox) closeLightbox(); });
  document.addEventListener("keydown", (e) => {
    if (!lightbox.classList.contains("open")) return;
    if (e.key === "Escape") closeLightbox();
    if (e.key === "ArrowLeft" && lightboxIndex > 0) renderLightbox(lightboxIndex - 1);
    if (e.key === "ArrowRight" && lightboxIndex < orderedSlides.length - 1) renderLightbox(lightboxIndex + 1);
  });

  const setStatus = (msg) => {
    app.innerHTML = "";
    const box = document.createElement("div");
    box.className = "status";
    box.textContent = msg;
    app.append(box);
  };

  function base64UrlToBytes(str) {
    const pad = str.length % 4 === 0 ? "" : "=".repeat(4 - (str.length % 4));
    const b64 = (str + pad).replace(/-/g, "+").replace(/_/g, "/");
    const bin = atob(b64);
    const out = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
    return out;
  }

  async function decryptAesGcm(combined, cryptoKey, aadText) {
    if (combined.byteLength <= 28) throw new Error("Invalid ciphertext");
    const nonce = combined.slice(0, 12);
    const ciphertext = combined.slice(12);
    const aad = new TextEncoder().encode(aadText);
    return crypto.subtle.decrypt({ name: "AES-GCM", iv: nonce, additionalData: aad }, cryptoKey, ciphertext);
  }

  // Same-origin stateless byte-proxy avoids Drive CORS errors while #key stays strictly inside the browser.
  function blobUrl(fileId) {
    return `/s/blob/${encodeURIComponent(fileId)}`;
  }

  function triggerDownload(url, filename) {
    const a = document.createElement("a");
    a.href = url;
    a.download = filename || "photo";
    document.body.append(a);
    a.click();
    a.remove();
  }

  try {
    if (!window.crypto || !window.crypto.subtle) {
      setStatus("This browser doesn't support local decryption. Open this link in a modern HTTPS browser.");
      return;
    }
    const fragment = (window.location.hash || "").replace(/^#/, "").trim();
    const parts = window.location.pathname.split("/").filter(Boolean);
    // Expected: /s/d/<manifestObjectId>#<base64urlKey>
    if (!fragment || parts.length !== 3 || parts[0] !== "s" || parts[1] !== "d") {
      setStatus("This share link is incomplete or missing its decryption key.");
      return;
    }
    const manifestId = parts[2];
    const rawKey = base64UrlToBytes(fragment);
    if (rawKey.length !== 32) {
      setStatus("Invalid decryption key in link.");
      return;
    }
    const cryptoKey = await crypto.subtle.importKey("raw", rawKey, { name: "AES-GCM" }, false, ["decrypt"]);
    // Scrub the 256-bit key fragment from the address bar so it doesn't linger in browser history or synced tabs.
    try {
      window.history.replaceState(null, "", window.location.pathname);
    } catch (_) {}

    const res = await fetch(blobUrl(manifestId));
    if (!res.ok) {
      setStatus("This share link was revoked or is no longer available.");
      return;
    }
    const manifestBytes = new Uint8Array(await res.arrayBuffer());
    const plainManifestBuf = await decryptAesGcm(manifestBytes, cryptoKey, "lelvo-share-v1");
    const manifest = JSON.parse(new TextDecoder().decode(plainManifestBuf));
    const items = Array.isArray(manifest.items) ? manifest.items : [];

    if (manifest.expiresAt && Math.floor(Date.now() / 1000) >= manifest.expiresAt) {
      setStatus("This share link has expired.");
      return;
    }
    if (items.length === 0) {
      setStatus("This shared album is empty.");
      return;
    }

    const expiryText = manifest.expiresAt
      ? ` · Expires ${new Date(manifest.expiresAt * 1000).toLocaleDateString(undefined, { month: "short", day: "numeric", year: "numeric" })}`
      : "";

    app.innerHTML = "";
    const h1 = document.createElement("h1");
    h1.textContent = manifest.title || "Shared Photos";
    const meta = document.createElement("div");
    meta.className = "meta";
    let decryptedCount = 0;
    const updateMeta = () => {
      const itemLabel = `${items.length} ${items.length === 1 ? "item" : "items"}`;
      const progress = decryptedCount < items.length ? ` · Decrypting ${decryptedCount + 1} of ${items.length}…` : " · Decrypted privately in this browser";
      meta.textContent = `${itemLabel}${expiryText}${progress}`;
    };
    updateMeta();

    const grid = document.createElement("div");
    grid.className = items.length === 1 ? "grid single" : "grid";
    app.append(h1, meta, grid);

    const queue = items.map((item, idx) => {
      const card = document.createElement("div");
      card.className = "card";
      const wrap = document.createElement("div");
      wrap.className = "media-wrap loading";
      const foot = document.createElement("div");
      foot.className = "card-foot";
      const nameEl = document.createElement("span");
      nameEl.className = "card-name";
      nameEl.textContent = item.name || "Photo";
      foot.append(nameEl);
      card.append(wrap, foot);
      grid.append(card);
      return { item, idx, wrap, foot, nameEl };
    });

    async function fetchAndDecrypt(fileId, aad) {
      const r = await fetch(blobUrl(fileId));
      if (!r.ok) throw new Error("Unavailable");
      const encBuf = new Uint8Array(await r.arrayBuffer());
      return decryptAesGcm(encBuf, cryptoKey, aad);
    }

    async function processCard({ item, idx, wrap, foot, nameEl }) {
      const mime = normalizeMime(item.mime);
      const isVideo = SAFE_VIDEO_MIMES.has(mime) || mime.startsWith("video/");
      const hasBrowserPreview = !isVideo && SAFE_IMAGE_MIMES.has(mime);
      const useThumbForPreview = !isVideo && !hasBrowserPreview && Boolean(item.thumbId);

      let cachedOriginalUrl = null;
      async function downloadOriginal(btn) {
        if (cachedOriginalUrl) {
          triggerDownload(cachedOriginalUrl, item.name || "photo");
          return;
        }
        if (btn) {
          btn.disabled = true;
          btn.textContent = "Decrypting…";
        }
        try {
          const plain = await fetchAndDecrypt(item.objectId, `lelvo-share-v1:${item.id}`);
          const safeDlMime = SAFE_IMAGE_MIMES.has(mime) || SAFE_VIDEO_MIMES.has(mime) ? mime : "application/octet-stream";
          cachedOriginalUrl = trackUrl(new Blob([plain], { type: safeDlMime }));
          triggerDownload(cachedOriginalUrl, item.name || "photo");
        } catch (_) {
          nameEl.textContent = `${item.name || "Item"} (download failed)`;
        } finally {
          if (btn) {
            btn.disabled = false;
            btn.textContent = "Download";
          }
        }
      }

      try {
        const previewFileId = useThumbForPreview ? item.thumbId : item.objectId;
        const previewAad = useThumbForPreview ? `lelvo-share-v1:${item.id}:thumb` : `lelvo-share-v1:${item.id}`;
        const plainBuf = await fetchAndDecrypt(previewFileId, previewAad);
        const displayMime = useThumbForPreview
          ? "image/jpeg"
          : (SAFE_IMAGE_MIMES.has(mime) || SAFE_VIDEO_MIMES.has(mime) ? mime : "application/octet-stream");
        const previewUrl = trackUrl(new Blob([plainBuf], { type: displayMime }));
        if (!useThumbForPreview) cachedOriginalUrl = previewUrl;

        wrap.classList.remove("loading");
        const showFallback = () => {
          wrap.innerHTML = "";
          const fb = document.createElement("div");
          fb.className = "fallback";
          fb.textContent = manifest.allowDownload
            ? "Preview isn't supported in this browser. Use Download to save the original file."
            : "Preview isn't supported in this browser.";
          wrap.append(fb);
        };

        if (isVideo) {
          const videoEl = document.createElement("video");
          videoEl.controls = true;
          videoEl.playsInline = true;
          videoEl.src = previewUrl;
          videoEl.onerror = showFallback;
          wrap.append(videoEl);
        } else if (displayMime.startsWith("image/")) {
          const imgEl = document.createElement("img");
          imgEl.alt = item.name || "Shared photo";
          imgEl.src = previewUrl;
          imgEl.onerror = showFallback;
          const onDownload = manifest.allowDownload ? () => downloadOriginal(lightboxDownload) : null;
          lightboxByIndex.set(idx, { itemIdx: idx, previewUrl, name: item.name || "Shared photo", onDownload });
          imgEl.addEventListener("click", () => openLightboxForItem(idx));
          wrap.append(imgEl);
        } else {
          showFallback();
        }

        if (manifest.allowDownload) {
          const dl = document.createElement("button");
          dl.type = "button";
          dl.className = "btn";
          dl.textContent = "Download";
          dl.addEventListener("click", () => downloadOriginal(dl));
          foot.append(dl);
        }
      } catch (_) {
        wrap.classList.remove("loading");
        const fb = document.createElement("div");
        fb.className = "fallback";
        fb.textContent = "Couldn't decrypt this item.";
        wrap.append(fb);
        nameEl.textContent = `${item.name || "Item"} (unavailable)`;
      } finally {
        decryptedCount += 1;
        updateMeta();
      }
    }

    // Decrypt up to 3 items concurrently so large albums stay snappy without spiking browser memory.
    const concurrency = Math.min(3, queue.length);
    let cursor = 0;
    await Promise.all(Array.from({ length: concurrency }, async () => {
      while (cursor < queue.length) {
        const next = queue[cursor++];
        await processCard(next);
      }
    }));
  } catch (_) {
    setStatus("Couldn't decrypt this share link. Check that the full link including the key was copied.");
  }
})();
