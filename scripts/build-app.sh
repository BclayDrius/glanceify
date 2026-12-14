#!/bin/bash
# Compila Glanceify, arma el .app y lo firma localmente.
#   scripts/build-app.sh            -> build/Glanceify.app
#   scripts/build-app.sh install    -> además lo copia a /Applications y lo abre
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Glanceify"
BUNDLE_ID="app.glanceify.Glanceify"
IDENTITY="Glanceify Local Signing"
CONFIG="${CONFIG:-release}"
OUT="$ROOT/build/$APP_NAME.app"

mkdir -p "$ROOT/build"
touch "$ROOT/build/.metadata_never_index"

swift build -c "$CONFIG" --arch arm64 --package-path "$ROOT"
BIN="$(swift build -c "$CONFIG" --arch arm64 --package-path "$ROOT" --show-bin-path)/$APP_NAME"

mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp "$BIN" "$OUT/Contents/MacOS/$APP_NAME"
# SwiftPM stamps the binary with the deployment target as its SDK version (26.0) even though it
# compiles against the current SDK. macOS then runs some frameworks in their older mode: on-device
# Translation reports installed language models as "not installed". Record the real SDK.
SDK_VERSION="$(xcrun --show-sdk-version)"
MIN_OS="$(vtool -show-build "$OUT/Contents/MacOS/$APP_NAME" | awk '/minos/ {print $2; exit}')"
vtool -set-build-version macos "${MIN_OS:-26.0}" "$SDK_VERSION" -replace \
    -output "$OUT/Contents/MacOS/$APP_NAME" "$OUT/Contents/MacOS/$APP_NAME"
clang -O2 -arch arm64 -framework IOKit -framework CoreFoundation "$ROOT/scripts/gfy_smc_helper.c" -o "$OUT/Contents/MacOS/glanceify-smc"
rsync -a --delete "$ROOT/Resources/Fonts" "$ROOT/Resources/Layouts" "$OUT/Contents/Resources/"
cp "$ROOT/assets/Glanceify.icns" "$OUT/Contents/Resources/Glanceify.icns"

BUILD_STAMP="$(date +%Y%m%d%H%M%S)"
sed "s/__BUILD__/$BUILD_STAMP/" "$ROOT/Resources/Info.plist" > "$OUT/Contents/Info.plist"

# Firma: con el certificado local si existe (identidad estable entre compilaciones);
# si no, ad-hoc con un requisito designado fijo en vez del cdhash.
if security find-identity -v -p codesigning 2>/dev/null | grep -q "$IDENTITY"; then
    codesign --force --sign "$IDENTITY" --identifier "${BUNDLE_ID}.glanceify-smc" "$OUT/Contents/MacOS/glanceify-smc"
    codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID" "$OUT"
    echo "Firmado con: $IDENTITY"
else
    codesign --force --sign - --identifier "${BUNDLE_ID}.glanceify-smc" "$OUT/Contents/MacOS/glanceify-smc"
    codesign --force --sign - --identifier "$BUNDLE_ID" \
        -r="designated => identifier \"$BUNDLE_ID\"" "$OUT"
    echo "Firmado ad-hoc (requisito: identifier \"$BUNDLE_ID\")"
fi
codesign --verify --strict "$OUT"
echo "Build $BUILD_STAMP -> $OUT"

if [ "${1:-}" = "install" ]; then
    DEST="/Applications/$APP_NAME.app"
    pkill -x "$APP_NAME" 2>/dev/null || true
    mkdir -p "$DEST"
    rsync -a --delete "$OUT/" "$DEST/"
    codesign --verify --strict "$DEST"
    rm -rf "$OUT"
    open -g "$DEST"
    echo "Instalado y abierto: $DEST"
fi
