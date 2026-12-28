# Lelvo Plus (`phase2_plus`) — Progress, Compliance & Pain-Ordered Build Plan

**Single source of truth for `phase2_plus`.**
If a session stops or resets, start the next session with:
> *"Read `../Memvo-plus/docs/phase2/PLUS_PROGRESS.md` (or `docs/phase2/PLUS_PROGRESS.md` inside `Memvo-plus`) and continue from **Resume here**."*

---

## ⚠️ Agent & Worktree Rules (Read First Every Session)

- **Two-folder `git worktree` setup (never mix `main` and `phase2_plus`):**
  - **Stable `main`:** `/Users/shahil/Dev/Coding/Personal/Startup/Memvo` → bug fixes (`fix/...`) & Free features (`free/...`) only. Always stays clean & releasable.
  - **Plus `phase2_plus`:** `/Users/shahil/Dev/Coding/Personal/Startup/Memvo-plus` → ALL Plus development happens here.
- **Backup to GitHub every session:** Always push commits to `origin/phase2_plus` (`git push`) at the end of each step/session so no local work is ever lost.
- **Syncing `main` fixes into Plus:** Whenever a bug fix or Free feature merges into `main`, run `git fetch origin && git merge origin/main` inside `Memvo-plus/` (never rebase).
- **Cleanup after merge (DO NOT FORGET):** Once `phase2_plus` is merged into `main` (via PR), clean up the worktree and branch:
  ```sh
  # From /Users/shahil/Dev/Coding/Personal/Startup/Memvo (on main):
  git pull origin main
  git worktree remove ../Memvo-plus
  git branch -d phase2_plus
  git push origin --delete phase2_plus
  ```
  *(If continuing directly to Wave 2, either reuse `phase2_plus` after merging `main` into it, or remove it and create a fresh worktree for the next wave.)*

---

## 1. Locked Business & Product Model

- **Free (forever):** 1 library on **Telegram OR Google Drive** — full E2E encryption, automatic backup, restore, gallery, viewer, albums, favorites, Recently Deleted, Free Up Space, Save to Photos / Download a copy, Google Takeout import. Never paywall access to a user's own photos.
- **Plus (paid software — ~85% margin, $0 server cost):** **All paid features** live in Plus (multi-copy backup, multiple libraries, Locked Folder, Smart Cleanup, Smart Search/OCR & AI Semantic Search, People & Pets, Encrypted Share Links, S3/R2/B2/WebDAV/NAS, Mac folder backup, Offline Travel Mode, Cloud-to-Cloud Migration, Memories/Widgets/Map, EXIF editor, Safe Share, Family plan).
- **Pro (paid hosted storage — later, only after Plus converts):** **Everything in Plus + Lelvo Cloud (our zero-knowledge server storage).** No non-storage features are held back for Pro.
- **Expiration Promise (Trust Rule):** If Plus expires, users **never** lose access to their photos, extra libraries, or Locked Folder items — everything stays viewable, searchable (free index), and exportable forever. Plus only gates *creating new* Plus items or running Plus tools.

---

## 2. Hard Compliance & Policy Guardrails (NEVER Break These)

Every feature in `phase2_plus` MUST pass these checks before coding and before release:

### Telegram API Terms (`core.telegram.org/api/terms`)
- **Rule 1.5 (ML / AI):** On-device ML (Vision, ML Kit, MobileCLIP, MobileFaceNet) runs **ONLY on local device photos** (before upload or while on device). **NEVER** download media from Telegram to run ML/AI indexing or training.
- **Rule 2.2–2.4 (Branding & Disclosure):** Keep the Telegram API disclosure visible in onboarding and store descriptions; never use Telegram's name/logo in Lelvo branding.
- **Rule 3.1–3.2 (Monetization):** Monetization is allowed, **provided every monetization method (Plus monthly/yearly/lifetime/family) is explicitly listed in ALL store descriptions** (App Store + Google Play).
- **Pacing & Account Safety:** Always honour `FLOOD_WAIT` exactly, keep Telegram strictly at **≤ 2 parallel uploads** with pacing, never rotate or spread one library across multiple Telegram accounts, and **never** use Telegram channels for public share links (Encrypted Share Links use Drive/S3/R2 only).

### Google API Services User Data Policy (Google Drive Limited Use)
- **Scope:** Strictly `drive.file` (non-sensitive). Lelvo only sees and touches files/folders it created — never reads the user's other Drive files.
- **Limited Use & AI/ML:** Never use Google Drive data for generalized AI/ML training, ads, or data brokering. Drive is strictly E2E-encrypted (`CGFE`) blob storage for user-initiated backup, restore, multi-copy, and user-initiated encrypted share links. On-device ML runs on the user's **local Photos library** only.
- **Disclosures:** Keep the Google Limited Use statement in `PRIVACY.md` and in-context disclosure at Google sign-in.

### Apple App Store & Google Play Policies
- **IAP Only:** Digital Plus features must use StoreKit 2 (iOS/macOS) and Google Play Billing (Android) with **Restore Purchases** and system **Offer Code Redemption** (no homemade coupon strings or external web checkout for in-app features).
- **No Placeholders (App Review 2.1 / 2.3.1):** Ship **only** what works in that build — zero disabled "Coming soon" buttons or rows in Release.
- **Honest Copy:** Never write *"unlimited"*, *"free storage"*, or *"never lose"* anywhere in UI, paywalls, or store text.
- **No Sign-in Wall:** Users always reach the timeline before any account or storage sign-in.
- **Ongoing Value:** Shipping Plus in waves (W1 → W2 → W3) provides continuous subscriber value for App Store 3.1.2.

---

## 3. Future-Proof Git Workflow (`main` vs `phase2_plus`)

`main` is always the **stable, shippable production branch** (`1.3.0+`). Bug fixes and Free features branch from `main` (`fix/...` or `free/...`) and merge back to `main`.

### How to Avoid Branch-Switching Issues Permanently
1. **Use `git worktree` (Recommended — zero switching pain):**
   Instead of `git checkout` back and forth (which breaks XcodeGen/SwiftPM/Gradle caches and leaves uncommitted files behind), keep `main` and `phase2_plus` in **two separate folders**:
   ```sh
   # From /Users/shahil/Dev/Coding/Personal/Startup/Memvo (on clean main):
   git worktree add -b phase2_plus ../Memvo-plus main
   ```
   - `Memvo/` stays on **`main`** for quick bug fixes, Free features, and hotfix releases.
   - `Memvo-plus/` stays on **`phase2_plus`** for all Plus work.
   - Zero stashing, zero cache rebuilds, zero accidental commits to `main`.
2. **Prevent SQLite / Room Downgrade Crashes:**
   - Whenever `phase2_plus` bumps the local DB schema (e.g., Room v7→v8 or SQLite migration), **never** run `main` over the same simulator/emulator app install without deleting the test app or using a separate Simulator/AVD ("Lelvo Main" vs "Lelvo Plus").
   - Keep all Cloud Format changes (`docs/CLOUD_FORMAT.md`) **additive & backward-compatible** so `main` can always open libraries touched by `phase2_plus`.
3. **Sync `main` → `phase2_plus` After Every `main` Merge (Weekly Rule):**
   ```sh
   cd ../Memvo-plus
   git fetch origin
   git merge main
   ```
   Always **merge** `main` into `phase2_plus` (never rebase a long-lived branch). Resolve small conflicts immediately instead of letting months of drift build up.
4. **Ship Wave-by-Wave to `main`:**
   - Merge **Wave 1** to `main` as `1.4.0` (Plus launch!).
   - Continue **Wave 2** (`1.5.0`) and **Wave 3** (`1.6.0`) in clean waves rather than holding one giant branch for months.
   - Gate unfinished Plus features behind `#if DEBUG` / `BuildConfig.DEBUG` until their wave is ready for Release.
5. **If You Ever Switch Branches in One Folder:**
   - Always `git status` clean first → run `xcodegen generate` (iOS/Mac) after switching if `project.yml` or file lists changed → clean Gradle only if schema/build files changed.

---

## 4. Resume Here (Live Development Status)

- **Last updated:** 2026-12-27
- **Current Branch & Worktree:** `phase2_plus` at `/Users/shahil/Dev/Coding/Personal/Startup/Memvo-plus` (synced with `origin/main` @ `v1.5.7` / `a955ef2`).
- **Active Step:** **Wave 1 (Steps 0–5), Wave 2 (Steps 6–9), and Wave 3 Core & Power Tools (Steps 10–12) Complete** — ready for device QA & shipping Plus (`1.6.0`)!
- **Completed:**
  - **Step 0 — Plus Foundation + Design-System Paywall Upgrade:** Renamed `PRO` → `PLUS` (`lelvo_plus_monthly`, `lelvo_plus_yearly` w/ 7-day trial, `lelvo_plus_lifetime`, offer code `LELVOFOUNDERS`), wired StoreKit 2 (iOS/macOS) and Google Play Billing Library `8.3.0` (Android) with Restore Purchases and Redeem Code, and upgraded `PlusPaywallView` (Apple) & `PlusSettingsScreen` / `PlusPaywallSheet` (Android) to Lelvo's design system (`DS`, `Brand.gradient`, `LelvoMark`/`StaticMark`, grouped feature card, selectable plan cards, single primary CTA, trust & expiration promise card).
  - **Step 1 — Multi-Copy Backup (3-2-1 Safety) + Integrity Audit:** Added cross-platform `MultiCopyPlan` (`LelvoCore` Swift + Android `core` Kotlin + unit tests), `MultiCopyService` (Apple & Android), Free Up Space dual-copy safety gate, and native Destinations / Add Second Copy / Integrity Audit & 1-tap repair UI in `BackupDashboardView` (iOS/macOS) and `BackupScreen` (Android).
  - **Step 2 — Multiple Libraries:** Added `MultiCopyPlan.canCreateAdditionalLibrary` rule and gated creating additional libraries behind Plus (`PlusFeature.multipleLibraries` / `MultipleLibraries`) on iOS, macOS, and Android while preserving instant switching & full access to existing libraries on expiration.
  - **Step 3 — Locked Folder (Synced E2E Vault) + App Lock:** Enforced the Expiration Promise on Apple (`LockedFolderView`) and Android (`LockedFolderScreen`) so existing locked items stay unlockable, viewable, and exportable if Plus expires; added full-app biometric lock (`appLockEnabled`) and stealth Collections hide (`hideLockedFolderEntry`) with Settings access on Apple.
  - **Step 4 — Smart Cleanup Studio:** Linked Smart Cleanup directly from the Backup Tools section on iOS, macOS, and Android, and added live *"Selected to reclaim"* byte totals alongside Free Up Space (Free forever) and Plus cleanup categories.
  - **Step 5 — Smart Search + OCR (Layer 1 ML):** Enforced strict local-device-only ML indexing in Apple `SearchService.swift` (matching Android `PhotoLabels.kt`, compliant with Telegram API 1.5 & Google Limited Use) with Free metadata search + Plus Vision/ML Kit OCR & scene/object search.
- **Existing Code Ready to Finish & Gate:**
  - `Shared/Services/Plus/LockedFolderStore.swift`, `BiometricGate.swift`, `Shared/Views/Plus/LockedFolderView.swift` — Locked Folder + biometrics + privacy cover
  - `Shared/Services/SearchService.swift` — Apple Vision OCR + scene/object tagging (`Indexes(free:full:)` already split!)
  - `Shared/Services/SmartCleanupService.swift`, `SimilarPhotosService.swift` — cleanup & similar-photo scaffolding
  - `Shared/Services/SecondCopyService.swift` — Mac second-copy folder sync
- **Next Concrete Actions:**
  1. Work inside `/Users/shahil/Dev/Coding/Personal/Startup/Memvo-plus` (branch `phase2_plus`).
  2. QA **Wave 1** (Steps 0–5) on iOS, macOS, and Android, then ship Wave 1 via PR to `main` (e.g. `1.6.0`) — OR start **Wave 2 (Step 6 — AI Semantic Search)** cleanly on `phase2_plus`.

---

## 5. Master Progress Tracker (Pain-Ordered)

Status: `[x]` shipped & verified · `[~]` partial code exists · `[ ]` not started · `[-]` N/A

| Step | Wave | Feature | User Pain Solved | Core | iOS | macOS | Android | Status |
|---|---|---|---|---|---|---|---|---|
| **0** | W1 | **Plus Billing & Rename (`PRO` → `PLUS`)** | Enables buying ($2.99/mo, $19.99/yr w/ 7-day trial, $49 founding lifetime), Restore & Offer Codes | [x] | [x] | [x] | [x] | **Done** |
| **1** | W1 | **Multi-Copy Backup (3-2-1 Safety) + Integrity Audit** | *"What if Telegram bans me or Drive fails? I need 2 verified copies + auto-repair."* | [x] | [x] | [x] | [x] | **Done** |
| **2** | W1 | **Multiple Libraries** | *"Keep Personal, Work, Family & Archive completely separate."* | [x] | [x] | [x] | [x] | **Done** |
| **3** | W1 | **Locked Folder (E2E Synced Vault) + App Lock** | *"Hide private photos/IDs behind Face ID so nobody sees them on my phone."* | [x] | [x] | [x] | [x] | **Done** |
| **4** | W1 | **Smart Cleanup Studio** | *"My phone is full of blurry shots, bursts, old screenshots & huge videos."* | [x] | [x] | [x] | [x] | **Done** |
| **5** | W1 | **Smart Search + OCR (Layer 1 ML)** | *"I can't find that receipt, Wi-Fi password, ID, or screenshot."* | [x] | [x] | [x] | [x] | **Done** |
| **6** | W2 | **AI Semantic Search (Layer 2 — MobileCLIP)** | *"Search 'red car in rain' or 'dinner at sunset' like Google Photos, 100% private."* | [x] | [x] | [x] | [x] | **Core + Runners Done** (`phase-6-semantic-search.md`; awaiting `models-v1` asset) |
| **7** | W2 | **Encrypted Share Links + Web Viewer + Trip Drop-Links** | *"Share original-quality albums privately without Google Photos (Drive/S3 only)."* | [x] | [x] | [x] | [x] | **Done** (`phase-7-sharing.md`) |
| **8** | W2 | **BYO Power Clouds (S3 / R2 / B2 / Wasabi / MinIO)** | *"Use my Cloudflare R2, Backblaze B2, AWS S3, or MinIO bucket."* *(WebDAV/Dropbox/OneDrive deferred)* | [x] | [x] | [x] | [x] | **Done** (`phase-8-s3-storage.md`) |
| **9** | W2 | **Mac Watch-Folder Backup + Selective Backup Rules** | *"Auto-backup DSLR RAW folders / SD cards; skip WhatsApp/Screenshots; quiet hours."* | [x] | [x] | [x] | [x] | **Core Rules + Mac Second Copy Done** |
| **10** | W3 | **On-Device People & Pets (Layer 3 ML)** | *"Show every photo of Mom or my dog — 100% local, zero cloud spying."* | [x] | [x] | [x] | [x] | **Done** (persistent Vision face clusters + tap-to-view grid & lightbox) |
| **11** | W3 | **Offline Travel Mode (Pin Albums) + Rich Memories, Map Heatmap & Widgets** | *"Access favorite albums on flights; bring library alive with stories, map & widgets."* | [x] | [x] | [x] | [x] | **Done** (Library Insights + Offline Travel Mode UI on Apple & Android) |
| **12** | W3 | **Power Tools & Family (Safe Share EXIF Stripper, Recovery Key Drill, EXIF Editor, Family Plan)** | *"Strip GPS on share, prove recovery key works, share Plus with 5 family members."* | [x] | [x] | [x] | [x] | **Done** (Safe Share, Recovery Drill, Place Search + Date Picker EXIF Editor) |

---

## 6. Step-by-Step Pain-Ordered Blueprint

### Wave 1 — Launch Plus & Start Earning (`1.4.0`)
*Highest pain, fastest to ship, leverages existing scaffolding.*

#### Step 0 — Plus Foundation (`PRO` → `PLUS` + Billing)
- Rename all user-facing `PRO` badges/views/IDs to `PLUS` before launch (`lelvo_plus_monthly`, `lelvo_plus_yearly` + 7-day free trial, `lelvo_plus_lifetime` founding offer).
- Wire StoreKit 2 (iOS/macOS) + Play Billing (Android) with on-device entitlement checks, **Restore Purchases**, and **Redeem Code** (`LELVOFOUNDERS`).
- Contextual pain-moment paywalls (short, calm native sheets triggered when tapping a Plus action).
- Update App Store & Play Store descriptions to list Plus monetization (Telegram API 3.1–3.2).

#### Step 1 — Multi-Copy Backup (3-2-1 Safety) + Integrity Audit
- Attach a **second destination** to any library (e.g., Telegram + Google Drive).
- Item counts as "Protected (2 copies)" only when **every** configured provider confirms all parts + size/checksum.
- Background integrity audit + one-tap repair from the healthy copy if a part is missing on the other.

#### Step 2 — Multiple Libraries
- Free = 1 library; Plus = unlimited libraries across any supported provider.
- Switching is instant; if Plus expires, all existing libraries stay readable & exportable.

#### Step 3 — Locked Folder (Synced E2E Vault) + App Lock
- Cross-device E2E sync via `CGM1E:` metadata notes on iOS, macOS, and Android.
- Face ID / Touch ID / Biometrics + optional separate vault passphrase, app-switcher privacy blur, one-tap *"Remove from phone after locking"*, optional full-app lock + stealth hide toggle.

#### Step 4 — Smart Cleanup Studio
- Free Up Space stays **Free forever**.
- Plus unlocks guided cleanup categories: **Blurry photos**, **Burst & near-duplicate best-shot picker**, **Old screenshots**, **Screen recordings**, **WhatsApp/meme clutter**, and **Oversized videos** with live *"Reclaim X.X GB"* progress.

#### Step 5 — Smart Search + OCR (Layer 1 ML)
- Free search: dates, places, albums, filenames, media kinds.
- Plus search: **on-device OCR** (receipts, IDs, whiteboards, Wi-Fi passwords) + **on-device scene/object tags** (`Vision` on Apple, `ML Kit` on Android). Local device photos only (Telegram 1.5 & Google Limited Use compliant).

---

### Wave 2 — Semantic AI, Viral Sharing & Power Clouds (`1.5.0`)

#### Step 6 — AI Semantic Search (Layer 2 ML — MobileCLIP)
- **Native 2026 advantage:** Quantized **MobileCLIP-S0/S1** (~45–60 MB downloaded on-demand on Wi-Fi) running on CoreML (Apple Neural Engine) & LiteRT (Android NPU) at ~10–30 ms/photo.
- **Storage & Speed:** 512-dim float16 vector = **1 KB/photo** (~50 MB for 50k photos in SQLite). Cosine similarity via `Accelerate`/`vDSP` (Apple) and SIMD (Android) searches 50k photos in **<15 ms**.
- **Hybrid Ranking:** Combines Layer 1 (exact OCR/tags/places/dates) + Layer 2 (semantic score) for natural-language queries (*"red car in rain"*, *"coffee at sunset"*).
- **Policy & Thermal Safe:** Runs **only on local device photos**, paused during uploads, warm thermal states, and Battery Saver. Optional encrypted embedding cache synced to user's Drive/S3 so second devices don't re-index.

#### Step 7 — Encrypted Share Links + Web Viewer + Trip Drop-Links
- Zero-knowledge links (`lelvo.app/s/<id>#<key>`) stored on user's **Drive or S3/R2** (never Telegram). The `#key` fragment never hits any server.
- Opens in Lelvo app (Universal/App Links) or static zero-knowledge web viewer with original-quality download, optional password, expiry (24h/7d/30d), and one-tap revoke.
- Later sub-step: collaborative encrypted Trip Drop-Links so family/friends can add photos to an album on your Drive/S3.

#### Step 8 — Power-User BYO Clouds + Cloud-to-Cloud Mover
- Add **S3 / Backblaze B2 / Cloudflare R2 / Wasabi / WebDAV / Home NAS (Synology, TrueNAS, Nextcloud)** + **OneDrive & Dropbox** behind `StorageProvider` + `provider-conformance.json`.
- **Cloud-to-Cloud Migration:** One-tap verified move of a library from one provider to another (e.g., Telegram → Drive or Drive → NAS) with zero lock-in.

#### Step 9 — Mac Watch-Folder Backup + Selective Backup Rules
- Watch arbitrary Mac folders (SD cards, DSLR RAW folders, Downloads) + scheduled external-drive Second Copy.
- Per-album include/exclude filters (e.g., skip Screenshots / WhatsApp), quiet hours, and bandwidth limits.

---

### Wave 3 — Complete Google Photos Replacement (`1.6.0`)

#### Step 10 — On-Device People & Pets (Layer 3 ML)
- Built-in `Vision` (Apple) / `ML Kit` (Android) face detection (0 MB extra) + tiny quantized **MobileFaceNet / EdgeFace** (~5–8 MB on-demand download).
- Shared incremental cosine clustering in `LelvoCore` (Swift + Kotlin) + clean *"Name / Merge / Not this person"* UI. Local photos only.

#### Step 11 — Offline Travel Mode + Rich Memories, Map Heatmap & Widgets
- **Offline Travel Mode (Pin Albums):** Pin Favorites or specific albums to stay cached locally on-device for flights / zero-signal trips without duplicating into system Photos.
- **Rich Memories & Year in Review:** Polished "On This Day", automatic Trip/Weekend stories, shareable highlight cards (100% on-device).
- **Interactive World Map & Library Insights:** Photo heatmap, countries/cities visited, storage-by-year & camera/lens stats.
- **Home Screen & Lock Screen Widgets:** "On This Day", "Favorites", and "Backup Status".

#### Step 12 — Photographer Tools, Privacy Polish & Family Plan
- **EXIF Date, Timezone & Location Editor** + **Private Photo Notes/Captions** (synced E2E).
- **Safe Share (Privacy Stripper):** One-tap strip GPS, camera EXIF, and timestamps before sharing to WhatsApp/social media.
- **Batch Export & Format Converter:** Export albums in Year/Month folders, ZIP, or resized JPEG/HEIC.
- **Recovery Key Drill:** 30-second guided test in Settings to prove your passphrase/recovery key actually unlocks a sample file.
- **Custom App Icons & Themes** + **Lelvo Plus Family Plan** (up to 5 via Apple Family Sharing / Play Family at $29.99/yr) + **Priority Support**.

---

## 7. Session Log

- **2026-12-28 (MobileCLIP2-S0 `models-v1` Live Release & Apple End-to-End Wiring + `lelvo.app` Deployed):**
  - **Published `models-v1` on GitHub Releases:** Exported Apple `MobileCLIP2-S0` (`dfndr2b`) to CoreML (FP16 `image.mlpackage` + INT8 `text.mlpackage` with 0.99992 cosine similarity vs FP16 + CLIP BPE `vocab.json`), archived and published `mobileclip2-s0-apple.zip` (`79,825,319` bytes, SHA-256 `274631d85ab85b1e459f240eb57dd73770487870760679705ee3126f61ccef91`) + `SHA256SUMS.txt` at `https://github.com/shahil-kv/Lelvo/releases/tag/models-v1`.
  - **Apple End-to-End Wiring (`SemanticModelManager.swift`, `AppEnvironment.swift`, `SettingsView.swift`):** Pinned `SemanticModelManager.mobileCLIP2Apple`, added zero-dependency `.zip` extraction via `LelvoCore.ZipArchive` with path-traversal guards and `.verified-sha256` markers, wired automatic `CoreMLSemanticRunner` activation on startup and post-download, and added native Download / Progress / Cancel / Remove UI in Storage Settings (iOS & macOS).
  - **Deployed `lelvo.app` to Cloudflare Workers (`c42403f5-8afe-4784-8936-1c093d60a00e`):** Verified live `/privacy`, `/terms`, and `/s/d/...` with strict CSP headers.

- **2026-12-28 (Android People & Pets Wiring, Provider Transparency Privacy/Terms & `models-v1` Runbook):**
  - **Android People & Pets End-to-End (`PeopleStore.kt`, `PeopleScreen.kt`, `CollectionsScreen.kt`, `MainActivity.kt`, `LelvoApp.kt`, `Selection.kt`, `ic_people.xml`):** Added zero-dependency on-device `PeopleStore` using Android `FaceDetector` + bundled ML Kit pet labeling, persisting faces/overrides/scanned IDs in `noBackupFilesDir`, strictly excluding & purging Locked Folder items, stopping on background, and clearing on sign-out; wired `"People & Pets"` into Collections and `MainActivity`; upgraded `PeopleScreen` with MediaStore avatars, live scan progress, non-Plus Expiration Promise banner, 3-column `PersonDetailScreen` with viewer integration, cover photo, `"Not this person"` split, `"Merge with…"`, Rename, and Hide.
  - **Provider Transparency & Lelvo Plus Disclosures (`PRIVACY.md`, `TERMS.md`, `website/privacy.html`, `website/terms.html`):** Documented explicitly what each provider can and cannot see (Telegram, Google Drive `drive.file`, BYO S3, Cloudflare Worker `/s/blob/` for Encrypted Share Links, Apple/Google Play billing, and GitHub Releases `models-v1`), added auto-renewing Lelvo Plus subscription terms + Expiration Promise, and regenerated bare store-safe website HTML via `python3 Scripts/website-pages.py`.
  - **`models-v1` Packaging & Cloudflare Deploy Tooling (`Scripts/package-ml-models.sh`, `docs/ML_MODELS_HOSTING.md`):** Added deterministic archive + SHA-256 + `gh release create models-v1` helper script and end-to-end ML hosting & `wrangler deploy` runbook.

- **2026-12-28 (Feature-by-Feature Perfection Pass — Phase 12: Photographer & Power Tools — Metadata Editor, Safe Share, Recovery Key Drill, Export):**
  - **Honest Store-Safe Copy (`PlusStore.swift`, `PlusStore.kt`):** Aligned `PlusFeature.metadataEditor` / `PlusFeature.MetadataEditor` copy with actual behavior (local Photos + local index edits, removing unshipped cross-device encrypted sync claim per `AGENTS.md` Rule 8).
  - **Safe Share Privacy Hardening & Full macOS Parity (`SafeShareService.swift`, `SafeShareService.kt`, `ViewerView.swift`, `MacActions.swift`, `MacGalleryView.swift`, `ItemActions.kt`, `LelvoApp.kt`):** Expanded Apple `SafeShareService` to also strip DNG/CIFF/8BIM/Canon/Nikon/Fuji maker dictionaries and clean up partial outputs; expanded Android `SafeShareService` with lens/serial/owner/subsec/timezone/GPS-direction tags and fixed the critical HEIC JPEG-fallback bug by returning a `.jpg` `File` instead of writing JPEG bytes into a `.heic` filename; cleaned up unstripped temp source directories right after stripping on iOS/macOS/Android; removed dead `stripGPSMetadata` helper in `ViewerView.swift`; added `SafeShare`/`SafeShareSrc` cleanup to Android `LelvoApp.resetEverything`; added `MacActions.safeShare` and `"Share Without Location & Info…"` to `MacGalleryView`.
  - **EXIF Metadata Editor Polish & Full macOS Parity (`EditMetadataSheet.swift`, `EditMetadataDialog.kt`, `ViewerView.swift`, `MacInfoPanel.swift`, `InfoSheet.kt`):** Added `"Edit Date & Location…"` to macOS `MacInfoPanel` (`SingleInfo`); gated iOS/macOS/Android Edit controls behind `PlusStore.offered` / `PlusStore.OFFERED` and excluded Locked Folder items; fixed Android `InfoSheet` label (`"Edit date & location"` instead of `"Edit location"`); added `"No places found"` feedback, `.platformGroupedForm()`, macOS sheet sizing, `.interactiveDismissDisabled(isSaving)`, and haptics in `EditMetadataSheet.swift`; added `saving` double-tap guard, `KeyboardType.Decimal` coordinate inputs, and local-index footer in `EditMetadataDialog.kt`.
  - **Recovery Key Drill & Export Library Polish (`RecoveryKeyDrillView.swift`, `EncryptionScreen.kt`, `SettingsView.swift`):** Added `.platformGroupedForm()`, `.onChange` stale-result clearing, `.onSubmit` verification, and `.mismatch` error haptics in `RecoveryKeyDrillView.swift`; gated Android Recovery Key Drill behind `PlusStore.OFFERED`, disabled keyboard autocorrect (`AGENTS.md` Rule 4), and added confirm/reject haptics in `EncryptionScreen.kt`; excluded pending Locked Folder items from Apple `ExportLibraryView` and fixed its two pre-existing Swift 6 compiler warnings (`unused fm`, `nonisolated uniqueURL`).
  - **All Phases 0–12 Complete:** Next and final step is **GitHub ML model asset hosting (`models-v1`)** (MobileCLIP / face models).

- **2026-12-28 (Feature-by-Feature Perfection Pass — Phase 11: Offline Travel Mode, Rich Memories & Library Insights):**
  - **Real Offline Travel Mode Caching (`LibraryInsightsView.swift`, `LibraryInsightsScreen.kt`):** Wired `"Pin Favorites for offline travel"` to actually download and cache favorite cloud-only photos locally via `CloudMediaService.displayed(for:)` (Apple) and `CloudMedia.displayed(item)` (Android) with live progress (`Caching X of Y…`), cached totals, manual `"Cache now"` retry, and clean cancellation on toggle-off/exit (previously the toggle only saved a boolean without caching anything).
  - **Locked Folder Privacy & Local Timezone Accuracy (`LibraryInsightsView.swift`, `LibraryInsightsScreen.kt`, `Wave3Core.kt`):** Excluded both synced and pending Locked Folder items from Library Insights counts and Offline Travel caching; passed `Calendar.current` (Apple) and `ZoneId.systemDefault()` (Android) into `LibraryInsights.compute` so Dec 31 photos land in the user's local year.
  - **macOS Parity & Native Polish (`MacSettingsView.swift`, `MemoriesSettingsView.swift`, `LibraryInsightsView.swift`, `LibraryInsightsScreen.kt`):** Added **Insights** sub-tab to macOS `MacStorageSettingsTab`, added empty states, `monospacedDigit()` / `tabular()` numerals, selection/success haptics, and fixed iOS blue-tint button styling on `MemoriesSettingsView` Theme row.
  - **Next feature in queue:** **Phase 12 — Photographer & Power Tools (EXIF Metadata Editor, Safe Share, Recovery Key Drill, Export)**.

- **2026-12-28 (Feature-by-Feature Perfection Pass — Phase 10: On-Device People & Pets — Layer 3 ML):**
  - **Core Clustering & Override Hardening (`PeopleClustering.swift`, `Wave3Core.kt`, `Wave3CoreTests.swift`, `Wave3CoreTest.kt`):** Preserved a named source cluster's display name when merged into an unnamed target, added `setCover(clusterId:faceId:)`, skipped zero-norm/empty embeddings so degenerate crops never form ghost clusters, and expanded Swift & Kotlin unit tests.
  - **Privacy Guardrails, Pet Detection & Off-Main Clustering (`PeopleStore.swift`, `LockedFolderStore.swift`, `AppEnvironment.swift`):** Added built-in 0-MB Apple Vision pet detection (`VNRecognizeAnimalsRequest`) alongside face detection so People & Pets genuinely groups cats & dogs too; persisted `scannedPhotoKeys` (`people-scanned.json`) so repeat scans skip zero-face photos instead of re-decoding them; moved `PeopleClustering.cluster(...)` off `@MainActor` with generation ordering (`AGENTS.md` Rule 5); wired `purgeLockedPhotos(...)` into `LockedFolderStore.lockEntries` so newly locked photos vanish from People immediately; wired `reset()` into `AppEnvironment.resetEverything` (`AGENTS.md` Rule 4) and excluded People JSON files from iCloud Backup with iOS file protection.
  - **Full macOS Parity & Native UI Polish (`PeopleView.swift`, `MainWindowView.swift`, `PeopleScreen.kt`, `PlusStore.swift`):** Added `.people` (`People & Pets`) to the macOS sidebar under Photos; wired `"Use as cover photo"`, `"Not this person"` split, and `"Merge with…"` into `PersonDetailView`; resolved avatars via `coverPhotoKey(for:)`; added live scan progress when clusters already exist, non-Plus Expiration Promise banner, `.macSheetSize` on Merge sheet, haptics, `navigationBarsPadding()` on Android `PeopleScreen`, and fixed Swift 6 `nonisolated static let offered` warning in `PlusStore.swift`.
  - **Next feature in queue:** **Phase 11 — Offline Travel Mode, Rich Memories & Library Insights**.

- **2026-12-28 (Feature-by-Feature Perfection Pass — Phase 9: Mac Second Copy & Selective Backup Rules):**
  - **Quiet Hours Enforcement Fixed (`BackupEngine.swift`, `BackupEngine.kt`, `LelvoApp.kt`):** Wired `SelectiveBackupRules.isQuietHour(...)` into both Apple `BackupEngine.runBody` and Android `BackupEngine.run` for automatic/background runs (`!userStarted`), while manual `"Back up now"` always runs immediately (previously Quiet Hours UI existed on all platforms without being enforced anywhere in the backup engines).
  - **Apple Screen-Recording Filter & Live Plus Gating Fixed (`PhotoLibraryService.swift`, `BackupEngine.kt`):** Fixed Apple `skipScreenRecordings` querying `.smartAlbumVideos` (which matched `"Videos"`, never `"Screen Recordings"`) to query `.smartAlbum` `.any` and match subtype `217` (`.smartAlbumScreenRecordings`) or `SelectiveBackupRules.isScreenRecordingFolder`; replaced hardcoded `isPlus: true` on both Apple & Android with live `PlusStore.isPlusSnapshot` / `{ plus.isPlus.value }`.
  - **Messaging & Screen-Recording Matcher Hardening (`SelectiveBackupRules.swift`, `SelectiveBackupRules.kt`, `SelectiveBackupRulesTests.swift`, `SelectiveBackupRulesTest.kt`):** Added `"instagram"` (matching UI copy), switched `"line"` and `"signal"` to whole-word matching so everyday albums like `"NYC Skyline"`, `"Timeline"`, and `"Airlines"` are never falsely skipped, and added `isScreenRecordingFolder(...)` avoiding `"Green Screen"` / `"Screenshots"` false positives with Swift & Kotlin unit tests.
  - **Mac Second Copy Expiration Handling & UI Polish (`SecondCopyService.swift`, `MacSecondCopyView.swift`, `SettingsView.swift`, `BackupOptionsScreen.kt`):** Enforced `PlusStore.isPlusSnapshot` inside `SecondCopyService.pass()` with calm Expiration Promise messaging (existing files stay untouched), added renewal CTA in `MacSecondCopyView`, gated Apple/Android selective rules behind `PlusStore.offered` / `PlusStore.OFFERED`, added same-hour quiet-hours warning on both platforms, and added selection haptics.
  - **Next feature in queue:** **Phase 10 — On-Device People & Pets (Layer 3 ML)**.

- **2026-12-27 (Feature-by-Feature Perfection Pass — Phase 8: BYO S3 Storage — R2 / B2 / S3 / Wasabi / MinIO):**
  - **Critical Cross-Platform Wire Parity (`S3Provider.swift`, `S3Provider.kt`, `S3ProviderTests.swift`, `S3ProviderTest.kt`):** Standardized both Apple and Android `S3Provider` on Base64-encoded UTF-8 captions in `x-amz-meta-lelvo` (previously Android wrote raw text to `x-amz-meta-lelvo-caption`, breaking cross-platform libraries and S3 HTTP header rules), while keeping backward read fallback to legacy `x-amz-meta-lelvo-caption`; aligned `limits.maxObjectSize` & `partSize` to `50 MiB` on both platforms and added `obj.file.length() == obj.size` integrity check on Android.
  - **Critical Android SigV4 Double-Encoding Fix (`S3Signer.kt`, `S3Signer.swift`, `S3SignerTest.kt`, `S3SignerTests.swift`):** Fixed Android `S3Signer.sign` double-encoding `%2F`, `%2B`, `%3D`, and spaces in `rawQuery` and `rawPath` (which caused 403 `SignatureDoesNotMatch` on real R2/B2/S3/Wasabi/MinIO whenever `prefix` or `continuation-token` was present); added strict RFC 3986 `percentDecode` (preserving `+` literally), percent-encoded path segments in `S3Config.objectUrl` / `objectURL`, trimmed pasted whitespace in `S3Credentials`, and added `<IsTruncated>` handling in `S3ListXMLParser` & `parseListObjectsV2`.
  - **Streaming IO, Fast Batch Verification & Server Clock (`S3Provider.swift`, `S3Provider.kt`, `BackgroundUploadSession.swift`):** Replaced full-buffer RAM uploads/downloads with streaming `URLSession.upload(for:fromFile:)` / `URLSession.download(for:)` (Apple) and 64 KiB streaming `downloadFile` + atomic `.tmp` rename (Android); added O(pages) `describeAll(_:)` via `ListObjectsV2` on Apple; eliminated N+1 `HEAD` calls in `removeLibrary()` on both platforms; implemented real RFC 1123 HTTP `Date` `serverTime(timeout:)` and `Retry-After` (`429`/`503`) handling on Apple; parsed `LastModified` ISO-8601 dates and skipped folder marker keys; fixed `BackgroundUploadSession` early-cancellation continuation race.
  - **Android S3 Library & Multi-Copy Wiring + Sign-Out Key Cleanup (`LibraryService.kt`, `MultiCopyService.kt`, `LelvoApp.kt`, `AppEnvironment.swift`, `S3ConnectionService.swift`, `S3ConnectionService.kt`):** Implemented `LibraryLocation.S3` in Android `LibraryService.refreshHeader()` & `replaceHeader()` (previously threw `notALibrary` / `headerNotSaved`), wired `s3Provider` into Android `MultiCopyService`, invalidated Apple `AppEnvironment` storage cache on S3 save/clear, and cleared S3 Keychain/Keystore credentials on sign-out/reset (`AGENTS.md` Rule 4).
  - **Native UI Polish (`S3SetupView.swift`, `S3SetupSheet.kt`):** Added macOS `.formStyle(.grouped)`, explicit Android `Close` button, testing spinner + disabled controls + `.interactiveDismissDisabled`, stale status/error clearing on field edits, plain-HTTP transport note, `KeyboardOptions(autoCorrectEnabled = false)`, `heightIn(min = 48.dp)` scaling, Keystore/Keychain reassurance, haptics, and destructive confirmation before removing saved S3 credentials.
  - **Next feature in queue:** **Phase 9 — Mac Watch-Folder Backup & Selective Backup Rules**.

- **2026-12-27 (Feature-by-Feature Perfection Pass — Phase 7: Encrypted Share Links & Web Viewer):**
  - **Core Contract & Cross-Platform Limits (`ShareLink.swift`, `ShareLink.kt`, `ShareLinkTests.swift`, `ShareLinkTest.kt`):** Added `maxItemBytes` / `MAX_ITEM_BYTES` (`100 MiB` browser WebCrypto & mobile RAM guard), item-scoped preview AAD (`thumbItemId`), browser-displayable image MIME classification (`isWebDisplayableImage`), and strict HTTPS-only `parseURL` validation with Swift & Kotlin unit tests.
  - **Android Silent Revoke & Cancellation Wedge Fixed (`DriveBridgeFactory.kt`, `ShareLinkService.kt`):** Fixed `DriveBridgeFactory.deleteFiles` silently swallowing all non-404 errors (previously offline/500 revokes removed the link from UI while leaving Drive blobs public) and added rollback if `makeAnyoneReader` fails. Fixed `ShareLinkService.createLink` leaving `isWorking = true` permanently wedged and leaking partial Drive uploads when cancelled (`NonCancellable` rollback in `finally`), plus re-entry guard on `revoke`.
  - **Apple Orphan Rollback, Key Cleanup & Companion Web Previews (`ShareLinkService.swift`, `AppEnvironment.swift`, `LelvoApp.kt`, `CreateShareLinkSheet.swift`, `CreateEncryptedLinkDialog.kt`):** Tracked every uploaded blob, preview, and manifest ID *before* `makeAnyoneReader` / `buildURL` so permission or URL errors never orphan Drive files; added `reset()` wired into Apple & Android `resetEverything` so local `#key` share records and staging files are wiped on sign-out (and stored with iOS file protection + backup exclusion); added 100 MiB pre-read size checks (no OOM on large videos); generated companion JPEG previews (`thumbId`) for non-web images (HEIC/HEIF/RAW/TIFF) so Chrome/Windows/Android browsers render iPhone photos inline while **Download** delivers the untouched original.
  - **Edge Worker & Web Viewer Hardening (`website-worker.js`, `website/s/index.html`):** Added strict CSP (`default-src 'none'`, `frame-ancestors 'none'`, `connect-src 'self'`), `Referrer-Policy: no-referrer`, `Cross-Origin-Resource-Policy: same-origin`, `X-Frame-Options: DENY`, and clean Drive fileId validation for `/s/d/<id>`; upgraded `website/s/index.html` with centered single-photo hero layout, safe MIME allowlist, `thumbId` preview + on-demand original download, graceful browser-decode fallback, bounded 3-way parallel decryption with shimmer & progress, keyboard-navigable lightbox (`←`/`→`/`Esc`) preserving manifest order, expiry header, and `pagehide` Object URL cleanup.
  - **Full macOS Parity & Native UI Polish (`MacSettingsView.swift`, `MacGalleryView.swift`, `ShareLinksView.swift`, `ShareLinksScreen.kt`, `ViewerView.swift`, `ViewerScreen.kt`, `SettingsScreen.kt`):** Added `"Share Links"` tab to macOS Settings and `"Create Encrypted Link…"` (single or multi-select) to `MacGalleryView` context menu; added `"Copy"` buttons with inline `"Copied"` feedback, combined expiry + download subtitles, non-Plus Expiration Promise banners, Locked Folder defense-in-depth filtering, `PlusStore.offered` gates, and plain copy (`"Share without location & info"`).
  - **Next feature in queue:** **Phase 8 — BYO S3 Storage (R2 / B2 / S3 / Wasabi / MinIO)**.

- **2026-12-27 (Feature-by-Feature Perfection Pass — Phase 6: AI Semantic Search Layer 2 — MobileCLIP; model hosting deferred to end):**
  - **Strict Model Spec Verification (`SemanticSearch.swift`, `SemanticSearch.kt`, `SemanticSearchTests.swift`, `SemanticSearchTest.kt`):** Hardened `SemanticModelSpec.verifies(...)` to reject zero/negative `expectedBytes` and non-64-char hex hashes, with cross-platform unit tests.
  - **Apple Model Loader, Progress & Continuation Safety (`CoreMLSemanticRunner.swift`, `SemanticModelManager.swift`, `SemanticSearchService.swift`):** Cached compiled `.mlmodelc` bundles next to `.mlpackage` (eliminating ~50 MB `/tmp` leaks and 2 s recompiles on every launch); added live `URLSessionDownloadDelegate` progress streaming to `SemanticModelManager.download`; cleared SQLite embeddings + in-memory index on `deleteModel`; wrapped `localThumbnail` continuation in `OSAllocatedUnfairLock` + `withTaskCancellationHandler` for thread-safe PhotoKit cancellation.
  - **Android Concurrency, Wi-Fi Default & Background Indexing Parity (`SemanticModelManager.kt`, `SemanticSearchService.kt`):** Replaced unsynchronized `HashMap` with `ConcurrentHashMap` + `remove(id, job)`; enforced Wi-Fi-only default (`allowCellular = false`) and maximum stream size cap (`expectedBytes + 1 MB`); added full Android `indexInBackground(...)` (strictly local MediaStore photos, Locked Folder excluded, `SemanticIndexingPolicy` enforced), `progress`, `stopIndexing()`, `reset()`, and `deleteModel(spec)`.
  - **Memory Pressure & Sign-Out Lifecycle (`AppEnvironment.swift`, `LelvoApp.swift`, `LelvoMacApp.swift`, `LelvoApp.kt`):** Wired `reset()` into sign-out and `stopIndexing()` + `trimMemory()` into background and low-memory warnings across iOS, macOS, and Android (freeing up to ~100 MB of float32 embedding matrices under memory pressure).
  - **Next feature in queue:** **Phase 7 — Encrypted Share Links + Web Viewer**.

- **2026-12-27 (Feature-by-Feature Perfection Pass — Phase 5: Smart Search + OCR Layer 1):**
  - **Apple Sign-Out Place Cache Fix & Multi-Language OCR (`SearchService.swift`):** Fixed `SearchService.reset()` deleting the wrong directory (`AppPaths.support/search-places.json` instead of `placesURL` in `AppPaths.caches`), so signing out now wipes geocoded place caches properly. Enabled `VNRecognizeTextRequest.automaticallyDetectsLanguage = true` for multi-language on-device OCR across receipts, signs, and documents.
  - **Android Store Policy Honesty (`PlusStore.kt`, `SearchScreen.kt`):** Aligned Android `PlusFeature.SmartSearch` copy and search placeholder with what Android ships (objects & scenes via ML Kit Image Labeling, removing misleading unimplemented OCR text claims per `AGENTS.md` Rule 8 / Google Play policy).
  - **Android Index Memory Savings & UI Polish (`SearchCorpus.kt`, `SearchScreen.kt`, `SearchView.swift`, `MacSearchView.swift`, `SearchModel.swift`):** Added `includeFree: Boolean = true` to `SearchCorpus.index(...)` (halving CPU/RAM for Plus users, matching Apple) and unified OEM screenshot bucket matching via `SmartCleanupPolicy.isScreenshotBucket`; reset iOS `statusChip` to `.all` when clearing the search field so stale filters don't hide future queries; upgraded macOS & Android `NeedsPlus` cards with brand styling + `PlusBadge()`, fixed zero-gap `PlusBadge` spacing on Android, added selection haptics on iOS chips, and replaced `"kinds"` code jargon with `"media types"`.
  - **Next feature in queue:** **Phase 6 — AI Semantic Search (Layer 2 — MobileCLIP; model hosting at the end)**.

- **2026-12-27 (Feature-by-Feature Perfection Pass — Phase 4: Smart Cleanup Studio):**
  - **Shared Core Policy + Unit Tests (`SmartCleanupPolicy.swift`, `SmartCleanupPolicy.kt`, `SmartCleanupPolicyTests.swift`, `SmartCleanupPolicyTest.kt`):** Unified large-video thresholds (`>= 90s` or `>= 50 MB`), aesthetic blur ceiling (`< -0.25`, non-utility), OEM screenshot bucket matching (`Screenshots` / `Screenshot`), `H:MM:SS` duration formatting, page size (`40`), and Plus reclaim estimates across Swift & Kotlin with unit tests.
  - **Apple Pagination Delete Bug & 10x Scan Speedup (`BackupDashboardView.swift`, `SmartCleanupService.swift`):** Fixed `DuplicatesView.selectedIds(in:)` hardcoding `items.prefix(40)` (which silently dropped selected items past page 1 after tapping `"Show more"`). Deferred `PHAssetResource.assetResources(for:)` XPC calls in `SmartCleanupService.scan` to only screenshots, videos, blurry shots, and multi-photo burst runs (~90% fewer XPC calls on large libraries).
  - **Locked Folder Privacy Exclusions Across All Duplicate Scans (`BackupEngine.swift`, `Duplicates.kt`, `SimilarPhotosService.kt`):** Excluded both synced and pending Locked Folder items from Apple & Android exact cloud/phone duplicate scans and Android Similar Photos so locked items never leak into unlocked cleanup review.
  - **Android Smart Cleanup Selection, Dialog & Reclaim Fixes (`DuplicatesScreen.kt`):** Fixed `"Select N shown"` hardcoding `> 40`, preserved selections in other buckets on delete (`selectedSmart - deletedIds`), dismissed `confirmSmart` immediately before launching Android's system Trash sheet (`pendingSmartDelete`), suppressed App Lock double-prompt on system Trash dialogs, added real `similarExtraBytes` into `"Space you can free"`, and added `statusBarsPadding()` + `navigationBarsPadding()` to full-screen photo/video preview dialogs and list padding.
  - **Cross-Platform UI Polish (`BackupDashboardView.swift`, `MacBackupView.swift`, `DuplicatesScreen.kt`):** Added one-tap `"Deselect all"` toggles across all buckets, fixed Light Mode contrast on Apple `"Kept"` duplicate badges, removed `"Photos Vision"` framework jargon, fixed singular/plural delete alerts, aligned macOS Smart Cleanup row to `DS.ColorToken.brand` + conditional `PlusBadge`, added `PlusBadge` on gated Android headers, added `monospacedDigit()` / `tabular()` numerals and selection haptics.
  - **Next feature in queue:** **Phase 5 — Smart Search + OCR (Layer 1 ML)**.

- **2026-12-27 (Feature-by-Feature Perfection Pass — Phase 3: Locked Folder & App Lock):**
  - **Shared Core Policy + Unit Tests (`LockedFolderPolicy.swift`, `LockedFolderPolicy.kt`, `LockedFolderPolicyTests.swift`, `LockedFolderPolicyTest.kt`):** Centralized Expiration Promise vault access (`canAccessVault`), new-item gating (`canLockNewItems`), fail-closed monotonic auto-lock timing (`shouldAutoLock`), window-security invariant (`shouldKeepWindowSecure`), and auto-lock timeout labels across Swift & Kotlin with full unit tests.
  - **Android `FLAG_SECURE`, Rotation & Double-Prompt Fixes (`LockedFolderScreen.kt`, `MainActivity.kt`, `LelvoApp.kt`, `LockedFolderStore.kt`):** Fixed a critical security bug where leaving Locked Folder cleared `FLAG_SECURE` even while full App Lock was enabled; moved App Lock session state from `MainActivity` into process-scoped `LockedFolderStore` and ignored `isChangingConfigurations` stops so rotating the phone never re-locks; added one-shot `suppressNextBackgroundLock()` around internal credential/trash prompts to prevent App Lock double-prompt loops.
  - **Android "Delete from Photos app only" After Lock Fixed (`FreeUpSpaceService.kt`, `Selection.kt`):** Added `requireFreshVerification: Boolean = true` to `FreeUpSpaceService.safeToRemove(...)` and passed `false` after locking (matching Apple), fixing a bug where newly locked photos always failed deletion unless Free Up Space had been run within 24 hours (live primary + secondary verification still runs before every delete).
  - **Plaintext Cache & ML Indexing Privacy Guardrails (`LockedFolderStore.kt`, `DiskCache.kt`, `CloudMedia.kt`, `SearchService.kt`, `PhotoLabels.kt`, `LockedFolderStore.swift`):** On Android, evicted plaintext cached thumbnails/originals, search locations/labels, semantic embeddings, and Coil memory cache when locking items, and excluded both synced and pending locked items from `SearchService.readPlaces()` & `readThings()`. On Apple, added `SemanticSearchService.shared.trimMemory()` on lock so in-memory vector caches immediately drop newly locked items.
  - **macOS App Lock, Stealth Hide & Desktop Parity (`LockedFolderPrivacyCover.swift`, `LelvoMacApp.swift`, `MainWindowView.swift`, `LockedFolderView.swift`, `MacSettingsView.swift`):** Wired macOS `didHide`, `screensDidSleep`, `sessionDidResignActive`, and focus-loss grace into `LockedFolderPrivacyCover` and `MacAppDelegate` (since desktop `scenePhase` rarely emits `.background`); made `MacSidebar` honor `hideLockedFolderEntry` and `onboardingComplete` and hide `PlusBadge` once subscribed; added `"Open Locked Folder"` in macOS Settings and `"Hide Locked Folder in Sidebar"` desktop copy.
  - **Cross-Platform UI Polish (`LockedFolderSettingsScreen.kt`, `RemoveFromPhoneAfterLockSheet.kt`, `RemoveFromPhoneAfterLockSheet.swift`, `AlbumsView.swift`, `GalleryView.swift`):** Added the missing Auto-Lock timeout picker on Android; fixed the Compose `.height(48.dp).padding(top = 10.dp)` modifier-order bug shrinking the destructive button to 38dp + added `navigationBarsPadding()`; removed the duplicate manual grabber pill & added `.macSheetSize` on Apple; hid `PlusBadge` for Plus subscribers in iOS Collections and inside unlocked vaults; gated iOS `"Move to Locked Folder"` before the confirmation dialog; added calm Expiration Promise reassurance on both platforms; fixed singular/plural move dialogs.
  - **Next feature in queue:** **Phase 4 — Smart Cleanup Studio**.

- **2026-12-27 (Feature-by-Feature Perfection Pass — Phase 2: Multiple Libraries):**
  - **Atomic Library Creation & Zero Data Loss (`LibraryScreens.kt`, `AppModel.kt`, `LibrariesScreen.kt`, `AppEnvironment.swift`):** Split Android `LibrarySetup` hooks into `beforeCreate`/`afterCreate` and `beforeChoose`/`afterChoose` so outgoing choices are saved and `store.deleteAll()` + `reader.forgetCaches()` run *only after* remote library creation or selection succeeds (previously failed creation wiped the active library's local index and dropped outgoing choices). On Apple, preserved the outgoing Telegram library snapshot before `createLibraryAndSwitch(...)` and guarded `.s3` against Drive fallback.
  - **Library-Switch Cache & Sync Hygiene (`AppEnvironment.swift`, `AppModel.kt`):** Called `dropStorageCache()`, `TrashSync.shared.afterCatchUp()`, `MultiCopyService.shared.reloadForCurrentLibrary()`, and restarted `TrashSync.shared.startForegroundPolling()` across Apple `switchLibrary(to:)`, `switchLibrary(toDrive:)`, and `createLibraryAndSwitch(...)`. On Android, added missing `app.reader.forgetCaches()` (preventing channel-scoped Telegram `messageId -> remoteId` cache leaks across libraries) and restarted `app.sync.startForegroundPolling` in both `switchToOpened` and `createdLibrary`.
  - **Closed Onboarding Multiple-Libraries Plus Bypass (`OnboardingView.swift`, `LibraryScreens.kt`, `MainActivity.kt`):** Gated `"Start a new library instead"` on the `"Welcome back"` screen behind `MultiCopyPlan.canCreateAdditionalLibrary` with `PlusBadge` + `PlusPaywallView`/`PlusPaywallSheet(.multipleLibraries)`, while keeping restoring/switching any existing library 100% Free forever (Expiration Promise).
  - **Explicit S3 Primary Handling & UI Polish (`SettingsView.swift`, `OnboardingView.swift`, `LibrariesScreen.kt`, `LibraryScreens.kt`):** Handled S3 primary cleanly in Apple `LibrarySettingsView` (skips `driveChoices()`, displays bucket label, hides `"New library"`); replaced silent `try?` / toast-only discovery failures with inline retry cards on both Apple and Android; kept Apple Switch/Create sheets open with inline validation errors and `.interactiveDismissDisabled` + `.macSheetSize(...)`; added calm Expiration Promise copy when `needsPlusToCreate && libraries.count > 1`; aligned `LibraryCard`/`LibraryTile` with Lelvo's Electric Violet brand gradient (`Brand.gradient` / `LaunchColor`) and neutral legacy tiles (`docs/DESIGN.md`); added `navigationBarsPadding()` on Android `LibrariesScreen`; expanded `canCreateAdditionalLibrary` unit tests in Swift & Kotlin.
  - **Next feature in queue:** **Phase 3 — Locked Folder & App Lock**.

- **2026-12-27 (Feature-by-Feature Perfection Pass — Phase 1: Multi-Copy Backup, Integrity Audit & Free Up Space Gate):**
  - **D-010 Strict E2E Guardrail (`MultiCopyPlan.canMirrorItem`, `MultiCopyService.swift`, `MultiCopyService.kt`):** Refused connecting or mirroring unencrypted legacy Telegram libraries or legacy plain items onto Google Drive; enforced non-nil `captionKey` and verified `CG1E:` encrypted caption prefix before every `put()`. Added `mimeType`, `sourceLocalIdentifier`, and empty-album cleanup parity in Swift `MultiCopyPlan.mirrorParts` + Swift & Kotlin unit tests.
  - **Live Free Up Space Secondary Verification (`FreeUpSpaceService.swift`, `FreeUpSpaceService.kt`, `MultiCopyService`):** Replaced stale-ledger-only pre-delete checks with live `verifySecondaryItemsLive(...)` (`describeAll(...)` against Google Drive right before local deletion), failing closed if Drive is unreachable or any part is missing/mismatched (`AGENTS.md` Rule 1).
  - **Telegram `FLOOD_WAIT` Compliance (`AGENTS.md` Rule 3):** Removed the 10-second clamp (`min(wait, 10)`) during mirroring so `FLOOD_WAIT` delays are honoured verbatim (or pause cleanly when > 60 s instead of retrying early).
  - **Lifecycle, Concurrency & Cleanup Fixes:** Added `resetAllLocalData()` wired into Apple `AppEnvironment.resetEverything` and Android `LelvoApp.resetEverything` (cancels in-flight mirroring and wipes local ledgers/staging across account resets); fixed `LibraryService.forget()` UserDefaults ordering; prevented audit/repair overlap and post-pause stray audits; updated `verifiedSecondaryItemCount` live during copying; stamped `"mac"` instead of `"ios"` on macOS; cleaned orphaned `mc-*.cgfe` staging files; excluded Apple ledger files from iCloud Backup; removed dead code.
  - **macOS Full Parity + Apple/Android UI Polish (`MacBackupView.swift`, `MultiCopySectionView.swift`, `MultiCopySection.kt`):** Built native desktop `MultiCopyDestinationsCard` in `MacBackupView` (previously missing on macOS!); fixed `IntegrityAuditSheet` hiding Reconnect when `lastAuditReport == nil`; added macOS sheet sizing, WCAG AA dark-mode CTA contrast, explicit Android sheet Close buttons, `heightIn(min = ...)` scaling, `tabular()` / `monospacedDigit()` live counts, encrypted-library explanation card, and safe reconnect error handling on Android.
  - **Next feature in queue:** **Phase 2 — Multiple Libraries**.

- **2026-12-27 (Feature-by-Feature Perfection Pass — Phase 0: Plus Billing, Entitlements & Paywall):**
  - **Critical Android crash fix (`LelvoApp.kt`):** Fixed `UninitializedPropertyAccessException` on cold start where `backup.onUploaded` was assigned 27 lines before `backup = BackupEngine(...)` was initialized.
  - **Shared Core Billing Rules + Swift Unit Tests:** Added `Packages/LelvoCore/Sources/LelvoCore/Support/PlusBilling.swift` and `PlusBillingTests.swift` (product IDs, active entitlement precedence, dynamic savings %, natural trial duration & CTA grammar, and selection reconciliation), mirrored in Android `PlusStore.kt` + `PlusStoreTest.kt`.
  - **Apple StoreKit 2 (`PlusStore.swift`, `PlusPaywallView.swift`, `SettingsView.swift`, `MacGalleryView.swift`, `LibraryInsightsView.swift`):** Coalesced overlapping `loadProducts()` calls and refreshed renewal status after product load (fixed launch race leaving `willAutoRenew` nil); skipped `t.isUpgraded` transactions; surfaced billing retry / grace-period payment issues (`hasBillingIssue`); synced `isPlusSnapshot` immediately in `init()`; moved `Transaction.updates` listener to a detached task; removed dangerous cross-SKU purchase fallback (`selectedProduct` never substitutes a different plan); added macOS modal sheet sizing (`480×620`), `44×44` close target, Reduce Motion + selection haptics, high-contrast dark-mode mark tile, single `.onChange(of: plus.isPlus)` unlock handler, `.interactiveDismissDisabled(busy)`, natural `"Start 7-day free trial"` grammar + App Store 3.1.2(c) auto-renewing trial disclosures (platform-accurate `Settings` vs `App Store`), full 13-feature contextual highlighting + `PlusFeature.offlineTravel`, removed unfinished `#if DEBUG` "shared albums" promise from Release copy, fixed `"Passcode or your passcode"` repetition, and wired macOS `MacGalleryView` directly to `PlusPaywallView` instead of a dead-end toast.
  - **Android Play Billing 8.3.0 (`PlusStore.kt`, `PlusSettingsScreen.kt`, `SettingsScreen.kt`, `LibraryInsightsScreen.kt`):** Serialized Play Billing mutable state under `stateLock` (eliminated callback thread races); exposed `isAutoRenewing` on active member card; deduplicated `startConnection()` and `acknowledgePurchase()` (with 3-attempt backoff); fixed `restore()` falsely reporting "No Plus subscription found" on network/service errors or `PENDING` purchases; set `_busy` during billing launch and cleared cleanly on all `onPurchasesUpdated` branches; removed dangerous cross-SKU fallback (`selectedOffer`); added explicit Close button on `PlusPaywallSheet` (Play 4.2), auto-dismiss on modal unlock, `heightIn(min = 50.dp)` + `"Working…"` text for large fonts/TalkBack, `tabular()` prices, full 13-feature contextual highlighting + `PlusFeature.OfflineTravel`, Play 4.2 auto-renewing trial/monthly disclosures, and clean Settings row (`"Extra tools for your library"`, no duplicate `PLUS` badge when active).
  - **Store Disclosures:** Synced `docs/APP_STORE_RELEASE.md` and `docs/PLAYSTORE.md` with accurate auto-renewing Plus subscription terms and shipped features.
  - **Next feature in queue:** **Phase 1 — Multi-Copy Backup (3-2-1 Safety) + Integrity Audit & Free Up Space Gate**.

- **2026-12-27 (Round 2 — Full 10/10 Deep Upgrade Across Phases 1–12):**
  - **Phase 1 (True Restorable Multi-Copy + Auto-Mirroring):** Added `MirrorPartPlan` + `MultiCopyPlan.mirrorParts(...)` in Swift & Kotlin (`MultiCopyPlan.swift`, `MultiCopyPlan.kt`) with round-trip `CaptionCodec` → `LibraryIndexer.build` restore tests (`MultiCopyPlanTests.swift`, `MultiCopyPlanTest.kt`). Upgraded Apple & Android `MultiCopyService` to write standard Format-1 encrypted captions (`CG1E:`) + opaque names instead of `CG1M:` placeholders, and wired automatic post-backup mirroring (`triggerAutoMirrorIfNeeded`) into `BackupEngine` on both platforms.
  - **Phase 3 (Android Full App Lock + Hide Locked Folder):** Added `appLockEnabled`, `hideLockedFolderEntry`, and `pinFavoritesOffline` prefs, new `LockedFolderSettingsScreen.kt` (confirm screen lock before enabling, Hide Locked Folder toggle, Open Locked Folder), Settings Privacy entry, Collections stealth hide, and `MainActivity.kt` full-app lock overlay with `FLAG_SECURE`, `onStop()` re-lock, `KeyguardManager` auto-prompt, and safe bypass when no device screen lock is set.
  - **Phase 4 & 9 (Smart Cleanup Lightbox/Pagination & Android Quiet Hours):** Added tap-to-preview photo lightbox (`SmartPhotoPreviewSheet` on Apple, full-screen `Dialog` on Android) + `"Show more"` pagination for Screenshots/Low Quality/Large Videos, and custom `Pause from` / `Resume at` hour pickers in Android `BackupOptionsScreen.kt`.
  - **Phase 6 (CLIP BPE Tokenizer):** Added optional `vocab.json` CLIP BPE vocabulary loading with greedy longest-subword tokenization and deterministic fallback in `CoreMLSemanticRunner.swift`.
  - **Phase 7 (Real Browser Share Link Proxy + Video & Lightbox):** Added stateless zero-knowledge `/s/blob/<driveFileId>` ciphertext byte-proxy and `/s/d/*` rewrite in `website-worker.js`, and upgraded `website/s/index.html` to fetch via `/s/blob/`, play videos inline (`<video controls playsinline>`), show click-to-zoom photo lightbox, and render filenames XSS-safely (`textContent`).
  - **Phase 8 (Android `S3Provider`):** Implemented full Android `S3Provider.kt` (`put`/`list`/`read`/`download`/`describe`/`describeAll`/`delete`/`readHeader`/`writeHeader`/`removeLibrary` + `S3Signer.parseListObjectsV2`) with `S3ProviderTest.kt`, and wired `s3.provider()` into `S3ConnectionService`, `ActiveStorage`, and `LelvoApp`.
  - **Phase 10 (People & Pets Persistence + Photo Grid):** Added off-main `people-faces.json` persistence + incremental scan skipping in `PeopleStore.swift` (`DetectedFace: Codable`), and added `PersonDetailView` (3-column photo grid + full-screen `PersonPhotoLightbox` + Rename/Hide menu) in `PeopleView.swift`.
  - **Phase 11 (Library Insights & Offline Travel Mode UI):** Created `LibraryInsightsView.swift` (Apple) and `LibraryInsightsScreen.kt` (Android) with library totals, year breakdown bars, geotagging stats, and Offline Travel Mode favorite pinning toggle, wired into Settings on both platforms.
  - **Phase 12 (Place Search & Native Date Picker):** Added `MKLocalSearch` place-name search to Apple `EditMetadataSheet.swift` and native Material 3 `DatePickerDialog` + `Geocoder` place search to Android `EditMetadataDialog.kt`.
  - **Verified:** `node --check website-worker.js`, Swift Core tests (`Scripts/build.sh test`), macOS (`Scripts/build.sh mac`), iOS (`Scripts/build.sh ios`), and Android (`./gradlew :core:test :data:testDebugUnitTest :app:assembleDebug`) all pass with zero warnings in touched files.
- **2026-12-27 (Full Phase 0–12 Production Audit & Hardening across Core, iOS, macOS & Android):**
  - **Phase 0 (Plus Billing & Paywall):** Real StoreKit 2 intro-offer eligibility (`isEligibleForIntroOffer`) & trial duration, active member view with renewal info & native Manage Subscription (iOS `.manageSubscriptionsSheet`, macOS App Store link, Android Play SKU link), dynamic localized savings & monthly equivalents (removed all hardcoded USD fallbacks & `"SAVE 44%"`), Play Billing 8.x trial-offer selection + `acknowledgePurchase` retry, foreground entitlement refresh on iOS/macOS/Android, dead Lifetime SKU cleanup, accurate `PlusFeature` paywall contexts across all screens, and plain zero-jargon copy.
  - **Phase 1 (Multi-Copy Backup & Verification):** Strict per-part index + byte-size verification (`MultiCopyPlan.arePartsVerified` + tests), Free Up Space `delete(_:)` double-check on Apple, off-main JSON ledger IO, library-switch reload hooks on Android & Apple, honest provider gating (`supportsAutomaticSecondCopy`) removing broken non-Telegram mirror button, S3 primary display fix, immediate mirroring after Drive connect, empty-ledger reachability check, rate-limit state transitions, live progress bars, and plain copy.
  - **Phase 2 (Multiple Libraries):** Fixed loading/offline Plus-gate bypass (`max(libraries.count, hasLocation ? 1 : 0)`) and fixed Android `LibrariesScreen` S3 primary display instead of calling `driveChoices()`.
  - **Phase 3 (Locked Folder & App Lock):** Wired Android `LockedFolderScreen` `onOpen` to `ViewerScreen` (previously a no-op), added biometric confirmation before enabling Apple App Lock & safe fallback when passcode is unavailable, added Android auto-prompt on open, and hid `PlusBadge` once subscribed.
  - **Phase 4 (Smart Cleanup):** Added real photo thumbnails for Screenshots & Low Quality items on iOS/macOS (`SmartPhotoThumb`) and Android (`PhoneThumbnail`), added Android Select all + count-aware Delete actions, and hid `PlusBadge` headers once subscribed.
  - **Phase 5 (Smart Search):** Subscribed `SearchModel` to `PlusStore.shared.$isPlus` so unlocking Plus immediately re-runs the active query, and updated Android Search placeholder for Plus users.
  - **Phase 6 (AI Semantic Search):** Made `SemanticModelManager.installedBytes()` off-main (`nonisolated`), replaced byte-by-byte `AsyncBytes` download with fast `URLSession.download`, fixed `PHImageManager` iCloud-only continuation hang in `SemanticSearchService.swift`, wired Android `PowerManager.currentThermalStatus`, and replaced `"AI model"` copy with `"search model"`.
  - **Phase 7 (Encrypted Links & Shared Albums):** Moved Apple share-link encryption/file-reads off `@MainActor`, kept failed `revoke()` links visible instead of silently dropping still-public Drive links, wired Android `CreateEncryptedLinkDialog` to `PlusPaywallSheet` + real MIME detection, gated unfinished `SharedAlbumsView` behind `#if DEBUG` (`AGENTS.md` Rule 8), and cleaned copy.
  - **Phase 8 (BYO S3 & Background Uploads):** Encrypted Android S3 credentials in hardware-backed `SecretStore` (`AndroidKeyStore` AES-GCM) with automatic plaintext migration, added structured `withTaskCancellationHandler` & eliminated Swift 6 Sendable warning in `BackgroundUploadSession`, reset `verified` on every S3 form field edit on Apple, and added Android remove-config + `navigationBarsPadding()`.
  - **Phase 9 (Selective Backup Rules):** Added Plus gating + `PlusPaywallSheet(.SelectiveBackup)` parity to Android `BackupOptionsScreen.kt`.
  - **Phase 10 (People & Pets):** Excluded Locked Folder photos from Apple `PeopleStore.scanLocalFaces()` (privacy guardrail), rendered real circular photo avatars (`PersonAvatarView`) instead of generic SF Symbols, moved overrides persistence off-main, fixed `DESIGN.md` tile tint (`.purple`), and removed jargon.
  - **Phase 11 & 12 (Memories, Safe Share, EXIF Editor & Recovery Drill):** Added HEIC/format fallback + orientation preservation to Android `SafeShareService`, moved Apple `EditMetadataSheet` SQLite update off-main, wired Android `EditMetadataDialog` to `PlusPaywallSheet`, cleared typed secrets on `RecoveryKeyDrillView` disappear, and cleaned copy.
- **2026-12-26 (S3 LibraryLocation, Collaborative Partner Albums UI & Live Vision Face Clustering):**
  - Added `.s3(bucket:prefix:)` / `LibraryLocation.S3` across Swift (`Packages/LelvoCore`) & Kotlin (`android/core`) and wired it through `AppEnvironment.storage`, `LibraryService` (header read/write + TrashLog/MetaLog notes), `MultiCopyService`, `TelegramProvider`, and `LibrariesScreen`.
  - Built 3-tier Collaborative / Partner Albums end-to-end on Apple: `SharedAlbumService` (Keychain X25519 identity, owner-wrapped `albumKey`, partner X25519 ECDH invites, 1-tap revoke/delete) + `SharedAlbumsView`, wired provider-aware into `SettingsView.swift` (Drive/S3 only, never Telegram).
  - Upgraded `PeopleStore` + `PeopleView` with live 0-MB on-device Vision face detection & feature-print clustering (`VNDetectFaceRectanglesRequest` + `VNGenerateImageFeaturePrintRequest` strictly on local `PHAsset` thumbnails, zero network IO, Telegram API 1.5 compliant).
  - Verified: Swift Core (755/755), iOS & macOS **BUILD SUCCEEDED**, Android `:core:test` (430/430) + `:data:testDebugUnitTest` + `:app:assembleDebug` **BUILD SUCCESSFUL**.
- **2026-12-26 (3-Tier Collaborative Album Crypto + Provider-Aware Capabilities):**
  - Added cross-platform `StorageCapabilities` (Telegram vs Drive/S3 feature matrix: `supportsPublicShareLinks`, `supportsCollaborativeAlbums`, `supportsSystemBackgroundUploads`, `supportsMultiCopy`) and Ente-style 3-tier `SharedAlbumCrypto` (`masterKey` → `albumKey` wrapped for owner + **X25519 ECDH + HKDF-SHA256 + AES-256-GCM** partner key exchange → per-item HKDF keys; strictly rejects Telegram) in Swift (`Packages/LelvoCore`) & Kotlin (`android/core`) with unit tests.
  - Made `Create Encrypted Link` & `Share links` provider-aware in iOS `ViewerView.swift`, `SettingsView.swift`, and Android `ViewerScreen.kt`, and added `People & Pets` navigation link in `SettingsView.swift`.
  - Verified: Swift Core (755/755), iOS & macOS **BUILD SUCCEEDED**, Android `:core:test` (430/430) + `:data:testDebugUnitTest` + `:app:assembleDebug` **BUILD SUCCESSFUL**.
- **2026-12-26 (Full Plus UI Wiring — Background Uploads, Safe Share, Create Link, Selective Rules, People, EXIF Editor & S3 Transport):**
  - Wired `BackgroundDriveTransport` & `BackgroundS3Transport` (`URLSessionConfiguration.background` / `nsurlsessiond` with live send progress) into `GoogleSignIn.transport`, `S3Provider.put` (`sendFile`), and `AppEnvironment.s3Provider()`.
  - Wired **Safe Share (No Metadata)** (`SafeShareService`) and **Create Encrypted Link** (`CreateShareLinkSheet` / `CreateEncryptedLinkDialog`) into iOS `ViewerView` and Android `ViewerScreen` + `ItemActions.kt`.
  - Wired **Selective Backup Rules & Quiet Hours** into `Preferences.swift` / `Prefs.kt`, `BackupOptionsView` / `BackupOptionsScreen.kt`, `PhotoLibraryService.swift`, and `BackupEngine.kt`.
  - Added **EXIF Date & Location Editor** (`EditMetadataSheet` / `EditMetadataDialog`) wired into `InfoSheet` on iOS & Android, and **People & Pets UI** (`PeopleStore` + `PeopleView` on Apple, `PeopleScreen` on Android).
  - Verified: Swift Core 751/751, iOS & macOS **BUILD SUCCEEDED**, Android `:core:test` (428/428) + `:data:testDebugUnitTest` + `:app:assembleDebug` **BUILD SUCCESSFUL**.
- **2026-12-26 (Background Uploads, Android Recovery Drill & Release S3 Gate):** Added `BackgroundUploadSession` (`URLSessionConfiguration.background` / `nsurlsessiond`) wired into `iOS/App/LelvoApp.swift`, provider-specific iOS background hints in `BackupOptionsView` (explaining Telegram open/overnight behavior vs. Drive/S3 system background uploads), Android **Recovery Key Drill** dialog in `EncryptionScreen.kt` + `LibraryService.verifySecret` (parity with Apple `RecoveryKeyDrillView`), and gated the unfinished S3 storage card behind `#if DEBUG` / `BuildConfig.DEBUG` (`AGENTS.md` Rule 8). Verified: Swift Core 751/751, iOS & macOS build succeeded, Android `:core:test` (428/428) + `:data:testDebugUnitTest` + `:app:assembleDebug` pass.
- **2026-12-09:** Created & finalized `PLUS_PROGRESS.md` with full compliance guardrails (Telegram API Terms, Google Drive Limited Use, App Store/Play), future-proof `git worktree` branching workflow (`main` vs `phase2_plus`), expanded 12-step pain-ordered feature list (incl. Offline Travel Mode, Cloud-to-Cloud Migration, Safe Share, Recovery Key Drill, Batch Export), and 3-layer native ML architecture. Ready to create `phase2_plus` worktree and begin **Step 0**.
- **2026-12-09 (Step 0):** Completed Step 0 across Apple (StoreKit 2 `PlusStore`, `PlusPaywallView`, `PlusBadge`, `Config/Lelvo.storekit`, `MacSettingsView` Plus pane) and Android (Google Play Billing Library `8.3.0` `PlusStore`, `PlusPaywallSheet`, `PlusSettingsScreen`, `PlusBadge`, `PlusStoreTest`). Updated `docs/APP_STORE_RELEASE.md` and `docs/PLAYSTORE.md` with Lelvo Plus monetization disclosures per Telegram API Terms 3.1–3.2. Verified core tests, iOS/macOS builds, and Android unit tests + Debug APK build. Ready for **Step 1**.
- **2026-12-26 (Wave 3 — Steps 10, 11 & 12):** Built cross-platform Step 10 `PeopleClustering` + `PeopleOverrides` (name, merge, split "Not this person", cover, hide/ignore strangers, model-swappable), Step 11 `OfflinePinPlan` & `LibraryInsights` (by-year breakdown & geotagged stats), and Step 12 `SafeShareService` (native `ImageIO` / framework `ExifInterface` GPS/EXIF/camera privacy stripper) + `RecoveryKeyDrillView` (cryptographic 30-second key proof wired into `EncryptionSettingsView`). All Swift Core, iOS, macOS, and Android builds/tests pass.
- **2026-12-26 (Wave 2 Completion — Steps 7, 8 & 9):** Wired `Share links` into Apple `SettingsView` & Android `SettingsScreen`; implemented full `S3Provider` conforming to `StorageProvider` (`put`/`list`/`describe`/`read`/`download`/`delete`/`removeLibrary` + `S3ProviderTests`); added cross-platform Step 9 `SelectiveBackupRules` (skip Screenshots, Screen Recordings, Messaging folders + Quiet Hours with midnight wrap-around) in Swift & Kotlin with unit tests. Verified: Swift Core 749/749, iOS & macOS build succeeded, Android `:core:test` (426/426) + `:data:testDebugUnitTest` + `:app:assembleDebug` pass.
- **2026-12-26 (Wave 2 — Step 8.1–8.4):** Researched rclone/restic S3 prior art (`PRIOR_ART.md`), wrote `phase-8-s3-storage.md`, and shipped dependency-free AWS4-HMAC-SHA256 `S3Signer` + `S3Preset` (R2, B2, AWS S3, Wasabi, Custom/MinIO) + `ListObjectsV2` XML parser (verified against official AWS SigV4 test vectors in Swift & Kotlin), `S3ConnectionService` (live SigV4 test + Keychain storage), `S3SetupView`/`S3SetupSheet`, and the Plus *"Your own S3 cloud"* card in `StorageChooserSheet` on Apple & Android. All 746 Swift tests, iOS, macOS, and Android builds/tests pass.
- **2026-12-26 (Wave 2 — Step 7.3–7.5):** Added item-bound AES-256-GCM blob crypto (`encryptBlob`/`decryptBlob`), Google Drive `makeAnyoneReader` permission helper (ciphertext-only, never library originals), Apple & Android `ShareLinkService` (create + atomic rollback + 1-tap revoke deleting all remote files), native `ShareLinksView` / `ShareLinksScreen`, and zero-knowledge static WebCrypto viewer (`website/s/index.html`). All 743 Swift tests, iOS, macOS, and Android builds/tests pass.
- **2026-12-26 (Wave 2 — Step 7.1 & 7.2):** Researched Ente Public Links & Mozilla/Tresorit Send prior art (`PRIOR_ART.md`), wrote `phase-7-sharing.md`, and implemented cross-platform `ShareLink` (isolated 256-bit CSPRNG share key in `#fragment`, strict Telegram rejection, AES-256-GCM `lelvo-share-v1` manifest codec, expiry enforcement) in Swift (`Packages/LelvoCore`) and Kotlin (`android/core`) with unit tests (742/742 Swift + 421/421 Android Core pass).
- **2026-12-26 (Wave 2 — Step 6.5–6.7):** Completed Apple `CoreMLSemanticRunner` (ANE `computeUnits = .all`), Apple & Android `SemanticSearchService` (strictly local-only photos, Locked Folder excluded, `SemanticIndexingPolicy` upload/thermal/battery throttling), `HybridSearchRanker` wired into `SearchModel.swift` and `SearchScreen.kt`, and *"On-device AI models"* storage reporting in `StorageSettingsView` and `StorageScreen`. All 738 Swift tests, iOS, macOS, and Android builds/tests pass.
- **2026-12-26 (Wave 2 — Step 6.3 & 6.4):** Added model-swappable `search_embeddings(key, model_id, dims, stamp, vector)` tables to SQLite v11 (`LibraryStore.swift`) and Room v8 (`IndexDatabase.kt` + `MIGRATION_7_8`), plus streaming GitHub Releases on-demand `SemanticModelManager` (Wi-Fi default, pinned SHA-256 verification, atomic install, clean deletion) and `SemanticEmbeddingRunner` abstraction on Apple and Android. All 738 Swift tests, iOS, macOS, and Android builds/tests pass.
- **2026-12-26 (Wave 2 — Step 6.1 & 6.2):** Researched Ente Photos & MobileCLIP2 prior art (`PRIOR_ART.md`), wrote `phase-6-semantic-search.md`, and shipped cross-platform `SemanticVector` (L2 norm, bit-identical IEEE-754 float16 codec, Accelerate/vDSP `vDSP_mmul` search), `SemanticVectorIndex`, `HybridSearchRanker`, `SemanticModelSpec`, and `SemanticIndexingPolicy` in Swift (`Packages/LelvoCore`) and Kotlin (`android/core`) with unit tests (737/737 Swift tests + Android `:core:test` pass).
- **2026-12-26 (Sync `main` `v1.5.7` → `phase2_plus`):** Merged all 17 commits from `origin/main` (`1.4.0`–`1.5.7`, including `1.4.3` UI redesign, OOM fixes, nested Apple Photos folders, instant library launch, `1.5.7` native macOS Settings redesign & Logs console) into `phase2_plus`. Preserved `1.5.7` native UI (`MacSettingsView`, interactive `HowBackupWorksSheet`, `HelpSupportView`, `LargestFilesView`, `SmartVideoPreviewSheet`), re-wired `PlusStore`/`PlusPaywallView`, fixed leftover `ProStore` reference in `SearchModel.swift`, and added `Terms of use` & `Privacy policy` links to both Apple (`PlusPaywallView.swift`) and Android (`PlusSettingsScreen.kt`) paywalls. Verified: Swift core 731/731 pass, iOS & macOS build succeeded (0 new warnings), Android `:core:test` + `:data:testDebugUnitTest` + `:app:assembleDebug` pass.
- **2026-12-09 (Wave 1 — Paywall + Steps 1–5):** Upgraded Lelvo Plus paywall on iOS, macOS, and Android to Lelvo's design system (`DS`, `Brand.gradient`, `LelvoMark`/`StaticMark`, selectable plan cards, single primary CTA, trust card). Built Step 1 (Multi-Copy Backup & Integrity Audit across Swift/Kotlin core, Apple & Android), Step 2 (Multiple Libraries Plus gating with Expiration Promise), Step 3 (Locked Folder Expiration Promise + Full-App Lock + Stealth Hide), Step 4 (Smart Cleanup Studio Tools entry + live reclaimed bytes), and Step 5 (Smart Search + OCR local-only ML compliance fix + Plus gating). Verified all core unit tests, iOS/macOS builds, and Android tests + Debug APK.
