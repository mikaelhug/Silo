#!/usr/bin/env bash
# Assemble dist/Silo.app from the SwiftPM release build (no Xcode required).
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="Silo"
BIN_NAME="silo"
CONFIG="release"
APP="dist/$APP_NAME.app"

# Versions come from versions.env (the single source of truth). Regenerate the committed Swift mirror so
# the assembled app always matches, then read the marketing version for the Info.plist.
./Scripts/gen-versions.sh
set -a; . ./versions.env; set +a
. ./Scripts/sdk-env.sh
VERSION="$SILO_VERSION"
BUILD=$(date +%Y%m%d%H%M)

# CI/distribution builds compile wine logging OFF (SILO_QUIET_WINE → WINEDEBUG=-all); LOCAL builds stay
# verbose (+loaddll) so launch logs carry the diagnostics we (and the GraphicsFallback guardrail) need
# while developing. GitHub Actions sets $CI, so the shipped app is automatically silent.
QUIET=""
if [ -n "${CI:-}" ]; then QUIET="-Xswiftc -DSILO_QUIET_WINE"; echo "==> CI build: wine logging OFF"; fi

# The app must declare the SDK it was built against, or macOS draws it in the compatibility appearance.
. ./Scripts/platform-version.sh

echo "==> swift build -c $CONFIG $QUIET (deployment $MIN_OS, SDK $SDK_VERSION)"
swift build -c "$CONFIG" $QUIET "${PLATFORM_VERSION[@]}"
BIN_PATH=".build/$CONFIG/$BIN_NAME"

# Guard, because the flags above are the whole reason the window looks like a current macOS app: a
# toolchain that stopped honouring them would ship the compatibility appearance again, and nothing in a
# diff would say so.
RECORDED_SDK=$(vtool -show-build-version "$BIN_PATH" | awk '/^ *sdk /{print $2; exit}')
if [ "$RECORDED_SDK" != "$SDK_VERSION" ]; then
    echo "!! the binary records SDK $RECORDED_SDK, not $SDK_VERSION — macOS would draw Silo in the" >&2
    echo "   compatibility appearance (see Scripts/platform-version.sh)" >&2
    exit 1
fi

echo "==> assembling $APP (v$VERSION build $BUILD)"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_PATH" "$APP/Contents/MacOS/$APP_NAME"

sed -e "s/\${VERSION}/$VERSION/g" -e "s/\${BUILD}/$BUILD/g" \
    Resources/Info.plist.template > "$APP/Contents/Info.plist"

printf 'APPL????' > "$APP/Contents/PkgInfo"

# SwiftPM resource bundles (SiloKit's carries the toolbar's Steam logo).
shopt -s nullglob
for bundle in ".build/$CONFIG"/*.bundle; do
    cp -R "$bundle" "$APP/Contents/Resources/"
done
shopt -u nullglob
# The app doesn't crash without it (SteamIcon falls back to an SF Symbol), so a packaging slip would ship
# silently — fail here instead.
if ! find "$APP/Contents/Resources/Silo_SiloKit.bundle" -name steam.pdf 2>/dev/null | grep -q .; then
    echo "!! Silo_SiloKit.bundle with steam.pdf is missing from $APP/Contents/Resources" >&2
    exit 1
fi

[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"

./Scripts/sign.sh "$APP"
echo "==> Built $APP"
