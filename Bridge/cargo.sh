#!/bin/bash
# Use the same compiler and dependency cache for fetch, tests, and release.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z "${CARGO_HOME:-}" && -d ../work/cargo/git/checkouts ]]; then
    export CARGO_HOME="$(cd ../work/cargo && pwd -P)"
fi
cd build/zapfast-main
pin="$(awk -F '"' '/^channel = / {print $2; exit}' rust-toolchain.toml)"
# A stable alias may already contain exactly the pinned compiler. Resolve the
# real binaries together so an alternate CARGO_HOME needn't contain proxies.
if [[ -z "${RUSTUP_TOOLCHAIN:-}" ]] && stable="$(rustup which --toolchain stable rustc 2>/dev/null)" &&
   [[ "$("$stable" --version)" == "rustc $pin "* ]]; then
    export RUSTUP_TOOLCHAIN=stable
fi
if command -v rustup >/dev/null; then
    compiler="$(rustup which rustc)"
    export PATH="$(dirname "$compiler"):$PATH"
    # The macOS rust-objcopy bundled with some toolchains looks for LLVM
    # next to the target libraries. rustup installs it under the host root.
    # Limit the loader change to this build subprocess and its children.
    libdir="$(dirname "$(dirname "$compiler")")/lib"
    if [[ -f "$libdir/libLLVM.dylib" && "$1" == rustc ]]; then
        export DYLD_FALLBACK_LIBRARY_PATH="$libdir:${DYLD_FALLBACK_LIBRARY_PATH:-$HOME/lib:/usr/local/lib:/usr/lib}"
    fi
fi
if [[ "$1" == fetch ]]; then
    host="$(rustc -vV | awk '/^host: / {print $2}')"
    echo "Using $(rustc --version) for $host"
    set -- "$@" --target "$host"
fi
exec cargo "$@"
