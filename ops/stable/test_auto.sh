#!/usr/bin/env bash
set -euo pipefail
here=$(dirname "$(readlink -f "$0")")
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/ops" "$t/state/cache"
cp "$here/auto.sh" "$here/stablectl.py" "$here/always-security" "$t/ops/"
printf 'base=2026/11/16\n' >"$t/ops/channel"
: >"$t/ops/security-overrides"
cat >"$t/ops/container-test.sh" <<'SH'
#!/usr/bin/env bash
echo "ct $(basename "$1") ${*:3}" >>"$STABLE_STATE/../calls"
[ -z "${CT_FAIL:-}" ]
SH
cat >"$t/ops/deploy.sh" <<'SH'
#!/usr/bin/env bash
echo "deploy $(basename "$1")" >>"$STABLE_STATE/../calls"
exit "${DEPLOY_RC:-0}"
SH
chmod +x "$t/ops"/*.sh
export STABLE_STATE="$t/state" STABLE_TRACKER=""

pass=0
ok() { pass=$((pass + 1)); echo "ok $pass - $*"; }
fail() { echo "FAIL: $*"; cat "$t/out" 2>/dev/null; exit 1; }

snap() {
	python3 -I - "$here" "$STABLE_STATE/cache/$1" "$2" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from pathlib import Path
import test_stablectl as ts
d, v = Path(sys.argv[2]), sys.argv[3]
ts.write_snapshot(d, {"core": [ts.pkg("linux", v), ts.pkg("zlib", "1-1")]})
(d / ".complete").write_text("")
PY
}
run() { STABLE_TODAY=$1 "$t/ops/auto.sh" "${@:2}" >"$t/out" 2>&1; }
calls() { cat "$t/calls" 2>/dev/null; : >"$t/calls"; }
chan() { tr '\n' ' ' <"$STABLE_STATE/channel"; }
snap 2026-11-16 1-1
snap 2026-11-19 2-1
snap 2026-11-20 3-1
snap 2026-11-21 4-1
snap 2026-11-29 5-1

snap 2026-10-01 0-1
mkdir -p "$STABLE_STATE/cache/container/run/old" "$STABLE_STATE/cache/container/run/new"
touch -d '30 days ago' "$STABLE_STATE/cache/2026-10-01" "$STABLE_STATE/cache/2026-11-16" "$STABLE_STATE/cache/container/run/old"
run 2026/11/20 || fail "first run"
if [ ! -e "$STABLE_STATE/cache/2026-10-01" ] && [ -d "$STABLE_STATE/cache/2026-11-16" ] && [ ! -e "$STABLE_STATE/cache/container/run/old" ] && [ -d "$STABLE_STATE/cache/container/run/new" ]; then ok "old snapshots and test runs pruned, the channel base kept"; else fail "cache pruning"; fi
c=$(calls)
if grep -q '^ct .* --from 2026/11/16$' <<<"$c" && grep -q '^deploy ' <<<"$c"; then ok "first run tests from the base snapshot and deploys"; else fail "first run calls: $c"; fi
if [ "$(chan)" = "base=2026/11/16 source=2026/11/19 " ] && grep -q '^linux	' "$STABLE_STATE/security-overrides"; then ok "state records the source date and the linux override"; else fail "state after first run: $(chan)"; fi
first=$(readlink -f "$STABLE_STATE/releases/deployed")
if grep -q '"linux"' "$first/manifest.json" && grep -q '2-1' "$first/manifest.json"; then ok "deployed release carries linux 2-1"; else fail "release content"; fi
if grep -q 'mode security' "$t/out"; then ok "a 4 day old base runs the security lane"; else fail mode; fi

run 2026/11/20 || fail "second run"
if [ -z "$(calls)" ] && grep -q 'nothing to do' "$t/out" && [ "$(find "$STABLE_STATE/releases" -mindepth 1 -maxdepth 1 -type d | wc -l)" = 1 ]; then ok "unchanged dbs are not tested, deployed or kept"; else fail "second run"; fi

sleep 1
run 2026/11/21 || fail "third run"
c=$(calls)
if grep -q "^ct .* --prev-release $first\$" <<<"$c" && grep -q '^deploy ' <<<"$c"; then ok "new fixes are tested as an upgrade from the deployed release"; else fail "third run calls: $c"; fi
second=$(readlink -f "$STABLE_STATE/releases/deployed")
[ "$second" != "$first" ] || fail "deployed link not moved"

cp "$STABLE_STATE/channel" "$t/chan.before"
sleep 1
if CT_FAIL=1 run 2026/11/22; then fail "run with a failing container test"; fi
if ! grep -q '^deploy' <<<"$(calls)" && cmp -s "$t/chan.before" "$STABLE_STATE/channel" && [ "$(readlink -f "$STABLE_STATE/releases/deployed")" = "$second" ]; then ok "a failed container test deploys nothing and keeps the state"; else fail "after failed test"; fi

sleep 1
if DEPLOY_RC=1 run 2026/11/22; then fail "run with a failing deploy"; fi
calls >/dev/null
if cmp -s "$t/chan.before" "$STABLE_STATE/channel" && [ "$(readlink -f "$STABLE_STATE/releases/deployed")" = "$second" ]; then ok "a failed deploy keeps the state"; else fail "after failed deploy"; fi

sleep 1
DEPLOY_RC=3 run 2026/11/22 && fail "unverified deploy reported success"
calls >/dev/null
if [ "$(sed -n 's/^source=//p' "$STABLE_STATE/channel")" = 2026/11/21 ] && [ "$(readlink -f "$STABLE_STATE/releases/deployed")" != "$second" ]; then ok "an installed but unverified deploy records the state and exits non-zero"; else fail "after rc 3"; fi

sleep 1
run 2026/11/30 || fail "promote run"
if grep -q 'mode promote' "$t/out" && [ "$(chan)" = "base=2026/11/29 " ] && [ ! -s "$STABLE_STATE/security-overrides" ] && grep -q '^deploy' <<<"$(calls)"; then ok "a 14 day old base is promoted to yesterday's snapshot"; else fail "promote: $(chan)"; fi

n=$(find "$STABLE_STATE/releases" -mindepth 1 -maxdepth 1 -type d ! -name '.*' | wc -l)
if [ "$n" -le 4 ] && [ -d "$(readlink -f "$STABLE_STATE/releases/deployed")" ]; then ok "local releases pruned to four and the deployed one kept"; else fail "kept $n"; fi

rm -rf "${STABLE_STATE:?}/releases" "$STABLE_STATE/channel" "$STABLE_STATE/security-overrides"
STABLE_MAX_BASES=0 run 2026/11/20 || fail "oversized closure run"
if grep -q 'promoting 2026/11/19 instead' "$t/out" && [ "$(chan)" = "base=2026/11/19 " ]; then ok "an oversized security closure falls back to promotion"; else fail "fallback: $(chan)"; fi
calls >/dev/null

exec 8>"$STABLE_STATE/.lock"
flock 8
if run 2026/11/21 && grep -q 'another auto.sh run' "$t/out" && [ -z "$(calls)" ]; then ok "a held lock skips the run"; else fail lock; fi
exec 8>&-

if [ -z "$(find "$STABLE_STATE" -maxdepth 1 -name '.run-*')" ]; then ok "work dirs cleaned up"; else fail "run dirs left"; fi
noexec=$(cd "$here" && for f in *.sh; do [ -x "$f" ] || echo "$f"; done)
if [ -z "$noexec" ]; then ok "every script in ops/stable is executable"; else fail "not executable: $noexec"; fi
echo "$pass passed"
