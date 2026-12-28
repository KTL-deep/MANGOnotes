#!/usr/bin/env bash
# Build the pinned GPL engine only for Mango Voice. No network except rustup
# setup performed by CI; no model packaged into the app.
set -euo pipefail
abi=${1:?arm64-v8a or x86_64 required}
sdk=${ANDROID_SDK_ROOT:-${ANDROID_HOME:?Android SDK is required}}
ndk="${MANGO_ASR_NDK:-$sdk/ndk/28.2.13676358}"
toolchain="$ndk/toolchains/llvm/prebuilt/linux-x86_64/bin"
case "$abi" in
  arm64-v8a) rust_target=aarch64-linux-android; clang=aarch64-linux-android28-clang ;;
  x86_64) rust_target=x86_64-linux-android; clang=x86_64-linux-android28-clang ;;
  *) echo "Unsupported ABI"; exit 1 ;;
esac
test -x "$toolchain/$clang"
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
linkvar="CARGO_TARGET_$(echo "$rust_target" | tr '[:lower:]-' '[:upper:]_')_LINKER"
env "$linkvar=$toolchain/$clang" \
  RUSTFLAGS="-Clink-arg=-Wl,-z,max-page-size=16384" \
  CARGO_TARGET_DIR="$root/build/tinyasr-android/cargo" \
  cargo +1.91.1 build --locked --release --features c-api \
    --manifest-path native/tinyasr/Cargo.toml --target "$rust_target"
out="$root/build/tinyasr-android/jniLibs/$abi"
mkdir -p "$out"
cp "$root/build/tinyasr-android/cargo/$rust_target/release/libtinyasr.so" "$out/"
"$toolchain/llvm-nm" -D --defined-only "$out/libtinyasr.so" | grep ' tinyasr_version$'
"$toolchain/llvm-readelf" -l "$out/libtinyasr.so" | grep -q '0x4000' || {
  echo "Missing 16KiB page alignment"; exit 1;
}
echo "Pinned TinyASR engine built for $abi"
