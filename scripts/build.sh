#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
LO_DIR="${ROOT_DIR}/libreoffice"
JOBS="${1:---jobs $(sysctl -n hw.ncpu 2>/dev/null || nproc)}"
SKIP_CLONE="${SKIP_CLONE:-false}"

# macOS ships with BSD make 3.x; LibreOffice needs GNU make >= 4.2
if command -v gmake &>/dev/null; then
    MAKE=gmake
else
    MAKE=make
fi

echo "========================================"
echo " EUnifyer — Build"
echo "========================================"

# 1. Fetch the pinned LibreOffice source if not present
# shellcheck source=../config/libreoffice.env
source "${ROOT_DIR}/config/libreoffice.env"
if [ "$SKIP_CLONE" != "true" ] && [ ! -d "$LO_DIR" ]; then
    echo ">> Fetching LibreOffice ${LO_VERSION} (${LO_REF})..."
    # Fetch beside the target so an interrupted download never looks complete.
    LO_TMP="${LO_DIR}.fetching"
    rm -rf "$LO_TMP"
    git init -q "$LO_TMP"
    git -C "$LO_TMP" remote add origin "$LO_REPO"
    git -C "$LO_TMP" fetch --depth 1 origin "$LO_REF"
    git -C "$LO_TMP" checkout -q -b "$LO_BRANCH" FETCH_HEAD
    mv "$LO_TMP" "$LO_DIR"
fi

cd "$LO_DIR"

# A tree left over from an earlier release would build old code under a new
# version number. Set ALLOW_UNPINNED=1 only for local development.
LO_HEAD="$(git rev-parse HEAD)"
if [ "$LO_HEAD" != "$LO_REF" ] && [ "${ALLOW_UNPINNED:-0}" != "1" ]; then
    echo "ERROR: ${LO_DIR} is at ${LO_HEAD}, expected ${LO_REF} (LibreOffice ${LO_VERSION})." >&2
    echo "Move that directory away and run again, or set ALLOW_UNPINNED=1 for local development." >&2
    exit 1
fi
# Ties LO_REF to LO_VERSION: updating only one of them must not pass.
if ! grep -qF "AC_INIT([LibreOffice],[${LO_VERSION}]," configure.ac; then
    echo "ERROR: ${LO_REF} is not LibreOffice ${LO_VERSION}: $(grep -m1 '^AC_INIT' configure.ac)" >&2
    echo "Update LO_VERSION and LO_REF together in config/libreoffice.env." >&2
    exit 1
fi

# Build environment fixups for macOS + Homebrew
mkdir -p /tmp/lo-build-bin

# GNU make >= 4.2 required (macOS ships 3.x)
if [ "$MAKE" = "gmake" ]; then
    ln -sf "$(which gmake)" /tmp/lo-build-bin/make
    export PATH="/tmp/lo-build-bin:$PATH"
fi

# The bundled afdko (font toolkit) #includes <libxml/tree.h> without adding an
# include path. On macOS libxml2 lives under the SDK (and/or Homebrew) in a
# libxml2/ subdir, so expose it via CPATH for every clang invocation.
if [ "$(uname)" = "Darwin" ]; then
    _libxml_paths=""
    _sdk="$(xcrun --show-sdk-path 2>/dev/null || true)"
    [ -d "${_sdk}/usr/include/libxml2" ] && _libxml_paths="${_sdk}/usr/include/libxml2"
    if command -v brew &>/dev/null; then
        _brew_xml="$(brew --prefix libxml2 2>/dev/null || true)/include/libxml2"
        [ -d "$_brew_xml" ] && _libxml_paths="${_libxml_paths:+$_libxml_paths:}$_brew_xml"
    fi
    [ -n "$_libxml_paths" ] && export CPATH="${_libxml_paths}${CPATH:+:$CPATH}"
    echo ">> CPATH=${CPATH:-<unset>}"
fi


# 2. Configure
if [ ! -f config_host.mk ]; then
    echo ">> Running autogen.sh..."
    # Windows-only flags: the gpg externals (libgpg-error/libassuan/gpgmepp)
    # don't build cleanly under Cygwin+MSVC, and OpenPGP doc encryption isn't
    # essential — disable on Windows while keeping it on mac/Linux.
    WIN_FLAGS=""
    # Linux: bundle Python. With the system one, the login extension and macros
    # only work where the build machine's exact Python version is installed.
    LINUX_FLAGS=""
    [ "$(uname -s)" = "Linux" ] && LINUX_FLAGS="--enable-python=internal"
    case "$(uname -s)" in
        CYGWIN*|MINGW*|MSYS*)
            # gpg externals fail under Cygwin+MSVC; firebird's build-time tools
            # fail on missing UCRT DLLs. Both features are non-essential — disable
            # on Windows (mac/Linux keep them).
            WIN_FLAGS="--disable-gpgmepp --disable-firebird-sdbc" ;;
    esac
    MESON="$(python3 -c 'import shutil; print(shutil.which("meson"))')" \
    ./autogen.sh \
        --with-vendor="EUnifyer" \
        --with-product-name="EUnifyer" \
        --with-theme="colibre" \
        --without-java \
        --disable-cli \
        $WIN_FLAGS \
        $LINUX_FLAGS \
        --enable-release-build \
        --enable-bogus-pkg-config
fi

# Windows: configure can emit ATL_INCLUDE/ATL_LIB as Cygwin (/cygdrive/c/…)
# paths, which the native MSVC cl.exe can't read (it needs C:/… form like the
# other SDK includes), breaking the ActiveX module. Rewrite them in place.
case "$(uname -s)" in
    CYGWIN*|MINGW*|MSYS*)
        sed -i -E 's#^(export ATL_INCLUDE=)/cygdrive/c/#\1C:/#; s#^(export ATL_LIB=)/cygdrive/c/#\1C:/#' config_host.mk ;;
esac

# Windows: meson-based externals (e.g. harfbuzz) rely on the standard MSVC
# INCLUDE/LIB env vars, but LO's own gbuild passes -I/-LIBPATH explicitly and
# never exports LIB — so the external's link fails (LNK1104: MSVCRT.lib). Import
# INCLUDE/LIB from vcvars64 so the native cl.exe/link.exe work for those.
case "$(uname -s)" in
    CYGWIN*|MINGW*|MSYS*)
        _vcvars="/cygdrive/c/Program Files (x86)/Microsoft Visual Studio/2022/BuildTools/VC/Auxiliary/Build/vcvars64.bat"
        if [ -f "$_vcvars" ]; then
            # Write a tiny .bat that calls vcvars (no output redirect — redirecting
            # the call breaks it) then dumps `set`; parse INCLUDE/LIB out of it.
            printf '@echo off\r\ncall "%s"\r\nset\r\n' \
                'C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat' \
                > .vcdump.bat
            while IFS= read -r _l; do
                _l="${_l%$'\r'}"
                case "$_l" in INCLUDE=*|LIB=*) export "$_l" ;; esac
            done < <(cmd /c "$(cygpath -w "$(pwd)")\\.vcdump.bat" 2>/dev/null)
            rm -f .vcdump.bat
            echo ">> Imported MSVC env from vcvars64 (LIB len: ${#LIB}, INCLUDE len: ${#INCLUDE})"
        fi ;;
esac

# Windows: harfbuzz builds via meson, whose cl.exe sanity check reads the bare
# INCLUDE env var — but LO only converts INCLUDE to the proper ';'-separated,
# no-'-I' form for its *nmake* externals (gb_ExternalProject_INCLUDE), leaving
# meson with the raw '-I…' SOLARINC form → cl.exe error D8038. Prefix harfbuzz's
# meson call with the correctly-converted INCLUDE.
case "$(uname -s)" in
    CYGWIN*|MINGW*|MSYS*)
        _hbmk=external/harfbuzz/ExternalProject_harfbuzz.mk
        if [ -f "$_hbmk" ] && ! grep -q 'export INCLUDE=' "$_hbmk"; then
            # Three Windows fixes injected into harfbuzz's meson run:
            #  - chmod +x the .py scripts (the tarball unpacks them without the
            #    exec bit; meson runs gen-hb-version.py via its shebang → EACCES).
            #  - export INCLUDE in proper ';'/no-'-I' form so BOTH meson setup and
            #    the ninja compile see it (cl.exe reads INCLUDE → else D8038).
            #  - export bare PKG_CONFIG (configure rewrites it to a Windows path
            #    the cygwin meson can't exec); deps resolve via .pc in pkgconf's
            #    default dir.
            sed -i 's#PKG_CONFIG_PATH="#find . -name "*.py" -exec chmod +x {} + \&\& export INCLUDE="$(gb_ExternalProject_INCLUDE)" \&\& export PKG_CONFIG=pkgconf \&\& PKG_CONFIG_PATH="#' "$_hbmk"
            echo ">> Patched harfbuzz env (chmod +x .py, export INCLUDE/PKG_CONFIG)"
        fi ;;
esac

# 3. Build
echo ">> Building with $MAKE (this takes 2-3h on first run)..."
$MAKE $JOBS

# 4. Apply branding (SKIP_BRAND=1 to build the bare instdir and brand separately
# — useful when iterating branding without a multi-hour recompile)
if [ "${SKIP_BRAND:-0}" = "1" ]; then
    echo ">> Skipping branding (SKIP_BRAND=1)"
else
    echo ">> Applying EUnifyer branding..."
    "${SCRIPT_DIR}/brand-overlay.sh"
fi

echo ""
echo "========================================"
echo " Build complete!"
echo " Run: ${LO_DIR}/instdir/program/soffice"
echo "========================================"
