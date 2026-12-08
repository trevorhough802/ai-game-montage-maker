#!/usr/bin/env bash
# Build the Rust engine for the desktop (Linux/macOS) or for Android.
#
#   scripts/build_core.sh            # desktop, release
#   scripts/build_core.sh android    # arm64-v8a + x86_64 into the Android app
#
# Android needs the NDK and cargo-ndk:  cargo install cargo-ndk
#   rustup target add aarch64-linux-android x86_64-linux-android
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/core"

if [[ "${1:-}" == "android" ]]; then
  cargo ndk -t arm64-v8a -t x86_64 -o "$ROOT/app/android/app/src/main/jniLibs" build --release -p montage-ffi
else
  # target-cpu=native turns on AVX2 etc. for the build machine. Drop it for
  # binaries you distribute to other PCs.
  RUSTFLAGS="${RUSTFLAGS:-} ${NATIVE:+-C target-cpu=native}" cargo build --release -p montage-ffi -p montage-cli
fi
echo "Engine built."
