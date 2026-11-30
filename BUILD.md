# FFmpeg Build Guide

**Script:** `scripts/build_ffmpeg_visionos.sh`
**Version:** n9.0.2 (dav1d 1.5.4) | **License:** LGPL 2.1+ (no `--enable-gpl`) | **Output:** 5 dynamic XCFrameworks (framework-form)

> **Update cadence:** review each stable FFmpeg release — watch
> [ffmpeg.org/download.html](https://ffmpeg.org/download.html) (or the Debian tracker filtered to
> matroska/mov/mpegts/hls + h264/hevc/vp9/aac/ac3/eac3/dca/truehd). Same-branch bumps are ABI-compatible
> drop-ins (identical configure line). Do **not** track master — Rules 23/24 are calibrated against release
> semantics. **Republish the matching LGPL source release on every rebuild** (see FFMPEG_SOURCE.md).
> n9.0.2 is pinned by signed tag and exact commit in the build script (bumped from n9.0.1 for security: upstream fixes an H.264 out-of-bounds read, VP8/MOV demuxer/VVC memory-safety issues and an HTTP cookie free in components that decode untrusted server media; dav1d 1.5.3 → 1.5.4 is a maintenance release rebuilt in the same pass). `git verify-tag` needs the tag signer's public key in the GnuPG keyring (n9.0.2 and n9.0.1: EdDSA `DD1EC9E8DE085C629B3E1846B18E8928B3948D64`, Michael Niedermayer; the release tarball is signed by the FFmpeg release key `FCF986EA15E6E293A5644F10B4322F04D67658D8`). SDK note: slices build against whatever XROS SDK
> `xcrun` resolves (e.g. 26.5; the 2026-09-29 n9.0.2 rebuild used the 27.0 SDK) while MinimumOSVersion stays 26.2 — the SDK floats above the min target (expected).

## Architecture Decisions

| Decision | Choice | Rationale |
|----------|--------|-----------|
| **Network I/O** | Native HTTPS plus trust-delegated AVIO | CA-validated HTTPS stays in FFmpeg's native TLS path. Explicitly pinned HTTPS media uses `FFmpegCachingProtocol` through `JellyfinHostSession`; pinned HLS must use the trust loopback proxy. No FFmpeg TLS-verification disable flag is permitted. |
| **TLS backend** | SecureTransport | Zero binary overhead (system framework). Deprecated but functional on visionOS 26.2. Migration path: mbedTLS (Apache 2.0, +828KB, TLS 1.3). |
| **VideoToolbox in FFmpeg** | Enabled (`--enable-videotoolbox`) | PathDVideoDecoder uses FFmpeg's VT hwaccel (`av_hwdevice_ctx_create(AV_HWDEVICE_TYPE_VIDEOTOOLBOX)`) for HEVC decode. FFmpeg's internal DPB handles B-frame reordering, outputting frames in display order (monotonic PTS). This eliminates HEVC startup hitches caused by non-monotonic PTS being fed to AVSampleBufferDisplayLayer. `AV_PIX_FMT_VIDEOTOOLBOX` → zero-copy `CVPixelBufferRef` from VT IOSurface pool. **visionOS patch required:** `kCVPixelBufferOpenGLESCompatibilityKey` is unavailable on xros — `build_ffmpeg_visionos.sh` patches `libavcodec/videotoolbox.c` with `#if !TARGET_OS_VISION` guard on fetch. |
| **libdav1d** | Built from source per SDK (meson) | Homebrew `dav1d` is macOS-only; FFmpeg’s configure link test fails when cross-compiling to visionOS. The script builds static libdav1d for `xros` and `xrsimulator` before FFmpeg. |
| **Other FFmpeg decoders** | Native (no extra GPL libs) | Opus, Vorbis, DTS, TrueHD, VP9, etc. via FFmpeg’s own decoders. No GPL risk. |
| **libavfilter** | ❌ REMOVED (2026-07, MTX-010) | Zero `avfilter_*` call sites in the app — cropdetect→MetalCropAnalyzer, overlay→ASBDL, volume/atempo→AVFoundation. `--disable-everything` implies it off; no separate xcframework is produced or shipped. |

## Critical Build Flags

```
--enable-network                    # REQUIRED: HTTPS streaming from Jellyfin
--enable-securetransport            # TLS via Security.framework
--enable-protocol=file,http,https,tcp,tls   # Note: FFmpeg 8.1 removed the old hls:// protocol handler
--enable-demuxer=hls                # HLS playlists via HTTP/HTTPS (not hls+http)
--enable-videotoolbox               # FFmpeg VT hwaccel for HEVC (PathDVideoDecoder)
--enable-hwaccel=hevc_videotoolbox  # Enables CONFIG_HEVC_VIDEOTOOLBOX_HWACCEL in config.h
--enable-hwaccel=h264_videotoolbox  # h264 hwaccel available (currently unused — ASBDL path handles h264)
--enable-hwaccel=av1_videotoolbox   # K15/K14: AV1 hardware decode (M3+); host = native `--enable-decoder=av1`
--enable-decoder=vc1 --enable-decoder=wmv3  # K15/D43: VC-1 direct play via FFmpeg software decode
--enable-decoder=libdav1d           # Rule 15: stays the software AV1 decoder (resolves before native av1)
--disable-everything + selective enables  # Minimal attack surface
```

## K15 additions (D43 VC-1 + K14 AV1 hwaccel) — 2026-09-29

| Flag | Why |
|-|-|
| `--enable-decoder=vc1`, `--enable-decoder=wmv3` | D43: VC-1 (Advanced) and WMV3 (Simple/Main) direct play via FFmpeg software decode. |
| `--enable-decoder=av1` + `--enable-hwaccel=av1_videotoolbox` | K14: AV1 VideoToolbox hwaccel (M3+). The native `av1` decoder is only the hwaccel host. |

**libdav1d stays the software AV1 decoder (Rule 15).** `avcodec_find_decoder(AV_CODEC_ID_AV1)` returns the first AV1 decoder in `libavcodec/allcodecs.c` order, not configure-flag order. In n9.0.2 `ff_libdav1d_decoder` (line 776) precedes `ff_av1_decoder` (line 849), so the plain `avcodec_find_decoder` sites (CropDetector, FFmpegSingleFrameExtractor, PathDVideoDecoder, CodecCapabilities) still resolve to libdav1d. `FFmpegDecoderAvailabilityTests.test_av1_findDecoder_resolvesToLibdav1d` pins this; re-check on every FFmpeg bump. FFmpeg n9 has no public `av_hwaccel_iterate`, so the hwaccel test reads the native decoder's `avcodec_get_hw_config` list instead.

**Binary size delta (bytes, per slice, vs. the n9.0.2 K12 build; only libavcodec changed in size):**

| Slice | Before | After | Delta |
|-|-|-|-|
| libavcodec xros-arm64 (device) | 6,523,392 | 6,737,360 | +213,968 (+3.3%) |
| libavcodec xros-arm64-simulator | 6,523,312 | 6,720,880 | +197,568 (+3.0%) |
| libavformat / libavutil / libswresample / libswscale (both slices) | unchanged | unchanged | 0 |

The rebuilt xcframeworks go through Git LFS (`git lfs push` after merge). The LGPL source release (`THIRD_PARTY_LICENSES/FFMPEG_SOURCE.md`) must be republished with the updated build script.

## Rebuild FFmpeg

```bash
cd JellyLens   # your checkout of the JellyLens app sources
bash scripts/build_ffmpeg_visionos.sh
```

After rebuild, XCFrameworks in `Jelly_ffmpeg/` are updated in-place. No Xcode project changes needed (paths unchanged).

## XCFramework Packaging Rules (learned from build failures)

1. **Per-library headers** — Each XCFramework gets ONLY its own library's headers. Sharing all headers causes Xcode "Multiple commands produce" errors.
2. **Dereference symlinks** — Use `cp -L` before `xcodebuild -create-xcframework`. FFmpeg installs versioned dylibs with symlinks; the tool copies only the symlink, leaving dangling refs.
3. **Fix versioned install names** — FFmpeg embeds versioned sonames (for example `@rpath/libavcodec.63.dylib` in FFmpeg 9) but XCFrameworks use unversioned names. Derive every `install_name_tool` rewrite from the built binary; never hard-code an ABI major.
4. **Framework-form, not loose dylib (build→wrap chain)** — `create_xcframeworks()` emits dylib-form slices, then **chains `scripts/wrap-ffmpeg-dylibs-as-frameworks.sh`** to convert them IN PLACE to `.framework` bundles (binary + Info.plist + Headers, @rpath rewritten to framework form). App Store forbids loose `.dylib` (ITMS-90426). `scripts/validate-appstore-bundle.sh` gates on this. A fresh machine reproduces the shipped set end-to-end with one `bash scripts/build_ffmpeg_visionos.sh`.
5. **Privacy manifests (ITMS-91053, research-appstore G3)** — every embedded dynamic framework carries its own `PrivacyInfo.xcprivacy` (Apple attributes required-reason API use per binary; a missing manifest gets the upload flagged). `scripts/wrap-ffmpeg-dylibs-as-frameworks.sh` writes it before the ad-hoc codesign so the seal covers it. The API list comes from the single `PRIVACY_API_TABLE` in that script and must match `nm -u`:

   ```bash
   nm -u Jelly_ffmpeg/<lib>.xcframework/xros-arm64/<lib>.framework/<lib> \
     | grep -E '_(fstat|lstat|stat|getattrlist|utimes|futimes|statfs|statvfs|mach_absolute_time)$'
   ```

   Committed state (2026-09-30): libavformat `_fstat _lstat` and libavutil `_fstat` → `NSPrivacyAccessedAPICategoryFileTimestamp` C617.1; libavcodec, libswresample, libswscale and fribidi import nothing on Apple's list (empty `NSPrivacyAccessedAPITypes`; `_sysctl`/`_sysctlbyname` are not required-reason APIs). Re-check `nm -u` and edit the table whenever FFmpeg is rebuilt or bumped. The script is idempotent and does not need the dylibs: on already framework-form slices it adds the manifest and re-signs in place. **`build_ffmpeg_visionos.sh` chains it automatically, and `build_libass_visionos.sh` chains its manifest-only mode (`wrap-ffmpeg-dylibs-as-frameworks.sh --manifest-only fribidi`) right after re-creating `fribidi.xcframework`, so both emit manifest-carrying, re-signed frameworks with no manual re-run** (`build_libass_visionos.sh --seal-fribidi` repeats just that step on the committed tree). The full wrap run validates every extra framework (fribidi) exists before it converts anything. Shell test: `scripts/tests/test_libass_privacy_manifest.sh`. Static `libass.xcframework` needs none (it links into the app binary). The gate is `PrivacyManifestInvariantsTests.test_ffmpegFrameworks_carryOwnPrivacyManifest` (manifest present, listed in the seal's `files2`, exact `xros-arm64` / `xros-arm64-simulator` slices).
6. **5 XCFrameworks:** libavcodec, libavformat, libavutil, libswresample, libswscale — all embedded via "Embed Frameworks" build phase. (libavfilter removed 2026-07; dav1d is statically inside libavcodec, so no separate libdav1d framework.)

## libass chain (D42/D45, WP06 K10c)

`scripts/build_libass_visionos.sh` builds the ASS renderer stack separately from FFmpeg (the FFmpeg script is untouched):

```bash
bash scripts/build_libass_visionos.sh            # build + package + verify (needs: brew install meson ninja pkg-config)
bash scripts/build_libass_visionos.sh --verify   # check the packaged artifacts only
```

| Library | Version | Link | Licence |
|-|-|-|-|
| libass | 0.17.5 | static, merged into `libass.a` | ISC |
| FreeType | 2.14.3 | static, merged into `libass.a` | FTL (credit line required) |
| HarfBuzz | 14.5.0 | static, merged into `libass.a` | Old MIT |
| FriBidi | 1.0.17 | **dynamic** `fribidi.framework` | LGPL-2.1-or-later |

Tarballs are SHA-256 pinned in the script. Outputs: `Jelly_ffmpeg/libass.xcframework` (one static lib per slice), `Jelly_ffmpeg/fribidi.xcframework` (framework, install name `@rpath/fribidi.framework/fribidi`) and `Jelly_ffmpeg/headers/{ass,fribidi}`, for `xros-arm64` and `xros-arm64-simulator`.

Hardening (K10c, audit-libass-hardening F1/F11, R7/R10): every library in the chain is built with `-fstack-protector-strong -D_FORTIFY_SOURCE=2 -ftrivial-auto-var-init=zero` (cross-file `c_args`/`cpp_args`) and `-Db_ndebug=false`, so libass `assert()`s stay live. `--verify`, which the build runs last, fails unless `nm -u` of each `libass.a` slice lists `___stack_chk_fail` and at least one `___*_chk` import; the committed pre-flag archives already passed that check through Apple's toolchain defaults, so the flags now make it explicit rather than add new imports. The explicit flags grew `libass.a` by about 194 KB per slice (3,276,016 to 3,470,440 bytes for `xros-arm64`, 3,375,456 to 3,569,816 for `xros-arm64-simulator`); `fribidi` is byte-identical in size. **Not yet applied:** the bitmap-size cap (reject any glyph or drawing bitmap larger than 4 x the frame area, F1) needs a local libass patch (`patches/libass/0001-bitmap-size-cap.patch`, applied after the SHA-256-verified extraction) and waits on the owner's answer to audit question Q1 (docs/research/2026-09-30/audit-libass-hardening.md section 6). Until then `LibASSSmokeTests/hostileEventStaysUnderFootprintCap` carries the giant-glyph and +-4000 px drawing rows as strict known issues (167 MB and 328 MB against a 64 MB cap); the patch turns them green and the wrapper then fails, so it is removed in the same change.

Xcode wiring (K10c2): `libass.xcframework` is linked, not embedded (static). `fribidi.xcframework` is linked, embedded and signed with the other frameworks. The test target links both as well, because the host app does not reference libass yet and unreferenced static-library members are not in its binary. `JellyLens-Bridging-Header.h` includes `<ass/ass.h>`; `Jelly_ffmpeg/headers` is already on `HEADER_SEARCH_PATHS`. FriBidi stays replaceable for LGPL section 6, see `THIRD_PARTY_LICENSES/FRIBIDI_SOURCE.md`.
## What's NOT Included (and Why)

| Library | Why Not |
|---------|---------|
| libass (inside FFmpeg) | Not enabled in the FFmpeg build (no `subtitles`/`ass` filter). The D42 libass renderer is a separate xcframework set, see "libass chain" below. |
| OpenSSL/GnuTLS | SecureTransport works for Jellyfin local/LAN HTTPS. No TLS 1.3 need. |
| libvpx | FFmpeg's built-in VP9 decoder used (Path B software decode). |
| fdk-aac | Triggers `--enable-nonfree`. FFmpeg native AAC decoder is sufficient. |

## GPU Acceleration Architecture

### Why No Vulkan/libplacebo/libshaderc?

JellyLens does **NOT** use Vulkan, libplacebo, or libshaderc for GPU acceleration on visionOS. Here's why:

| Technology | Status | Reason |
|------------|--------|--------|
| **Vulkan** | ❌ Not used | Apple platforms use **Metal**, not Vulkan. MoltenVK exists but adds complexity with no benefit. |
| **libplacebo** | ❌ Not enabled | FFmpeg video filter for GPU processing. Not needed because: <br>1. VideoToolbox handles all hardware decode <br>2. Metal is used directly for any custom GPU compute <br>3. AVSampleBufferDisplayLayer handles HDR rendering |
| **libshaderc** | ❌ Not used | Shader compiler for Vulkan. Irrelevant on Metal-based platforms. |

### What We Use Instead

| Component | Technology | Purpose |
|-----------|------------|---------|
| **Hardware Decode** | VideoToolbox (VT) | H.264, HEVC, ProRes hardware acceleration |
| **HDR Rendering** | AVSampleBufferDisplayLayer + EDR | Automatic HDR10/HLG/Dolby Vision display |
| **HDR Tone Mapping** | visionOS System | Automatic luminance mapping to display capability |
| **GPU Compute** | Metal (when needed) | Custom kernels (e.g., YUV conversion if required) |
| **SIMD Optimization** | ARM NEON | Software decoder acceleration (VP9, AV1 on M2) |

### GPU Acceleration by Codec

| Codec | Decode | HDR | Implementation |
|-------|--------|-----|----------------|
| H.264 | ✅ Hardware | ✅ Yes | VideoToolbox |
| HEVC 10-bit | ✅ Hardware | ✅ Yes | VideoToolbox (Main 10 profile) |
| VP9 | ❌ Software | ⚠️ Decode only | FFmpeg + NEON optimizations |
| AV1 | Software on M2 (`libdav1d`) | ✅ Yes | **Rule 15:** M2 has NO VideoToolbox AV1 decoder — AV1 routes to Path B (`FFmpegPipeline` + `libdav1d`, `FF_THREAD_SLICE`), never VT. M5 has hardware AV1 and may use VT. The native FFmpeg `av1` decoder is NOT built (hwaccel-host only). |
| VP8 | Software (`libvpx`/FFmpeg) | ✅ Yes | Path B software decode — `--enable-decoder=vp8`, wired up 2026-07 (0.6a). |
| Dolby Vision | ✅ Hardware | ✅ Yes | VideoToolbox base layer decode |

**Note**: M2 Vision Pro lacks hardware VP9/AV1 decoders (AV1 → Path B `libdav1d`, Rule 15). M5 Vision Pro adds hardware AV1. VP9 is always software on Apple Silicon.

### Build Flags for Hardware Acceleration

```bash
# VideoToolbox (hardware decode H.264/HEVC)
--enable-videotoolbox               # ENABLED: PathDVideoDecoder uses FFmpeg VT hwaccel for HEVC

# ARM64/M2 Optimizations (CRITICAL for software decoder performance)
--extra-cflags="-O3 -march=armv8-a+simd -mcpu=apple-m2 -ffast-math"
--enable-neon
--enable-asm
--enable-cross-compile

# No Vulkan/Metal in FFmpeg - we use native Metal directly
# --disable-vulkan (implicit via --disable-everything)
```

**Critical:** `-march=armv8-a+simd` enables all ARM SIMD extensions on M2. Without this, VP9/AV1 software decoding runs at ~60% of potential performance.

### Metal Usage

JellyLens includes Metal shaders (`.metal` files) for:
- GPU-accelerated YUV→RGB conversion (if needed)
- Compute kernels for video processing

These are compiled into the app bundle and used via native Metal APIs, not FFmpeg's filter pipeline.

### Summary

- ✅ **VideoToolbox** = Hardware decode (H.264, HEVC, ProRes)
- ✅ **EDR (Extended Dynamic Range)** = HDR display on Vision Pro
- ✅ **NEON SIMD** = Software decoder optimization
- ✅ **Metal** = Native GPU compute (if needed)
- ❌ **Vulkan** = Not used (Apple uses Metal)
- ❌ **libplacebo** = Not needed (VideoToolbox handles everything)
