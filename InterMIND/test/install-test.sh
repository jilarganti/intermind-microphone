#!/bin/bash
set -euo pipefail

# Installs the built packages on this Mac and checks what a call app would see:
# the microphone appears without a restart, carries our names, passes audio at unity
# gain with its volume slider at 60%, and is gone after the uninstaller. The microphone
# and speakers the system used before stay the system's choice at every step.
#
# It installs a system audio driver and restarts the audio service: sound in running
# apps drops for a moment. Meant for a clean CI machine; needs sudo.
#
#   ./InterMIND/build.sh && ./InterMIND/test/install-test.sh

out="${OUT:-dist}"
uid="InterMIND_UID"
driver="/Library/Audio/Plug-Ins/HAL/InterMIND.driver"

installer=$(ls "$out"/InterMIND-Microphone-[0-9]*.pkg)
uninstaller=$(ls "$out"/InterMIND-Microphone-Uninstaller-*.pkg)

tool="${AUDIODEVICE:-}"
if [ -z "$tool" ]; then
    tool=$(mktemp -d)/audiodevice
    swiftc -O -swift-version 5 InterMIND/test/audiodevice.swift -o "$tool"
fi

echo "==> Before: system uptime and audio devices"
uptime
"$tool" list
if "$tool" wait "$uid" absent 0 > /dev/null 2>&1; then :; else
    echo "The microphone is already installed on this Mac: the test needs a clean one" >&2
    exit 1
fi
bootBefore=$(sysctl -n kern.boottime)
defaultsBefore=$("$tool" defaults)
echo "default devices: $defaultsBefore"

# What the system must keep: each role that had a device of its own. A Mac with no sound
# hardware at all (some CI machines) reports the placeholder "Null Audio Device"; macOS
# leaves it for any device that appears, and there is nothing to keep in that role.
keptBefore=$(printf '%s\n' "$defaultsBefore" | sed 's/ | /\
/g' | grep -v -e '=none$' -e '=NullAudioDevice_UID$' || true)
if [ -z "$keptBefore" ]; then
    echo "this machine has no sound device of its own: the default-device check has nothing to compare"
fi

# The audio service restarts during an install, so the answer is read for up to 15 s.
sameDefaults() {
    [ -n "$keptBefore" ] || return 0
    local now="" role same i
    for i in $(seq 1 50); do
        now=$("$tool" defaults)
        same=1
        while IFS= read -r role; do
            case " | $now | " in
                *" | $role | "*) ;;
                *) same=0 ;;
            esac
        done <<< "$keptBefore"
        if [ "$same" = 1 ]; then
            echo "default devices $1: unchanged"
            return 0
        fi
        sleep 0.3
    done
    echo "The system's default devices changed $1: were '$defaultsBefore', now '$now'" >&2
    exit 1
}

# A package a person downloads carries the quarantine mark; one built here does not.
# The test installs the files as a browser would have left them.
stamp=$(printf '%x' "$(date +%s)")
for file in "$installer" "$uninstaller"; do
    xattr -w com.apple.quarantine "0083;$stamp;Chrome;" "$file"
done
echo "quarantine mark on the installer: $(xattr -p com.apple.quarantine "$installer")"

echo "==> Install"
sudo installer -pkg "$installer" -target /
test -d "$driver"
pkgutil --pkg-info com.intermind.microphone

echo "==> The microphone appears without a restart"
"$tool" wait "$uid" present 30
"$tool" check "$uid" InterMIND InterMIND 2 2
if [ "$(sysctl -n kern.boottime)" != "$bootBefore" ]; then
    echo "The machine restarted during the install" >&2
    exit 1
fi
sameDefaults "after the install"

echo "==> Installed bundle"
if xattr -p com.apple.quarantine "$driver" > /dev/null 2>&1; then
    echo "The installed driver carries the quarantine mark of its package" >&2
    exit 1
fi
codesign --verify --strict "$driver"
plutil -extract CFBundleIdentifier raw "$driver/Contents/Info.plist"
ls "$driver/Contents/Resources"

echo "==> Unity gain with the volume slider at 60%"
"$tool" loopback "$uid" 0.6
sameDefaults "after audio went through the microphone"

echo "==> Install again over itself (upgrade path)"
sudo installer -pkg "$installer" -target /
"$tool" wait "$uid" present 30
"$tool" check "$uid" InterMIND InterMIND 2 2
sameDefaults "after the second install"

echo "==> Uninstall"
sudo installer -pkg "$uninstaller" -target /
"$tool" wait "$uid" absent 30
if [ -e "$driver" ]; then
    echo "The driver is still on disk after the uninstaller" >&2
    exit 1
fi
if pkgutil --pkg-info com.intermind.microphone > /dev/null 2>&1; then
    echo "The install receipt is still there after the uninstaller" >&2
    exit 1
fi
sameDefaults "after the uninstaller"

echo "==> All checks passed"
