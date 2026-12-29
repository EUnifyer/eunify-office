#!/bin/bash
# Build native (Windows MSVC) pkgconf 2.4.3 as pkgconf-2.4.3.exe, the exact
# name LO's configure.ac looks up on Cygwin. Run under Cygwin bash after
# setup-toolchain.ps1 has installed native Python (with meson/ninja).
set -euo pipefail

TOOLS_WIN="${NATIVE_TOOLS_WIN:-D:/nativetools}"
PYTHON_WIN="${NATIVE_PYTHON_WIN:-D:/python313}"
MESON_EXE="${PYTHON_WIN}/Scripts/meson.exe"
NINJA_EXE="${PYTHON_WIN}/Scripts/ninja.exe"
PKGCONF_VERSION="2.4.3"
ARCHIVE_SHA256="cea5b0ed69806b69c1900ce2f6f223a33f15230ad797243634df9fd56e64b156"
ARCHIVE_URL="https://github.com/pkgconf/pkgconf/archive/refs/tags/pkgconf-${PKGCONF_VERSION}.tar.gz"

TOOLS_CYG="$(cygpath -u "$TOOLS_WIN")"
BUILD_CYG="/cygdrive/d/pkgconf-build"
mkdir -p "$TOOLS_CYG" "$BUILD_CYG"
cd "$BUILD_CYG"

if [ ! -x "$TOOLS_CYG/pkgconf-2.4.3.exe" ]; then
    if [ ! -f "pkgconf-${PKGCONF_VERSION}.tar.gz" ]; then
        curl -fsSL -o "pkgconf-${PKGCONF_VERSION}.tar.gz" "$ARCHIVE_URL"
    fi
    echo "${ARCHIVE_SHA256}  pkgconf-${PKGCONF_VERSION}.tar.gz" | sha256sum -c -
    # GitHub-generated archives use a pkgconf-pkgconf-<ver>/ top folder;
    # unpack into a folder we create so the name does not matter.
    rm -rf pkgconf-src _bn
    mkdir -p pkgconf-src
    tar -xzf "pkgconf-${PKGCONF_VERSION}.tar.gz" --strip-components=1 -C pkgconf-src
    cd pkgconf-src

    # Import MSVC INCLUDE/LIB (meson --vsenv also does this, but the
    # configure probe below is run by cl directly).
    _vswhere="/cygdrive/c/Program Files (x86)/Microsoft Visual Studio/Installer/vswhere.exe"
    _vcvars=""
    if [ -x "$_vswhere" ]; then
        _install="$("$_vswhere" -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>/dev/null | tr -d '\r' | head -1)"
        [ -n "$_install" ] && _vcvars="$(cygpath -u "$_install")/VC/Auxiliary/Build/vcvars64.bat"
    fi
    [ -n "$_vcvars" ] && [ -f "$_vcvars" ] || { echo "ERROR: vcvars64.bat not found" >&2; exit 1; }
    printf '@echo off\r\ncall "%s"\r\nset\r\n' "$(cygpath -w "$_vcvars")" > .vcdump.bat
    while IFS= read -r _l; do
        _l="${_l%$'\r'}"; case "$_l" in INCLUDE=*|LIB=*) export "$_l" ;; esac
    done < <(cmd /c "$(cygpath -w "$(pwd)")\\.vcdump.bat" 2>/dev/null)
    # ninja (run after meson setup) spawns cl.exe, and meson --vsenv only
    # fixes the setup process itself. Prepend just the VC bin dir so the
    # Cygwin PATH (rm, tar, ...) survives.
    _vcbin="$(dirname "$(dirname "$(dirname "$_vcvars")")")/bin/Hostx64/x64"
    [ -x "$_vcbin/cl.exe" ] && export PATH="$_vcbin:$PATH" || { echo "ERROR: cl.exe not found in $_vcbin" >&2; exit 1; }
    rm -f .vcdump.bat

    export CC=cl CXX=cl
    # --vsenv imports the full MSVC environment (incl. PATH to cl.exe) itself;
    # the INCLUDE/LIB dump above alone leaves cl unfindable.
    "$(cygpath -u "$MESON_EXE")" setup --vsenv _bn --buildtype=release -Dtests=disabled
    "$(cygpath -u "$NINJA_EXE")" -C _bn pkgconf.exe
    cp _bn/pkgconf.exe "$TOOLS_CYG/pkgconf-2.4.3.exe"
    # The built DLL (if any) must sit next to the .exe.
    cp _bn/*.dll "$TOOLS_CYG/" 2>/dev/null || true
    cp "$(cygpath -u "$NINJA_EXE")" "$TOOLS_CYG/ninja.exe"
    cd "$BUILD_CYG"
fi
echo ">> Native pkgconf ready: $TOOLS_WIN/pkgconf-2.4.3.exe"
