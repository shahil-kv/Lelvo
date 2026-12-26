# Wave 2, Step 7 — Encrypted Share Links & Zero-Knowledge Web Viewer

**Status:** Core format & crypto in progress (`phase2_plus`)  
**Platforms:** Core (`Packages/LelvoCore` + `android/core`), iOS, macOS, Android, Static Web (`website/s/`)  
**Plan tier:** Lelvo Plus

---

## 1. Goal

Let Lelvo Plus users share original-quality photos or albums via a private zero-knowledge link (`https://lelvo.app/s/<provider>/<manifestId>#<key>`) that opens in Lelvo or any modern browser — **with $0 server cost and zero server access to photos or keys**.

---

## 2. Policy & Security Guardrails (`AGENTS.md` Rules 2, 3, 4, 8)

- **Never Telegram:** Public share links are **strictly forbidden** on Telegram channels (Telegram API terms). Share links use **Google Drive (`drive.file`)**, **S3/R2/B2**, or **WebDAV** only.
- **Key isolation:** Every share link generates a fresh CSPRNG 256-bit `shareKey`. The user's library master key is **never** placed in a share link or used to encrypt shared manifests.
- **Zero-knowledge URL:** The `shareKey` lives strictly in the URL `#fragment` (never query parameters, never logged by `AppLog`, never sent to any HTTP server).
- **Clean revoke:** Revoking a link deletes the encrypted share manifest and shared copies from the provider.

---

## 3. Format (`lelvo-share-v1`)

- **URL:** `https://lelvo.app/s/<p>/<id>#<base64urlKey>`
  - `<p>`: provider code (`d` = Google Drive, `s` = S3/R2/B2 public/presigned object).
  - `<id>`: opaque manifest object identifier on the provider.
  - `#<base64urlKey>`: unpadded URL-safe Base64 of the 32-byte `shareKey` (43 chars).
- **Manifest encryption:** AES-256-GCM with 12-byte random nonce, AAD `"lelvo-share-v1"`, stored as `nonce (12) || ciphertext || tag (16)`.
- **Manifest JSON:**
  ```json
  {
    "v": 1,
    "id": "<uuid>",
    "title": "Goa Trip",
    "createdAt": 1766700000,
    "expiresAt": 1767304800,
    "allowDownload": true,
    "items": [
      { "id": "...", "name": "IMG_001.HEIC", "mime": "image/heic", "size": 2450123, "objectId": "...", "thumbId": "..." }
    ]
  }
  ```

---

## 4. Tasks

| Task | Description | Core | iOS | macOS | Android | Web |
|---|---|---|---|---|---|---|
| 7.1 | Prior art + spec (`PRIOR_ART.md`, `phase-7-sharing.md`) | [x] | [-] | [-] | [-] | [-] |
| 7.2 | `ShareLink` (256-bit key, URL builder/parser, provider gate rejecting Telegram, AES-256-GCM manifest encrypt/decrypt, expiry) + Swift & Kotlin unit tests | [x] | [-] | [-] | [x] | [-] |
| 7.3 | Drive share-folder uploader & revoker (`ShareLinkService` on Apple & Android) | [-] | [ ] | [ ] | [ ] | [-] |
| 7.4 | Native "Create Share Link" sheet (expiry picker, download toggle, copy/share, manage & revoke active links) | [-] | [ ] | [ ] | [ ] | [-] |
| 7.5 | Zero-knowledge static WebCrypto viewer (`website/s/index.html`) | [-] | [-] | [-] | [-] | [ ] |
