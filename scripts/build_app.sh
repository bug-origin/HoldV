#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/HoldV.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

VERSION="${VERSION:-1.3.0}"
BUILD_NUMBER="${BUILD_NUMBER:-8}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
ARCH_LABEL="arm64"

INSTALL_APP=false
PACKAGE_RELEASE=false

for arg in "$@"; do
    case "$arg" in
        --install) INSTALL_APP=true ;;
        --dmg|--release) PACKAGE_RELEASE=true ;;
        *)
            echo "Unknown option: $arg" >&2
            echo "Usage: $0 [--install] [--dmg]" >&2
            exit 1
            ;;
    esac
done

echo "==> Building HoldV v${VERSION} (Release, ${ARCH_LABEL}, CMO)..."
cd "$ROOT_DIR"
swift build -c release --arch arm64 \
    -Xswiftc -cross-module-optimization

BIN_PATH="$(swift build -c release --arch arm64 \
    -Xswiftc -cross-module-optimization \
    --show-bin-path)/HoldV"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: compiled binary not found at $BIN_PATH" >&2
    exit 1
fi

echo "==> Generating macOS AppIcon.icns..."
ICON_TMP="$BUILD_DIR/icon_tmp"
ICONSET_DIR="$ICON_TMP/AppIcon.iconset"
rm -rf "$ICON_TMP"
mkdir -p "$ICONSET_DIR"

BASE_PNG="$ICON_TMP/icon_1024.png"
swift "$ROOT_DIR/scripts/generate_icon.swift" "$BASE_PNG"

for spec in \
    "16 icon_16x16.png" \
    "32 icon_16x16@2x.png" \
    "32 icon_32x32.png" \
    "64 icon_32x32@2x.png" \
    "128 icon_128x128.png" \
    "256 icon_128x128@2x.png" \
    "256 icon_256x256.png" \
    "512 icon_256x256@2x.png" \
    "512 icon_512x512.png" \
    "1024 icon_512x512@2x.png"
do
    read -r px name <<< "$spec"
    sips -z "$px" "$px" "$BASE_PNG" --out "$ICONSET_DIR/$name" >/dev/null
done

echo "==> Assembling HoldV.app bundle..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/HoldV"
chmod +x "$MACOS_DIR/HoldV"
strip -x "$MACOS_DIR/HoldV"
iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"

cat > "$CONTENTS_DIR/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh-Hans</string>
    </array>
    <key>CFBundleDisplayName</key>
    <string>HoldV</string>
    <key>CFBundleExecutable</key>
    <string>HoldV</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.holdv.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>HoldV</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 HoldV Contributors. MIT License.</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

rm -rf "$ICON_TMP"

echo "==> Codesigning HoldV.app (${SIGN_IDENTITY})..."
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    codesign --force --deep --sign - --identifier com.holdv.app "$APP_BUNDLE"
else
    codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
fi

codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

if [[ -n "$NOTARY_PROFILE" && "$SIGN_IDENTITY" != "-" ]]; then
    echo "==> Notarizing HoldV.app (profile: ${NOTARY_PROFILE})..."
    APP_NOTARY_ZIP="$BUILD_DIR/HoldV-app-notary.zip"
    rm -f "$APP_NOTARY_ZIP"
    ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$APP_NOTARY_ZIP"
    xcrun notarytool submit "$APP_NOTARY_ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
    rm -f "$APP_NOTARY_ZIP"
    xcrun stapler staple "$APP_BUNDLE"
    xcrun stapler validate "$APP_BUNDLE"
    spctl --assess --type execute --verbose=4 "$APP_BUNDLE"
fi

echo "==> App bundle ready: $APP_BUNDLE"

if [[ "$PACKAGE_RELEASE" == "true" ]]; then
    RELEASE_DIR="$BUILD_DIR/release"
    DMG_STAGING="$BUILD_DIR/dmg_staging"
    ZIP_PATH="$RELEASE_DIR/HoldV-${VERSION}-${ARCH_LABEL}.zip"
    DMG_PATH="$RELEASE_DIR/HoldV-${VERSION}-${ARCH_LABEL}.dmg"
    CHECKSUM_PATH="$RELEASE_DIR/SHA256SUMS.txt"

    rm -rf "$RELEASE_DIR" "$DMG_STAGING"
    mkdir -p "$RELEASE_DIR" "$DMG_STAGING"

    echo "==> Creating ZIP archive: $ZIP_PATH"
    ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

    echo "==> Creating DMG installer: $DMG_PATH"
    cp -R "$APP_BUNDLE" "$DMG_STAGING/HoldV.app"
    ln -s /Applications "$DMG_STAGING/Applications"
    hdiutil create \
        -volname "HoldV ${VERSION}" \
        -srcfolder "$DMG_STAGING" \
        -ov \
        -format UDZO \
        -imagekey zlib-level=9 \
        "$DMG_PATH" >/dev/null
    rm -rf "$DMG_STAGING"

    if [[ "$SIGN_IDENTITY" != "-" ]]; then
        echo "==> Codesigning DMG (${SIGN_IDENTITY})..."
        codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_PATH"
        codesign --verify --verbose=2 "$DMG_PATH"
    fi

    if [[ -n "$NOTARY_PROFILE" && "$SIGN_IDENTITY" != "-" ]]; then
        echo "==> Submitting DMG for Apple Notarization (profile: ${NOTARY_PROFILE})..."
        xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$DMG_PATH"
        xcrun stapler validate "$DMG_PATH"
        spctl --assess --type open --context context:primary-signature --verbose=4 "$DMG_PATH"
    fi

    echo "==> Generating SHA-256 checksums..."
    (
        cd "$RELEASE_DIR"
        shasum -a 256 "$(basename "$DMG_PATH")" "$(basename "$ZIP_PATH")" > "$CHECKSUM_PATH"
    )
    cat "$CHECKSUM_PATH"
fi

if [[ "$INSTALL_APP" == "true" ]]; then
    echo "==> Installing to /Applications/HoldV.app..."
    rm -rf "/Applications/HoldV.app"
    cp -R "$APP_BUNDLE" "/Applications/HoldV.app"
    echo "==> Installed to /Applications/HoldV.app"
fi
