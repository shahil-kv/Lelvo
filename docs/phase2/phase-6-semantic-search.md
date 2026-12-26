# Wave 2, Step 6 — On-Device AI Semantic Search (MobileCLIP2)

**Status:** Approved to build Core & platform foundation (`phase2_plus`)  
**Platforms:** Core (`Packages/LelvoCore` + `android/core`), iOS, macOS, Android  
**Plan tier:** Lelvo Plus (Free metadata search stays Free forever; Layer 1 OCR/tags + Layer 2 Semantic Search are Plus)

---

## 1. Goal

Let Lelvo Plus users search their library with natural language (*"red car in rain"*, *"coffee at sunset"*, *"birthday cake"*) — **100% on-device, zero servers, zero data leaving the phone or Mac**, faster and cooler than Ente Photos.

---

## 2. Policy & Store Safety Check (`AGENTS.md` Rules 3, 4, 7, 8)

- **Telegram API Terms 1.5 (ML/AI):** On-device ML (Vision, ML Kit, and MobileCLIP2) runs **strictly on local device photos** (`PHAsset` / Android `MediaStore`). Lelvo **never** downloads cloud-only photos from Telegram to run ML indexing or embedding generation. Already-computed local embeddings remain in the local SQLite/Room index after Free Up Space so previously local photos stay searchable.
- **Google Drive Limited Use:** Same rule — Drive is strictly encrypted blob storage; ML never pulls Drive files for indexing.
- **Locked Folder Privacy:** Locked Folder items are excluded from both Layer 1 and Layer 2 vector indexes.
- **App Store Review 2.1 / 2.3.1 & Play Policy:** No "coming soon" or broken toggles in Release. Semantic search activates only once the on-demand model is downloaded and verified; before download, Settings/Search offers a clear, honest *"Download AI Search model (~50 MB, Wi-Fi)"* action (only when Plus is active).
- **Dependencies (`AGENTS.md` Rule 7):**
  - **Apple (iOS/macOS):** Zero new dependencies — uses built-in `CoreML` + `Accelerate` (`vDSP`).
  - **Android:** Core vector engine, codec, hybrid ranker, Room storage, and model manager use zero new dependencies. Native ONNX Runtime Mobile (`com.microsoft.onnxruntime:onnxruntime-android`) is isolated behind an `EmbeddingRunner` interface and gated on an approved dependency issue before flipping Android inference on.

---

## 3. Architecture

### 3.1 Model & Hosting
- **Model:** `MobileCLIP2-S0` (512-dim L2-normalized image & text embeddings).
  - Apple: CoreML `.mlpackage` (runs on Apple Neural Engine at ~1.5–3 ms/photo).
  - Android: Quantized `.onnx` (exact same weights & 512-dim vector space, XNNPACK CPU default to avoid Mali Vulkan GPU hangs and GrapheneOS crashes documented in `PRIOR_ART.md`).
- **Distribution:** On-demand download from **GitHub Releases** (`models-v1` tag) — $0 server cost, Wi-Fi by default, **SHA-256 pinned** in `SemanticModelManifest`, removable anytime from Settings → Storage.

### 3.2 Vector Storage (`float16`, 1 KB/photo)
- Each L2-normalized 512-dim float32 vector is encoded as **512 IEEE-754 `float16` values (little-endian) = 1,024 bytes/photo** (~50 MB for 50,000 photos).
- Stored in local SQLite (`search_embeddings` table, additive migration) keyed by `(key, model_id, stamp, vector_blob)`.
- Cosine similarity against 50,000 float16 vectors completes in **<15 ms** off the main thread.

### 3.3 Hybrid Search Ranking (`HybridSearchRanker`)
Pure CLIP search sometimes ranks vague visual matches above exact OCR receipts or places. `HybridSearchRanker` merges both layers deterministically:
1. **Tier 1 (Exact Layer 1 hits):** Matches from dates, places, albums, filenames (Free) + OCR & scene tags (Plus) always appear first, preserving their order.
2. **Tier 2 (Semantic Layer 2 hits):** Remaining items whose cosine similarity to the query text embedding meets `minScore` (default `0.22`), sorted by descending cosine similarity, capped at `maxSemanticResults` (default `200`).
3. **Expiration & Free gating:** If Plus is not active, semantic hits are never returned in results; if Free hits are empty and semantic hits exist, `needsPlusForQuery` prompts a calm contextual Plus sheet.

### 3.4 Thermal, Battery & Upload Throttling (Prior Art — Ente Lessons)
- Never runs while a backup upload is active.
- Pauses immediately on `.serious`/`.critical` thermal state (iOS/macOS) or Battery Saver / thermal throttling (Android).
- Yields between photos on battery; optional *"Index while charging only"* toggle in Search/Settings.

---

## 4. Tasks

| Task | Description | Core | iOS | macOS | Android |
|---|---|---|---|---|---|
| 6.1 | Prior art + spec (`PRIOR_ART.md`, `phase-6-semantic-search.md`) | [x] | [-] | [-] | [-] |
| 6.2 | `SemanticVector` (L2 norm, float16 codec, cosine similarity, top-K index) + `HybridSearchRanker` + `SemanticModelManifest` + unit tests (incl. 10k-vector speed test) | [x] | [-] | [-] | [x] |
| 6.3 | Additive SQLite (`LibraryStore`) & Room (`IndexDatabase`) `search_embeddings` table + migration tests | [x] | [-] | [-] | [x] |
| 6.4 | `SemanticModelManager` (Wi-Fi on-demand download from GitHub Releases + SHA-256 verification + delete from Storage) | [x] | [x] | [x] | [x] |
| 6.5 | Apple CoreML `MobileCLIP2` runner + background local-only indexer + `SearchModel` hybrid wiring | [-] | [x] | [x] | [-] |
| 6.6 | Android `EmbeddingRunner` + `SemanticSearchService` + `SearchScreen` hybrid wiring (ONNX runner plugs in once Rule 7 dependency is approved) | [-] | [-] | [-] | [x] |
| 6.7 | Native Storage UI (On-device AI models size row, zero placeholders before model release asset is published) | [-] | [x] | [x] | [x] |
