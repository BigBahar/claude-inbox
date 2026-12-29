#!/bin/sh
# Builds the app without an Xcode project.  usage: build.sh sim|phone VERSION BUILD   example: build.sh phone 1.0 1
set -e
cd "$(dirname "$0")"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
case "$1" in
  sim) SDK=iphonesimulator PLATFORM=iPhoneSimulator TARGET=arm64-apple-ios18.0-simulator;;
  phone) SDK=iphoneos PLATFORM=iPhoneOS TARGET=arm64-apple-ios18.0;;
  *) sed -n 2p "$0" >&2; exit 2;;
esac
[ -n "$2" ] && [ -n "$3" ] || { sed -n 2p "$0" >&2; exit 2; }
CONF="$HOME/.config/claude-inbox/config.sh"
[ -f "$CONF" ] || { echo "claude-inbox: copy config.example.sh to $CONF and fill it in" >&2; exit 1; }
. "$CONF"
OUT=build/$1; APP="$OUT/SendToClaude.app"; EXT="$APP/PlugIns/Share.appex"
rm -rf "$OUT"; mkdir -p "$EXT"
cp App-Info.plist "$APP/Info.plist"; cp Share-Info.plist "$EXT/Info.plist"
SWIFT="xcrun --sdk $SDK swiftc -target $TARGET -swift-version 5 -enable-bare-slash-regex -O -parse-as-library"
$SWIFT -module-name SendToClaude App.swift Shared.swift -o "$APP/SendToClaude"
$SWIFT -module-name Share -application-extension Share.swift Shared.swift -Xlinker -e -Xlinker _NSExtensionMain -o "$EXT/Share"
xcrun actool Assets.xcassets --compile "$APP" --platform $SDK --minimum-deployment-target 18.0 --target-device iphone \
  --app-icon AppIcon --output-partial-info-plist "$OUT/icon.plist" >"$OUT/actool.log" || { cat "$OUT/actool.log" >&2; exit 1; }
/usr/libexec/PlistBuddy -c "Merge $OUT/icon.plist" "$APP/Info.plist" >/dev/null
for P in "$APP/Info.plist" "$EXT/Info.plist"; do
  plutil -replace CFBundleShortVersionString -string "$2" "$P"
  plutil -replace CFBundleVersion -string "$3" "$P"
  plutil -replace InboxURL -string "$INBOX_URL" "$P"
  plutil -replace MinimumOSVersion -string 18.0 "$P"
  plutil -replace UIDeviceFamily -json '[1]' "$P"
  plutil -replace CFBundleSupportedPlatforms -json "[\"$PLATFORM\"]" "$P"
  plutil -replace DTPlatformName -string "$SDK" "$P"
  plutil -replace DTSDKName -string "$SDK$(xcrun --sdk $SDK --show-sdk-version)" "$P"
done
if [ "$1" = sim ]; then codesign -fs - "$EXT"; codesign -fs - "$APP"; fi
echo "$PWD/$APP"
