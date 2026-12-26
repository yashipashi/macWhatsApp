#!/bin/sh
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d ./sidebar-bench.XXXXXXXX)
trap 'rm -rf "$tmp"' EXIT
sw_vers
uname -m
xcrun swiftc -version
xcrun swiftc -parse-as-library -O -module-cache-path "$tmp/modules" Sidebar.swift -o "$tmp/sidebar"
"$tmp/sidebar"
