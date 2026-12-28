#!/usr/bin/env bash
# Packages, hashes, and optionally publishes Lelvo's optional on-device ML models to GitHub Releases (`models-v1`).
#
# Usage:
#   Scripts/package-ml-models.sh <staging-dir> [--publish]
#
# Put your converted model artifacts inside <staging-dir>:
#   - mobileclip2-s0-apple.mlpackage/   (directory containing image.mlpackage, text.mlpackage, vocab.json)
#   - mobileclip2-s0-android.onnx       (or mobileclip2-s0-android.zip)
#
# The script produces deterministic archives + SHA256SUMS.txt + Swift/Kotlin SemanticModelSpec snippets,
# and when `--publish` is passed, creates/uploads them to GitHub Releases tag `models-v1` via `gh`.
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <staging-dir> [--publish]" >&2
  exit 1
fi

STAGING_DIR="$(cd "$1" && pwd)"
PUBLISH="${2:-}"
OUT_DIR="${STAGING_DIR}/dist-models-v1"
REPO="${LELVO_GITHUB_REPO:-shahil-kv/Lelvo}"
TAG="${LELVO_MODELS_TAG:-models-v1}"

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"

shopt -s nullglob
for entry in "$STAGING_DIR"/*; do
  name="$(basename "$entry")"
  [[ "$name" == "dist-models-v1" ]] && continue
  if [[ -d "$entry" ]]; then
    zip_out="${OUT_DIR}/${name}.zip"
    echo "Archiving directory ${name} -> $(basename "$zip_out")"
    (cd "$STAGING_DIR" && zip -q -r -X "$zip_out" "$name")
  elif [[ -f "$entry" ]]; then
    echo "Copying artifact ${name}"
    cp "$entry" "${OUT_DIR}/${name}"
  fi
done
shopt -u nullglob

ARTIFACTS=("$OUT_DIR"/*)
if [[ ${#ARTIFACTS[@]} -eq 0 ]]; then
  echo "Error: no model files or directories found in $STAGING_DIR" >&2
  exit 1
fi

SUMS_FILE="${OUT_DIR}/SHA256SUMS.txt"
: > "$SUMS_FILE"

echo ""
echo "=== Packaged Artifacts (${TAG}) ==="
echo ""
for file in "${ARTIFACTS[@]}"; do
  [[ "$(basename "$file")" == "SHA256SUMS.txt" ]] && continue
  fname="$(basename "$file")"
  bytes="$(stat -f%z "$file" 2>/dev/null || stat -c%s "$file")"
  sha="$(shasum -a 256 "$file" | awk '{print $1}')"
  url="https://github.com/${REPO}/releases/download/${TAG}/${fname}"
  echo "${sha}  ${fname}" >> "$SUMS_FILE"
  echo "File:   ${fname}"
  echo "Bytes:  ${bytes}"
  echo "SHA256: ${sha}"
  echo "URL:    ${url}"
  echo ""
  echo "Swift SemanticModelSpec:"
  cat <<EOF
SemanticModelSpec(
    id: "${fname%.*}",
    filename: "${fname}",
    expectedBytes: ${bytes},
    sha256Hex: "${sha}",
    downloadURL: URL(string: "${url}")!
)
EOF
  echo ""
  echo "Kotlin SemanticModelSpec:"
  cat <<EOF
SemanticModelSpec(
    id = "${fname%.*}",
    filename = "${fname}",
    expectedBytes = ${bytes}L,
    sha256Hex = "${sha}",
    downloadUrl = "${url}",
)
EOF
  echo "----------------------------------------"
done

echo "Wrote checksums to ${SUMS_FILE}"

if [[ "$PUBLISH" == "--publish" ]]; then
  command -v gh >/dev/null 2>&1 || { echo "Error: gh CLI not installed" >&2; exit 1; }
  if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
    echo "Uploading assets to existing release ${TAG} on ${REPO}..."
    gh release upload "$TAG" "${OUT_DIR}"/* --repo "$REPO" --clobber
  else
    echo "Creating release ${TAG} on ${REPO}..."
    gh release create "$TAG" "${OUT_DIR}"/* \
      --repo "$REPO" \
      --title "Lelvo On-Device ML Models (${TAG})" \
      --notes "Optional on-device ML model bundles downloaded only when a user enables AI Semantic Search. Every file is verified client-side against a pinned SHA-256 checksum before loading."
  fi
  echo "Published ${TAG} on https://github.com/${REPO}/releases/tag/${TAG}"
else
  echo "Dry run complete. Re-run with --publish to upload to GitHub Releases (${TAG})."
fi
