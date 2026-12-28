# Hosting On-Device ML Models (`models-v1`) & Deploying `lelvo.app`

This runbook covers the two external publishing steps for Lelvo Plus:
1. Packaging and hosting optional on-device ML models on GitHub Releases (`models-v1`) with pinned SHA-256 verification.
2. Deploying `website/` and `website-worker.js` to Cloudflare Workers (`lelvo.app`).

---

## 1. On-Device ML Models (`models-v1`)

Lelvo never sends photos or search queries to any server. Layer 1 Smart Search (Apple Vision scenes + multi-language OCR; Android ML Kit Image Labeling) and People & Pets work out of the box with **0 MB** extra download.

Layer 2 (**AI Semantic Search — MobileCLIP2**) uses an optional on-demand model download verified locally against a hardcoded byte size and SHA-256 hash (`SemanticModelSpec`).

### Step A — Export & Quantize MobileCLIP2

1. **Apple (CoreML — iOS & macOS Neural Engine):**
   - Clone Apple's `ml-mobileclip` repository (`apple/ml-mobileclip`) and export `mobileclip_s0` (or `mobileclip2_s0`) image encoder + text encoder with FP16/INT8 weight quantization (`coremltools`).
   - Place the exported bundle in a staging folder:
     ```text
     /tmp/lelvo-models/
       mobileclip2-s0-apple/
         image.mlpackage/
         text.mlpackage/
         vocab.json
     ```
   - `CoreMLSemanticRunner` automatically loads `vocab.json` for CLIP BPE tokenization and compiles `.mlpackage` once into `.mlmodelc` inside Application Support.

2. **Android (ONNX / LiteRT):**
   - Export INT8-quantized image & text encoders (`mobileclip2-s0-android-image.onnx`, `mobileclip2-s0-android-text.onnx`, and `vocab.json`) into `/tmp/lelvo-models/mobileclip2-s0-android/`.
   - Note: Adding ONNX Runtime (`com.microsoft.onnxruntime:onnxruntime-android`) to `android/data/build.gradle.kts` requires an approved issue per `AGENTS.md` Rule 7 before wiring an `OnnxSemanticRunner` on Android.

### Step B — Package, Hash & Publish to GitHub Releases

Run the packaging helper (dry run first to inspect sizes and hashes):

```sh
chmod +x Scripts/package-ml-models.sh
Scripts/package-ml-models.sh /tmp/lelvo-models
```

This creates deterministic archives + `SHA256SUMS.txt` and prints ready-to-paste Swift and Kotlin `SemanticModelSpec` definitions.

When ready to publish to GitHub Releases (`https://github.com/shahil-kv/Lelvo/releases/tag/models-v1`):

```sh
Scripts/package-ml-models.sh /tmp/lelvo-models --publish
```

### Step C — Pin the Hashes in Code

Paste the exact `expectedBytes`, `sha256Hex`, and `downloadURL` printed by `Scripts/package-ml-models.sh` into:
- Apple: `Shared/Services/Plus/SemanticModelManager.swift` (and wire `CoreMLSemanticRunner` into `SemanticSearchService.shared.setRunner(...)` once installed).
- Android: `android/data/src/main/kotlin/app/lelvo/data/SemanticModelManager.kt` (once the Android runner is wired).

Never publish or ship a model spec without verifying that `SemanticModelSpec.verifies(bytes:sha256Hex:)` passes on a fresh download.

---

## 2. Deploying `lelvo.app` (Privacy, Terms, & Encrypted Share Link Viewer)

`wrangler.jsonc` configures Cloudflare Workers Builds to deploy `website/` + `website-worker.js` automatically whenever `main` is updated.

### Regenerate HTML from Markdown

After editing `PRIVACY.md`, `TERMS.md`, `docs/CHANGELOG.md`, or `docs/ABOUT.md`:

```sh
python3 Scripts/website-pages.py
```

Verify the worker syntax before deploying:

```sh
node --check website-worker.js
```

### Deploy Manually (or Preview Before Merging to `main`)

From the repository root:

```sh
# Preview locally
npx wrangler dev

# Deploy directly to Cloudflare Workers
npx wrangler deploy
```

Or merge `phase2_plus` into `main` to let Cloudflare Workers Builds deploy automatically.

### Post-Deploy Smoke Check

1. Open `https://lelvo.app/privacy` and `https://lelvo.app/terms` — confirm the per-provider breakdown (Telegram, Google Drive, S3, Share Links Worker, Apple/Google Play) renders cleanly in both light and dark themes.
2. Create an encrypted share link from Lelvo (one HEIC photo + one video), open `https://lelvo.app/s/d/<id>#<key>` in Safari and Chrome, verify inline decryption + original download, then tap **Revoke** in Lelvo and confirm the link immediately returns an expired/revoked state.
