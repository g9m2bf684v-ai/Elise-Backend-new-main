#!/usr/bin/env bash
# Sandbox test for install.sh: rewrites system paths into a temp root so the
# installer can be exercised without root or a real init system.
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SRC="${HERE}/../install.sh"
ROOT=$(mktemp -d /tmp/elise-sandbox.XXXXXX)
T="$ROOT/install.sh"

sed \
  -e "s#/etc/elise#$ROOT/etc/elise#g" \
  -e "s#/usr/local/elise#$ROOT/usr/local/elise#g" \
  -e "s#/usr/local/bin/elise#$ROOT/usr/local/bin/elise#g" \
  -e "s#/etc/systemd/system#$ROOT/systemd#g" \
  -e "s#/var/log/elise#$ROOT/var/log/elise#g" \
  -e "s#/run/systemd/system#$ROOT/no-systemd#g" \
  -e "s#/etc/init.d/elise#$ROOT/init.d/elise#g" \
  -e "s#/usr/bin/elise#$ROOT/usr/bin/elise#g" \
  "$SRC" >"$T"

# Neutralise root check and the online management CLI download.
python3 - "$T" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
s = s.replace('[[ "$(id -u)" == 0 ]] || die "This command must run as root (try: sudo bash install.sh ...)"', ':')
s = s.replace('''    local staged_cli=""
    if [[ -f "${WORK}/elise/elise.sh" ]]; then''', '''    local staged_cli=""
    if true; then''')
open(p, 'w').write(s)
PY

# Replace install_management_cli with the offline fallback *before* the entry
# guard, and keep the guard itself so both `bash install.sh` and
# `cat install.sh | bash -s --` behave exactly like the shipped script.
python3 - "$T" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
guard = (
    'if [[ -z "${BASH_SOURCE[0]:-}" || "${BASH_SOURCE[0]}" == "$0" ]]; then\n'
    '    main "$@"\n'
    'fi'
)
override = (
    'install_management_cli() {\n'
    '    mkdir -p "$(dirname "$BIN_LINK")"\n'
    '    write_fallback_cli "${BIN_LINK}.new"\n'
    '    chmod 755 "${BIN_LINK}.new"\n'
    '    mv -f "${BIN_LINK}.new" "$BIN_LINK"\n'
    '    ok "Management CLI installed (offline fallback)"\n'
    '}'
)
assert guard in s, 'entry guard not found in install.sh'
s = s.replace(guard, override + '\n\n' + guard)
open(p, 'w').write(s)
PY
chmod +x "$T"

# Make the sandbox exercise the systemd code path on every platform (macOS has
# no systemctl, and CI runners differ): a fake systemctl plus the marker dir
# that detect_service_manager looks for.
mkdir -p "$ROOT/no-systemd" "$ROOT/fakebin"
cat >"$ROOT/fakebin/systemctl" <<'EOS'
#!/usr/bin/env bash
case "${1:-}" in
    is-active)  exit 3 ;;
    is-enabled) exit 1 ;;
    daemon-reload|enable|disable|start|stop|restart|status) exit 0 ;;
    *) exit 0 ;;
esac
EOS
chmod +x "$ROOT/fakebin/systemctl"
export PATH="$ROOT/fakebin:$PATH"

mkdir -p "$ROOT/bin"
cat >"$ROOT/bin/fake-elise" <<'EOF'
#!/bin/sh
echo "elise 1.0.0"
EOF
chmod +x "$ROOT/bin/fake-elise"

pass=0; fail=0
check() { # check <desc> <command...>
    local desc=$1; shift
    if "$@" >/dev/null 2>&1; then
        printf 'PASS %s\n' "$desc"; pass=$((pass + 1))
    else
        printf 'FAIL %s\n' "$desc"; fail=$((fail + 1))
    fi
}
check_not() {
    local desc=$1; shift
    if "$@" >/dev/null 2>&1; then
        printf 'FAIL %s\n' "$desc"; fail=$((fail + 1))
    else
        printf 'PASS %s\n' "$desc"; pass=$((pass + 1))
    fi
}
grepq() { grep -q "$1" "$ROOT/etc/elise/elise.conf"; }

echo "== sandbox: $ROOT"

# 1. plain install, no certificate (VLESS REALITY style)
bash "$T" install --panel-url=https://panel.example.com --api-key=secretkey \
    --node-id=224 --node-type=vless --panel-type=v3board --cert-mode=none \
    --local-binary="$ROOT/bin/fake-elise" --no-start >/dev/null 2>&1
check "install creates the config" test -f "$ROOT/etc/elise/elise.conf"
check "panel type normalized to v2board" grepq '^type=v2board$'
check "panel url stored" grepq '^panel_url=https://panel.example.com$'
check "api key stored" grepq '^panel_key=secretkey$'
check "node id stored" grepq '^node_id=224$'
check "node section has forced node_type" grepq '^node_type=vless$'
check "node section has cert_mode none" grepq '^cert_mode=none$'
check "binary installed" test -x "$ROOT/usr/local/elise/elise"
check "management CLI installed" test -x "$ROOT/usr/local/bin/elise"

# 2. add a second node with a certificate, without touching the first
mkdir -p "$ROOT/etc/elise/cert"
: >"$ROOT/etc/elise/cert/cert.pem"; : >"$ROOT/etc/elise/cert/key.pem"
bash "$T" add --node-id=225 --node-type=hysteria2 --cert-mode=file \
    --cert-file="$ROOT/etc/elise/cert/cert.pem" \
    --key-file="$ROOT/etc/elise/cert/key.pem" --no-start >/dev/null 2>&1
check "second node appended" grepq '^node_id=224,225$'
check "first node section preserved" grepq '^node_type=vless$'
check "second node type hysteria2" bash -c "grep -A 6 '^\[node_225\]$' '$ROOT/etc/elise/elise.conf' | grep -q '^node_type=hysteria2$'"
check "second node cert file" bash -c "grep -A 8 '^\[node_225\]$' '$ROOT/etc/elise/elise.conf' | grep -q '^cert_file=$ROOT/etc/elise/cert/cert.pem$'"
check "second node mode file" bash -c "grep -A 8 '^\[node_225\]$' '$ROOT/etc/elise/elise.conf' | grep -q '^cert_mode=file$'"

# 3. re-running install must not drop the other node
bash "$T" install --panel-url=https://panel.example.com --api-key=secretkey \
    --node-id=224 --node-type=vless --panel-type=v2board --cert-mode=none \
    --local-binary="$ROOT/bin/fake-elise" --no-start >/dev/null 2>&1
check "reinstall keeps node 224" grep -q '^node_id=.*\b224\b' "$ROOT/etc/elise/elise.conf"
check "reinstall keeps node 225" grep -q '^node_id=.*\b225\b' "$ROOT/etc/elise/elise.conf"
check "reinstall keeps hysteria2 node" grep -q '^\[node_225\]$' "$ROOT/etc/elise/elise.conf"

# 4. missing certificate must fail for `add` and roll back the node list
bash "$T" add --node-id=226 --node-type=trojan --cert-mode=file \
    --cert-file="$ROOT/etc/elise/cert/missing.pem" \
    --key-file="$ROOT/etc/elise/cert/missing.key" --no-start >/dev/null 2>&1
check_not "add fails on missing certificate" grep -q '^node_id=.*226' "$ROOT/etc/elise/elise.conf"

# 5. self-signed bootstrap
check "self-signed certificate generated" bash "$T" install \
    --panel-url=https://panel.example.com --api-key=secretkey --node-id=227 \
    --node-type=trojan --cert-mode=file --self-signed \
    --cert-file="$ROOT/etc/elise/cert/self.pem" \
    --key-file="$ROOT/etc/elise/cert/self.key" \
    --local-binary="$ROOT/bin/fake-elise" --no-start
check "self-signed cert exists" test -s "$ROOT/etc/elise/cert/self.pem"

# 6. duplicate add is rejected
check_not "duplicate node rejected" bash "$T" add --node-id=225 --node-type=trojan --cert-mode=none

# 7. status/config output
check "status prints nodes" bash -c "bash '$ROOT/usr/local/bin/elise' status | grep -q 'nodes'"
check "config masks the key" bash -c "bash '$ROOT/usr/local/bin/elise' config | grep -q 'panel_key=\*\*\*\*\*\*\*\*'"

# 7b. offline install from a release tarball shipped next to install.sh
case "$(uname -m)" in
    x86_64|amd64) tarch=amd64 ;;
    *) tarch=arm64 ;;
esac
mkdir -p "$ROOT/dist" "$ROOT/stage/elise/example"
cp "$ROOT/bin/fake-elise" "$ROOT/stage/elise/elise"
tar -czf "$ROOT/dist/elise-linux-${tarch}.tar.gz" -C "$ROOT/stage" elise
bash "$T" install --panel-url=https://panel.example.com --api-key=k \
    --node-id=301 --node-type=shadowsocks --cert-mode=none --no-start >/dev/null 2>&1
check "offline tarball install works" test -x "$ROOT/usr/local/elise/elise"
check "offline tarball node recorded" grep -q '^\[node_301\]$' "$ROOT/etc/elise/elise.conf"

# 7c. release tag parser (pure bash, no python3) used by --beta / latest
cat >"$ROOT/rel-latest.json" <<'JSON'
{ "tag_name": "v2.0.0", "draft": false, "prerelease": false }
JSON
cat >"$ROOT/rel-list.json" <<'JSON'
[
  { "tag_name": "v2.0.9-draft", "draft": true, "prerelease": false },
  { "tag_name": "v2.1.0-beta.1", "draft": false, "prerelease": true },
  { "tag_name": "v2.0.0", "draft": false, "prerelease": false }
]
JSON
awk '/^release_tag_from\(\) \{/{f=1} f{print} f&&/^\}$/{exit}' "$T" >"$ROOT/tagfn.sh"
cat >"$ROOT/tagcall.sh" <<'EOS'
set -euo pipefail
source "$1"
release_tag_from "$2" "$3"
EOS
check "tag parser: latest release" test "$(bash "$ROOT/tagcall.sh" "$ROOT/tagfn.sh" "$ROOT/rel-latest.json" any)" = "2.0.0"
check "tag parser: beta picks prerelease" test "$(bash "$ROOT/tagcall.sh" "$ROOT/tagfn.sh" "$ROOT/rel-list.json" prerelease)" = "2.1.0-beta.1"
check "tag parser: skips draft releases" test "$(bash "$ROOT/tagcall.sh" "$ROOT/tagfn.sh" "$ROOT/rel-list.json" any)" = "2.1.0-beta.1"

# 7d. piped execution (`curl ... | bash -s -- ...`) — the documented path
cat "$T" | bash -s -- install --panel-url=https://panel.example.com --api-key=k \
    --node-id=302 --node-type=vless --cert-mode=none --no-start >/dev/null 2>&1
check "piped install (stdin) works" test -x "$ROOT/usr/local/elise/elise"
check "piped install records the node" grep -q '^\[node_302\]$' "$ROOT/etc/elise/elise.conf"

# 7e. v2node-style invocation: --api-host alias, no subcommand, space separated
bash "$T" --api-host=https://panel.example.com --api-key=k \
    --node-id=303 --node-type=vless --cert-mode=none --no-start >/dev/null 2>&1
check "v2node style (--api-host, no subcommand)" grep -q '^\[node_303\]$' "$ROOT/etc/elise/elise.conf"
check "v2node style keeps panel url" grep -q '^panel_url=https://panel.example.com$' "$ROOT/etc/elise/elise.conf"

# 7f. space separated values + underscore flag names
bash "$T" install --panel_url https://panel.example.com --api_key k2 \
    --node_id 304 --node_type trojan --cert_mode none --no-start >/dev/null 2>&1
check "space separated values work" grep -q '^\[node_304\]$' "$ROOT/etc/elise/elise.conf"
check "underscore flags accepted" grep -q '^panel_key=k2$' "$ROOT/etc/elise/elise.conf"
check "space separated node type" grep -A 3 '^\[node_304\]$' "$ROOT/etc/elise/elise.conf" | grep -q '^node_type=trojan$'

# 7g. --panel-insecure writes panel_insecure=true
bash "$T" install --panel-url=https://panel.example.com --api-key=k \
    --node-id=305 --node-type=vless --cert-mode=none --panel-insecure --no-start >/dev/null 2>&1
check "panel-insecure flag stored" grep -q '^panel_insecure=true$' "$ROOT/etc/elise/elise.conf"
check "panel-insecure keeps the node" grep -q '^\[node_305\]$' "$ROOT/etc/elise/elise.conf"

# 8. uninstall keeps the config, purge removes it
bash "$T" uninstall >/dev/null 2>&1
check "uninstall keeps /etc/elise" test -f "$ROOT/etc/elise/elise.conf"
check_not "binary removed" test -x "$ROOT/usr/local/elise/elise"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
echo "sandbox at $ROOT"
[[ "$fail" == 0 ]]
