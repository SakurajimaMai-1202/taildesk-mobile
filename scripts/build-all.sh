#!/usr/bin/env bash
set -euo pipefail

echo "=== [1/4] Running Rust workspace unit tests (seq wraparound, Move Barrier, HEVC csd-0/HVCC) ==="
cargo test --workspace

echo "=== [2/4] Building M0 Desktop Smoke CLI ==="
cargo build -p desktop-smoke --release
echo "M0 Smoke CLI ready! Run the 4 gatekeeper checks against your macOS / Windows / Linux Host:"
echo "  1) Normal handshake:      ./target/release/desktop-smoke 'http://192.168.1.50:7444/?token=YOUR_TOKEN' normal"
echo "  2) video-ready causality: ./target/release/desktop-smoke 'http://192.168.1.50:7444/?token=YOUR_TOKEN' hold-video-ready"
echo "  3) Two moves in order:    ./target/release/desktop-smoke 'http://192.168.1.50:7444/?token=YOUR_TOKEN' two-moves"
echo "  4) Hard-kill held key:    ./target/release/desktop-smoke 'http://192.168.1.50:7444/?token=YOUR_TOKEN' kill-held-input"

if command -v cargo-ndk >/dev/null 2>&1; then
  echo "=== [3/4] Cross-compiling Android NDK arm64-v8a (Galaxy Z Fold7) ==="
  # --platform 28 和 android/app/build.gradle.kts 的 minSdk 一致。解碼那一層用到的 AMediaCodec_getName、
  # AMediaCodec_releaseName、AMediaFormat_getRect，照 NDK 標頭是 API 28 才有（其餘用到的函式是 21 或 23）；
  # ndk-sys 0.6.0 的綁定本身沒有標 API 等級，所以這是對照標頭的記憶，不是從綁定查到的。
  # 這一行沒有實際執行過（這裡沒有 NDK）。
  cargo ndk -t arm64-v8a --platform 28 -o android/app/src/main/jniLibs build -p tr-ffi --release
  ls -lh android/app/src/main/jniLibs/arm64-v8a/libtr_ffi.so
fi

if [[ "$(uname -s)" == "Darwin" ]]; then
  echo "=== [4/4] Cross-compiling iOS arm64 staticlib ==="
  rustup target add aarch64-apple-ios >/dev/null 2>&1 || true
  cargo build -p tr-ffi --target aarch64-apple-ios --release
  ls -lh target/aarch64-apple-ios/release/libtr_ffi.a
fi
