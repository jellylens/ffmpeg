# JellyLens — FFmpeg Source (LGPL v2.1+)

This repository provides the **complete corresponding source code** for the
FFmpeg libraries distributed inside the JellyLens visionOS app, as required by
the GNU Lesser General Public License, version 2.1.

## What ships in the app

- FFmpeg **n8.1.2** (`libavcodec`, `libavformat`, `libavutil`, `libswresample`,
  `libswscale`), built as **dynamic** XCFrameworks
  (`--enable-shared --disable-static`) so the libraries can be replaced by the
  user (LGPL §6). n8.1.2 (2026-06-17) fixes CVE-2026-8461 and CVE-2026-30999.
- `libavfilter` is **not** shipped (removed 2026-07 — the app has zero
  `avfilter_*` call sites).
- Configured **LGPL-only**: no `--enable-gpl`, no `--enable-nonfree`, no GPL
  external libraries (no x264/x265). Decoder-only build.
- One external codec library is statically linked into `libavcodec`:
  **dav1d 1.5.3** (AV1 decoder, **BSD-2-Clause**,
  https://code.videolan.org/videolan/dav1d, tag `1.5.3`), enabled via
  `--enable-libdav1d`. It is permissively licensed (no copyleft); its notice
  ships in the app's third-party license list. VP8/VP9 use FFmpeg's own
  built-in native decoders — no external `libvpx`.

## Source

The full source is attached to the [**v8.1.2** release](https://github.com/jellylens/ffmpeg/releases/tag/v8.1.2)
as `JellyLens-FFmpeg-n8.1.2-Source.tar.gz` (FFmpeg n8.1.2, base commit `38b8833`).

### JellyLens modifications to upstream

Two files are modified relative to upstream n8.1.2. The exact diff is in
[`jellylens-ffmpeg-8.1.2-modifications.patch`](jellylens-ffmpeg-8.1.2-modifications.patch):

- `libavcodec/videotoolbox.c` — guard `kCVPixelBufferOpenGLESCompatibilityKey`
  behind `#if !TARGET_OS_VISION` (visionOS has no OpenGL ES).
- `libavformat/tls_securetransport.c` — skip `SSLClose` on an aborted handshake
  (SecureTransport NULL-deref, JellyVision defect #23).

The modified files are included in the source tarball above.

## Building

The exact configure flags and XCFramework packaging are in
[`build_ffmpeg_visionos.sh`](build_ffmpeg_visionos.sh) — the script used to
produce the shipped binaries. It shallow-clones FFmpeg `n8.1.2`, applies the two
modifications above as inline patches, builds static dav1d 1.5.3 per SDK (device
+ simulator), cross-compiles FFmpeg with LTO / `-O3` / NEON + SecureTransport,
and wraps the results into framework-form XCFrameworks (App Store ITMS-90426).

## Previous releases

- [`v8.1`](https://github.com/jellylens/ffmpeg/releases/tag/v8.1) — FFmpeg n8.1.1
  (superseded by n8.1.2 for CVE fixes).

## License

LGPL v2.1+ — see [`COPYING.LGPLv2.1`](COPYING.LGPLv2.1).
