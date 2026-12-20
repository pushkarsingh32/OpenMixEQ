#!/bin/sh
# Builds dist/OpenMixEQ.app: web UI, audio driver and app, with the driver embedded.
# Needs Xcode, CocoaPods, Node and Yarn. Signs ad-hoc (runs on the Mac that built it).
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NATIVE="$ROOT/native"
BUILD="$NATIVE/build"
DIST="$ROOT/dist"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

echo "==> Web UI"
(cd "$ROOT" && yarn install --ignore-engines --frozen-lockfile >/dev/null)
(cd "$ROOT/ui" && yarn build >/dev/null)

echo "==> CocoaPods"
(cd "$NATIVE" && pod install >/dev/null)

xcbuild () {
  xcodebuild -workspace "$NATIVE/eqMac.xcworkspace" -scheme "$1" -configuration Release \
    -derivedDataPath "$BUILD" CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual \
    DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER= build >"$BUILD/$2.log" 2>&1 \
    || { echo "Build failed, see $BUILD/$2.log"; grep -E 'error:' "$BUILD/$2.log" | sort -u | head -20; exit 1; }
}

mkdir -p "$BUILD"
echo "==> Driver"
xcbuild "Driver - Release" driver
echo "==> App"
xcbuild eqMac app

PRODUCTS="$BUILD/Build/Products/Release"
APP="$DIST/OpenMixEQ.app"
rm -rf "$APP" && mkdir -p "$DIST"
cp -R "$PRODUCTS/eqMac.app" "$APP"
mkdir -p "$APP/Contents/Resources/Embedded"
cp -R "$PRODUCTS/eqMac.driver" "$APP/Contents/Resources/Embedded/OpenMixEQ.driver"

echo "==> Signing (ad-hoc)"
codesign --force --deep --sign - "$APP/Contents/Resources/Embedded/OpenMixEQ.driver"
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"

echo "Built $APP"
