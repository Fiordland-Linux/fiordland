#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fails=0
ok() { echo "ok - $1"; }
fail() { echo "FAIL - $1"; fails=$((fails + 1)); }
check() { local name=$1; shift; if "$@"; then ok "$name"; else fail "$name"; fi; }

mkdir -p "$t/bin" "$t/etc" "$t/run"
sed "s#/etc/#$t/etc/#g; s#/run/#$t/run/#g; s#sleep 2#true#" "$here/../packages/fiordland-base/files/dns" > "$t/dns"
cat > "$t/bin/systemctl" <<'B'
#!/usr/bin/env bash
echo "systemctl $*" >> "$T/calls"
B
cat > "$t/bin/resolvectl" <<'B'
#!/usr/bin/env bash
[ -e "$T/dns-ok" ]
B
cat > "$t/bin/id" <<'B'
#!/usr/bin/env bash
echo 0
B
chmod +x "$t"/bin/*
export T=$t PATH=$t/bin:$PATH
reset() { rm -rf "${t:?}/etc" "$t/calls" "$t/dns-ok"; mkdir -p "$t/etc"; echo "nameserver 192.168.1.1" > "$t/etc/resolv.conf"; }

reset
touch "$t/dns-ok"
check "tls works when lookups work" bash "$t/dns" tls
check "tls: conf written" grep -q "DNSOverTLS=yes" "$t/etc/systemd/resolved.conf.d/50-fiordland-tls.conf"
check "tls: resolv.conf points at the stub" test "$(readlink "$t/etc/resolv.conf")" = "$t/run/systemd/resolve/stub-resolv.conf"
check "tls: old resolv.conf kept" grep -q 192.168.1.1 "$t/etc/resolv.conf.fiordland-old"
check "mode shows tls" test "$(bash "$t/dns")" = tls

reset
if out=$(bash "$t/dns" tls 2>&1); then fail "tls without working lookups should fail"; else ok "tls fails when lookups fail"; fi
check "rollback: conf gone" test ! -e "$t/etc/systemd/resolved.conf.d/50-fiordland-tls.conf"
check "rollback: resolv.conf restored" grep -q 192.168.1.1 "$t/etc/resolv.conf"
check "rollback: resolv.conf not a link" test ! -L "$t/etc/resolv.conf"
check "rollback: says why" grep -q "put back as it was" <<<"$out"
check "rollback: mode shows default" test "$(bash "$t/dns")" = default

reset
ln -sfn "$t/run/systemd/resolve/stub-resolv.conf" "$t/etc/resolv.conf"
bash "$t/dns" tls >/dev/null 2>&1 || true
check "rollback keeps an existing stub link" test "$(readlink "$t/etc/resolv.conf")" = "$t/run/systemd/resolve/stub-resolv.conf"

reset
touch "$t/dns-ok"
bash "$t/dns" tls >/dev/null
check "default removes the conf" bash "$t/dns" default
check "default: mode shows default" test "$(bash "$t/dns")" = default

echo "$fails failed"
[ "$fails" -eq 0 ]
