#!/bin/bash
# Build Lumen for a simulator, install and launch it.
#
#   scripts/sim_run.sh ios  "iPad Pro 11-inch (M5)"
#   scripts/sim_run.sh tvos "Apple TV 4K (4th generation)"
#
# Why the signing settings: a build with CODE_SIGNING_ALLOWED=NO has no application-identifier,
# so the simulator ties its Keychain to that one binary and every rebuild loses the Plex sign-in.
# Signing ad hoc with a fixed application-identifier keeps the Keychain items across rebuilds.
# iCloud is left out (it needs a provisioning profile).
set -euo pipefail
cd "$(dirname "$0")/.."

PLATFORM=${1:-ios}
DEVICE=${2:-}
case "$PLATFORM" in
  ios)  SCHEME=LumenMobile; DEST_OS="iOS Simulator";  PRODUCTS=Debug-iphonesimulator; APP=LumenMobile.app
        DEVICE=${DEVICE:-"iPhone 18 Pro"} ;;
  tvos) SCHEME=Lumen;       DEST_OS="tvOS Simulator"; PRODUCTS=Debug-appletvsimulator; APP=Lumen.app
        DEVICE=${DEVICE:-"Apple TV 4K (4th generation)"} ;;
  *) echo "usage: $0 ios|tvos [simulator name]"; exit 1 ;;
esac
BUNDLE_ID=com.fahad00x.lumen
APP_PATH="build/dd/Build/Products/$PRODUCTS/$APP"

mkdir -p build
cat > build/sim.entitlements <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>application-identifier</key><string>SIMULATOR.$BUNDLE_ID</string>
</dict></plist>
PLIST

if ! xcodebuild -project Lumen.xcodeproj -scheme "$SCHEME" \
    -destination "platform=$DEST_OS,name=$DEVICE" -derivedDataPath build/dd \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER= \
    AD_HOC_CODE_SIGNING_ALLOWED=YES CODE_SIGN_ENTITLEMENTS="$PWD/build/sim.entitlements" \
    build > "build/$SCHEME.log" 2>&1; then
  grep -E "error:" "build/$SCHEME.log" | head -20
  echo "BUILD FAILED (build/$SCHEME.log)"
  exit 1
fi

UDID=$(xcrun simctl list devices available | grep -F "$DEVICE (" | head -1 | grep -oE '[0-9A-F-]{36}')
[ -n "$UDID" ] || { echo "No simulator named $DEVICE"; exit 1; }
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl install "$UDID" "$APP_PATH"
xcrun simctl launch --terminate-running-process "$UDID" "$BUNDLE_ID"
echo "Running $SCHEME on $DEVICE"
