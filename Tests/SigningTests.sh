#!/bin/bash
# Isolated build-policy checks. No private identity or live account required.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
tmp=$(mktemp -d build/policy-test.XXXXXXXX)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/Bridge"
cp Bridge/signing.sh "$tmp/Bridge/"
cp SignPreview.command "$tmp/"
mkdir "$tmp/Resources"
cp Resources/Info.plist "$tmp/Resources/"
(
    cd "$tmp"
    policy() { bash Bridge/signing.sh "$@"; }
    reject() {
        if "$@" >rejected.log 2>&1; then
            echo "Unexpected success for $*" >&2
            exit 1
        fi
    }
    [[ $(policy identity 2>warning.log) == - ]]
    grep -q 'ad hoc' warning.log
    printf 'int main(void) { return 0; }\n' | xcrun clang -x c - -o fixture
    /usr/bin/codesign --force --sign - --identifier org.macWhatsApp.native fixture
    policy verify fixture 2>signing.log
    grep -q "No Apple Team ID" signing.log
    policy report fixture 2>signing.log
    grep -q "Keychain may ask again" signing.log
    reject policy report missing-file
    /usr/bin/codesign --force --sign - --identifier org.macWhatsApp.offline fixture
    reject policy verify fixture
    reject policy verify-preview fixture
    /usr/bin/codesign --force --sign - --identifier org.macWhatsApp.native fixture
    for invalid in "" "-" "bad" '$(exit 1)' "1234"; do
        echo "$invalid" >.signing-identity
        reject policy identity
        reject policy verify fixture
    done
    expected=0000000000000000000000000000000000000000
    echo "$expected" >.signing-identity
    [[ $(policy identity) == "$expected" ]]
    reject policy verify fixture
    policy verify-preview fixture
    reject env MW_SIGN_IDENTITY=- bash Bridge/signing.sh configure
    [[ $(policy identity) == "$expected" ]]
    version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
    number=$(plutil -extract CFBundleVersion raw Resources/Info.plist)
    app=build/Preview-$version-$number/macWhatsApp.app
    signed=build/Signed-$version-$number/macWhatsApp.app
    mkdir -p "$app"/Contents/{MacOS,Frameworks,Resources}
    sed 's/__NAME__/macWhatsApp/g;s/__ID__/native/g' Resources/Info.plist >"$app/Contents/Info.plist"
    cp fixture "$app/Contents/MacOS/macWhatsApp"
    reader="$app/Contents/XPCServices/MWArchiveReader.xpc"
    mkdir -p "$reader/Contents/MacOS"
    cp ../../Helpers/ArchiveReader-Info.plist "$reader/Contents/Info.plist"
    cp fixture "$reader/Contents/MacOS/MWArchiveReader"
    /usr/bin/codesign --force --options runtime --sign - "$reader"
    echo original >"$app/Contents/Resources/fixture"
    /usr/bin/codesign --force --sign - "$app"
    policy verify-preview "$app"
    /usr/bin/plutil -remove XPCService.JoinExistingSession "$reader/Contents/Info.plist"
    /usr/bin/codesign --force --options runtime --sign - "$reader"
    /usr/bin/codesign --force --sign - "$app"
    reject policy verify-preview "$app"
    grep -q 'login session' rejected.log
    cp ../../Helpers/ArchiveReader-Info.plist "$reader/Contents/Info.plist"
    /usr/bin/codesign --force --options runtime --sign - "$reader"
    /usr/bin/codesign --force --sign - "$app"
    policy verify-preview "$app"
    echo "PASS validly signed previews with an isolated archive reader are rejected"
    mv .signing-identity pinned
    reject bash SignPreview.command
    grep -q "Configure a local signing identity" rejected.log
    mv pinned .signing-identity
    ln -s fixture "$app/Contents/Resources/link"
    reject bash SignPreview.command
    grep -q "Unexpected links" rejected.log
    rm "$app/Contents/Resources/link"
    echo changed >"$app/Contents/Resources/fixture"
    reject bash SignPreview.command
    ! grep -q 'Checking whether' rejected.log || exit 1
    echo original >"$app/Contents/Resources/fixture"
    policy verify-preview "$app"
    reject bash SignPreview.command
    grep -q 'Checking whether' rejected.log
    policy verify-preview "$app"
    [[ ! -e "$signed" && -z $(find build -name 'sign-preview.*' -print -quit) ]]
    echo "PASS signing a preview refuses missing pins, unexpected links, altered resources or absent identities and preserves the original"
    mkdir -p "$(dirname "$signed")"
    mv "$app" "$signed"
    reject bash SignPreview.command
    grep -q 'Signed archive reader required' rejected.log
    plutil -replace CFBundleVersion -string 0 "$signed/Contents/Info.plist"
    reject bash SignPreview.command
    grep -q 'does not match build' rejected.log
    plutil -replace CFBundleVersion -string "$number" "$signed/Contents/Info.plist"
    plutil -insert MWArchiveClient -string v2 "$signed/Contents/Info.plist"
    /usr/bin/codesign --force --options runtime --sign - "$signed"
    reject bash SignPreview.command
    ! grep -q 'Checking the signed reader' rejected.log || exit 1
    echo "PASS relaunch rejects stale versions, disabled readers and ad hoc copies before invoking the app"
    echo "PASS signing policy, bundle identifier, invalid pins, rejected ad hoc replacement and retained configuration"
)
