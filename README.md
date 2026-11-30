# FFmpeg Source Code

As required by LGPL v2.1, the complete corresponding source code for FFmpeg n9.0.2-982-g836df4e858 used in JellyLens is available at:

**GitHub Release:**
https://github.com/jellylens/ffmpeg/releases/tag/v9.0.2-982-g836df4e858

**Provenance:**
FFmpeg n9.0.2-982-g836df4e858 is the upstream `release/9.0` branch commit `836df4e85894b757debe268f84ffc08c57623a73`
(https://git.ffmpeg.org/gitweb/ffmpeg.git/commit/836df4e85894b757debe268f84ffc08c57623a73), 982 commits after the signed
release tag n9.0.2 (`946fcce07b6dcd0331c8cc609192aeff5e1924f8`): the 9.0 security and robustness backports, taken before
upstream tagged 9.0.3. Upstream publishes no signed archive for a branch commit, so the source is identified by that
commit id and by the SHA-256 of its `git archive --format=tar --prefix=ffmpeg/` stream,
`63558228d84e0bbaa3e74bd53fb59ceeaecb90c8fe1ea3bb343730e2f2cf1823`.

**Contents:**
- FFmpeg n9.0.2-982-g836df4e858 source code (the commit above plus a `VERSION` file naming it) with both JellyLens patches from `scripts/ffmpeg-patches/9.0.2/` applied (see `JELLYLENS_MODIFICATIONS.md` and `SOURCE_PROVENANCE.txt`)
- All build scripts used to compile the libraries
- Configuration flags and build instructions (the shipped configure line enables the vc1/wmv3 and native av1 decoders and the av1_videotoolbox hwaccel in addition to the earlier set; see `scripts/build_ffmpeg_visionos.sh`)
- XCFramework creation scripts

VP8/VP9 are decoded by FFmpeg's own built-in native decoders — JellyLens does **not** link the external libvpx library. The only external codec library linked into FFmpeg is **dav1d 1.5.4** (AV1, BSD 2-Clause), built and statically linked via `--enable-libdav1d`; its source is at https://code.videolan.org/videolan/dav1d (tag 1.5.4) and its notice is in `THIRD_PARTY_LICENSES/dav1d_BSD-2-Clause.txt`.

**Build Instructions:**
See `BUILD.md` in the release archive for complete build reproduction steps.

**LGPL License:**
FFmpeg and its core libraries (libavcodec, libavformat, libavutil, libswscale, libswresample) are licensed under LGPL v2.1+. See `COPYING.LGPLv2.1` in the source archive.

**Dynamic Linking:**
JellyLens uses dynamic linking (.dylib) to comply with LGPL Section 6. Users can replace FFmpeg libraries with modified versions using the @rpath mechanism.

This written offer is valid for at least three (3) years from the date of distribution.

**Date:** 2026-11-27
**FFmpeg Version:** n9.0.2-982-g836df4e858 (release/9.0 commit 836df4e85894b757debe268f84ffc08c57623a73)
**Build Configuration:** visionOS 26.2+ (device + simulator)
**Architecture:** arm64
