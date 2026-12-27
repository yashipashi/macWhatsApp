#!/bin/bash
# Run in the login session that owns the local code signing identity.
# This only signs a staged copy. The preview can stay open during signing.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
cd "$(dirname "$0")"
umask 077
fail() { echo "$*" >&2; exit 1; }
policy() { /bin/bash Bridge/signing.sh "$@"; }
check_session() {
    echo "Checking the signed reader and shared login session without requesting an archive key."
    "$1/Contents/MacOS/macWhatsApp" --check-archive-reader || fail "The archive reader or login session check failed. Keep the current app open."
}
version=$(/usr/bin/plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
number=$(/usr/bin/plutil -extract CFBundleVersion raw Resources/Info.plist)
[[ "$version" =~ ^[0-9]+[.][0-9]+[.][0-9]+$ && "$number" =~ ^[0-9]+$ ]] || fail "Invalid build number."
sourceApp="build/Preview-$version-$number/macWhatsApp.app"
dest="build/Signed-$version-$number/macWhatsApp.app"
check_version() {
    local info="$1/Contents/Info.plist"
    [[ "$(/usr/bin/plutil -extract CFBundleVersion raw "$info")" == "$number" &&
       "$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$info")" == "$version" ]] ||
        fail "The app does not match build $version ($number)."
}
show_signed() {
    check_version "$dest"
    [[ "$(/usr/bin/plutil -extract MWArchiveClient raw "$dest/Contents/Info.plist" 2>/dev/null)" == v2 &&
       -d "$dest/Contents/XPCServices/MWArchiveReader.xpc" ]] || fail "Signed archive reader required."
    policy verify "$dest"
    check_session "$dest"
    echo "Verified the signed app at $PWD/$dest"
    echo "After finishing calls and saving attachments, quit macWhatsApp with Command-Q and open this signed copy."
    /usr/bin/open -R "$dest"
}
identity=$(policy identity)
[[ "$identity" != - ]] || fail "Configure a local signing identity before signing the preview."
[[ ! -L "$(dirname "$dest")" && ! -L "$dest" ]] || fail "Unexpected signing destination."
if [[ -e "$dest" ]]; then
    # A relaunch should reuse the exact signed copy, even after preview cleanup.
    show_signed
    exit 0
fi
[[ -d "$sourceApp" && ! -L "$sourceApp" ]] || fail "Build the preview first."
tmp=$(mktemp -d build/sign-preview.XXXXXXXX)
trap 'rm -rf "$tmp"' EXIT
app="$tmp/macWhatsApp.app"
/usr/bin/ditto "$sourceApp" "$app"
[[ -z "$(find "$app" -type l -print -quit)" ]] || fail "Unexpected links in the preview."
policy verify-preview "$app"
check_version "$app"
reader="$app/Contents/XPCServices/MWArchiveReader.xpc"
helper="$app/Contents/Helpers/MWSelectiveBackup"
/usr/bin/codesign --verify --strict '-R=identifier "org.macWhatsApp.native.ArchiveReader"' "$reader"
if [[ -e "$helper" ]]; then
    /usr/bin/codesign --verify --strict '-R=identifier "org.macWhatsApp.native.backup"' "$helper"
fi
echo "Checking whether two builds can use the same local signing identity."
policy check
echo "Signing macWhatsApp $version build $number locally."
if [[ -e "$helper" ]]; then
    /usr/bin/codesign --force --sign "$identity" --identifier org.macWhatsApp.native.backup "$helper"
fi
policy seal "$app"
policy verify "$app"
check_session "$app"
mkdir -p "$(dirname "$dest")"
[[ ! -e "$dest" ]] || fail "A build already exists at $dest."
mv "$app" "$dest"
show_signed
