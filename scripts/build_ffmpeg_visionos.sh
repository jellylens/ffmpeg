#!/bin/bash
# ============================================================================
# FFmpeg Build Script for visionOS — JellyLens
# ============================================================================
#
# Produces 5 dynamic XCFrameworks: libavcodec, libavformat, libavutil,
# libswresample, libswscale.
# (libavfilter dropped 2026-07 per FFmpeg package review §5/MTX-010 — zero
#  avfilter_* call sites; cropdetect→MetalCropAnalyzer, overlay→ASBDL,
#  volume/atempo→AVFoundation. dav1d is linked STATICALLY into libavcodec, so
#  no separate libdav1d.xcframework is produced or shipped.)
#
# PACKAGING: build_target() emits dylib-form slices; create_xcframeworks() then
# chains scripts/wrap-ffmpeg-dylibs-as-frameworks.sh to convert them IN PLACE to
# .framework form (App Store forbids loose .dylib — ITMS-90426). The committed
# artifact set is framework-form; validate-appstore-bundle.sh gates on it.
#
# ARCHITECTURE:
#   FFmpeg is used for DEMUXING + software audio/video decode.
#   Video decode uses Apple VideoToolbox directly (not FFmpeg's VT wrapper).
#   AV1 software decode uses libdav1d (2-3x faster than FFmpeg built-in on M2);
#   libdav1d stays the software AV1 decoder although the native av1 decoder is compiled in
#   as the av1_videotoolbox hwaccel host (K15).
#   Network I/O uses BOTH FFmpeg native HTTPS and custom AVIO (FFmpegCachingProtocol):
#     - Native HTTPS: MKV/WebM (FFmpeg handles EBML streaming robustly)
#     - Custom AVIO:  MP4/MOV (caching benefits seek-heavy moov parsing)
#
# LICENSE: LGPL 2.1+ (no --enable-gpl, no GPL external libraries)
#
# TLS: Apple SecureTransport (deprecated but functional on visionOS 26.2)
#   Future migration path: mbedTLS (Apache 2.0, +828KB, TLS 1.3 support)
#
# DEPENDENCIES:
#   libdav1d: Required for optimized AV1 decode (2-3x faster than FFmpeg built-in)
#   - Built from source for visionOS device + simulator (Homebrew dav1d is macOS-only;
#     linking it when cross-compiling FFmpeg fails: "built for macOS").
#   - Meson + Ninja required: brew install meson ninja
#   - License: BSD 2-clause (compatible with LGPL)
#
# Default version: n9.0.2-982-g836df4e858 = release/9.0 commit 836df4e858 (owner Q-FFMPEG-1125 = B: the release/9.0
# backports after n9.0.2, no n9.0.3 tag existed on 2026-11-27; audit: docs/ffmpeg-release-9-0-backports.md).
# Only the explicitly pinned refs below are accepted: signed tags, or ONE audited commit snapshot fetched by its id.
# Do not track master or a branch head: the shipped source must remain reproducible and publishable under
# the LGPL source-offer process in THIRD_PARTY_LICENSES/FFMPEG_SOURCE.md.
# SDK NOTE: the shipped slices are built against whatever XROS SDK `xcrun` resolves
#   (e.g. 26.5) while the deployment target / MinimumOSVersion stays 26.2 — the SDK
#   floats above the min target, which is expected and App-Store-accepted.
# ============================================================================

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FFMPEG_SRC="${ROOT_DIR}/build/ffmpeg-src"
BUILD_DIR="${ROOT_DIR}/build/ffmpeg-build"
FFMPEG_GIT_URL="https://git.ffmpeg.org/ffmpeg.git"
if [ -n "${FFMPEG_TAG:-}" ]; then
  echo "ERROR: FFMPEG_TAG was renamed FFMPEG_REF (a ref is a signed tag or a pinned commit snapshot)." >&2
  exit 2
fi
FFMPEG_REF="${FFMPEG_REF:-n9.0.2-982-g836df4e858}"
VISIONOS_DEPLOYMENT_TARGET="26.2"

# Tag refs: signed tag, verified with `git verify-tag`. Snapshot refs (FFMPEG_SNAPSHOT=1): a branch commit has no
# signed tag, so it is fetched by FFMPEG_COMMIT itself and verified with `git rev-parse HEAD`.
FFMPEG_SNAPSHOT=0
FFMPEG_PATCH_DIR="${ROOT_DIR}/scripts/ffmpeg-patches/${FFMPEG_REF#n}"
case "${FFMPEG_REF}" in
  n8.1.2)
    FFMPEG_COMMIT="38b88335f99e76ed89ff3c93f877fdefce736c13"
    FFMPEG_ABI_MAJORS="62,62,60,6,9"
    ;;
  n9.0.1)
    FFMPEG_COMMIT="bf1b838f2ab88b4f8fd83443325c782ea0e0f7fa"
    FFMPEG_ABI_MAJORS="63,63,61,7,10"
    ;;
  n9.0.2)
    # Signed tag (git verify-tag: EdDSA DD1EC9E8DE085C629B3E1846B18E8928B3948D64, same signer as n9.0.1).
    FFMPEG_COMMIT="946fcce07b6dcd0331c8cc609192aeff5e1924f8"
    FFMPEG_ABI_MAJORS="63,63,61,7,10"
    ;;
  n9.0.2-982-g836df4e858)
    # release/9.0 head on 2026-11-27 (982 commits after the signed n9.0.2, RELEASE says 9.0.3 but no tag yet).
    # The n9.0.2 patches apply unchanged (git apply --check PASS, 2026-11-27).
    FFMPEG_COMMIT="836df4e85894b757debe268f84ffc08c57623a73"
    FFMPEG_ABI_MAJORS="63,63,61,7,10"
    FFMPEG_SNAPSHOT=1
    FFMPEG_PATCH_DIR="${ROOT_DIR}/scripts/ffmpeg-patches/9.0.2"
    ;;
  *)
    echo "ERROR: unsupported FFMPEG_REF=${FFMPEG_REF}; add pinned commit, ABI majors, and versioned patches first." >&2
    exit 2
    ;;
esac

# dav1d: same major as Homebrew for predictable behavior (override with DAV1D_TAG)
DAV1D_SRC="${ROOT_DIR}/build/dav1d-src"
DAV1D_TAG="${DAV1D_TAG:-1.5.4}"
# A tag is movable, so the fetched source is verified against a pinned commit (same pattern as
# FFMPEG_COMMIT). Overriding DAV1D_TAG requires DAV1D_COMMIT (or a new case entry).
if [ -z "${DAV1D_COMMIT:-}" ]; then
  case "${DAV1D_TAG}" in
    1.5.4)
      # Commit the annotated tag peels to (git ls-remote ... refs/tags/1.5.4^{}); tag object is 191bdda98ec3.
      DAV1D_COMMIT="54706fc6bc0cdecab7e9593974a4039cc038fca7"
      ;;
    *)
      echo "ERROR: unsupported DAV1D_TAG=${DAV1D_TAG} without DAV1D_COMMIT; add a pinned commit case or set DAV1D_COMMIT to the expected 40-hex commit." >&2
      exit 2
      ;;
  esac
fi
# Parallel compile jobs for dav1d and FFmpeg (default: all cores). Shared build hosts cap heavy jobs at 4
# (host admission rule), e.g. `FFMPEG_BUILD_JOBS=4 bash scripts/build_ffmpeg_visionos.sh`.
FFMPEG_BUILD_JOBS="${FFMPEG_BUILD_JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || echo 4)}"
DAV1D_PREFIX_XROS="${ROOT_DIR}/build/dav1d-prefix-xros"
DAV1D_PREFIX_XRSIM="${ROOT_DIR}/build/dav1d-prefix-xrsimulator"

COMMON_FLAGS=(
  # === PLATFORM / CROSS-COMPILE ===
  --enable-cross-compile
  --target-os=darwin

  # === ARCHITECTURE / OPTIMIZATION ===
  --enable-optimizations
  --enable-lto
  --enable-pthreads
  --enable-neon           # ARM NEON SIMD - critical for software fallback decoders
  --enable-asm            # Assembly optimizations
  --enable-hardcoded-tables
  --disable-debug
  # Note: Additional ARM64 flags (-O3 -march=armv8-a+simd -mcpu=apple-m2)
  # are set in --extra-cflags in build_target() below. -ffast-math was REMOVED
  # 2026-07 (FFmpeg review RES-02): upstream FATE-tests + distributes without it;
  # it breaks compensated float summation in AAC/Vorbis/Opus decoders for zero gain
  # (the hot loops are NEON asm). No reference project uses it.

  # === BUILD TYPE: Dynamic libraries for XCFramework embedding ===
  --enable-shared
  --disable-static
  --install-name-dir=@rpath

  # === DISABLE DEFAULTS ===
  --disable-everything
  --disable-programs
  --disable-doc
  --disable-autodetect

  # =========================================================================
  # NETWORK & TLS (CRITICAL: Required for HTTPS streaming from Jellyfin)
  # =========================================================================
  # FFmpeg needs native HTTPS for MKV/WebM direct streaming.
  # The custom AVIO path (FFmpegCachingProtocol) handles MP4/MOV caching.
  # Both paths coexist — see FFmpegDemuxer.swift shouldDisableCache logic.
  # SecureTransport provides TLS via Apple's Security.framework (zero binary overhead).
  --enable-network
  --enable-securetransport

  # === PROTOCOLS ===
  --enable-protocol=file       # Local file access
  --enable-protocol=http       # HTTP streaming (Jellyfin fallback/local)
  --enable-protocol=https      # HTTPS streaming (Jellyfin primary)
  --enable-protocol=tcp        # TCP transport (required by HTTP/HTTPS)
  --enable-protocol=tls        # TLS transport (required by HTTPS, selects SecureTransport)
  --enable-protocol=crypto     # AES-128 encrypted HLS segment decryption (MTX-004)
  --enable-protocol=data       # data: URIs — inline AES-128 key blobs in HLS manifests (MTX-004)
  # FFmpeg 8.1+: old HLS protocol (hls+http) removed; use hls demuxer + http/https.
  # crypto+data added 2026-07 (FFmpeg review 0.3a): the runtime protocol_whitelist in
  # FFmpegDemuxer names them for AES-128 HLS key fetch; they were previously absent →
  # encrypted HLS was silently dead on the FFmpeg fallback path.

  # =========================================================================
  # DEMUXERS (CONTAINER FORMATS)
  # =========================================================================
  # Core containers — every format Jellyfin can serve
  --enable-demuxer=matroska    # MKV/WebM (primary format for Jellyfin media)
  --enable-demuxer=mov         # MP4/MOV/M4V (Apple native containers)
  --enable-demuxer=mpegts      # MPEG Transport Stream (live TV, DVR recordings)
  --enable-demuxer=mpegps      # MPEG-1/2 Program Stream (VOB, .mpeg, .mpg files); internal name ff_mpegps_demuxer
  --enable-demuxer=avi         # AVI (legacy media)
  --enable-demuxer=flv         # Flash Video (legacy streaming)
  --enable-demuxer=ogg         # OGG (Opus/Vorbis audio, Theora video)
  --enable-demuxer=asf         # ASF/WMV/WMA (Windows Media)
  --enable-demuxer=mxf         # MXF (professional broadcast)
  --enable-demuxer=hls         # HLS playlist demuxer
  # concat/data demuxers dropped 2026-07 (FFmpeg review MTX-011) — no consumer.
  # Raw stream demuxers
  --enable-demuxer=h264        # Raw H.264 annex-B streams
  --enable-demuxer=hevc        # Raw HEVC streams
  --enable-demuxer=mpegvideo   # Raw MPEG-1/2 video — REQUIRED for MPEG-PS probe fix:
                               # avformat_find_stream_info sets request_probe=1 on MPEG-PS video PES
                               # (0xe0). Without mpegvideo_probe registered, mp3_probe wrongly wins
                               # on MPEG-2 bitstreams containing 0xff 0xf3 sync bytes. With this
                               # demuxer, mpegvideo_probe correctly identifies the video stream.
  --enable-demuxer=aac         # Raw AAC streams (ADTS renditions inside FFmpeg-HLS fallback)
  # flac/mp3/wav demuxers dropped 2026-07 (FFmpeg review MTX-011): audio-only
  # containers route Path A (AVPlayer); the app never opens them via avformat.
  # srt/ass subtitle-file demuxers dropped (MTX-011): external subs are fetched via
  # URLSession + parsed in Swift; verified zero subtitle-file avformat_open_input sites.

  # =========================================================================
  # MUXERS (output containers — needed by the v10 DV offline-cache path)
  # =========================================================================
  # MKVtoFMP4Remuxer (DV native v10, Rules 27-29) stream-copies HEVC+EAC3 from MKV
  # into a fragmented MP4 via FFmpeg's avformat_alloc_output_context2("mp4"). With
  # --disable-everything and no muxer enabled the call fails:
  #   "🎬 DV_NATIVE_FAILED stage=muxerUnavailable mp4_muxer_not_registered
  #    (FFmpeg --disable-muxers)" (device 2026-06-03)
  # which forces the v10 offline path to a degraded fallback. movenc provides both
  # mov and mp4 (incl. fragmented/fMP4). Copy-remux only — no encoders required.
  # The streaming-proxy default (Rule 30) does NOT use this; it only restores the
  # offline cache path.
  --enable-muxer=mov           # MOV container (movenc)
  --enable-muxer=mp4           # MP4 / fragmented MP4 (movenc) — required by MKVtoFMP4Remuxer

  # =========================================================================
  # VIDEO DECODERS
  # =========================================================================
  # Modern codecs (hardware decode via VideoToolbox, FFmpeg used as parser/fallback)
  --enable-decoder=h264
  --enable-decoder=hevc
  --enable-decoder=vp9         # No hardware decode on Vision Pro M2 — software only
  --enable-decoder=vp8         # Legacy WebM codec — software only
  --enable-decoder=libdav1d    # AV1 via dav1d (2-3x faster than built-in on M2)
                               # libdav1d stays the software AV1 decoder (Rule 15).
                               # avcodec_find_decoder(AV_CODEC_ID_AV1) returns the first AV1 decoder in
                               # libavcodec/allcodecs.c order (NOT configure-flag order); n9.0.2 (and the pinned snapshot) lists
                               # ff_libdav1d_decoder before ff_av1_decoder, so the plain find_decoder call
                               # sites (CropDetector, extractor, PathDVideoDecoder, CodecCapabilities)
                               # keep resolving to libdav1d. FFmpegDecoderAvailabilityTests pins the
                               # resolved name; re-check on every FFmpeg bump.
  --enable-decoder=av1         # K15/K14: native av1 = hwaccel HOST for av1_videotoolbox below (it cannot
                               # software-decode without a hwaccel). Not selected for software decode.
  # (The native av1 decoder was dropped 2026-07, FFmpeg review RES-10/ALT-03, and is re-added by K15
  # solely as the av1_videotoolbox hwaccel host; libdav1d + the av1 parser + av1 frame_merge/superframe
  # BSFs remain the software AV1 path, Rule 15 unchanged.)
  # Professional formats
  --enable-decoder=prores
  --enable-decoder=prores_aw
  --enable-decoder=prores_ks
  # dnxhd dropped (MTX-011): unadvertised, no capability set, no consumer.
  # Legacy formats
  # vc1/wmv3 decoders re-added by K15 (D43: VC-1 direct play via FFmpeg software decode; they were
  # dropped 2026-07 as policy-dead under the old Task-D hard-block, FFmpeg review 0.7a / MTX-009).
  # wmv3 = VC-1 Simple/Main, vc1 = Advanced. The vc1 parser is in the parsers section below.
  --enable-decoder=vc1
  --enable-decoder=wmv3
  --enable-decoder=mpeg2video
  --enable-decoder=mpeg4
  --enable-decoder=msmpeg4v2
  --enable-decoder=msmpeg4v3
  --enable-decoder=svq3
  --enable-decoder=h263
  --enable-decoder=flv
  # rv10/rv20/rv30/rv40 dropped (0.5a / MTX-003): RealMedia is transcode-only via
  # Jellyfin now (rm/rmvb removed from ffmpegContainers + the RM DirectPlayProfile);
  # no rm demuxer was ever compiled, so these decoders were unreachable.
  --enable-decoder=theora      # Theora (OGV) — completes the Experimental-Formats story (Rule 31);
                               # ogg demuxer already enabled (line above), software decode only.
  # vvc/H.266 (+parser) dropped (MTX-011/EFF-003): zero AV_CODEC_ID_VVC references in Swift.
  # Image decoders (cover art in MKV, thumbnails)
  --enable-decoder=mjpeg
  # png/webp dropped (MTX-011): no AV_CODEC_ID_PNG/WEBP consumer; MKV attachments are TTF/OTF only.

  # =========================================================================
  # AUDIO DECODERS
  # =========================================================================
  # Passthrough formats (AC3/EAC3/AAC use AVSampleBufferAudioRenderer hardware)
  --enable-decoder=aac
  --enable-decoder=aac_latm
  --enable-decoder=ac3
  --enable-decoder=eac3
  # Lossless audio (FFmpeg decode to PCM)
  --enable-decoder=flac
  --enable-decoder=truehd
  --enable-decoder=mlp
  --enable-decoder=alac
  --enable-decoder=wavpack
  # DTS family (FFmpeg decode to PCM)
  --enable-decoder=dca
  # Lossy audio (FFmpeg decode to PCM)
  --enable-decoder=opus
  --enable-decoder=vorbis
  --enable-decoder=mp3
  --enable-decoder=mp2
  --enable-decoder=speex        # Speex (MKV/OGG rips) — advertised in the audio table;
                                # added 2026-07 (FFmpeg review 0.2a / MTX-002). cook/atrac stay
                                # UNbuilt — their false-promise table rows are deleted this cycle.
  # Windows Media Audio
  --enable-decoder=wmalossless
  --enable-decoder=wmav1
  --enable-decoder=wmav2
  --enable-decoder=wmapro
  # PCM formats (passthrough/minimal decode)
  --enable-decoder=pcm_s16le
  --enable-decoder=pcm_s24le
  --enable-decoder=pcm_s32le
  --enable-decoder=pcm_f32le
  --enable-decoder=pcm_s16be
  --enable-decoder=pcm_s24be
  --enable-decoder=pcm_s32be
  --enable-decoder=pcm_f32be
  --enable-decoder=pcm_bluray
  # PCM variants advertised in CodecCapabilities.pcmCodecs for Direct Play — added
  # 2026-07 (FFmpeg review 0.1a / MTX-001). Missing before → Jellyfin approved Direct
  # Play → avcodec_find_decoder nil → permanent SILENT AUDIO with no user error.
  --enable-decoder=pcm_alaw
  --enable-decoder=pcm_mulaw
  --enable-decoder=pcm_u8
  --enable-decoder=pcm_f64le
  --enable-decoder=pcm_f64be
  # adpcm_ms/adpcm_ima_wav/g726/g729/gsm_ms dropped (MTX-011): in no capability table,
  # reachable only via the unknown-codec fallback "by accident".

  # =========================================================================
  # SUBTITLE DECODERS
  # =========================================================================
  # Text subtitles (extracted and rendered in Swift)
  --enable-decoder=ass
  --enable-decoder=ssa
  --enable-decoder=srt
  --enable-decoder=subrip
  --enable-decoder=webvtt
  --enable-decoder=movtext      # MP4 tx3g text subtitles. NAME FIX 2026-07 (BUG-0041): the config
                                # name is `movtext` (from ff_movtext_decoder); the old `mov_text` left
                                # CONFIG_MOVTEXT_DECODER=0 since n8.1.1 (never compiled). Re-add
                                # AV_CODEC_ID_MOV_TEXT to SubtitleDecodingCoordinator after this rebuild.
  --enable-decoder=text          # Raw text subtitles (MKV S_TEXT/ASCII) — added 2026-07
                                 # (FFmpeg review 0.4a / MTX-005): AV_CODEC_ID_TEXT is in the
                                 # coordinator's supported set; the missing decoder rendered nothing.
  # ttml dropped (0.4a / MTX-005): FFmpeg n8.1.2 ships only a TTML ENCODER (ff_ttml_encoder,
  # no decoder — verified in libavcodec/allcodecs.c) so --enable-decoder=ttml was a no-op. The
  # "ttml" advert is removed from createSubtitleProfiles + the coordinator's textCodecIds this cycle.
  --enable-decoder=microdvd      # MicroDVD text subtitles
  --enable-decoder=sami          # SAMI/SMI text subtitles
  # Bitmap subtitles (PGS/VOBSUB for burn-in via overlay filter)
  --enable-decoder=pgssub       # PGS (Blu-ray)
  --enable-decoder=dvdsub       # VOBSUB (DVD)
  --enable-decoder=dvbsub       # DVB

  # =========================================================================
  # PARSERS (Frame detection, codec parameter extraction)
  # =========================================================================
  --enable-parser=h264
  --enable-parser=hevc
  --enable-parser=vp9
  --enable-parser=av1
  --enable-parser=mpegvideo    # MPEG-1/2 video — required for avformat_find_stream_info to identify MPEG-PS video streams
  --enable-parser=mpeg4video
  --enable-parser=vc1
  --enable-parser=aac
  --enable-parser=aac_latm
  --enable-parser=flac
  --enable-parser=dca
  --enable-parser=ac3
  --enable-parser=mlp
  --enable-parser=mpegaudio
  --enable-parser=opus
  --enable-parser=vorbis

  # =========================================================================
  # BITSTREAM FILTERS
  # =========================================================================
  --enable-bsf=h264_mp4toannexb   # H.264 MP4 to Annex-B conversion (FFmpeg auto-insert consumer)
  --enable-bsf=hevc_mp4toannexb   # HEVC MP4 to Annex-B conversion (FFmpeg auto-insert consumer)
  --enable-bsf=av1_frame_merge    # AV1 temporal unit assembly (dav1d Path B)
  --enable-bsf=vp9_superframe     # VP9 superframe handling
  --enable-bsf=aac_adtstoasc      # AAC ADTS to ASC conversion (mp4 muxer auto-insert)
  --enable-bsf=extract_extradata  # Codec extradata (parameter-set) extraction
  # NOTE (USE-14): Atmos detection reads the codecpar profile, NOT a bitstream filter.
  # av1_metadata/opus_metadata/prores_metadata/dnxhd_metadata BSFs dropped 2026-07
  # (FFmpeg review MTX-011): zero av_bsf_* call sites AND not auto-inserted by the
  # mp4/mov muxer (verified in libavformat/movenc.c + mux.c for n8.1.2).

  # =========================================================================
  # FILTERS (libavfilter) — REMOVED 2026-07 (FFmpeg review §5 / MTX-010)
  # =========================================================================
  # --enable-avfilter and all --enable-filter entries dropped: the entire library
  # had ZERO avfilter_* / buffersrc / buffersink call sites in the app. The features
  # those filters implied are all done elsewhere: cropdetect→MetalCropAnalyzer,
  # overlay→ASBDL bitmap compositing, volume/atempo→AVFoundation, scale/format→
  # swscale + JVPixelConvert.c. libavfilter.xcframework is no longer produced/embedded.
  # (--disable-avfilter is implied by --disable-everything; no explicit flag needed.)

  # === RESAMPLING & CONVERSION ===
  --enable-swscale               # Video scaling/pixel format conversion
  --enable-swresample            # Audio resampling/format conversion

  # === SYSTEM LIBRARIES ===
  --enable-zlib                  # MKV compressed headers, some codecs

  # =========================================================================
  # EXPLICIT DISABLES (clarity — autodetect is off, but be explicit)
  # =========================================================================
  --enable-videotoolbox          # FFmpeg VT hwaccel for HEVC/H.264 decode (PathDVideoDecoder)
  --enable-hwaccel=hevc_videotoolbox      # HEVC: display-order PTS via FFmpeg DPB (PathDVideoDecoder)
  --enable-hwaccel=h264_videotoolbox      # H.264: REQUIRED — every non-AVI Annex-B H.264 (MPEG-TS/PS)
                                          # engages this via PathDVideoDecoder needsHWAccel (MTX-007).
  --enable-hwaccel=prores_videotoolbox    # ProRes: hardware VT decode (professional/MXF content)
  --enable-hwaccel=av1_videotoolbox       # K15/K14: AV1 hardware decode on M3+ (M1/M2 have none; libdav1d stays
                                          # the M2 software decoder, Rule 15). Host = native av1 decoder above.
  # mpeg2/mpeg4/vp9_videotoolbox hwaccels dropped 2026-07 (FFmpeg review Q1/MTX-011): never
  # engaged — MPEG-2/MPEG-4-Part2 are forced software by design, Apple Silicon M2 has no hardware
  # block for them or VP9 (they fall back to software regardless), and Path B never sets hw_device_ctx.
  --disable-audiotoolbox         # App handles audio via AVAudioEngine
  --disable-schannel             # Windows TLS (not applicable)
  --disable-gnutls               # We use SecureTransport instead
  --disable-openssl              # We use SecureTransport instead
  --disable-mbedtls              # We use SecureTransport instead
  --disable-gmp                  # Not needed without GnuTLS
  --disable-lcms2                # Color management (visionOS handles tone mapping)
  --enable-libdav1d              # External AV1 decoder (2-3x faster than built-in)
  --disable-libuavs3d            # No AVS3 decoder
  --disable-libxml2              # No DASH manifest parsing needed
)

clean() {
  rm -rf "${FFMPEG_SRC}" "${BUILD_DIR}" \
    "${DAV1D_SRC}" "${DAV1D_PREFIX_XROS}" "${DAV1D_PREFIX_XRSIM}"
}

fetch_src() {
  mkdir -p "${BUILD_DIR}"
  if [ "${FFMPEG_SNAPSHOT}" = 1 ]; then
    echo "   Fetching FFmpeg ${FFMPEG_REF} (commit ${FFMPEG_COMMIT}) from git.ffmpeg.org..."
    git init -q "${FFMPEG_SRC}"
    git -C "${FFMPEG_SRC}" fetch --depth 1 "${FFMPEG_GIT_URL}" "${FFMPEG_COMMIT}"
    git -C "${FFMPEG_SRC}" checkout -q --detach FETCH_HEAD
  else
    echo "   Cloning FFmpeg ${FFMPEG_REF} from git.ffmpeg.org..."
    git clone --depth 1 --branch "${FFMPEG_REF}" "${FFMPEG_GIT_URL}" "${FFMPEG_SRC}"
  fi

  local actual_commit
  actual_commit="$(git -C "${FFMPEG_SRC}" rev-parse HEAD)"
  if [ "${actual_commit}" != "${FFMPEG_COMMIT}" ]; then
    echo "ERROR: ${FFMPEG_REF} resolved to ${actual_commit}, expected ${FFMPEG_COMMIT}" >&2
    exit 1
  fi
  if [ "${FFMPEG_SNAPSHOT}" != 1 ]; then
    git -C "${FFMPEG_SRC}" verify-tag "${FFMPEG_REF}"
  fi
  # ffbuild/version.sh takes the version from VERSION first, as in FFmpeg release tarballs, so the binaries and
  # ffversion.h report exactly the pinned ref whatever the clone depth (a shallow fetch has no tags to describe).
  printf '%s\n' "${FFMPEG_REF}" > "${FFMPEG_SRC}/VERSION"

  if [ ! -d "${FFMPEG_PATCH_DIR}" ]; then
    echo "ERROR: missing required patch directory: ${FFMPEG_PATCH_DIR}" >&2
    exit 1
  fi
  local patches=("${FFMPEG_PATCH_DIR}"/*.patch)
  if [ ! -e "${patches[0]}" ]; then
    echo "ERROR: no required patches found in ${FFMPEG_PATCH_DIR}" >&2
    exit 1
  fi
  for patch in "${patches[@]}"; do
    echo "   Applying $(basename "${patch}")..."
    git -C "${FFMPEG_SRC}" apply --check "${patch}"
    git -C "${FFMPEG_SRC}" apply "${patch}"
  done
}

fetch_dav1d_src() {
  mkdir -p "$(dirname "${DAV1D_SRC}")"
  if [ ! -d "${DAV1D_SRC}" ]; then
    echo "   Cloning dav1d ${DAV1D_TAG}..."
    git clone --depth 1 --branch "${DAV1D_TAG}" https://code.videolan.org/videolan/dav1d.git "${DAV1D_SRC}"
  fi
  local actual_commit
  actual_commit="$(git -C "${DAV1D_SRC}" rev-parse HEAD)"
  if [ "${actual_commit}" != "${DAV1D_COMMIT}" ]; then
    echo "ERROR: dav1d source ${DAV1D_SRC} (${DAV1D_TAG}) is at ${actual_commit}, expected ${DAV1D_COMMIT}" >&2
    exit 1
  fi
}

# Build static libdav1d for the given visionOS SDK so FFmpeg's configure link test passes.
build_dav1d_for_sdk() {
  local sdk="$1"
  local prefix="$2"
  local target_triple=""
  if [[ "${sdk}" == "xros" ]]; then
    target_triple="arm64-apple-xros${VISIONOS_DEPLOYMENT_TARGET}"
  elif [[ "${sdk}" == "xrsimulator" ]]; then
    target_triple="arm64-apple-xros${VISIONOS_DEPLOYMENT_TARGET}-simulator"
  else
    echo "ERROR: unknown SDK ${sdk}"
    return 1
  fi

  local sysroot
  sysroot="$(xcrun --sdk "${sdk}" --show-sdk-path)"
  local build_dir="${DAV1D_SRC}/build-${sdk}"
  local cross_ini="${DAV1D_SRC}/cross-${sdk}.ini"

  echo "   Building dav1d for ${sdk} -> ${prefix}"

  cat > "${cross_ini}" <<CROSSINI
[binaries]
c = ['xcrun', '--sdk', '${sdk}', 'clang']
cpp = ['xcrun', '--sdk', '${sdk}', 'clang++']
ar = ['xcrun', '--sdk', '${sdk}', 'ar']
strip = ['xcrun', '--sdk', '${sdk}', 'strip']
pkg-config = ['pkg-config']

[properties]
needs_exe_wrapper = false
sys_root = '${sysroot}'
c_args = ['-target', '${target_triple}', '-isysroot', '${sysroot}']
cpp_args = ['-target', '${target_triple}', '-isysroot', '${sysroot}']
c_link_args = ['-target', '${target_triple}', '-isysroot', '${sysroot}']
cpp_link_args = ['-target', '${target_triple}', '-isysroot', '${sysroot}']

[host_machine]
system = 'darwin'
cpu_family = 'aarch64'
cpu = 'arm64'
endian = 'little'
CROSSINI

  pushd "${DAV1D_SRC}" >/dev/null
  rm -rf "${build_dir}"
  meson setup "${build_dir}" \
    --prefix="${prefix}" \
    --default-library=static \
    --buildtype=release \
    -Denable_tools=false \
    -Denable_tests=false \
    -Denable_docs=false \
    --cross-file="${cross_ini}"

  ninja -C "${build_dir}" -j"${FFMPEG_BUILD_JOBS}"
  ninja -C "${build_dir}" install
  popd >/dev/null

  if [ ! -f "${prefix}/lib/pkgconfig/dav1d.pc" ]; then
    echo "ERROR: dav1d install missing ${prefix}/lib/pkgconfig/dav1d.pc"
    return 1
  fi
}

build_target() {
  local arch="$1"
  local sdk="$2"       # xros or xrsimulator
  local out_dir="$3"

  mkdir -p "${out_dir}"
  pushd "${FFMPEG_SRC}" >/dev/null

  # Clean previous build
  make distclean 2>/dev/null || true

  # Both device and simulator use arm64 on Apple Silicon
  local target_triple=""
  local arch_flag=""
  if [[ "${sdk}" == "xros" ]]; then
    target_triple="arm64-apple-xros${VISIONOS_DEPLOYMENT_TARGET}"
    arch_flag="--arch=arm64 --cpu=armv8"  # --enable-neon comes from COMMON_FLAGS (deduped, RES-03)
  elif [[ "${sdk}" == "xrsimulator" ]]; then
    target_triple="arm64-apple-xros${VISIONOS_DEPLOYMENT_TARGET}-simulator"
    arch_flag="--arch=arm64 --cpu=armv8"  # --enable-neon comes from COMMON_FLAGS (deduped, RES-03)
  fi

  echo "   Target: ${target_triple} (${sdk})"

  local sysroot
  sysroot="$(xcrun --sdk "${sdk}" --show-sdk-path)"

  # visionOS-built dav1d (static .a); Homebrew dav1d is macOS and breaks the link test.
  local dav1d_pc=""
  if [[ "${sdk}" == "xros" ]]; then
    dav1d_pc="${DAV1D_PREFIX_XROS}/lib/pkgconfig"
  else
    dav1d_pc="${DAV1D_PREFIX_XRSIM}/lib/pkgconfig"
  fi

  # Optional: Homebrew pkg-config for zlib and other host helpers
  local hb_pc=""
  if [ -d "/opt/homebrew/lib/pkgconfig" ]; then
    hb_pc="/opt/homebrew/lib/pkgconfig"
  elif [ -d "/usr/local/lib/pkgconfig" ]; then
    hb_pc="/usr/local/lib/pkgconfig"
  fi

  local pkg_config_path="${dav1d_pc}"
  if [ -n "${hb_pc}" ]; then
    pkg_config_path="${dav1d_pc}:${hb_pc}"
  fi

  # Configure FFmpeg for visionOS
  PKG_CONFIG_PATH="${pkg_config_path}" \
  CC="xcrun --sdk ${sdk} clang" \
  CXX="xcrun --sdk ${sdk} clang++" \
  LD="xcrun --sdk ${sdk} clang" \
  ./configure \
    --sysroot="${sysroot}" \
    --prefix="${out_dir}" \
    --extra-cflags="-target ${target_triple} -isysroot ${sysroot} -O3 -march=armv8-a+simd -mcpu=apple-m2" \
    --extra-ldflags="-target ${target_triple} -isysroot ${sysroot}" \
    ${arch_flag} \
    "${COMMON_FLAGS[@]}"

  # Build with all cores
  echo "   Compiling with ${FFMPEG_BUILD_JOBS} jobs..."

  if ! make -j"${FFMPEG_BUILD_JOBS}"; then
    echo "Build failed for ${sdk}"
    echo "   Check ${FFMPEG_SRC}/ffbuild/config.log for details"
    popd >/dev/null
    return 1
  fi

  make install
  popd >/dev/null
}

fix_install_names() {
  # Rewrite every versioned FFmpeg soname discovered in the staged binary. ABI majors
  # intentionally come from the built artifact, not a hard-coded release table.
  local dylib="$1"
  local current_id
  current_id=$(otool -D "${dylib}" 2>/dev/null | tail -1)
  case "${current_id}" in
    @rpath/libavcodec.*.dylib|@rpath/libavformat.*.dylib|@rpath/libavutil.*.dylib|@rpath/libswresample.*.dylib|@rpath/libswscale.*.dylib)
      local basename="${current_id#@rpath/}"
      basename="${basename%%.*}"
      install_name_tool -id "@rpath/${basename}.dylib" "${dylib}"
      ;;
    *)
      echo "ERROR: unexpected FFmpeg install name in ${dylib}: ${current_id:-missing}" >&2
      exit 1
      ;;
  esac

  local linked
  while IFS= read -r linked; do
    case "${linked}" in
      @rpath/libavcodec.*.dylib|@rpath/libavformat.*.dylib|@rpath/libavutil.*.dylib|@rpath/libswresample.*.dylib|@rpath/libswscale.*.dylib)
        local linked_basename="${linked#@rpath/}"
        linked_basename="${linked_basename%%.*}"
        install_name_tool -change "${linked}" "@rpath/${linked_basename}.dylib" "${dylib}"
        ;;
    esac
  done < <(otool -L "${dylib}" | awk 'NR > 1 { print $1 }')
}

create_xcframeworks() {
  local device_lib="${BUILD_DIR}/visionos/lib"
  local sim_lib="${BUILD_DIR}/simulator/lib"
  local device_headers="${BUILD_DIR}/visionos/include"
  local sim_headers="${BUILD_DIR}/simulator/include"
  local output_dir="${ROOT_DIR}/Jelly_ffmpeg"

  # 5 FFmpeg libraries (libavfilter dropped 2026-07, MTX-010; dav1d is static-in-libavcodec)
  local libs=("libavcodec" "libavformat" "libavutil" "libswresample" "libswscale")

  # `xcodebuild -create-xcframework` compiles nothing, but the host admission shim
  # (scripts/lib/heavy-admission-bin/xcodebuild) appends `-jobs N` to every non-read-only call and
  # -create-xcframework rejects it ("invalid argument '-jobs'"). For this packaging step (here and in the wrap
  # script) xcodebuild resolves to the real binary the shim would exec; the compiles above stay capped by
  # FFMPEG_BUILD_JOBS. Without the shim this is the xcodebuild already on PATH.
  local packaging_bin="${BUILD_DIR}/packaging-bin"
  rm -rf "${packaging_bin}"
  mkdir -p "${packaging_bin}"
  ln -s "${JL_HEAVY_XCODEBUILD_REAL:-$(command -v xcodebuild)}" "${packaging_bin}/xcodebuild"
  local PATH="${packaging_bin}:${PATH}"

  echo "Creating XCFrameworks (dynamic libraries)..."

  echo "   Device + Simulator (universal) required"

  # Create per-library header directories to avoid "Multiple commands produce" Xcode errors.
  # Each XCFramework gets only its own library's headers. Cross-library includes
  # (e.g. libavformat including libavutil) resolve because Xcode combines header
  # search paths from all linked XCFrameworks.
  local per_lib_headers="${BUILD_DIR}/per-lib-headers"
  rm -rf "${per_lib_headers}"
  for lib in "${libs[@]}"; do
    local device_hdr_dir="${per_lib_headers}/${lib}/device/${lib}"
    local sim_hdr_dir="${per_lib_headers}/${lib}/sim/${lib}"
    mkdir -p "${device_hdr_dir}"
    if [ -d "${device_headers}/${lib}" ]; then
      cp "${device_headers}/${lib}"/*.h "${device_hdr_dir}/"
    fi
    mkdir -p "${sim_hdr_dir}"
    if [ -d "${sim_headers}/${lib}" ]; then
      cp "${sim_headers}/${lib}"/*.h "${sim_hdr_dir}/"
    fi
  done

  for lib in "${libs[@]}"; do
    local device_dylib="${device_lib}/${lib}.dylib"
    local sim_dylib="${sim_lib}/${lib}.dylib"
    local xcfw_path="${output_dir}/${lib}.xcframework"
    local lib_device_headers="${per_lib_headers}/${lib}/device"
    local lib_sim_headers="${per_lib_headers}/${lib}/sim"

    # Remove old framework
    if [ -d "${xcfw_path}" ]; then
      rm -rf "${xcfw_path}"
    fi

    if [ ! -f "${device_dylib}" ] || [ ! -f "${sim_dylib}" ]; then
      echo "ERROR: Missing required slice for ${lib}: device=${device_dylib}, simulator=${sim_dylib}" >&2
      exit 1
    fi

    # Stage dereferenced dylibs (FFmpeg installs versioned dylibs with symlinks;
    # xcodebuild -create-xcframework copies only the symlink, leaving a dangling ref)
    local staging="${BUILD_DIR}/staging/${lib}"
    rm -rf "${staging}"
    mkdir -p "${staging}/device" "${staging}/sim"
    cp -L "${device_dylib}" "${staging}/device/${lib}.dylib"

    # CRITICAL: Fix versioned install names for XCFramework compatibility.
    # FFmpeg embeds soname versions (e.g. @rpath/libavcodec.62.dylib) but
    # XCFrameworks package files as libavcodec.dylib (unversioned). At runtime,
    # dyld searches for the versioned name and crashes: "Library not loaded".
    # Fix: rewrite all install names and cross-references to unversioned form.
    fix_install_names "${staging}/device/${lib}.dylib"

    # Create XCFramework with per-library headers and dereferenced dylibs
    echo "   ${lib}.xcframework..."
    cp -L "${sim_dylib}" "${staging}/sim/${lib}.dylib"
    fix_install_names "${staging}/sim/${lib}.dylib"
    xcodebuild -create-xcframework \
      -library "${staging}/device/${lib}.dylib" \
      -headers "${lib_device_headers}" \
      -library "${staging}/sim/${lib}.dylib" \
      -headers "${lib_sim_headers}" \
      -output "${xcfw_path}"

    if [ -d "${xcfw_path}" ]; then
      local size
      size=$(du -sh "${xcfw_path}" | awk '{print $1}')
      echo "   OK ${lib}.xcframework (${size})"
    else
      echo "   FAILED to create ${lib}.xcframework"
      exit 1
    fi
  done

  echo "All XCFrameworks created (dylib form)"

  # ---- Convert dylib-form → framework-form IN PLACE (App Store ITMS-90426) --------
  # The committed/shipped artifact set is framework-form. Chaining the wrap step here
  # (FFmpeg review BLD-004/EFF-005) means a fresh machine reproduces the shipped set
  # end-to-end with no manual post-step. The wrap script rewrites @rpath install names +
  # inter-library references to framework form and re-signs each bundle ad-hoc.
  echo ""
  echo "Wrapping dylib slices as .framework bundles (framework-form packaging)..."
  if ! bash "${ROOT_DIR}/scripts/wrap-ffmpeg-dylibs-as-frameworks.sh"; then
    echo "ERROR: framework wrap step failed — the xcframeworks are dylib-form and will be"
    echo "       rejected by App Store Connect (ITMS-90426)."
    echo "       See scripts/wrap-ffmpeg-dylibs-as-frameworks.sh"
    exit 1
  fi
  bash "${ROOT_DIR}/scripts/ffmpeg-artifact-manifest.sh" --expect "${FFMPEG_ABI_MAJORS}"
}

copy_headers() {
  local headers_src="${BUILD_DIR}/visionos/include"
  local headers_dst="${ROOT_DIR}/Jelly_ffmpeg/headers"

  echo "Updating header files..."

  if [ ! -d "${headers_src}" ]; then
    echo "   No headers found in build output - skipping"
    return
  fi

  # Expose only headers for the five frameworks we actually ship. FFmpeg's install
  # tree also contains libavdevice/libavfilter headers even when those products are
  # not embedded, which would advertise an unsupported API surface to the app.
  local libs=("libavcodec" "libavformat" "libavutil" "libswresample" "libswscale")
  rm -rf "${headers_dst}"
  mkdir -p "${headers_dst}"
  local lib
  for lib in "${libs[@]}"; do
    if [ ! -d "${headers_src}/${lib}" ]; then
      echo "ERROR: missing headers for shipped framework ${lib}" >&2
      exit 1
    fi
    cp -R "${headers_src}/${lib}" "${headers_dst}/"
  done

  # Count headers
  local count
  count=$(find "${headers_dst}" -name "*.h" | wc -l | tr -d ' ')
  echo "   ${count} header files copied to Jelly_ffmpeg/headers/"

  # Verify critical headers
  local critical_headers=(
    "libavformat/avformat.h"
    "libavcodec/avcodec.h"
    "libswresample/swresample.h"
  )
  for hdr in "${critical_headers[@]}"; do
    if [ -f "${headers_dst}/${hdr}" ]; then
      echo "   OK ${hdr}"
    else
      echo "   MISSING ${hdr}"
    fi
  done
}

verify_https() {
  # Verify SecureTransport and HTTPS protocol are compiled in
  local device_lib="${BUILD_DIR}/visionos/lib/libavformat.dylib"
  if [ -f "${device_lib}" ]; then
    echo "Verifying HTTPS support..."
    # NOTE: use -E. macOS uses BSD grep where `\|` in a BASIC regex is a literal
    # pipe, NOT alternation — `grep "A\|B"` searched for the literal "A|B" and
    # never matched, producing a false "symbols not found" warning even on a
    # correctly-linked dylib (2026-06-03 false alarm). `_SSLCreateContext` is an
    # UNDEFINED import (`U _SSLCreateContext` in nm output) — that's the correct
    # signal that FFmpeg's SecureTransport TLS impl is compiled in and references
    # the system framework.
    if nm -g "${device_lib}" 2>/dev/null | grep -qE "SSLCreateContext|_ff_tls_open"; then
      echo "   OK SecureTransport TLS linked"
    else
      echo "   WARNING: SecureTransport symbols not found in libavformat"
    fi
  fi
}

main() {
  echo "================================================================"
  echo "  FFmpeg Build for visionOS"
  echo "================================================================"
  echo "  FFmpeg:     ${FFMPEG_REF}"
  echo "  Target:     visionOS ${VISIONOS_DEPLOYMENT_TARGET} (arm64 device + simulator)"
  echo "  Libraries:  5 XCFrameworks (dynamic, LGPL 2.1+; dav1d static-in-libavcodec)"
  echo "  License:    LGPL 2.1+ (no --enable-gpl)"
  echo "  TLS:        SecureTransport (Apple Security.framework)"
  echo "  Network:    Native HTTPS + custom AVIO (dual path)"
  echo "================================================================"
  echo ""

  # ---- Toolchain preflight (EFF-005/010): fail fast with a fix hint, not mid-run ----
  local missing=()
  for tool in meson ninja pkg-config; do
    command -v "${tool}" >/dev/null 2>&1 || missing+=("${tool}")
  done
  if [ "${#missing[@]}" -gt 0 ]; then
    echo "ERROR: missing build tool(s): ${missing[*]}"
    echo "       dav1d is built from source via meson/ninja and FFmpeg resolves it via pkg-config."
    echo "       Install with:  brew install ${missing[*]}"
    exit 1
  fi

  echo "Cleaning old builds..."
  clean

  echo "Fetching FFmpeg ${FFMPEG_REF}..."
  fetch_src

  echo ""
  echo "Building dav1d ${DAV1D_TAG} for visionOS (required for --enable-libdav1d)..."
  fetch_dav1d_src
  if ! build_dav1d_for_sdk "xros" "${DAV1D_PREFIX_XROS}"; then
    echo "Device dav1d build failed"
    exit 1
  fi

  if ! build_dav1d_for_sdk "xrsimulator" "${DAV1D_PREFIX_XRSIM}"; then
    echo "ERROR: simulator dav1d build failed; release artifacts require both slices." >&2
    exit 1
  fi

  echo ""
  echo "Building for visionOS device (arm64)..."
  if ! build_target "arm64" "xros" "${BUILD_DIR}/visionos"; then
    echo "Device build failed"
    exit 1
  fi
  echo "Device build complete"

  echo ""
  echo "Building for visionOS simulator (arm64)..."
  if ! build_target "arm64" "xrsimulator" "${BUILD_DIR}/simulator"; then
    echo "ERROR: simulator FFmpeg build failed; release artifacts require both slices." >&2
    exit 1
  fi

  echo ""
  echo "Creating XCFrameworks..."
  create_xcframeworks

  echo ""
  copy_headers

  echo ""
  verify_https

  # Verify
  echo ""
  echo "Final Verification..."
  local output_dir="${ROOT_DIR}/Jelly_ffmpeg"
  local libs=("libavcodec" "libavformat" "libavutil" "libswresample" "libswscale")
  local all_valid=true

  for lib in "${libs[@]}"; do
    local xcfw_path="${output_dir}/${lib}.xcframework"
    if [ -d "${xcfw_path}" ] && [ -f "${xcfw_path}/Info.plist" ]; then
      echo "   OK ${lib}.xcframework"
    else
      echo "   MISSING ${lib}.xcframework"
      all_valid=false
    fi
  done

  if [ "$all_valid" = true ]; then
    echo ""
    echo "================================================================"
    echo "  BUILD SUCCEEDED"
    echo "================================================================"
    echo "  FFmpeg:     ${FFMPEG_REF}  (dav1d ${DAV1D_TAG}, static-linked into libavcodec)"
    echo "  Video:      H.264, HEVC, VP9, VP8, AV1 (libdav1d), ProRes, MPEG-2/4, Theora"
    echo "  Audio:      AAC, AC3/EAC3, FLAC, TrueHD/MLP, DTS, Opus, Vorbis, WMA, WavPack, MP3/MP2,"
    echo "              Speex, PCM (s16/s24/s32/f32/f64 LE+BE, u8, alaw/mulaw, bluray)"
    echo "  Subtitles:  ASS/SSA, SRT, SubRip, WebVTT, MOV_TEXT, TEXT, MicroDVD, SAMI, PGS, VOBSUB, DVB"
    echo "  Containers: MKV, WebM, TS, PS, MP4, MOV, MXF, AVI, FLV, OGG, HLS"
    echo "  Network:    HTTPS (SecureTransport TLS), HTTP, crypto+data (AES-128 HLS); HLS via demuxer"
    echo "  Output:     ${output_dir}/ (5 framework-form xcframeworks; libavfilter dropped)"
    echo "================================================================"
  else
    echo "Build verification failed"
    exit 1
  fi
}

main "$@"
