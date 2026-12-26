#!/bin/bash
# Compile a separate helper so missing Homebrew dylibs never prevent the
# main app starting or reading an existing backup. No device discovery here.
set -eu
for prefix in /opt/homebrew /usr/local; do
    if [[ -f "$prefix/include/libimobiledevice/mobilebackup2.h" && -f "$prefix/include/plist/plist.h" ]]; then
        if [[ "$1" == --test ]]; then
            xcrun clang $FLAGS -I"$prefix/include" Helpers/MWBackupSink.m Tests/PhoneTransportTests.m \
                -L"$prefix/lib" -limobiledevice-1.0 -lplist-2.0 -framework Foundation -o build/phone-transport-tests
            ./build/phone-transport-tests
            exit 0
        fi
        mkdir -p "$1/Helpers"
        output="$1/Helpers/MWSelectiveBackup"
        xcrun clang $FLAGS -I"$prefix/include" Helpers/MWBackup{Sink,Transport}.m \
            -L"$prefix/lib" -limobiledevice-1.0 -lplist-2.0 -framework Foundation -o "$output"
        /usr/bin/codesign --force --sign "${2:?missing signing identity}" --identifier org.macWhatsApp.native.backup "$output"
        codesign --verify --strict "$output"
        exit 0
    fi
done
echo "Homebrew libimobiledevice headers unavailable. Only Finder backup import will be built." >&2
