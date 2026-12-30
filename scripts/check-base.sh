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
revision="${VERSION#"$release".}"
case "$revision" in
    "$VERSION" | "" | *[!0-9]*)
        fail "version ${VERSION} does not match LibreOffice ${LO_VERSION}; expected ${release}.N" ;;
esac

# versionrc (Linux, macOS) or version.ini (Windows). macOS ships several app
# bundles, each with its own copy, so every one of them has to match.
[ -d "$INSTDIR" ] || fail "${INSTDIR} does not exist; run scripts/build.sh first"
found=0
while IFS= read -r rc; do
    found=$((found + 1))
    buildid="$(sed -n 's/^buildid=//p' "$rc" | tr -d '\r')"
    [ "$buildid" = "$LO_REF" ] || fail "${rc} was built from ${buildid:-unknown}, expected ${LO_REF}"
done < <(find "$INSTDIR" \( -name versionrc -o -name version.ini \) -type f)
[ "$found" -gt 0 ] || fail "no versionrc/version.ini under ${INSTDIR}"

echo ">> Base verified: LibreOffice ${LO_VERSION}, commit ${LO_REF}"
