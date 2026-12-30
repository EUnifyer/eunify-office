#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
LO_DIR="${ROOT_DIR}/libreoffice"
JOBS="${1:---jobs $(sysctl -n hw.ncpu 2>/dev/null || nproc)}"
SKIP_CLONE="${SKIP_CLONE:-false}"

# macOS ships with BSD make 3.x; LibreOffice needs GNU make >= 4.2
# On Windows the make on PATH must win (build-windows.sh puts the native one first).
if [ "$(uname -o 2>/dev/null)" != "Cygwin" ] && command -v gmake &>/dev/null; then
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
    # Windows: meson must be the native Windows meson.exe (see
    # docs/WINDOWS-BUILD.md section 4), never the Cygwin one. build-windows.sh
    # sets NATIVE_MESON; fall back to PATH only on non-Windows.
    case "$(uname -s)" in
        CYGWIN*|MINGW*|MSYS*)
            [ -n "${NATIVE_MESON:-}" ] && [ -x "$NATIVE_MESON" ] || {
                echo "ERROR: NATIVE_MESON not set to an executable native meson.exe (use scripts/windows/build-windows.sh)." >&2; exit 1; }
            MESON="$NATIVE_MESON" ;;
        *) MESON="$(python3 -c 'import shutil; print(shutil.which("meson"))')" ;;
    esac
    MESON="$MESON" \
    ./autogen.sh \
        --with-vendor="EUnifyer" \
        --with-product-name="EUnifyer" \
        --with-theme="colibre" \
        --without-java \
        --disable-cli \
        $WIN_FLAGS \
        ${LO_EXTRA_CONFIGURE:-} \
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
# LIB from vcvars64; patch_harfbuzz.py gives harfbuzz its own INCLUDE.
case "$(uname -s)" in
    CYGWIN*|MINGW*|MSYS*)
        # Locate vcvars64.bat via vswhere (works for BuildTools, Enterprise,
        # Professional, ...) with a fixed-path fallback list. The runner ships
        # VS 2022 Enterprise, so the old BuildTools-only path missed it.
        _vcvars=""
        _vswhere="/cygdrive/c/Program Files (x86)/Microsoft Visual Studio/Installer/vswhere.exe"
        if [ -x "$_vswhere" ]; then
            _vs_install="$("$_vswhere" -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>/dev/null | tr -d '\r' | head -1)"
            [ -n "$_vs_install" ] && _vcvars="$(cygpath -u "$_vs_install")/VC/Auxiliary/Build/vcvars64.bat"
        fi
        for _cand in \
            "/cygdrive/c/Program Files (x86)/Microsoft Visual Studio/2022/BuildTools/VC/Auxiliary/Build/vcvars64.bat" \
            "/cygdrive/c/Program Files/Microsoft Visual Studio/2022/Enterprise/VC/Auxiliary/Build/vcvars64.bat" \
            "/cygdrive/c/Program Files/Microsoft Visual Studio/2022/Professional/VC/Auxiliary/Build/vcvars64.bat" \
            "/cygdrive/c/Program Files/Microsoft Visual Studio/2022/Community/VC/Auxiliary/Build/vcvars64.bat"; do
            [ -n "$_vcvars" ] && [ -f "$_vcvars" ] && break
            [ -f "$_cand" ] && _vcvars="$_cand"
        done
        if [ -n "$_vcvars" ] && [ -f "$_vcvars" ]; then
            # Write a tiny .bat that calls vcvars (no output redirect — redirecting
            # the call breaks it) then dumps `set`; parse LIB out of it.
            printf '@echo off\r\ncall "%s"\r\nset\r\n' "$(cygpath -w "$_vcvars")" > .vcdump.bat
            while IFS= read -r _l; do
                _l="${_l%$'\r'}"
                case "$_l" in LIB=*) export "$_l" ;; esac
            done < <(cmd /c "$(cygpath -w "$(pwd)")\\.vcdump.bat" 2>/dev/null)
            rm -f .vcdump.bat
            [ -n "${LIB:-}" ] || {
                echo "ERROR: vcvars64.bat did not set LIB." >&2; exit 1; }
            # Not INCLUDE: gbuild has a make variable of that name, and make
            # would paste the raw Windows path list into the midl.exe commands.
            unset INCLUDE
            echo ">> Imported MSVC env from $_vcvars (LIB len: ${#LIB})"
        else
            echo "ERROR: vcvars64.bat not found (looked via vswhere and fixed paths); cannot import MSVC LIB." >&2
            exit 1
        fi ;;
esac

# Windows: harfbuzz builds via meson, whose cl.exe sanity check reads the bare
# INCLUDE env var — but LO only converts INCLUDE to the proper ';'-separated,
# no-'-I' form for its *nmake* externals (gb_ExternalProject_INCLUDE), leaving
# meson with the raw '-I…' SOLARINC form → cl.exe error D8038. Prefix harfbuzz's
# meson call with the correctly-converted INCLUDE.
case "$(uname -s)" in
    CYGWIN*|MINGW*|MSYS*)
        # Native-meson override (docs/WINDOWS-BUILD.md section 4). Fails loudly
        # if the upstream text is not found; never skips silently. Requires
        # NATIVE_MESON / NATIVE_TOOLS_WIN set by scripts/windows/build-windows.sh.
        [ -n "${NATIVE_MESON:-}" ] && [ -n "${NATIVE_TOOLS_WIN:-}" ] || {
            echo "ERROR: NATIVE_MESON/NATIVE_TOOLS_WIN not set; run via scripts/windows/build-windows.sh." >&2; exit 1; }
        python3 "${SCRIPT_DIR}/windows/patch_harfbuzz.py" external/harfbuzz/ExternalProject_harfbuzz.mk ;;
esac

# 3. Build
case "$(uname -s)" in
    CYGWIN*|MINGW*|MSYS*)
        # The step most likely to break on Windows; a normal build only reaches
        # it after an hour.
        echo ">> Building harfbuzz first..."
        $MAKE $JOBS ExternalProject_harfbuzz || {
            tail -n 200 workdir/UnpackedTarball/harfbuzz/builddir/meson-logs/meson-log.txt 2>/dev/null || true
            exit 1; } ;;
esac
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
