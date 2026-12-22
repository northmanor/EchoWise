#!/usr/bin/env bash
# Build a self-contained, universal (arm64 + x86_64) whisper-cli from a pinned whisper.cpp release,
# so EchoWise ships its own transcription engine (no Homebrew needed on the user's Mac).
#   bash scripts/build_whisper.sh   -> Vendor/whisper-cli (static: no dylib dependencies)
# Needs: git, cmake (brew install cmake), Xcode command line tools.
set -euo pipefail
cd "$(dirname "$0")/.."
TAG="${WHISPER_TAG:-v1.9.5}"
SRC="${WHISPER_SRC:-$HOME/Library/Caches/EchoWise-build/whisper.cpp-$TAG}"
OUT="Vendor/whisper-cli"

if [ ! -d "$SRC/.git" ]; then
  git clone --depth 1 --branch "$TAG" https://github.com/ggml-org/whisper.cpp.git "$SRC"
fi

JOBS="${JOBS:-4}"   # keep memory use moderate
for ARCH in arm64 x86_64; do
  B="$SRC/build-$ARCH"
  # No -march=native (would crash on older Macs). Apple silicon baseline M1 = armv8.4-a + fp16 + dotprod.
  CPU=()
  [ "$ARCH" = arm64 ] && CPU=(-DGGML_CPU_ARM_ARCH=armv8.4-a+fp16+dotprod)
  # Map the local source/build paths to neutral ones so the binary does not carry this Mac's
  # home folder (__FILE__ strings in asserts and log messages).
  MAP="-ffile-prefix-map=$SRC=/whisper.cpp -fmacro-prefix-map=$SRC=/whisper.cpp -fdebug-prefix-map=$SRC=/whisper.cpp"
  cmake -S "$SRC" -B "$B" -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES="$ARCH" \
    -DCMAKE_C_FLAGS="$MAP" -DCMAKE_CXX_FLAGS="$MAP" -DCMAKE_OBJC_FLAGS="$MAP" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 ${CPU[@]+"${CPU[@]}"} \
    -DBUILD_SHARED_LIBS=OFF -DGGML_NATIVE=OFF -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON \
    -DGGML_BLAS=ON -DGGML_BLAS_VENDOR=Apple -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF \
    -DWHISPER_SDL2=OFF -DWHISPER_CURL=OFF >/dev/null
  cmake --build "$B" --config Release --target whisper-cli -j "$JOBS" >/dev/null
done

mkdir -p Vendor
lipo -create "$SRC/build-arm64/bin/whisper-cli" "$SRC/build-x86_64/bin/whisper-cli" -output "$OUT"
chmod +x "$OUT"
echo "whisper-cli $TAG -> $(pwd)/$OUT ($(lipo -archs "$OUT"))"
otool -L "$OUT" | tail -n +2
