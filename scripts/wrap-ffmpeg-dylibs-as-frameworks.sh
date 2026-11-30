#!/bin/bash
# ============================================================================
# wrap-ffmpeg-dylibs-as-frameworks.sh
# ============================================================================
# Converts the 6 FFmpeg xcframeworks from -library (.dylib) form to -framework
# (.framework) form, IN PLACE, reusing the committed binaries (no recompile).
#
# WHY: App Store Connect forbids standalone .dylib files embedded in an iOS/
# visionOS app (they must live inside a .framework bundle). Loose dylibs are
# rejected at submission with the misleading ITMS-90426 "SwiftSupport folder is
# missing" (confirmed by Apple DTS). libdav1d already ships as a .framework and
# passed; the 6 FFmpeg libs ship as loose .dylib and fail. This wraps each into
# a .framework (binary + Info.plist + Headers, mirroring libdav1d.framework) and
# rewrites the @rpath install names + inter-library references to framework form.
#
# Reuses the committed dylibs — does NOT rebuild FFmpeg (the committed binaries
# are not faithfully reproduced by any build script).
#
# Privacy manifests (G3, ITMS-91053): every framework also carries its own
# PrivacyInfo.xcprivacy, written BEFORE the ad-hoc codesign so the seal covers it.
# The required-reason API declarations come from PRIVACY_API_TABLE below, which must
# match `nm -u <binary>` (see docs/ffmpeg/BUILD.md "Privacy manifests").
#
# Idempotent: dylib-form slices are converted (temp dir, atomic swap); slices that are
# already framework-form only get the manifest added and are re-signed in place, so
# re-running this script never needs the dylibs (or an FFmpeg rebuild).
# fribidi.framework (built by build_libass_visionos.sh) is manifest-only.
#
# Usage:
#   bash scripts/wrap-ffmpeg-dylibs-as-frameworks.sh                       convert/seal the 5 FFmpeg libs + fribidi
#   bash scripts/wrap-ffmpeg-dylibs-as-frameworks.sh --manifest-only NAME...  manifest + re-sign only the named
#       already framework-form xcframeworks (build_libass_visionos.sh chains this for fribidi)
# ============================================================================

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR" || exit 1

RED='\033[0;31m'; GREEN='\033[0;32m'; BLUE='\033[0;34m'; NC='\033[0m'
die() { echo -e "${RED}✗ $*${NC}" >&2; exit 1; }
info() { echo -e "${BLUE}==> $*${NC}"; }

# 5 FFmpeg libs (libavfilter dropped 2026-07, FFmpeg review MTX-010; dav1d is static-in-libavcodec).
LIBS=(libavcodec libavformat libavutil libswresample libswscale)
SLICES=(xros-arm64 xros-arm64-simulator)
FFDIR="$ROOT_DIR/Jelly_ffmpeg"
# Frameworks that are not converted here but still need a manifest.
EXTRA_FRAMEWORKS=(fribidi)

# THE per-framework required-reason API table: "name|Category=REASON[,REASON...][;Category=...]".
# A framework absent from this table gets an empty NSPrivacyAccessedAPITypes.
# Source: `nm -u` on the xros-arm64 slices (2026-09-30):
#   libavformat: _fstat _lstat   libavutil: _fstat   (both File Timestamp, C617.1:
#   access timestamps of files inside the app container / file the user opened)
#   libavcodec/libavutil _sysctl/_sysctlbyname (CPU feature probes), libswresample,
#   libswscale, fribidi: nothing on Apple's required-reason list.
PRIVACY_API_TABLE=(
  "libavformat|NSPrivacyAccessedAPICategoryFileTimestamp=C617.1"
  "libavutil|NSPrivacyAccessedAPICategoryFileTimestamp=C617.1"
)

platform_for_slice() {  # CFBundleSupportedPlatforms value
  case "$1" in
    *-simulator) echo "XRSimulator" ;;
    *)           echo "XROS" ;;
  esac
}

write_info_plist() {  # $1=path $2=libname $3=platform
  cat > "$1" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key>
	<string>$2</string>
	<key>CFBundleIdentifier</key>
	<string>$2</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>$2</string>
	<key>CFBundlePackageType</key>
	<string>FMWK</string>
	<key>CFBundleShortVersionString</key>
	<string>1.0</string>
	<key>CFBundleSupportedPlatforms</key>
	<array>
		<string>$3</string>
	</array>
	<key>CFBundleVersion</key>
	<string>1.0</string>
	<key>MinimumOSVersion</key>
	<string>26.2</string>
</dict>
</plist>
PLIST
  plutil -lint "$1" >/dev/null || die "bad Info.plist: $1"
}

api_spec_for() {  # $1=name -> the table spec for that framework, or empty
  local row
  for row in "${PRIVACY_API_TABLE[@]}"; do
    if [ "${row%%|*}" = "$1" ]; then echo "${row#*|}"; return 0; fi
  done
  return 0
}

write_privacy_manifest() {  # $1=path $2=framework name
  local path="$1" spec entry category reasons reason api_types=""
  spec="$(api_spec_for "$2")"
  if [ -n "$spec" ]; then
    local IFS=';'
    for entry in $spec; do
      category="${entry%%=*}"; reasons=""
      local IFS=','
      for reason in ${entry#*=}; do
        reasons="$reasons
				<string>$reason</string>"
      done
      local IFS=';'
      api_types="$api_types
		<dict>
			<key>NSPrivacyAccessedAPIType</key>
			<string>$category</string>
			<key>NSPrivacyAccessedAPITypeReasons</key>
			<array>$reasons
			</array>
		</dict>"
    done
  fi
  local api_block="<array/>"
  [ -n "$api_types" ] && api_block="<array>$api_types
	</array>"
  cat > "$path" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>NSPrivacyAccessedAPITypes</key>
	$api_block
	<key>NSPrivacyCollectedDataTypes</key>
	<array/>
	<key>NSPrivacyTracking</key>
	<false/>
	<key>NSPrivacyTrackingDomains</key>
	<array/>
</dict>
</plist>
PLIST
  plutil -lint "$path" >/dev/null || die "bad PrivacyInfo.xcprivacy: $path"
}

# Ad-hoc sign (install_name_tool invalidates any signature; the manifest must be sealed).
# The app re-signs with the distribution cert via CodeSignOnCopy during archive.
resign_framework() {  # $1=framework dir $2=name
  codesign --remove-signature "$1/$2" 2>/dev/null || true
  rm -rf "$1/_CodeSignature"
  codesign -f -s - "$1" >/dev/null 2>&1 || die "codesign failed: $1"
}

# Framework-form slices already committed: add the manifest and re-sign in place.
manifest_in_place() {  # $1=name
  local name="$1" slice fwdir
  info "Adding privacy manifest to $name.xcframework (in place)"
  for slice in "${SLICES[@]}"; do
    fwdir="$FFDIR/$name.xcframework/$slice/$name.framework"
    [ -f "$fwdir/$name" ] || die "expected framework binary not found: $fwdir/$name"
    chmod u+w "$fwdir/$name"
    write_privacy_manifest "$fwdir/PrivacyInfo.xcprivacy" "$name"
    resign_framework "$fwdir" "$name"
  done
  echo -e "${GREEN}   ✓ $name.xcframework manifest written and re-signed${NC}"
}

# ---- arguments + up-front validation (nothing is modified before every target is known good) ----
MANIFEST_ONLY=0
if [ "${1:-}" = "--manifest-only" ]; then
  MANIFEST_ONLY=1; shift
  [ $# -gt 0 ] || die "usage: $0 --manifest-only NAME..."
  EXTRA_FRAMEWORKS=("$@")
  LIBS=()
else
  [ $# -eq 0 ] || die "usage: $0 [--manifest-only NAME...]"
fi
for extra in "${EXTRA_FRAMEWORKS[@]}"; do
  [ -d "$FFDIR/$extra.xcframework" ] || die "missing $FFDIR/$extra.xcframework (run scripts/build_libass_visionos.sh first); no framework was modified"
  for slice in "${SLICES[@]}"; do
    [ -f "$FFDIR/$extra.xcframework/$slice/$extra.framework/$extra" ] \
      || die "expected framework binary not found: $FFDIR/$extra.xcframework/$slice/$extra.framework/$extra; no framework was modified"
  done
done
# LIBS: the loop below picks the form from the first slice, so every slice must match that form.
for lib in ${LIBS[@]+"${LIBS[@]}"}; do
  [ -d "$FFDIR/$lib.xcframework" ] || die "missing $FFDIR/$lib.xcframework; no framework was modified"
  for slice in "${SLICES[@]}"; do
    if [ -d "$FFDIR/$lib.xcframework/${SLICES[0]}/$lib.framework" ]; then
      [ -f "$FFDIR/$lib.xcframework/$slice/$lib.framework/$lib" ] \
        || die "expected framework binary not found: $FFDIR/$lib.xcframework/$slice/$lib.framework/$lib; no framework was modified"
    else
      [ -f "$FFDIR/$lib.xcframework/$slice/$lib.dylib" ] \
        || die "expected dylib not found: $FFDIR/$lib.xcframework/$slice/$lib.dylib (already framework-form?); no framework was modified"
    fi
  done
done

WORK="$(mktemp -d -t jv-ffwrap.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

for lib in ${LIBS[@]+"${LIBS[@]}"}; do
  src_xcfw="$FFDIR/$lib.xcframework"
  [ -d "$src_xcfw" ] || die "missing $src_xcfw"

  if [ -d "$src_xcfw/${SLICES[0]}/$lib.framework" ]; then
    manifest_in_place "$lib"
    continue
  fi

  fw_args=()
  for slice in "${SLICES[@]}"; do
    src_dir="$src_xcfw/$slice"
    dylib="$src_dir/$lib.dylib"
    [ -f "$dylib" ] || die "expected dylib not found: $dylib (already framework-form?)"

    fwdir="$WORK/$slice/$lib.framework"
    mkdir -p "$fwdir"
    cp "$dylib" "$fwdir/$lib"
    chmod u+w "$fwdir/$lib"
    [ -d "$src_dir/Headers" ] && cp -R "$src_dir/Headers" "$fwdir/Headers"
    write_info_plist "$fwdir/Info.plist" "$lib" "$(platform_for_slice "$slice")"

    # Rewrite this binary's own id to framework form.
    install_name_tool -id "@rpath/$lib.framework/$lib" "$fwdir/$lib"
    # Rewrite every inter-FFmpeg reference from dylib form to framework form.
    for dep in "${LIBS[@]}"; do
      install_name_tool -change "@rpath/$dep.dylib" "@rpath/$dep.framework/$dep" "$fwdir/$lib" 2>/dev/null || true
    done
    write_privacy_manifest "$fwdir/PrivacyInfo.xcprivacy" "$lib"
    resign_framework "$fwdir" "$lib"

    fw_args+=(-framework "$fwdir")
  done

  info "Rebuilding $lib.xcframework (framework form)"
  out_tmp="$WORK/out/$lib.xcframework"
  mkdir -p "$WORK/out"
  xcodebuild -create-xcframework "${fw_args[@]}" -output "$out_tmp" >/dev/null \
    || die "create-xcframework failed for $lib"

  # Atomic swap into Jelly_ffmpeg/.
  rm -rf "$src_xcfw"
  mv "$out_tmp" "$src_xcfw"
  echo -e "${GREEN}   ✓ $lib.xcframework now framework-form${NC}"
done

for extra in "${EXTRA_FRAMEWORKS[@]}"; do
  manifest_in_place "$extra"
done

# ---- self-verification --------------------------------------------------------
info "Verifying install names + cross-references (device slices)"
fail=0
for lib in ${LIBS[@]+"${LIBS[@]}"} "${EXTRA_FRAMEWORKS[@]}"; do
  for slice in "${SLICES[@]}"; do
    fw="$FFDIR/$lib.xcframework/$slice/$lib.framework"
    [ -f "$fw/PrivacyInfo.xcprivacy" ] || { echo -e "${RED}   ✗ $lib ($slice): PrivacyInfo.xcprivacy missing${NC}"; fail=1; continue; }
    codesign --verify --strict "$fw" >/dev/null 2>&1 || { echo -e "${RED}   ✗ $lib ($slice): codesign verify failed${NC}"; fail=1; }
  done
  bin="$FFDIR/$lib.xcframework/xros-arm64/$lib.framework/$lib"
  [ -f "$bin" ] || { echo -e "${RED}   ✗ $lib: framework binary missing${NC}"; fail=1; continue; }
  id="$(otool -D "$bin" 2>/dev/null | tail -1)"
  [ "$id" = "@rpath/$lib.framework/$lib" ] || { echo -e "${RED}   ✗ $lib id=$id${NC}"; fail=1; }
  if otool -L "$bin" 2>/dev/null | grep -qE "@rpath/lib(avcodec|avformat|avutil|swresample|swscale)\.dylib"; then
    echo -e "${RED}   ✗ $lib still has a dylib-form cross-reference${NC}"
    otool -L "$bin" | grep -E "@rpath/lib.*\.dylib" | sed 's/^/        /'
    fail=1
  fi
done
if [ "$fail" -eq 0 ]; then
  if [ "$MANIFEST_ONLY" -eq 1 ]; then
    echo -e "${GREEN}✓ ${EXTRA_FRAMEWORKS[*]}: install names framework-correct; manifests present and sealed${NC}"
  else
    echo -e "${GREEN}✓ All ${#LIBS[@]} FFmpeg xcframeworks in framework form, install names framework-correct; manifests present and sealed${NC}"
  fi
fi
exit "$fail"
