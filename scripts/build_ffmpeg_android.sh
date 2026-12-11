#!/usr/bin/env bash
# Build FFmpeg + ffprobe for Android (arm64-v8a, x86_64) with MediaCodec
# hardware encode/decode and libx264 as the CPU fallback, and drop them into
# the app's jniLibs as libffmpeg.so / libffprobe.so. Android only lets apps run
# executables from their native library folder, hence the .so names.
#
#   ANDROID_NDK_HOME=/path/to/ndk scripts/build_ffmpeg_android.sh
#
# Output is cached by CI (key: this file's hash), so a rebuild only happens
# when the versions or flags below change.
set -euo pipefail
FFMPEG_VERSION="7.1.1"
X264_REF="stable"
API=24
ABIS=(${ABIS:-arm64-v8a x86_64})

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NDK="${ANDROID_NDK_HOME:?set ANDROID_NDK_HOME}"
TOOLS="$NDK/toolchains/llvm/prebuilt/linux-x86_64"
WORK="${WORK:-$ROOT/.build/ffmpeg-android}"
OUT="$ROOT/app/android/app/src/main/jniLibs"
JOBS="$(nproc)"
mkdir -p "$WORK"
cd "$WORK"

[[ -d "ffmpeg-$FFMPEG_VERSION" ]] || curl -fsSL "https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz" | tar xJ
[[ -d x264 ]] || { curl -fsSL "https://code.videolan.org/videolan/x264/-/archive/$X264_REF/x264-$X264_REF.tar.bz2" | tar xj && mv "x264-$X264_REF" x264; }

for ABI in "${ABIS[@]}"; do
  case "$ABI" in
    arm64-v8a) TRIPLE=aarch64-linux-android; ARCH=aarch64; CPU=armv8-a; X264_ASM=() ;;
    x86_64)    TRIPLE=x86_64-linux-android;  ARCH=x86_64;  CPU=x86-64;  X264_ASM=(--disable-asm) ;;
    *) echo "unknown ABI $ABI"; exit 1 ;;
  esac
  CC="$TOOLS/bin/${TRIPLE}${API}-clang"
  PREFIX="$WORK/prefix-$ABI"

  echo "== x264 ($ABI)"
  rm -rf "build-x264-$ABI" && cp -r x264 "build-x264-$ABI"
  (cd "build-x264-$ABI" && \
    CC="$CC" AR="$TOOLS/bin/llvm-ar" RANLIB="$TOOLS/bin/llvm-ranlib" STRIP="$TOOLS/bin/llvm-strip" \
    ./configure --host="$TRIPLE" --cross-prefix="$TOOLS/bin/llvm-" --sysroot="$TOOLS/sysroot" \
      --prefix="$PREFIX" --enable-static --enable-pic --disable-cli "${X264_ASM[@]}" && \
    make -j"$JOBS" && make install)

  echo "== FFmpeg ($ABI)"
  rm -rf "build-ffmpeg-$ABI" && mkdir "build-ffmpeg-$ABI"
  (cd "build-ffmpeg-$ABI" && \
    PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig" PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig" \
    "../ffmpeg-$FFMPEG_VERSION/configure" \
      --prefix="$PREFIX" --target-os=android --arch="$ARCH" --cpu="$CPU" \
      --enable-cross-compile --cross-prefix="$TOOLS/bin/llvm-" \
      --cc="$CC" --cxx="${CC}++" --ar="$TOOLS/bin/llvm-ar" --ranlib="$TOOLS/bin/llvm-ranlib" \
      --nm="$TOOLS/bin/llvm-nm" --strip="$TOOLS/bin/llvm-strip" --sysroot="$TOOLS/sysroot" \
      --pkg-config=pkg-config --pkg-config-flags=--static \
      --enable-gpl --enable-libx264 \
      --enable-jni --enable-mediacodec \
      --enable-static --disable-shared --enable-pic \
      --disable-doc --disable-ffplay --disable-debug --disable-network --disable-autodetect \
      --extra-cflags="-O3 -fPIC -I$PREFIX/include" \
      --extra-ldflags="-L$PREFIX/lib -pie" \
      --extra-libs="-lmediandk -landroid -lm" && \
    make -j"$JOBS")

  mkdir -p "$OUT/$ABI"
  "$TOOLS/bin/llvm-strip" -o "$OUT/$ABI/libffmpeg.so" "build-ffmpeg-$ABI/ffmpeg"
  "$TOOLS/bin/llvm-strip" -o "$OUT/$ABI/libffprobe.so" "build-ffmpeg-$ABI/ffprobe"
  echo "== $ABI done: $(du -h "$OUT/$ABI/libffmpeg.so" | cut -f1)"
done
