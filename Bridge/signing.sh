#!/bin/bash
# Live builds remember only a public certificate fingerprint in this checkout.
# Keep the private signing key in Keychain. Never read the archive credential.
set -euo pipefail
cd "$(dirname "$0")/.."
config=.signing-identity
local_name="macWhatsApp Local Development"
fail() { echo "$*" >&2; exit 1; }

check_fingerprint() {
    [[ $1 =~ ^[0-9A-Fa-f]{40}$ ]] || fail "Invalid signing certificate fingerprint. Run make configure-signing."
}

live_identity() {
    if [[ ! -e "$config" && ! -L "$config" ]]; then
        echo "No signer configured. This ad hoc build may prompt Keychain again. Run make configure-signing to pin a certificate." >&2
        echo -
        return
    fi
    [[ -f "$config" && ! -L "$config" && -r "$config" ]] || fail "Cannot read the local signing identity."
    local fingerprint
    fingerprint=$(cat "$config")
    check_fingerprint "$fingerprint"
    echo "$fingerprint"
}

requirement() {
    /usr/bin/codesign -d -r- "$1" | sed -n -E 's/^(# )?designated => //p'
}

# A stable designated requirement alone does not test the login Keychain.
# Inspect the signature only. Never request, read or modify the archive item.
report_signing() {
    local info team
    info=$(/usr/bin/codesign -dvvv "$1" 2>&1) || fail "Could not inspect the signature."
    team=$(printf '%s\n' "$info" | sed -n 's/^TeamIdentifier=//p')
    if [[ -d "$1/Contents/XPCServices/MWArchiveReader.xpc" ]] && [[ "$(plutil -extract MWArchiveClient raw "$1/Contents/Info.plist" 2>/dev/null)" == v2 ]]; then
        echo "Signed archive reader enabled. A new reader may need its own Keychain approval." >&2
    elif [[ -z "$team" || "$team" == "not set" ]]; then
        echo "No Apple Team ID. Keychain may ask again when the executable changes, even with the same local certificate." >&2
    else
        echo "The signature includes a Team ID. The signing check does not test access to the archive." >&2
    fi
}

check_signature() {
    local path=$1 fingerprint=$2 bundle_id=$3 rule
    rule="identifier \"$bundle_id\""
    if [[ $fingerprint != - ]]; then
        check_fingerprint "$fingerprint"
        rule="$rule and certificate leaf = H\"$fingerprint\""
    fi
    /usr/bin/codesign --verify --strict --deep "-R=$rule" "$path" || return 1
    if [[ $fingerprint != - ]]; then
        local dr
        dr=$(requirement "$path")
        [[ -n $dr && $dr != *cdhash* ]] || fail "The app lacks a stable designated requirement."
    fi
}

# Use two different Mach-O executables with a separate probe ID. They are
# never launched. Check that the second build satisfies the first's rule.
probe() (
    set -euo pipefail
    local fingerprint=$1 tmp version dr next probe_id=org.macWhatsApp.signing-probe
    check_fingerprint "$fingerprint"
    mkdir -p build
    tmp=$(mktemp -d build/signing-probe.XXXXXXXX)
    trap 'rm -rf "$tmp"' EXIT
    for version in 1 2; do
        printf 'int main(void) { return %s; }\n' "$version" | xcrun clang -x c - -o "$tmp/v$version"
        /usr/bin/codesign --force --sign "$fingerprint" --identifier "$probe_id" "$tmp/v$version"
        check_signature "$tmp/v$version" "$fingerprint" "$probe_id"
    done
    dr=$(requirement "$tmp/v1")
    next=$(requirement "$tmp/v2")
    [[ "$dr" == "$next" ]] || fail "Signing identity changed between builds."
    /usr/bin/codesign --verify --strict "-R=$dr" "$tmp/v2"
    echo "Two different executables verified with the same signing requirement."
)

configure() (
    set -euo pipefail
    umask 077
    local fingerprint=${MW_SIGN_IDENTITY:-} tmp
    if [[ -z $fingerprint ]]; then
        # A self-signed identity may not be listed under Apple-trusted identities.
        fingerprint=$(/usr/bin/security find-identity -p codesigning |
            awk -F '"' -v name="$local_name" '$2==name {split($1,a," "); print a[2]}' | sort -u)
        [[ -n $fingerprint ]] || fail "Create a Code Signing identity called '$local_name' in Keychain Access, or pass MW_SIGN_IDENTITY with the certificate fingerprint."
        [[ $fingerprint != *$'\n'* ]] || fail "Multiple matching signing identities. Set MW_SIGN_IDENTITY to the intended certificate fingerprint."
    fi
    check_fingerprint "$fingerprint"
    probe "$fingerprint"
    [[ ! -d $config && ! -L $config ]] || fail "Unexpected signing configuration path."
    tmp=$(mktemp .signing-identity.XXXXXXXX)
    trap 'rm -f "$tmp"' EXIT
    printf '%s\n' "$fingerprint" > "$tmp"
    mv -f "$tmp" "$config"
    echo "Live builds will use this certificate. Run make app verify-live to build."
)

reader_id=org.macWhatsApp.native.ArchiveReader
reader_path=Contents/XPCServices/MWArchiveReader.xpc
check_reader_session() {
    local plist="$1/Contents/Info.plist"
    [[ "$(plutil -extract XPCService.JoinExistingSession raw -expect bool "$plist" 2>/dev/null)" == true ]] ||
        fail "The archive reader must join the app's login session."
}

# Signing the outer bundle again must not re-sign its stable reader. Cache by
# the complete ad hoc service input and signing identity, excluding app version.
# Validate any cached copy against the pin before reuse. Never rely on its path.
seal() (
    local app=$1 signer reader digest cached tmp
    signer=$(live_identity)
    [[ "$signer" != - ]] || fail "A pinned signer is required."
    reader="$app/$reader_path"
    [[ -d "$reader" && ! -L "$reader" ]] || fail "Missing archive reader."
    check_reader_session "$reader"
    check_signature "$reader" - "$reader_id"
    digest=$(cd "$reader" && shasum -a 256 Contents/{Info.plist,MacOS/MWArchiveReader,_CodeSignature/CodeResources} | shasum -a 256 | cut -d' ' -f1)
    [[ "$digest" =~ ^[a-f0-9]{64}$ ]] || fail "Unexpected reader contents."
    umask 077
    cached="build/reader-$signer-$digest.xpc"
    tmp=$(mktemp -d build/reader-sign.XXXXXXXX)
    trap 'rm -rf "$tmp"' EXIT
    if [[ -e "$cached" || -L "$cached" ]]; then
        [[ -d "$cached" && ! -L "$cached" && -z "$(find "$cached" -type l -print -quit)" ]] || fail "Unsafe reader cache."
        /usr/bin/ditto "$cached" "$tmp/reader.xpc"
        check_signature "$tmp/reader.xpc" "$signer" "$reader_id"
        cmp "$reader/Contents/Info.plist" "$tmp/reader.xpc/Contents/Info.plist"
        # Different signature sizes change the Mach-O link-edit allocation.
        # Canonicalize BOTH disposable copies. Never re-sign the reused service.
        cp "$reader/Contents/MacOS/MWArchiveReader" "$tmp/current"
        cp "$tmp/reader.xpc/Contents/MacOS/MWArchiveReader" "$tmp/prior"
        for binary in "$tmp/current" "$tmp/prior"; do
            /usr/bin/codesign --remove-signature "$binary"
            /usr/bin/codesign --sign - --identifier org.macWhatsApp.compare --timestamp=none "$binary"
        done
        cmp "$tmp/current" "$tmp/prior"
        mv "$reader" "$tmp/unsigned.xpc"
        mv "$tmp/reader.xpc" "$reader"
        echo "Reusing the verified archive reader."
    else
        /usr/bin/codesign --force --options runtime --timestamp=none --sign "$signer" "$reader"
        check_signature "$reader" "$signer" "$reader_id"
        /usr/bin/ditto "$reader" "$tmp/reader.xpc"
        mv "$tmp/reader.xpc" "$cached"
    fi
    /usr/bin/plutil -insert MWArchiveClient -string v2 "$app/Contents/Info.plist"
    /usr/bin/codesign --force --options runtime --entitlements Resources/Runtime.entitlements --sign "$signer" "$app"
)

case ${1:-} in
    seal) seal "$2" ;;
    configure) configure ;;
    check)
        signer=$(live_identity)
        if [[ $signer != - ]]; then
            probe "$signer"
        fi ;;
    identity) live_identity ;;
    report) report_signing "$2" ;;
    verify-preview)
        check_signature "$2" - org.macWhatsApp.native
        if [[ -d "$2" ]]; then check_reader_session "$2/$reader_path"; fi
        /usr/bin/codesign -dv "$2" 2>&1 | grep -Fx 'Signature=adhoc' >/dev/null ||
            fail "Expected an ad hoc preview signature." ;;
    verify)
        signer=$(live_identity)
        check_signature "$2" "$signer" org.macWhatsApp.native
        if [[ $signer != - ]]; then
            if [[ -d "$2/$reader_path" ]]; then
                check_reader_session "$2/$reader_path"
                check_signature "$2/$reader_path" "$signer" "$reader_id"
                [[ "$(plutil -extract MWArchiveClient raw "$2/Contents/Info.plist")" == v2 ]] || fail "Reader disabled."
                for part in "$2" "$2/$reader_path"; do
                    /usr/bin/codesign -dvvv "$part" 2>&1 | grep -F '(runtime)' >/dev/null || fail "Missing hardened runtime."
                done
            else
                check_signature "$2/Contents/Frameworks/libzapfast.dylib" "$signer" org.macWhatsApp.native.zapfast
            fi
            helper="$2/Contents/Helpers/MWSelectiveBackup"
            if [[ -e $helper ]]; then
                check_signature "$helper" "$signer" org.macWhatsApp.native.backup
            fi
        fi
        report_signing "$2" ;;
    *) fail "Usage: bash Bridge/signing.sh configure | check | identity | report APP | verify APP | verify-preview APP" ;;
esac
