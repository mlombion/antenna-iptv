#!/bin/zsh
# Builds Antenna Home and installs it on a TV as the home screen.
# Usage: TVHome/install.sh <tv-ip>
# First time on a Google TV, the setup wizard and Google's home must be turned off too (see TVHome/README.md):
# make sure your Wi-Fi isn't owned by the setup wizard first, or turning it off deletes the network.
set -e
setopt pipefail
ROOT=${0:A:h}
TV=${1:?Usage: TVHome/install.sh <tv-ip>}:5555
ADB=~/Library/Android/sdk/platform-tools/adb
export JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home
cd "$ROOT"
./gradlew assembleRelease --console=plain -q
$ADB connect $TV >/dev/null
# `adb install` waits for an on-screen confirmation on Android 14 boxes; the package manager doesn't.
$ADB -s $TV push app/build/outputs/apk/release/app-release.apk /data/local/tmp/home.apk >/dev/null
$ADB -s $TV shell pm install -r /data/local/tmp/home.apk
$ADB -s $TV shell rm /data/local/tmp/home.apk
# Reinstalling can clear the default home choice: set it again.
$ADB -s $TV shell cmd package set-home-activity com.malick.antenna.home/.HomeActivity
echo "Antenna Home installed on $TV"
