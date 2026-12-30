#!/usr/bin/env bash
set -euo pipefail
repo="$1"
action="$2"
workspace=$(mktemp -d /tmp/eunify-office-qa.XXXXXX)
cleanup() {
    if [[ -n ${office_pid:-} ]]; then kill -TERM "$office_pid" 2>/dev/null || true; fi
    if [[ -n ${x_pid:-} ]]; then kill -TERM "$x_pid" 2>/dev/null || true; fi
    rm -rf -- "$workspace"
}
trap cleanup EXIT

base="$workspace/EUnifyer-Office-26.8.4.1-linux-amd64.deb"
curl -fsSL --retry 3 -o "$base" \
    https://github.com/EUnifyer/eunify-office-dist/releases/download/v26.8.4.1/EUnifyer-Office-26.8.4.1-linux-amd64.deb
printf '%s  %s\n' f234abfd80cde93229e5e1972cc9c38157f9cfa7dd736d20c47bc4a2c5be4226 "$base" | sha256sum --check -
sudo apt-get update -qq
sudo apt-get install -y "$base" xvfb xauth fontconfig fonts-dejavu-core dpkg-dev file
mkdir -p "$repo/libreoffice/instdir"
cp -a --no-preserve=ownership /opt/eunifyer-office/. "$repo/libreoffice/instdir/"
extension="$repo/libreoffice/instdir/share/extensions/auth-gate"
test -d "$extension"
rm -rf -- "$extension"
cp -a "$repo/extensions/auth-gate" "$extension"
"$repo/scripts/package-linux.sh" 26.8.4.2
sudo apt-get install -y "$repo/dist/EUnifyer-Office-26.8.4.2-linux-amd64.deb"
test "$(dpkg-query --showformat='${Version}' --show eunifyer-office)" = 26.8.4.2
test "$(cat /opt/eunifyer-office/version)" = 26.8.4.2
diff -rq "$repo/extensions/auth-gate" /opt/eunifyer-office/share/extensions/auth-gate

export HOME="$workspace/home"
export DISPLAY=:89
export SAL_USE_VCLPLUGIN=gen
mkdir -p "$HOME/.local/bin" "$workspace/profile/user"
: > "$workspace/profile/user/eunifyer_firstrun_v1"
: > "$workspace/profile/user/eunifyer_login_hint_v1"
export EUNIFYER_QA_LAUNCH="$workspace/desktop-launches.txt"
cat > "$HOME/.local/bin/eunifyer-desktop" <<'DESKTOP_STUB'
#!/bin/sh
printf '%s\n' launch >> "$EUNIFYER_QA_LAUNCH"
DESKTOP_STUB
chmod +x "$HOME/.local/bin/eunifyer-desktop"
Xvfb "$DISPLAY" -screen 0 1366x768x24 -nolisten tcp >"$workspace/xvfb.log" 2>&1 &
x_pid=$!
/opt/eunifyer-office/program/soffice "-env:UserInstallation=file://$workspace/profile" \
    --writer --norestore '--accept=socket,host=127.0.0.1,port=20127;urp;StarOffice.ComponentContext' \
    >"$workspace/soffice.log" 2>&1 &
office_pid=$!
if ! /opt/eunifyer-office/program/python "$repo/uno-office-check.py" \
    20127 "$EUNIFYER_QA_LAUNCH" "$workspace" "$action"; then
    cat "$workspace/xvfb.log" "$workspace/soffice.log"
    exit 1
fi

