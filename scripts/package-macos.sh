#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
LO_DIR="${ROOT_DIR}/libreoffice"
INSTDIR="${LO_DIR}/instdir"
OUTPUT_DIR="${ROOT_DIR}/dist"
# Must stay "EUnifyer Office.app": eunify-desktop's office.rs detects this exact
# path (/Applications/EUnifyer Office.app) and it avoids colliding with the
# Desktop app, which installs as "EUnifyer.app".
APP_NAME="EUnifyer Office.app"
DMG_NAME="EUnifyer-Office.dmg"
BUNDLE_ID="com.eunifyer.office"
# shellcheck source=../config/libreoffice.env
source "${ROOT_DIR}/config/libreoffice.env"
VERSION="${1:-$LO_VERSION}"
export APPLE_SIGNING_IDENTITY="${APPLE_SIGNING_IDENTITY:-}"
SIGNING_IDENTITY="$APPLE_SIGNING_IDENTITY"
STAGING_DIR="${OUTPUT_DIR}/.dmg-staging"

HAVE_NOTARY=0
if [ -n "${APPLE_API_KEY:-}" ] && [ -n "${APPLE_API_KEY_PATH:-}" ] && [ -n "${APPLE_API_ISSUER:-}" ]; then
    HAVE_NOTARY=api-key
elif [ -n "${APPLE_ID:-}" ] && [ -n "${APPLE_PASSWORD:-}" ] && [ -n "${APPLE_TEAM_ID:-}" ]; then
    HAVE_NOTARY=apple-id
fi
# Release builds set this, so an unsigned installer can never be published.
if [ "${REQUIRE_NOTARIZATION:-0}" = "1" ]; then
    case "$SIGNING_IDENTITY" in
        "" | "-") echo "ERROR: a release needs APPLE_SIGNING_IDENTITY (a Developer ID)" >&2; exit 1 ;;
    esac
    [ "$HAVE_NOTARY" != "0" ] || {
        echo "ERROR: a release needs notarization credentials (APPLE_API_* or APPLE_ID/APPLE_PASSWORD/APPLE_TEAM_ID)" >&2; exit 1; }
fi

echo ">> Packaging EUnifyer for macOS..."

"${SCRIPT_DIR}/check-base.sh" "$VERSION" "$INSTDIR"

mkdir -p "$OUTPUT_DIR"

# Create .app bundle structure
APP_DIR="${OUTPUT_DIR}/${APP_NAME}"
rm -rf "$APP_DIR"
mkdir -p "${APP_DIR}/Contents/MacOS"
mkdir -p "${APP_DIR}/Contents/Resources"

# Copy from the built .app bundle inside instdir. brand-overlay.sh also creates
# per-app wrapper bundles (EUnifyer Docs/Sheets/Slides.app) whose soffice is a
# symlink — pick the real main app: the one with a regular soffice binary.
BUILT_APP=""
while IFS= read -r app; do
    case "$(basename "$app")" in
        "EUnifyer Docs.app"|"EUnifyer Sheets.app"|"EUnifyer Slides.app") continue ;;
    esac
    if [ -f "${app}/Contents/MacOS/soffice" ] && [ ! -L "${app}/Contents/MacOS/soffice" ]; then
        BUILT_APP="$app"
        break
    fi
done < <(find "$INSTDIR" -maxdepth 1 -name "*.app" -type d | sort)
if [ -z "$BUILT_APP" ]; then
    echo "ERROR: No main .app bundle (with a real soffice) found in ${INSTDIR}" >&2
    exit 1
fi
echo "   Main app: $(basename "$BUILT_APP")"
cp -R "${BUILT_APP}/Contents/"* "${APP_DIR}/Contents/"

# Create Info.plist
cat > "${APP_DIR}/Contents/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleName</key>
    <string>EUnifyer Office</string>
    <key>CFBundleDisplayName</key>
    <string>EUnifyer Office</string>
    <key>CFBundleVersion</key>
    <string>${VERSION}</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleExecutable</key>
    <string>soffice</string>
    <key>CFBundleIconFile</key>
    <string>main</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>12.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

echo "   Created: ${APP_DIR}"

# ---------- Copy wrapper apps from instdir (created by brand-overlay.sh) ----------

echo ">> Copying wrapper apps..."

for wrapper in "EUnifyer Docs" "EUnifyer Sheets" "EUnifyer Slides"; do
    src="${INSTDIR}/${wrapper}.app"
    if [ -d "$src" ]; then
        rm -rf "${OUTPUT_DIR}/${wrapper}.app"
        # ditto preserves the bundle faithfully (internal framework symlinks,
        # perms). The wrappers are now full standalone apps, so do NOT use
        # cp -RL — dereferencing would break the Frameworks symlink layout.
        ditto "$src" "${OUTPUT_DIR}/${wrapper}.app"
        for key in CFBundleVersion CFBundleShortVersionString; do
            /usr/libexec/PlistBuddy -c "Set :${key} ${VERSION}" "${OUTPUT_DIR}/${wrapper}.app/Contents/Info.plist"
        done
        echo "   Copied: ${wrapper}.app"
    else
        echo "   WARN: ${wrapper}.app not found in instdir — run brand-overlay.sh first"
    fi
done

if [ -n "$SIGNING_IDENTITY" ]; then
    echo ">> Signing app bundles..."
    while IFS= read -r -d '' app; do
        "${SCRIPT_DIR}/sign-macos.sh" "$app"
    done < <(find "$OUTPUT_DIR" -maxdepth 1 -name "*.app" -print0 | sort -z)
else
    echo ">> Signing skipped. Set APPLE_SIGNING_IDENTITY to sign app bundles."
fi

echo ">> Building DMG..."
rm -rf "$STAGING_DIR"
mkdir -p "$STAGING_DIR"
while IFS= read -r -d '' app; do
    ditto "$app" "$STAGING_DIR/$(basename "$app")"
done < <(find "$OUTPUT_DIR" -maxdepth 1 -name "*.app" -print0 | sort -z)

rm -f "${OUTPUT_DIR}/${DMG_NAME}"
hdiutil create -volname "EUnifyer Office" -srcfolder "$STAGING_DIR" \
  -ov -format UDZO "${OUTPUT_DIR}/${DMG_NAME}" >/dev/null
rm -rf "$STAGING_DIR"

if [ -n "$SIGNING_IDENTITY" ] && [ "$SIGNING_IDENTITY" != "-" ]; then
    echo ">> Signing DMG..."
    codesign --force --sign "$SIGNING_IDENTITY" --timestamp "${OUTPUT_DIR}/${DMG_NAME}"

    if [ "$HAVE_NOTARY" = "api-key" ]; then
        echo ">> Notarizing DMG via App Store Connect API key..."
        xcrun notarytool submit "${OUTPUT_DIR}/${DMG_NAME}" \
          --key "$APPLE_API_KEY_PATH" \
          --key-id "$APPLE_API_KEY" \
          --issuer "$APPLE_API_ISSUER" \
          --wait
    elif [ "$HAVE_NOTARY" = "apple-id" ]; then
        echo ">> Notarizing DMG via Apple ID..."
        xcrun notarytool submit "${OUTPUT_DIR}/${DMG_NAME}" \
          --apple-id "$APPLE_ID" \
          --password "$APPLE_PASSWORD" \
          --team-id "$APPLE_TEAM_ID" \
          --wait
    else
        echo ">> Notarization skipped. Set APPLE_API_* or APPLE_ID/APPLE_PASSWORD/APPLE_TEAM_ID."
    fi

    if [ "$HAVE_NOTARY" != "0" ]; then
        while IFS= read -r -d '' app; do
            xcrun stapler staple "$app"
        done < <(find "$OUTPUT_DIR" -maxdepth 1 -name "*.app" -print0 | sort -z)
        xcrun stapler staple "${OUTPUT_DIR}/${DMG_NAME}"
        # What a customer's Mac checks when they open the download.
        xcrun stapler validate "${OUTPUT_DIR}/${DMG_NAME}"
        spctl --assess --type open --context context:primary-signature -v "${OUTPUT_DIR}/${DMG_NAME}"
    fi
fi

echo ">> Packaging complete."
echo "   App:    ${APP_DIR}"
echo "   Docs:   ${OUTPUT_DIR}/EUnifyer Docs.app"
echo "   Sheets: ${OUTPUT_DIR}/EUnifyer Sheets.app"
echo "   Slides: ${OUTPUT_DIR}/EUnifyer Slides.app"
echo "   DMG:    ${OUTPUT_DIR}/${DMG_NAME}"
