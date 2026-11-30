#!/usr/bin/env bash
# Prints and validates the shipped FFmpeg framework artifact set.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FFMPEG_DIR="${ROOT_DIR}/Jelly_ffmpeg"
EXPECTED_VERSIONS=""

usage() {
  cat <<'EOF'
Usage: bash scripts/ffmpeg-artifact-manifest.sh [--root PATH] [--expect versions]

Prints framework-form FFmpeg XCFramework metadata for the five libraries JellyLens
ships. `--expect` accepts comma-separated ABI majors in this order:
libavcodec,libavformat,libavutil,libswresample,libswscale.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --root) shift; FFMPEG_DIR="${1:?missing --root path}" ;;
    --expect) shift; EXPECTED_VERSIONS="${1:?missing --expect value}" ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

libs=(libavcodec libavformat libavutil libswresample libswscale)
slices=(xros-arm64 xros-arm64-simulator)
expected=()
if [ -n "$EXPECTED_VERSIONS" ]; then
  IFS=',' read -r -a expected <<< "$EXPECTED_VERSIONS"
  [ "${#expected[@]}" -eq "${#libs[@]}" ] || {
    echo "--expect requires ${#libs[@]} comma-separated versions" >&2
    exit 2
  }
fi

abi_major_for_framework() {
  local framework="$1"
  local lib="$2"
  local macro=""
  local header="version_major.h"
  case "$lib" in
    libavcodec) macro="LIBAVCODEC_VERSION_MAJOR" ;;
    libavformat) macro="LIBAVFORMAT_VERSION_MAJOR" ;;
    libavutil) macro="LIBAVUTIL_VERSION_MAJOR"; header="version.h" ;;
    libswresample) macro="LIBSWRESAMPLE_VERSION_MAJOR" ;;
    libswscale) macro="LIBSWSCALE_VERSION_MAJOR" ;;
    *) return 1 ;;
  esac
  sed -nE "s/^#define ${macro}[[:space:]]+([0-9]+).*/\\1/p" \
    "${framework}/Headers/${lib}/${header}" | head -1
}

failed=0
echo "FFmpeg artifact manifest: ${FFMPEG_DIR}"
for index in "${!libs[@]}"; do
  lib="${libs[$index]}"
  framework="${FFMPEG_DIR}/${lib}.xcframework"
  plist="${framework}/Info.plist"
  if [ ! -f "$plist" ]; then
    echo "ERROR missing XCFramework metadata: $plist" >&2
    failed=1
    continue
  fi

  for slice in "${slices[@]}"; do
    binary="${framework}/${slice}/${lib}.framework/${lib}"
    if [ ! -f "$binary" ]; then
      echo "ERROR missing framework binary: $binary" >&2
      failed=1
      continue
    fi

    install_id="$(otool -D "$binary" 2>/dev/null | tail -1)"
    expected_id="@rpath/${lib}.framework/${lib}"
    if [ "$install_id" != "$expected_id" ]; then
      echo "ERROR ${lib}/${slice} install-id=${install_id:-missing}, expected=${expected_id}" >&2
      failed=1
    fi
    if otool -L "$binary" 2>/dev/null | grep -qE '@rpath/lib(avcodec|avformat|avutil|swresample|swscale)\\.dylib'; then
      echo "ERROR ${lib}/${slice} retains dylib-form FFmpeg dependency" >&2
      failed=1
    fi

    version="$(abi_major_for_framework "${framework}/${slice}/${lib}.framework" "$lib")"
    if [ -n "$EXPECTED_VERSIONS" ] && [ "$version" != "${expected[$index]}" ]; then
      echo "ERROR ${lib}/${slice} ABI major=${version:-unknown}, expected=${expected[$index]}" >&2
      failed=1
    fi
    sha="$(shasum -a 256 "$binary" | awk '{print $1}')"
    printf '%s\tslice=%s\tmajor=%s\tsha256=%s\n' "$lib" "$slice" "${version:-unknown}" "$sha"
  done
done

if [ "$failed" -ne 0 ]; then
  exit 1
fi
