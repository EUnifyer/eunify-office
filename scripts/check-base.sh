#!/bin/bash
# check-base.sh — refuse to package a build whose LibreOffice base does not match
# config/libreoffice.env or the version it is about to be released under.
#
# The version number users see must tell them which LibreOffice security fixes
# they have, so it is compared with the build ID compiled into the binaries, not
# with the source checkout.
#
# Usage: ./scripts/check-base.sh VERSION [INSTDIR]
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:?usage: check-base.sh VERSION [INSTDIR]}"
INSTDIR="${2:-${ROOT_DIR}/libreoffice/instdir}"
# shellcheck source=../config/libreoffice.env
source "${LO_ENV_FILE:-${ROOT_DIR}/config/libreoffice.env}"

fail() { echo "ERROR: $*" >&2; exit 1; }

# 26.8.4.1 -> 26.8.4; the last component is ours to bump between rebuilds.
release="${LO_VERSION%.*}"
case "$VERSION" in
    "$release".*) ;;
    *) fail "version ${VERSION} does not match LibreOffice ${LO_VERSION}; expected ${release}.N" ;;
esac

# versionrc (Linux, macOS) or version.ini (Windows)
rc="$(find "$INSTDIR" \( -name versionrc -o -name version.ini \) -type f 2>/dev/null | head -1)"
[ -n "$rc" ] || fail "no versionrc/version.ini under ${INSTDIR}"
buildid="$(sed -n 's/^buildid=//p' "$rc" | tr -d '\r')"
[ "$buildid" = "$LO_REF" ] || fail "${rc} was built from ${buildid:-unknown}, expected ${LO_REF}"

echo ">> Base verified: LibreOffice ${LO_VERSION}, commit ${LO_REF}"
