#!/bin/bash
set -euo pipefail

# Builds the InterMIND Microphone driver and its installer packages.
#
# The driver is BlackHole (https://github.com/ExistentialAudio/BlackHole) built with
# other names and identifiers. BlackHole's source files are not edited: everything that
# differs is passed to the compiler below or applied to the built bundle.
#
# Run from the repository root:
#
#   ./InterMIND/build.sh
#
# Environment (all optional):
#   SIGN_APP          codesign identity for the driver bundle, e.g.
#                     "Developer ID Application: Example OÜ (TEAMID)". Unset: ad-hoc signature.
#   SIGN_INSTALLER    productsign identity for the packages, e.g.
#                     "Developer ID Installer: Example OÜ (TEAMID)". Unset: unsigned packages.
#   SIGN_KEYCHAIN     keychain that holds the identities (CI). Unset: default search list.
#   NOTARY_PROFILE    notarytool keychain profile, or the three below
#   NOTARY_APPLE_ID, NOTARY_TEAM_ID, NOTARY_PASSWORD
#                     With SIGN_APP the driver is notarized and its ticket stapled into the
#                     bundle; with SIGN_INSTALLER the packages are notarized and stapled too.
#   OUT               output directory, default ./dist

driverName="InterMIND"
bundleID="com.intermind.microphone"
uninstallerID="com.intermind.microphone.uninstaller"
sourceURL="https://github.com/jilarganti/intermind-microphone"

# CoreFoundation registers CFPlugIn factories globally by UUID, so ours must differ from
# upstream's and from every other BlackHole build installed next to it. Fixed, not
# generated, so the same commit always produces the same bundle.
upstreamFactoryUUID="e395c745-4eea-4d94-bb92-46224221047c"
factoryUUID="f1458749-4788-4903-a252-4bcca7f350b2"

if [ ! -d BlackHole.xcodeproj ] || [ ! -d InterMIND ]; then
    echo "Run this script from the repository root: ./InterMIND/build.sh" >&2
    exit 1
fi

# InterMIND/VERSION = the BlackHole tag this build is based on + our revision of the build
# recipe: 0.7.3.2 is BlackHole v0.7.3, our second build. macOS Installer compares it to tell
# an upgrade from a reinstall. (The VERSION file in the repository root is upstream's and
# lags behind upstream's own tags.)
version=$(tr -d '[:space:]' < InterMIND/VERSION)
upstreamVersion="${version%.*}"

out="${OUT:-dist}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
rm -rf "$out"
mkdir -p "$out"

keychainArgs=()
if [ -n "${SIGN_KEYCHAIN:-}" ]; then
    keychainArgs=(--keychain "$SIGN_KEYCHAIN")
fi

notaryArgs=()
if [ -n "${NOTARY_PROFILE:-}" ]; then
    notaryArgs=(--keychain-profile "$NOTARY_PROFILE")
elif [ -n "${NOTARY_APPLE_ID:-}" ] && [ -n "${NOTARY_TEAM_ID:-}" ] && [ -n "${NOTARY_PASSWORD:-}" ]; then
    notaryArgs=(--apple-id "$NOTARY_APPLE_ID" --team-id "$NOTARY_TEAM_ID" --password "$NOTARY_PASSWORD")
fi
notarizedParts=""

# Sends a file to Apple's notary service and stops the build unless it is accepted.
notarize() {
    local file="$1" status submission
    echo "==> Notarizing $(basename "$file")"
    xcrun notarytool submit "$file" "${notaryArgs[@]}" --wait --output-format json > "$work/notary.json"
    cat "$work/notary.json"; echo
    status=$(plutil -extract status raw "$work/notary.json" 2>/dev/null || true)
    if [ "$status" != "Accepted" ]; then
        submission=$(plutil -extract id raw "$work/notary.json" 2>/dev/null || true)
        if [ -n "$submission" ]; then
            xcrun notarytool log "$submission" "${notaryArgs[@]}" || true
        fi
        echo "Notarization was not accepted for $(basename "$file")" >&2
        exit 1
    fi
}

echo "==> Building $driverName.driver $version (BlackHole $upstreamVersion)"

# kDriver_Name and kDevice_Name both: with the name format off, upstream's default device
# name is the driver name plus a trailing space.
# kEnableVolumeControl=false: the device passes audio at unity gain whatever its volume
# slider says. A virtual microphone left at 60% loses 26 dB with nobody noticing.
xcodebuild \
    -project BlackHole.xcodeproj \
    -configuration Release \
    -target BlackHole \
    CONFIGURATION_BUILD_DIR="$work/build" \
    SYMROOT="$work/sym" \
    OBJROOT="$work/obj" \
    PRODUCT_NAME="$driverName" \
    PRODUCT_BUNDLE_IDENTIFIER="$bundleID" \
    MARKETING_VERSION="$version" \
    CODE_SIGN_IDENTITY="" \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGNING_ALLOWED=NO \
    GCC_PREPROCESSOR_DEFINITIONS='$GCC_PREPROCESSOR_DEFINITIONS kNumber_Of_Channels=2 kHas_Driver_Name_Format=false kEnableVolumeControl=false kPlugIn_BundleID=\"'$bundleID'\" kDriver_Name=\"'$driverName'\" kDevice_Name=\"'$driverName'\" kManufacturer_Name=\"'$driverName'\" kPlugIn_Icon=\"'$driverName'.icns\"' \
    > "$work/xcodebuild.log" 2>&1 || { tail -n 60 "$work/xcodebuild.log" >&2; exit 1; }

driver="$work/build/$driverName.driver"
plist="$driver/Contents/Info.plist"
binary="$driver/Contents/MacOS/$driverName"

# Our factory UUID in place of upstream's (two places: the factory and the type's list).
plutil -convert xml1 "$plist"
sed -i '' "s/$upstreamFactoryUUID/$factoryUUID/g" "$plist"
if grep -q "$upstreamFactoryUUID" "$plist" || [ "$(grep -c "$factoryUUID" "$plist")" != "2" ]; then
    echo "Factory UUID was not replaced in Info.plist" >&2
    exit 1
fi

# Our icon in place of upstream's (kPlugIn_Icon above names it).
rm -f "$driver/Contents/Resources/BlackHole.icns"
cp "InterMIND/$driverName.icns" "$driver/Contents/Resources/$driverName.icns"

# From BlackHole 0.7.1 the driver looks itself up by kPlugIn_BundleID; a mismatch with
# CFBundleIdentifier crashes coreaudiod. Device UIDs derive from kDriver_Name: a lost
# escape in the defines would silently change them and cost people their saved choice
# of microphone in every call app.
builtID=$(plutil -extract CFBundleIdentifier raw "$plist")
strings -a "$binary" > "$work/strings.txt"
for expected in "$bundleID" "${driverName}_UID" "$driverName.icns"; do
    if ! grep -qx "$expected" "$work/strings.txt"; then
        echo "Expected the string '$expected' in the driver binary" >&2
        exit 1
    fi
done
if [ "$builtID" != "$bundleID" ]; then
    echo "CFBundleIdentifier is '$builtID', expected '$bundleID'" >&2
    exit 1
fi
archs=$(lipo -archs "$binary")
if [ "$archs" != "x86_64 arm64" ] && [ "$archs" != "arm64 x86_64" ]; then
    echo "Expected a universal binary, got: $archs" >&2
    exit 1
fi

# ${array[@]+...}: macOS ships bash 3.2, where an empty array under `set -u` is an error.
if [ -n "${SIGN_APP:-}" ]; then
    codesign --force --options runtime --timestamp ${keychainArgs[@]+"${keychainArgs[@]}"} --sign "$SIGN_APP" "$driver"
    codesign --verify --strict "$driver"
    if [ ${#notaryArgs[@]} -gt 0 ]; then
        # The ticket goes into the bundle, so the installed driver carries it whatever
        # way it got to the Mac: this package, a copy by hand, a management tool.
        ditto -c -k --keepParent "$driver" "$work/$driverName.driver.zip"
        notarize "$work/$driverName.driver.zip"
        xcrun stapler staple "$driver"
        notarizedParts="the driver"
    fi
else
    codesign --force --sign - "$driver"
fi
codesign --verify --strict "$driver"

echo "==> Packaging"

# The driver package. Not relocatable: Installer must put the driver into
# /Library/Audio/Plug-Ins/HAL and never next to another copy with the same identifier
# (a build folder, for one). Not version-checked: the package that is run is the one
# that ends up installed, older over newer too.
mkdir -p "$work/root" "$work/packages" "$work/resources"
cp -R "$driver" "$work/root/"
cat > "$work/component.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<array>
	<dict>
		<key>RootRelativeBundlePath</key>
		<string>$driverName.driver</string>
		<key>BundleIsRelocatable</key>
		<false/>
		<key>BundleIsVersionChecked</key>
		<false/>
		<key>BundleOverwriteAction</key>
		<string>upgrade</string>
	</dict>
</array>
</plist>
EOF
chmod 755 InterMIND/scripts/preinstall InterMIND/scripts/postinstall InterMIND/uninstaller-scripts/postinstall
pkgbuild \
    --root "$work/root" \
    --component-plist "$work/component.plist" \
    --identifier "$bundleID" \
    --version "$version" \
    --scripts InterMIND/scripts \
    --install-location /Library/Audio/Plug-Ins/HAL \
    "$work/packages/driver.pkg" > /dev/null

# The installer people open: licence, source link, then the driver package.
cp LICENSE "$work/resources/LICENSE"
for page in welcome conclusion; do
    sed -e "s|__VERSION__|$version|g" -e "s|__UPSTREAM_VERSION__|$upstreamVersion|g" -e "s|__SOURCE_URL__|$sourceURL|g" \
        "InterMIND/installer/$page.html" > "$work/resources/$page.html"
done
sed -e "s|__VERSION__|$version|g" InterMIND/installer/distribution.xml > "$work/distribution.xml"

installer="$out/InterMIND-Microphone-$version.pkg"
uninstaller="$out/InterMIND-Microphone-Uninstaller-$version.pkg"

productbuild \
    --distribution "$work/distribution.xml" \
    --resources "$work/resources" \
    --package-path "$work/packages" \
    "$work/installer-unsigned.pkg" > /dev/null

pkgbuild \
    --nopayload \
    --identifier "$uninstallerID" \
    --version "$version" \
    --scripts InterMIND/uninstaller-scripts \
    "$work/uninstaller-unsigned.pkg" > /dev/null

if [ -n "${SIGN_INSTALLER:-}" ]; then
    productsign --timestamp ${keychainArgs[@]+"${keychainArgs[@]}"} --sign "$SIGN_INSTALLER" "$work/installer-unsigned.pkg" "$installer"
    productsign --timestamp ${keychainArgs[@]+"${keychainArgs[@]}"} --sign "$SIGN_INSTALLER" "$work/uninstaller-unsigned.pkg" "$uninstaller"
    if [ ${#notaryArgs[@]} -gt 0 ]; then
        for package in "$installer" "$uninstaller"; do
            notarize "$package"
            xcrun stapler staple "$package"
        done
        notarizedParts="${notarizedParts:+$notarizedParts and }both packages"
    fi
else
    cp "$work/installer-unsigned.pkg" "$installer"
    cp "$work/uninstaller-unsigned.pkg" "$uninstaller"
fi

echo "==> Driver signature: $([ -n "${SIGN_APP:-}" ] && echo "Developer ID" || echo "ad hoc"). Package signature: $([ -n "${SIGN_INSTALLER:-}" ] && echo "Developer ID" || echo "none"). Notarized: ${notarizedParts:-nothing}."

( cd "$out" && shasum -a 256 ./*.pkg > SHA256SUMS )

echo "==> Done"
ls -l "$out"
