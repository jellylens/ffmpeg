# JellyLens modifications to FFmpeg n9.0.2-982-g836df4e858

JellyLens builds five dynamically linked visionOS XCFrameworks from FFmpeg n9.0.2-982-g836df4e858.
That is the upstream release/9.0 commit 836df4e85894b757debe268f84ffc08c57623a73 (https://git.ffmpeg.org/gitweb/ffmpeg.git/commit/836df4e85894b757debe268f84ffc08c57623a73), 982 commits after the signed tag n9.0.2.
Upstream publishes no signed archive for a branch commit: the tree was fetched by that commit id and its
`git archive --format=tar --prefix=ffmpeg/` stream has SHA-256 63558228d84e0bbaa3e74bd53fb59ceeaecb90c8fe1ea3bb343730e2f2cf1823.

The source tree in ffmpeg/ is the exact upstream commit plus a VERSION file containing n9.0.2-982-g836df4e858
(read by ffbuild/version.sh, as in FFmpeg release tarballs), with these patches applied:

a1b87e097b7dabe0e4650bf60823decd4f55d169fc1e1045081cf318ea946a41  tls-securetransport-handshake-close.patch
6fbacc38af94e59134fe180470176879911050301480a06a9ddc6bf59d2b4ed4  videotoolbox-visionos.patch

- videotoolbox-visionos.patch: avoids an unavailable OpenGL ES pixel-buffer compatibility key on visionOS.
- tls-securetransport-handshake-close.patch: avoids calling SSLClose after an interrupted, incomplete SecureTransport handshake.

The build uses dav1d 1.5.4 (BSD 2-Clause), statically linked into libavcodec.
Its upstream source is available at https://code.videolan.org/videolan/dav1d/-/tree/1.5.4.
Run scripts/build_ffmpeg_visionos.sh from the JellyLens repository root to reproduce the framework build.
