#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ ! -d build/zapfast-main/target/debug ]]; then
    echo "Run make check-live first to build the pinned egui dependency." >&2; exit 1
fi
work="$(mktemp -d ./build/layout-bench.XXXXXXXX)"
trap 'rm -rf "$work"' EXIT
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/opt/homebrew/opt/rustup/bin:/usr/local/bin:/usr/local/opt/rustup/bin:$PATH"
export RUSTUP_TOOLCHAIN="${RUSTUP_TOOLCHAIN:-stable}"
target=build/zapfast-main/target/debug
paths=()
if [[ -d "$target/deps" ]]; then
    paths+=(-L "dependency=$target/deps")
fi
for d in "$target"/build/*/*/out; do
    if [[ -d "$d" ]]; then paths+=(-L "dependency=$d"); fi
done
shopt -s nullglob
libs=("$target"/deps/libegui-*.rlib "$target"/build/egui/*/out/libegui-*.rlib)
if [[ ${#libs[@]} != 1 ]]; then
    echo "Expected a single debug egui library from make check-live, found ${#libs[@]}." >&2; exit 1
fi
echo "Using ${libs[0]}"
rustc -V
xcrun clang -O2 -c Benchmarks/chat-clock.c -o "$work/timer.o"
rustc -O --edition 2024 Benchmarks/chat-egui.rs "${paths[@]}" --extern "egui=${libs[0]}" -C "link-arg=$work/timer.o" -o "$work/egui"
xcrun clang -fobjc-arc -O2 -Wall -Werror Benchmarks/chat-appkit.m "$work/timer.o" -framework Cocoa -o "$work/AppKit"
for impl in AppKit egui egui AppKit; do "$work/$impl" >>"$work/samples"; done
python3 - "$work/samples" <<'PY'
from collections import defaultdict
from math import ceil
from statistics import median
import sys
series=defaultdict(list)
for line in open(sys.argv[1]):
    name,step,nanos=line.split()
    series[(name,step)].append(float(nanos)/1000)
assert len(series)==4
print("Implementation  Rows/step   N    p50 us   p95 us")
for (name,step),a in sorted(series.items()):
    assert len(a)==600 and min(a)>0
    print(f"{name:15s} {step:>9s} {len(a):3d}  {median(a):8.2f} {sorted(a)[ceil(.95*len(a))-1]:8.2f}")
PY
