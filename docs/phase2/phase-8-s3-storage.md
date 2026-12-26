# Wave 2, Step 8 — S3-Compatible BYO Clouds (R2, B2, AWS S3, Wasabi, MinIO)

**Status:** In progress (`phase2_plus`)  
**Platforms:** Core (`Packages/LelvoCore` + `android/core`), iOS, macOS, Android  
**Plan tier:** Lelvo Plus (Free stays 1 library on Telegram OR Google Drive; S3-compatible clouds unlock with Plus)  
**Explicitly deferred:** WebDAV / Home NAS, Dropbox, OneDrive (deferred to avoid high support burden until paying users request them).

---

## 1. Goal

Let Lelvo Plus users back up their E2E-encrypted library (or attach a second copy) to **any S3-compatible cloud** — **Cloudflare R2**, **Backblaze B2**, **AWS S3**, **Wasabi**, or self-hosted **MinIO** — through one clean, dependency-free `S3Provider` behind `StorageProvider`.

---

## 2. Policy & Security Guardrails (`AGENTS.md` Rules 1, 4, 7, 8)

- **Zero new dependencies:** Pure `AWS4-HMAC-SHA256` signing using built-in `CryptoKit` (Swift) and `javax.crypto` (Kotlin).
- **End-to-end encrypted always (D-010):** Every object uploaded to S3 is CGFE ciphertext with an opaque key (`<prefix>/<uuid>.cg`). Encrypted captions live in `x-amz-meta-lelvo` (Base64-encoded).
- **Credentials in secure storage only:** `accessKeyId` and `secretAccessKey` are stored strictly in Apple Keychain / Android `SecretStore` and redacted from `AppLog`.
- **Store-safe Storage Chooser:** Shows **Free** (Telegram, Google Drive) and **Plus** (S3-Compatible Cloud: R2 / B2 / S3 / MinIO) clearly, with zero "coming soon" rows.

---

## 3. Tasks

| Task | Description | Core | iOS | macOS | Android |
|---|---|---|---|---|---|
| 8.1 | Prior art + spec (`PRIOR_ART.md`, `phase-8-s3-storage.md`) | [x] | [-] | [-] | [-] |
| 8.2 | `S3Config`, `S3Preset`, `S3Signer` (AWS4-HMAC-SHA256), `ListObjectsV2` XML parser + Swift & Kotlin unit tests | [x] | [-] | [-] | [x] |
| 8.3 | `S3ConnectionService` (live SigV4 `ListObjectsV2` test + Apple Keychain / Android credential store) | [x] | [x] | [x] | [x] |
| 8.4 | Storage Chooser (Free vs Plus S3) + native S3 Connect form (`S3SetupView` / `S3SetupSheet`) | [-] | [x] | [x] | [x] |
