#!/bin/zsh
# Builds the Developer ID signed Release app (same as the shared package) and installs it as the only copy.
set -e
setopt pipefail  # a failed build must stop here, not reinstall an old one
ROOT=${0:A:h:h}
cd "$ROOT"
# The project ships with no team; then it comes from your Developer ID certificate.
TEAM=${ANTENNA_TEAM:-$(grep -m1 -E "DEVELOPMENT_TEAM = [A-Z0-9]+;" Antenna.xcodeproj/project.pbxproj | sed -E 's/.*= ([A-Z0-9]+);/\1/')}
[[ -n "$TEAM" ]] || TEAM=$(security find-identity -v -p codesigning | grep -m1 "Developer ID Application" | sed -E 's/.*\(([A-Z0-9]{10})\)".*/\1/')
xcodebuild -project Antenna.xcodeproj -scheme Antenna -configuration Release \
  -derivedDataPath .build/dd-dist -clonedSourcePackagesDirPath .build/spm \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application" \
  DEVELOPMENT_TEAM=$TEAM \
  ENABLE_HARDENED_RUNTIME=YES CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO OTHER_CODE_SIGN_FLAGS=--timestamp build \
  | grep -E "error:|BUILD (SUCCEEDED|FAILED)"
osascript -e 'tell application "Antenna IPTV" to quit' 2>/dev/null || true
sleep 1
rm -rf "/Applications/Antenna IPTV.app"
ditto ".build/dd-dist/Build/Products/Release/Antenna IPTV.app" "/Applications/Antenna IPTV.app"
# Build products must not show up in Launchpad or Spotlight next to the installed app.
LSR=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
for app in .build/*/Build/Products/*/*.app(N) ~/Library/Developer/Xcode/DerivedData/Antenna-*/Build/Products/*/*.app(N); do
  "$LSR" -u "$app" 2>/dev/null || true
done
"$LSR" -f "/Applications/Antenna IPTV.app"
# Launchpad must show one Antenna only: drop any other copy the Mac still knows about.
"$LSR" -dump 2>/dev/null | sed -nE 's/^path: +(.*Antenna IPTV[^/]*\.app) \(0x[0-9a-f]+\)$/\1/p' | sort -u | while read -r other; do
  [[ "$other" == "/Applications/Antenna IPTV.app" ]] || { "$LSR" -u "$other" 2>/dev/null || true; echo "Unregistered extra copy: $other"; }
done
COUNT=$("$LSR" -dump 2>/dev/null | grep -cE "^path: .*Antenna IPTV[^/]*\.app " || true)
[[ "$COUNT" -le 1 ]] || echo "Warning: $COUNT Antenna copies still registered"
echo "Installed /Applications/Antenna IPTV.app"
