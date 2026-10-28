#!/bin/zsh
# Builds the iPhone app signed for registered devices and installs it on the connected iPhone over the cable.
# Uses ideviceinstaller (brew install ideviceinstaller) because Xcode 26.6 can't mount iOS 27's developer disk image.
set -e
setopt pipefail  # a failed build must stop here, not install an old one
ROOT=${0:A:h:h}
cd "$ROOT"
# The newest Xcode on the Mac: the iPhone Duo only gives an app its whole inner screen when it's built with
# the iOS 27.1 SDK or later (Xcode 27). ANTENNA_XCODE=/path/to/Xcode.app picks one by hand.
if [[ -z "$DEVELOPER_DIR" ]]; then
  best=0
  for x in ${ANTENNA_XCODE:-} /Applications/Xcode*.app(N) ~/Downloads/Xcode*.app(N); do
    v=$(defaults read "$x/Contents/Info" CFBundleShortVersionString 2>/dev/null) || continue
    if (( ${v%%.*} > best )); then best=${v%%.*}; export DEVELOPER_DIR="$x/Contents/Developer"; fi
  done
  echo "Building with $(xcodebuild -version | head -1)"
fi
# The project ships with no team; then it comes from your signing certificate.
TEAM=${ANTENNA_TEAM:-$(grep -m1 -E "DEVELOPMENT_TEAM = [A-Z0-9]+;" Antenna.xcodeproj/project.pbxproj | sed -E 's/.*= ([A-Z0-9]+);/\1/')}
[[ -n "$TEAM" ]] || TEAM=$(security find-identity -v -p codesigning | grep -m1 "Developer ID Application" | sed -E 's/.*\(([A-Z0-9]{10})\)".*/\1/')
UDID=${1:-$(idevice_id -l | head -1)}
[[ -n "$UDID" ]] || { echo "No iPhone connected"; exit 1; }
xcodebuild -project Antenna.xcodeproj -scheme AntennaPhone -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath .build/dd-ios-device -clonedSourcePackagesDirPath .build/spm -allowProvisioningUpdates DEVELOPMENT_TEAM=$TEAM build \
  | grep -E "error|BUILD (SUCCEEDED|FAILED)"
APP=".build/dd-ios-device/Build/Products/Release-iphoneos/Antenna IPTV Phone.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Info.plist")
# Signed for this phone only; kept out of Release/, where the shareable unsigned IPA lives.
IPA=".build/Antenna-IPTV-iPhone-$VERSION-device.ipa"
rm -rf .build/ipa "$IPA"; mkdir -p .build/ipa/Payload
ditto "$APP" ".build/ipa/Payload/Antenna IPTV Phone.app"
(cd .build/ipa && zip -qry "../../$IPA" Payload)
rm -rf .build/ipa
ideviceinstaller -u "$UDID" install "$IPA" | tail -1
