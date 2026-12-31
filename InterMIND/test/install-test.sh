#!/bin/bash
set -euo pipefail

# Installs the built packages on this Mac and checks what a call app would see:
# the microphone appears without a restart, carries our names, passes audio at unity
# gain with its volume slider at 60%, and is gone after the uninstaller.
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

echo "==> Installed bundle"
codesign --verify --strict "$driver"
plutil -extract CFBundleIdentifier raw "$driver/Contents/Info.plist"
ls "$driver/Contents/Resources"

echo "==> Unity gain with the volume slider at 60%"
"$tool" loopback "$uid" 0.6

echo "==> Install again over itself (upgrade path)"
sudo installer -pkg "$installer" -target /
"$tool" wait "$uid" present 30
"$tool" check "$uid" InterMIND InterMIND 2 2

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

echo "==> All checks passed"
