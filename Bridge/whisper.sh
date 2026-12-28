#!/bin/bash
# Build-time only. Neither the app nor its users need Homebrew or an API key.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/whisper
cd build/whisper
version=1.9.2
source="whisper.cpp-$version"
artifact="v$version.tar.gz"

verified() {
    [[ -f "$1" && ! -L "$1" ]] && echo "$2  $1" | shasum -a 256 --check --status
}
fetch() {
    local name=$1 sha=$2 url=$3 tmp
    if verified "$name" "$sha"; then return; fi
    tmp=$(mktemp "$name.XXXXXX")
    trap 'rm -f "$tmp"' EXIT
    curl --fail --silent --show-error --location --proto '=https' --retry 2 --connect-timeout 20 --output "$tmp" "$url"
    verified "$tmp" "$sha" || { echo "Checksum failed for $name" >&2; exit 1; }
    mv "$tmp" "$name"
    trap - EXIT
}
case "$1" in
    model)
        fetch ggml-small.bin 1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b \
            https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.bin
        ;;
    library)
        fetch "$artifact" a6abd064fcca8b85e794d205abf328c522e9451db43a3eadc178b883b7d0e9cd \
            "https://codeload.github.com/ggml-org/whisper.cpp/tar.gz/refs/tags/v$version"
        tar -xzf "$artifact"
        cmake -S "$source" -B native -DCMAKE_BUILD_TYPE=Release \
            -DCMAKE_OSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}" \
            -DBUILD_SHARED_LIBS=OFF -DWHISPER_BUILD_EXAMPLES=OFF -DWHISPER_BUILD_TESTS=OFF \
            -DWHISPER_BUILD_SERVER=OFF -DGGML_NATIVE=OFF -DGGML_OPENMP=OFF -DGGML_CCACHE=OFF \
            -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_ACCELERATE=ON
        cmake --build native --target whisper --parallel 4
        xcrun libtool -static -o libMWWhisper.a native/src/libwhisper.a native/ggml/src/libggml*.a \
            native/ggml/src/ggml-metal/libggml-metal.a native/ggml/src/ggml-blas/libggml-blas.a
        ;;
    *) exit 2 ;;
esac
