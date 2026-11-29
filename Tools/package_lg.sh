#!/bin/zsh
# Packs the LG webOS app (LGwebOS/app) into an .ipk.
#   Tools/package_lg.sh                         a release build -> Release/Antenna-IPTV-LG-<version>.ipk
#   Tools/package_lg.sh --dev http://<mac>:8799  a dev build that sends its log lines to Tools/dev_log_server.py
# Needs LG's tools: npm install -g @webos-tools/cli  (or ARES_PACKAGE=/path/to/ares-package).
set -e
setopt pipefail
ROOT=${0:A:h:h}
cd "$ROOT"
DEV=""
[[ "$1" == "--dev" ]] && DEV="$2"
ARES=${ARES_PACKAGE:-$(command -v ares-package || true)}
[[ -n "$ARES" ]] || ARES="$ROOT/../2026-11-21_CouchTV/repo/build/ares/node_modules/.bin/ares-package"
[[ -x "$ARES" ]] || { echo "ares-package not found. Install LG's tools: npm install -g @webos-tools/cli"; exit 1; }
VERSION=$(python3 -c "import json; print(json.load(open('LGwebOS/app/appinfo.json'))['version'])")
ID=$(python3 -c "import json; print(json.load(open('LGwebOS/app/appinfo.json'))['id'])")
STAGE=.build/lg-stage
rm -rf "$STAGE"; mkdir -p "$STAGE"
cp -R LGwebOS/app "$STAGE/app"
# Dev builds can also sign in to a test server (LG_DEV_MOCK=http://<mac>:8766, the test account of Tools/mock_xtream.py)
DEVCFG=""
[[ -n "$DEV" && -n "$LG_DEV_MOCK" ]] && DEVCFG=", dev: { xtream: { server: \"$LG_DEV_MOCK\", user: \"antenna-test\", pass: \"test1234\" } }"
# LG_DEV_STREMIO=http://<mac>:8790 (dev builds only): Stremio sign-in and account from Tools/mock_stremio.py
[[ -n "$DEV" && -n "$LG_DEV_STREMIO" ]] && DEVCFG="$DEVCFG, stremioApi: \"$LG_DEV_STREMIO/api/\", stremioLink: \"$LG_DEV_STREMIO/link/\""
printf '// written by Tools/package_lg.sh\nwindow.ANTENNA_CFG = { logUrl: "%s", version: "%s"%s };\n' "$DEV" "$VERSION" "$DEVCFG" > "$STAGE/app/js/config.js"
if [[ -n "$DEV" ]]; then OUT=.build/lg-dev; else OUT=Release; fi
mkdir -p "$OUT"
"$ARES" "$STAGE/app" -o "$OUT" --no-minify | tail -1
SRC="$OUT/${ID}_${VERSION}_all.ipk"
if [[ -z "$DEV" ]]; then mv "$SRC" "$OUT/Antenna-IPTV-LG-$VERSION.ipk"; SRC="$OUT/Antenna-IPTV-LG-$VERSION.ipk"; fi
echo "Built $SRC ($(du -h "$SRC" | cut -f1))"
