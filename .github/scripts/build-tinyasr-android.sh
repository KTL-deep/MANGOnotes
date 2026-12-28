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
"$toolchain/llvm-readelf" -lW "$out/libtinyasr.so" > "$out/../$abi-program-headers.txt"
# On ARM64 the distributable library must support 16 KiB devices; check
# every PT_LOAD rather than matching one hex string (larger alignment is OK).
# x86_64 is only an emulator build. Derive its actual page size if connected.
minimum=16384
if [[ "$abi" == x86_64 ]] && command -v adb >/dev/null; then
  page_size=$(adb shell getconf PAGE_SIZE 2>/dev/null | tr -d '\r\n' || true)
  if [[ "$page_size" == 4096 ]]; then minimum=4096; fi
fi
python3 - "$out/../$abi-program-headers.txt" "$minimum" <<'PYCODE'
import sys
minimum=int(sys.argv[2])
rows=[line.strip() for line in open(sys.argv[1]) if line.split()[:1]==['LOAD']]
if not rows:
    raise SystemExit('Missing PT_LOAD program headers')
for row in rows:
    print(row)
    fields=row.split()
    offset,vaddr,alignment=(int(fields[i],0) for i in (1,2,-1))
    if alignment<minimum or alignment&(alignment-1) or (vaddr-offset)%alignment:
        raise SystemExit(f'Invalid LOAD alignment or congruence: need >= {minimum} bytes')
print(f'Validated all {len(rows)} PT_LOADs at >= {minimum} bytes')
PYCODE
echo "Pinned TinyASR engine built for $abi"
