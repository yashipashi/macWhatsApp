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
identity=$(policy identity)
[[ "$identity" != - ]] || fail "Configure a local signing identity before signing the preview."
[[ -d "$sourceApp" && ! -L "$sourceApp" ]] || fail "Build the preview first."
[[ ! -L "$(dirname "$dest")" && ! -L "$dest" ]] || fail "Unexpected signing destination."
[[ ! -e "$dest" ]] || {
    policy verify "$dest"
    check_session "$dest"
    echo "A signed build already exists at $PWD/$dest"
    exit 0
}
tmp=$(mktemp -d build/sign-preview.XXXXXXXX)
trap 'rm -rf "$tmp"' EXIT
app="$tmp/macWhatsApp.app"
/usr/bin/ditto "$sourceApp" "$app"
[[ -z "$(find "$app" -type l -print -quit)" ]] || fail "Unexpected links in the preview."
policy verify-preview "$app"
[[ "$(/usr/bin/plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")" == "$number" &&
   "$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" == "$version" ]] || fail "The preview version changed."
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
policy verify "$dest"
check_session "$dest"
echo "Verified the signed app at $PWD/$dest"
echo "After finishing calls and saving attachments, quit the preview with Command-Q and open this signed copy."
/usr/bin/open -R "$dest"
