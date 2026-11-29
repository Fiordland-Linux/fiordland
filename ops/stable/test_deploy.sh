#!/usr/bin/env bash
set -euo pipefail
here=$(dirname "$(readlink -f "$0")")
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/bin" "$t/srv" "$t/etc"
cat >"$t/bin/ssh" <<'SH'
#!/usr/bin/env bash
shift
if [ $# -eq 1 ]; then exec bash -c "$1"; fi
exec "$@"
SH
cat >"$t/bin/caddy" <<'SH'
#!/usr/bin/env bash
[ -z "${CADDY_FAIL:-}" ]
SH
cat >"$t/bin/systemctl" <<'SH'
#!/usr/bin/env bash
echo "systemctl $*" >>"$STABLE_ROOT/../systemctl.log"
SH
chmod +x "$t/bin"/*
export PATH="$t/bin:$PATH" STABLE_ROOT="$t/srv" STABLE_CADDY="$t/etc/fiordland-stable.caddy" STABLE_NO_VERIFY=1 STABLE_HOST=test

pass=0
ok() { pass=$((pass + 1)); echo "ok $pass - $*"; }
fail() { echo "FAIL: $*"; exit 1; }

mk() {
	python3 -I - "$here" "$t/cache" "$t/$1" "$2" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from pathlib import Path
import test_stablectl as ts
import stablectl as sc
cache, out, ver = Path(sys.argv[2]), sys.argv[3], sys.argv[4]
for d, v in (("2026-11-16", "1-1"), ("2026-11-29", ver)):
    ts.write_snapshot(cache / d, {"core": [ts.pkg("linux", v)]})
    (cache / d / ".complete").write_text("")
chan = cache / "chan"
chan.write_text("base=2026/11/16\nsource=2026/11/29\n")
ov = cache / "ov"
ov.write_text("linux\t2026-11-29\ttest\n")
sc.main(["--cache", str(cache), "--channel", str(chan), "--overrides", str(ov), "build", "--out", out])
PY
}
mk r1 2-1 >/dev/null
mk r2 3-1 >/dev/null

"$here/deploy.sh" "$t/r1" >"$t/out" 2>&1 || { cat "$t/out"; fail "first deploy"; }
if [ "$(readlink "$t/srv/current")" = releases/r1 ]; then ok "first deploy points current at r1"; else fail "current after first deploy"; fi
if cmp -s "$here/fiordland-stable.caddy" "$STABLE_CADDY"; then ok "caddy config installed"; else fail "caddy config"; fi
if grep -q 'reload caddy' "$t/systemctl.log"; then ok "caddy reloaded"; else fail "reload"; fi
if [ "$(readlink "$t/deployed")" = "$t/r1" ]; then ok "local deployed link updated"; else fail "deployed link"; fi
if [ ! -e "$t/srv/releases/r1/.deploy" ]; then ok "deploy metadata not served"; else fail "metadata left"; fi
: >"$t/systemctl.log"

"$here/deploy.sh" "$t/r2" >"$t/out" 2>&1 || { cat "$t/out"; fail "second deploy"; }
if [ "$(readlink "$t/srv/current")" = releases/r2 ] && [ "$(readlink "$t/srv/previous")" = releases/r1 ]; then ok "second deploy keeps r1 as previous"; else fail "symlinks after second deploy"; fi
if [ ! -s "$t/systemctl.log" ]; then ok "unchanged caddy config is not reloaded"; else fail "needless reload"; fi

if "$here/deploy.sh" "$t/r2" >"$t/out" 2>&1; then fail "redeploy of an existing id"; else ok "existing release id refused"; fi
[ "$(readlink "$t/srv/current")" = releases/r2 ] || fail "current moved after refused deploy"
if [ ! -e "$t/srv/releases/.incoming-r2" ]; then ok "refused upload cleaned up"; else fail "incoming left"; fi

before=$(stat -c %Y "$t/srv/releases/r1/core.db")
touch -d '2026-01-01' "$t/srv/releases/r1"/*.db
"$here/deploy.sh" --rollback >"$t/out" 2>&1 || { cat "$t/out"; fail rollback; }
if [ "$(readlink "$t/srv/current")" = releases/r1 ] && [ "$(readlink "$t/srv/previous")" = releases/r2 ]; then ok "rollback swaps current and previous"; else fail "rollback links"; fi
if [ "$(stat -c %Y "$t/srv/releases/r1/core.db")" -ge "$before" ]; then ok "rollback refreshes db mtimes"; else fail "rollback mtimes"; fi

cp -a "$t/r2" "$t/r3"
printf 'x' >>"$t/r3/core.db"
if "$here/deploy.sh" "$t/r3" >"$t/out" 2>&1; then fail "tampered release deployed"; else ok "release failing check is refused"; fi

cp -a "$t/r2" "$t/r4"
printf 'stale\n' >"$STABLE_CADDY"
"$here/deploy.sh" "$t/r4" >"$t/out" 2>&1 || { cat "$t/out"; fail "deploy over a differing caddy config"; }
if cmp -s "$here/fiordland-stable.caddy" "$STABLE_CADDY"; then ok "differing caddy config replaced"; else fail "caddy not replaced"; fi

cp -a "$t/r2" "$t/r5"
printf 'old\n' >"$STABLE_CADDY"
if CADDY_FAIL=1 "$here/deploy.sh" "$t/r5" >"$t/out" 2>&1; then fail "deploy with a rejected caddy config"; else ok "rejected caddy config fails the deploy"; fi
if [ "$(readlink "$t/srv/current")" = releases/r4 ] && [ "$(readlink "$t/srv/previous")" = releases/r1 ] && [ "$(cat "$STABLE_CADDY")" = old ]; then ok "rejected caddy config restores config and current"; else fail "restore after caddy rejection"; fi

status=$("$here/deploy.sh" --status)
if grep -q 'current: releases/r4' <<<"$status"; then ok "status shows current"; else fail status; fi
echo "$pass passed"
