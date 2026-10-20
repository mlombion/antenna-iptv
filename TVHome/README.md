# Antenna Home

A clean home screen for Android TV / Google TV boxes, in the spirit of Apple TV: black background, a large thin
clock, the apps you use most in a glassy top row, everything else in a grid below, and a soft glow in the colour of
the app in focus. Made for the living-room box; it shows whatever TV apps are installed.

## Using it
- **OK** opens an app. **Hold OK** (or the Menu button) on an app: add it to / remove it from the top row, move it
  left or right, hide it, or open its App info. Hidden apps come back from the "Hidden (n)" tile at the end of the grid.
- **Home** on the home screen goes back to the top row. Coming back from an app lands on the tile you opened it from.
- **Settings** (top right) opens the TV's settings.

## Installing
```sh
TVHome/install.sh <tv-ip>
```
On Google TV the Home button belongs to Google's home (`com.google.android.apps.tv.launcherx`), and with that turned
off the setup wizard (`com.google.android.tungsten.setupwraith`) takes over Home with a black "recovery" screen. Both
need to be disabled, which the box allows with `pm disable-user --user 0 <package>`.

Before disabling the setup wizard, check who owns the Wi-Fi:
`adb shell dumpsys wifi` — look for `cname=com.google.android.tungsten.setupwraith` next to your network. If it's
there, forget the network on the TV and join it again first; otherwise disabling the wizard deletes it and the TV
goes offline.

## Undoing it
```sh
adb shell pm enable --user 0 com.google.android.apps.tv.launcherx
adb shell pm enable --user 0 com.google.android.tungsten.setupwraith
adb shell cmd package set-home-activity com.google.android.apps.tv.launcherx/.home.HomeActivity
```
