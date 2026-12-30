#!/bin/bash
# Cygwin entry point for the Windows build. Run from the repo root (D:/lo)
# via:  C:\cygwin64\bin\bash.exe --login -c "cd /cygdrive/d/lo && ./scripts/windows/build-windows.sh --jobs 4"
# Stops the build itself at ~320 minutes so the workflow's ccache-save step
# still runs inside the 360-minute job limit; a rerun restores ccache and
# resumes. Branding is left to scripts/windows/brand-windows.ps1 (SKIP_BRAND=1).
set -euo pipefail

JOBS="${1:---jobs 4}"
case "$JOBS" in
    --jobs*) ;;
    *) echo "usage: build-windows.sh --jobs N" >&2; exit 1 ;;
esac

export PKG_CONFIG="/cygdrive/d/nativetools/pkgconf-2.4.3.exe"
export CCACHE_DIR="$(cygpath -m "${CCACHE_DIR:-D:/ccache}")"
export NATIVE_MESON="${NATIVE_MESON:-D:/python313/Scripts/meson.exe}"
export NATIVE_TOOLS_WIN="${NATIVE_TOOLS_WIN:-D:/nativetools}"
export SKIP_BRAND=1
# Not the runner's own PATH: configure bakes it into every command, and its ~90
# folders hold other copies of git, perl, bash and gcc.
_win="$(cygpath -u "${SYSTEMROOT:-C:/Windows}")"
export PATH="/cygdrive/d/nativetools:/cygdrive/c/Program Files/LLVM/bin:/usr/local/bin:/usr/bin:${_win}/system32:${_win}:${_win}/System32/Wbem:${_win}/System32/WindowsPowerShell/v1.0"

# MAKE_FLAVOR=native (default): LibreOffice's native Windows make, needed for
# ccache. MAKE_FLAVOR=cygwin: Cygwin make without ccache, as on the build VM.
MAKE_FLAVOR="${MAKE_FLAVOR:-native}"
case "$MAKE_FLAVOR" in
    native) export PATH="/opt/lo/bin:$PATH" ;;
    cygwin) export LO_EXTRA_CONFIGURE="--disable-ccache" ;;
    *) echo "ERROR: MAKE_FLAVOR must be native or cygwin, got ${MAKE_FLAVOR}" >&2; exit 1 ;;
esac
echo ">> make: ${MAKE_FLAVOR} ($(command -v make)): $(make --version | head -1)"

# GitHub runners set many variables the build never reads. Cygwin's find and
# xargs fail with "The environment is too large for exec()" at about 30 KB, and
# LibreOffice exports a lot of its own on top.
env_size() { env -0 | wc -c; }
_before="$(env_size)"
for _v in $(compgen -e); do
    case "$_v" in
        JAVA_HOME*|GOROOT*|ANDROID_*|GITHUB_*|RUNNER_*|ACTIONS_*|AZURE_*|AGENT_*|\
        ChocolateyInstall*|CONDA*|GRADLE_*|M2*|MAVEN_*|SBT_*|VCPKG_*|PG*|PSModulePath|\
        RTOOLS*|SELENIUM_*|CHROMEWEBDRIVER|EDGEWEBDRIVER|GECKOWEBDRIVER|IEWebDriver|\
        CABAL_DIR|GHCUP_*|PIPX_*|npm_config_*|DOTNET_*|STATS_*|AZ_*|ANT_HOME|COBERTURA_HOME|WIX)
            unset "$_v" ;;
    esac
done
echo ">> environment: ${_before} -> $(env_size) bytes"

# Clear zero-byte objects left by an interrupted prior run (LNK1136).
if [ -d libreoffice/workdir/CxxObject ]; then
    find libreoffice/workdir/CxxObject -name '*.o' -size 0 -delete 2>/dev/null || true
fi

mkdir -p "$(dirname "$CCACHE_DIR")"
ccache --set-config max_size=5G 2>/dev/null || true

# timeout is Cygwin coreutils; 19200s = 320 minutes. Suspend set -e around
# the pipeline so PIPESTATUS is captured on failure instead of exiting.
set +e
timeout -k 60 19200 ./scripts/build.sh "$JOBS" 2>&1 | tee build.log
BUILD_RC=${PIPESTATUS[0]}
set -e
if [ "$BUILD_RC" -eq 124 ]; then
    echo "ERROR: build timed out at 320 minutes; rerun to resume from the ccache." >&2
fi
exit "$BUILD_RC"
