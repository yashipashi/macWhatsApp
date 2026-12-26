#!/bin/bash
# A UI build number, staging directory, and outer app signature must never
# change the service executable. This check doesn't execute the service.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
tmp=$(mktemp -d build/reader-repro.XXXXXXXX)
trap 'rm -rf "$tmp"' EXIT
for version in 1 2; do
    base="$tmp/build-$version/macWhatsApp.app/Contents"
    reader="$base/XPCServices/MWArchiveReader.xpc"
    mkdir -p "$reader/Contents/MacOS" "$base/MacOS"
    cp Helpers/ArchiveReader-Info.plist "$reader/Contents/Info.plist"
    xcrun clang $FLAGS Helpers/MWArchiveReader.m -framework Security -framework Foundation -o "$reader/Contents/MacOS/MWArchiveReader"
    codesign --force --options runtime --sign - "$reader"
    sed "s/__NAME__/macWhatsApp/g;s/__ID__/native/g" Resources/Info.plist > "$base/Info.plist"
    plutil -replace CFBundleVersion -string "$version" "$base/Info.plist"
    printf 'int main(void){ return %d; }\n' "$version" | xcrun clang -x c - -o "$base/MacOS/macWhatsApp"
    codesign --force --options runtime --sign - "$base/.."
    codesign --verify --strict --deep "$base/.."
done
first="$tmp/build-1/macWhatsApp.app/Contents"
next="$tmp/build-2/macWhatsApp.app/Contents"
! cmp -s "$first/MacOS/macWhatsApp" "$next/MacOS/macWhatsApp" || exit 1
diff -qr "$first/XPCServices" "$next/XPCServices"
echo 'PASS changed app binaries and versions, byte-identical embedded archive readers'
