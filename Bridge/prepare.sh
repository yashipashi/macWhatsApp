#!/bin/bash
# Stage a private copy. Never touch an existing ZapFast installation or workspace.
set -euo pipefail
cd "$(dirname "$0")/.."
archive=Vendor/zapfast-5898fb8.zip
echo "e00b272fcd61298a67112ab52b4c247341dee261f8b726601b9d0d0726c66c2d  $archive" | shasum -a 256 -c -
mkdir -p build
dst=build/zapfast-main
if [[ ! -f "$dst/.prepared-5898fb8-v1" ]]; then
    unzip -qo "$archive" -d build
    sed -i '' -e '/^\[lib\]$/a\
crate-type = ["cdylib", "rlib"]
' -e 's/^panic = "abort"/panic = "unwind"/' "$dst/Cargo.toml"
    sed -i '' 's/rocks\.zapfast\.ZapFast/org.macWhatsApp.native.archive/g' "$dst/src/archive/encryption.rs"
    printf '\nmod mac_bridge;\n' >> "$dst/src/lib.rs"
    touch "$dst/.prepared-5898fb8-v1"
fi
if ! grep -q '^mod mac_waker;' "$dst/src/lib.rs"; then
    sed -i '' 's/^pub use fastframe_shell::Waker;$/pub use crate::mac_waker::Waker;/' "$dst/src/backend.rs"
    printf '\nmod mac_waker;\n' >> "$dst/src/lib.rs"
fi
grep -q '^pub use crate::mac_waker::Waker;' "$dst/src/backend.rs"
if ! cmp -s Bridge/mac_waker.rs "$dst/src/mac_waker.rs"; then cp Bridge/mac_waker.rs "$dst/src/mac_waker.rs"; fi
if ! cmp -s Bridge/mac_bridge.rs "$dst/src/mac_bridge.rs"; then cp Bridge/mac_bridge.rs "$dst/src/mac_bridge.rs"; fi
grep -q 'org.macWhatsApp.native.archive' "$dst/src/archive/encryption.rs"
grep -q 'crate-type = .*cdylib' "$dst/Cargo.toml"
# Share the pinned implementation of message markers, reaction and quote
# annotations, author choice and local timestamps with the AppKit client.
if ! grep -q '^mod mac_copy;' "$dst/src/lib.rs"; then
    sed -i '' 's/^fn message_copy_row(/pub(crate) fn message_copy_row(/' "$dst/src/ui/conversation.rs"
    printf '\nmod mac_copy;\n' >> "$dst/src/lib.rs"
fi
grep -q '^pub(crate) fn message_copy_row(' "$dst/src/ui/conversation.rs"
if ! cmp -s Bridge/mac_copy.rs "$dst/src/mac_copy.rs"; then cp Bridge/mac_copy.rs "$dst/src/mac_copy.rs"; fi
if ! grep -q '^mod mac_desktop;' "$dst/src/lib.rs"; then printf '\nmod mac_desktop;\n' >> "$dst/src/lib.rs"; fi
if ! cmp -s Bridge/mac_desktop.rs "$dst/src/mac_desktop.rs"; then cp Bridge/mac_desktop.rs "$dst/src/"; fi
version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
if ! grep -Fxq "\"$version\"" "$dst/src/mac_version.rs" 2>/dev/null; then printf '"%s"\n' "$version" > "$dst/src/mac_version.rs"; fi
if ! grep -q '^mod mac_animated;' "$dst/src/animation.rs"; then
    printf '\n#[path = "mac_animated.rs"]\nmod mac_animated;\n' >> "$dst/src/animation.rs"
fi
if ! cmp -s Bridge/mac_animated.rs "$dst/src/mac_animated.rs"; then cp Bridge/mac_animated.rs "$dst/src/"; fi
python3 Bridge/phone_stage.py
if ! cmp -s Bridge/mac_history.rs "$dst/src/archive/mac_history.rs"; then cp Bridge/mac_history.rs "$dst/src/archive/"; fi
if ! cmp -s Bridge/mac_phone.rs "$dst/src/backend/worker/mac_phone.rs"; then cp Bridge/mac_phone.rs "$dst/src/backend/worker/"; fi
if ! grep -q '^mod mac_archive;' "$dst/src/lib.rs"; then printf '\nmod mac_archive;\n' >> "$dst/src/lib.rs"; fi
if ! cmp -s Bridge/mac_archive.rs "$dst/src/mac_archive.rs"; then cp Bridge/mac_archive.rs "$dst/src/"; fi
python3 - <<'PY'
from pathlib import Path
path = Path("build/zapfast-main/src/archive/encryption.rs")
source = path.read_text()
needle = "    fs::create_dir_all(parent)?;\n    let store = platform_store()?;"
hook = """    fs::create_dir_all(parent)?;
    if let Some(reader) = crate::mac_archive::reader() {
        if !plaintext(path)? {
            return crate::mac_archive::existing_key(reader, &identity_for(parent)?);
        }
    }
    let store = platform_store()?;"""
if source.count(hook) != 1:
    if source.count(needle) != 1:
        raise SystemExit("Unexpected encryption.rs for the macOS archive reader")
    path.write_text(source.replace(needle, hook))
PY
