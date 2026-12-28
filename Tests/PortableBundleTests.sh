#!/bin/bash
# This is a structural test, not an Apple distribution assessment.
set -euo pipefail
app=${1:?Pass the standalone macWhatsApp.app path}
contents="$app/Contents"
executable="$contents/MacOS/macWhatsApp"
fail() { echo "$*" >&2; exit 1; }
[[ -x "$executable" && ! -L "$app" ]] || fail 'Missing standalone executable'
[[ "$(lipo -archs "$executable")" == arm64 ]] || fail 'Expected an Apple silicon executable'
for resource in ggml-small.bin ACKNOWLEDGEMENTS.txt THIRD-PARTY-NOTICES.md ZapFast-LICENSE OpenAI-Whisper-LICENSE whisper.cpp-LICENSE; do
    [[ -s "$contents/Resources/$resource" ]] || fail "Missing bundled resource: $resource"
done
[[ ! -e "$contents/Helpers" && ! -e "$contents/XPCServices" ]] || fail 'Unexpected nested helper or service'
[[ -z $(find "$contents" -type l -print -quit) ]] || fail 'Unexpected symlink'
[[ -z $(find "$contents" -type f ! -path "$executable" \( -perm -100 -o -perm -010 -o -perm -001 \) -print -quit) ]] ||
    fail 'Unexpected second executable'
if plutil -extract MWArchiveClient raw "$contents/Info.plist" >/dev/null 2>&1; then
    fail 'Standalone app must not request an external archive reader'
fi
loads=$(otool -L "$executable" | sed '1d')
[[ -n "$loads" ]] || fail 'Could not inspect dynamic libraries'
while read -r path rest; do
    case "$path" in
        /System/Library/*|/usr/lib/*) ;;
        *) fail "External library in standalone app: $path" ;;
    esac
done <<< "$loads"
codesign --verify --strict --deep '-R=identifier "org.macWhatsApp.native"' "$app"
info=$(codesign -dvv "$app" 2>&1)
grep -Eq '^CodeDirectory .*[(,]runtime[,)]' <<< "$info" || fail 'Hardened runtime required'
echo 'PASS standalone app has a valid local signature, one executable and only system libraries'
