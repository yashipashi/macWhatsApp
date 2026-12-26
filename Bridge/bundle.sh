#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
demo=0
signer=-
name=macWhatsApp
id=native
extra=()
dir=build
if [[ "${1:-}" == demo ]]; then
    demo=1
    name=macWhatsApp-Demo
    id=offline
    extra=(Tests/WindowTests.m)
elif [[ "${1:-}" == preview ]]; then
    echo "Building a separate ad hoc preview. Keychain may prompt again." >&2
    dir=build/Preview-0.1.3-16
else
    signer=$(bash Bridge/signing.sh identity)
    if [[ "${MW_STAGE_UPDATE:-0}" == 1 ]]; then dir=build/Update-0.1.3-16; fi
fi
mkdir -p "$dir"
dest="$dir/$name.app"
tmp="$(mktemp -d build/bundle.XXXXXXXX)"
cleanup() {
    if [[ -d "$tmp/previous.app" && ! -e "$dest" ]]; then
        mv "$tmp/previous.app" "$dest" || { echo "Previous build retained in $tmp/previous.app" >&2; return 1; }
    fi
    rm -rf "$tmp"
}
trap cleanup EXIT
contents="$tmp/$name.app/Contents"
mkdir -p "$contents/"{Resources,MacOS,Frameworks}
sed "s/__NAME__/$name/g;s/__ID__/$id/g" Resources/Info.plist > "$contents/Info.plist"
plutil -lint "$contents/Info.plist"
cp Vendor/ZapFast-LICENSE "$contents/Resources/"
cp Resources/macWhatsApp.icns "$contents/Resources/"
python3 Bridge/localizations.py "$contents/Resources"
for asset in wallpaper.svg icons/LICENSE.txt sounds/alert.wav sounds/receive.wav sounds/README.md; do
    unzip -p Vendor/zapfast-5898fb8.zip "zapfast-main/assets/$asset" > "$contents/Resources/${asset##*/}"
done
unzip -p Vendor/zapfast-5898fb8.zip zapfast-main/THIRD-PARTY-NOTICES.md > "$contents/Resources/THIRD-PARTY-NOTICES.md"
if [[ $demo == 0 ]]; then
    bash Bridge/usb.sh "$contents" "$signer"
    reader="$contents/XPCServices/MWArchiveReader.xpc"
    mkdir -p "$reader/Contents/MacOS"
    cp Helpers/ArchiveReader-Info.plist "$reader/Contents/Info.plist"
    xcrun clang $FLAGS Helpers/MWArchiveReader.m -framework Security -framework Foundation -o "$reader/Contents/MacOS/MWArchiveReader"
    /usr/bin/codesign --force --options runtime --sign - "$reader"
    extra=($ENGINE_LINK)
fi
# FLAGS and LINK are constants exported by the Makefile.
xcrun clang $FLAGS -DMW_DEMO=$demo Sources/*.m "${extra[@]}" $LINK -framework ServiceManagement -o "$contents/MacOS/macWhatsApp"
if [[ "$signer" != - ]]; then
    bash Bridge/signing.sh seal "$tmp/$name.app"
else
    /usr/bin/codesign --force --sign - "$tmp/$name.app"
fi
if [[ $demo == 1 ]]; then
    /usr/bin/codesign --verify --strict --deep "$tmp/$name.app"
elif [[ "${1:-}" == preview ]]; then
    bash Bridge/signing.sh verify-preview "$tmp/$name.app"
else
    bash Bridge/signing.sh verify "$tmp/$name.app"
fi
if [[ -e "$dest" ]]; then mv "$dest" "$tmp/previous.app"; fi
mv "$tmp/$name.app" "$dest"
echo "Built $dest"
