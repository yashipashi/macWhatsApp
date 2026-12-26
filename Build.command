#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/opt/homebrew/opt/rustup/bin:/usr/local/bin:/usr/local/opt/rustup/bin:$PATH"
if [[ -e .signing-identity || -L .signing-identity ]]; then
    make check-signing
fi
make app verify-live
open build/macWhatsApp.app
