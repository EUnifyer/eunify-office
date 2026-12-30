#!/bin/bash
# Sign one EUnifyer Office .app bundle for distribution, innermost code first.
# Usage: APPLE_SIGNING_IDENTITY="Developer ID Application: ..." sign-macos.sh <App.app>
#
# Follows LibreOffice's solenv/bin/macosx-codesign-app-bundle. `codesign --deep`
# is not enough: it gives every nested binary the outer options and skips code
# in places such as the Python framework's bin folder, which Apple rejects.
# Never changes a bundle identifier.
set -euo pipefail

APP="${1:?usage: sign-macos.sh <App.app>}"
APP="${APP%/}"
IDENTITY="${APPLE_SIGNING_IDENTITY:?APPLE_SIGNING_IDENTITY is not set}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ENTITLEMENTS="${SCRIPT_DIR}/macos/hardened-runtime.entitlements"
QUICKLOOK_ENTITLEMENTS="${SCRIPT_DIR}/macos/quicklook.entitlements"

plist_id() { /usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$1"; }

[ -d "$APP/Contents" ] || { echo "ERROR: not an app bundle: $APP" >&2; exit 1; }
BUNDLE_ID="$(plist_id "$APP/Contents/Info.plist")"
SIGN=(codesign --force --timestamp --options runtime --sign "$IDENTITY")

echo ">> Signing $(basename "$APP") (${BUNDLE_ID})"

# 0. Python caches. The bundled files carry build-time dates, so on first use
# Python would rewrite them inside the app and break the seal. Caches marked
# unchecked-hash are accepted as they are and never rewritten.
PY_FRAMEWORK="$(find "$APP/Contents/Frameworks/LibreOfficePython.framework/Versions" -mindepth 1 -maxdepth 1 -type d)"
PY_LIB="$(find "$PY_FRAMEWORK/lib" -mindepth 1 -maxdepth 1 -type d -name 'python3*')"
find "$APP/Contents" -name '*.pyc' -type f -delete
# A few test fixtures are invalid Python on purpose, so failures there are expected.
"$APP/Contents/Resources/python" -B -m compileall -q -f -j 0 --invalidation-mode unchecked-hash \
    -x '/(test|tests|lib2to3|idlelib)/' "$PY_LIB" "$APP/Contents/Resources"

# 1. Libraries and Python modules, several at a time (each asks Apple for a timestamp).
find "$APP/Contents" -type f \( -name '*.dylib' -o -name '*.dylib.*' -o -name '*.so' -o -name '*.jnilib' \) -print0 |
    xargs -0 -n 20 -P 8 "${SIGN[@]}" --prefix "${BUNDLE_ID}."

# 2. Executables inside frameworks, then the framework versions themselves.
while IFS= read -r -d '' version; do
    if [ -d "$version/bin" ]; then
        find "$version/bin" -type f -print0 |
            xargs -0 -n 20 "${SIGN[@]}" --prefix "${BUNDLE_ID}." --entitlements "$ENTITLEMENTS"
    fi
    while IFS= read -r -d '' nested; do
        "${SIGN[@]}" --entitlements "$ENTITLEMENTS" "$nested"
    done < <(find "$version" -depth -name '*.app' -type d -print0)
    "${SIGN[@]}" "$version"
done < <(find "$APP/Contents/Frameworks" -path '*.framework/Versions/*' -prune -type d -print0)

# 3. Spotlight importers and Quick Look plugins (these load only with a sandbox).
while IFS= read -r -d '' bundle; do
    "${SIGN[@]}" "$bundle"
done < <(find "$APP/Contents" -name '*.mdimporter' -type d -print0)
while IFS= read -r -d '' bundle; do
    "${SIGN[@]}" --entitlements "$QUICKLOOK_ENTITLEMENTS" "$bundle"
done < <(find "$APP/Contents" -name '*.appex' -type d -print0)

# 4. Everything in Contents/MacOS except the bundle's own main executable.
MAIN_EXECUTABLE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Contents/Info.plist")"
while IFS= read -r -d '' file; do
    [ "$file" = "$APP/Contents/MacOS/$MAIN_EXECUTABLE" ] && continue
    "${SIGN[@]}" --prefix "${BUNDLE_ID}." --entitlements "$ENTITLEMENTS" "$file"
done < <(find "$APP/Contents/MacOS" -type f -print0)

# 5. The bundle, which also seals Contents/Resources.
"${SIGN[@]}" --entitlements "$ENTITLEMENTS" "$APP"

codesign --verify --deep --strict --verbose=1 "$APP"

# Any binary signed without our identity would fail Apple's check later.
# The output is captured first: `codesign | grep -q` breaks under pipefail.
if [ "$IDENTITY" != "-" ]; then
    unsigned=0
    while IFS= read -r -d '' file; do
        case "$(file -b "$file")" in *Mach-O*) ;; *) continue ;; esac
        details="$(codesign -dv --verbose=2 "$file" 2>&1 || true)"
        case "$details" in
            *"Authority=Developer ID Application"*"Timestamp="*) ;;
            *) echo "ERROR: not signed for distribution: $file" >&2; unsigned=1 ;;
        esac
    done < <(find "$APP" -type f \( -perm -u+x -o -name '*.dylib*' -o -name '*.so' \) -print0)
    exit "$unsigned"
fi
