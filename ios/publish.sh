#!/bin/sh
# Builds, signs and publishes a new version; the app on the iPhone then offers it.  usage: publish.sh VERSION   example: publish.sh 1.1
set -e
cd "$(dirname "$0")"
case "$1" in ""|*[!0-9.]*) sed -n 2p "$0" >&2; exit 2;; esac
CONF="$HOME/.config/claude-inbox/config.sh"
[ -f "$CONF" ] || { echo "claude-inbox: copy config.example.sh to $CONF and fill it in" >&2; exit 1; }
. "$CONF"
BUILD=$(date +%Y%m%d%H%M)
./build.sh phone "$1" "$BUILD"
OUT=build/publish; rm -rf "$OUT"; mkdir -p "$OUT"
sign_app build/phone/SendToClaude.app "$OUT/SendToClaude.ipa"
python3 - "$1" "$BUILD" "$OUT" "$INBOX_URL" <<'PY'
import json, plistlib, sys
version, build, out, url = sys.argv[1:]
base = url + "/app/"
plistlib.dump({"items": [{"assets": [{"kind": "software-package", "url": base + "SendToClaude.ipa"}], "metadata": {
    "bundle-identifier": "com.bigbahar.sendtoclaude", "bundle-version": build, "kind": "software", "title": "Send to Claude"}}]}, open(out + "/manifest.plist", "wb"))
json.dump({"version": version, "build": int(build)}, open(out + "/version.json", "w"))
PY
R=$INBOX_HOST:ServerApps/claude-inbox/app
for f in SendToClaude.ipa manifest.plist version.json; do scp -q "$OUT/$f" "$R/.new.$f"; done
ssh -o BatchMode=yes "$INBOX_HOST" 'cd ServerApps/claude-inbox/app && for f in SendToClaude.ipa manifest.plist version.json; do mv ".new.$f" "$f" || exit 1; done'
echo "Published $1 ($BUILD)"
