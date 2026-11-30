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
tested() {
	echo "manifest=$(sha256sum "$t/$1/manifest.json" | cut -d' ' -f1)" >"$t/$1/.tested"
}
mk r1 2-1 >/dev/null
mk r2 3-1 >/dev/null

if "$here/deploy.sh" "$t/r1" >"$t/out" 2>&1; then fail "untested release deployed"; else ok "release without a container-test pass refused"; fi
mk r0 9-1 >/dev/null
cp "$t/r0/manifest.json" "$t/r1/x"
echo "manifest=$(sha256sum "$t/r0/manifest.json" | cut -d' ' -f1)" >"$t/r1/.tested"
rm "$t/r1/x"
if "$here/deploy.sh" "$t/r1" >"$t/out" 2>&1; then fail "release with a pass for another manifest deployed"; else ok "pass for a different manifest refused"; fi
[ ! -e "$t/srv/current" ] || fail "current created by a refused deploy"
tested r1
tested r2
"$here/deploy.sh" "$t/r1" >"$t/out" 2>&1 || { cat "$t/out"; fail "first deploy"; }
if [ "$(readlink "$t/srv/current")" = releases/r1 ]; then ok "first deploy points current at r1"; else fail "current after first deploy"; fi
if cmp -s "$here/fiordland-stable.caddy" "$STABLE_CADDY"; then ok "caddy config installed"; else fail "caddy config"; fi
if grep -q 'reload caddy' "$t/systemctl.log"; then ok "caddy reloaded"; else fail "reload"; fi
if [ "$(readlink "$t/deployed")" = "$t/r1" ]; then ok "local deployed link updated"; else fail "deployed link"; fi
if [ ! -e "$t/srv/releases/r1/.deploy" ] && [ ! -e "$t/srv/releases/r1/.tested" ]; then ok "deploy metadata and test marker not uploaded"; else fail "metadata left"; fi
if (cd "$t/srv/releases/r1" && sha256sum --quiet --strict -c .SHA256SUMS) && grep -q ' manifest.json$' "$t/srv/releases/r1/.SHA256SUMS" && grep -q ' extra.files.tar.gz$' "$t/srv/releases/r1/.SHA256SUMS"; then ok "release keeps its checksums on the server"; else fail "server checksums"; fi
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

printf 'x' >>"$t/srv/releases/r2/core.db"
if "$here/deploy.sh" --rollback r2 >"$t/out" 2>&1; then fail "rollback onto a corrupted release"; else ok "rollback refuses a release that fails its checksums"; fi
[ "$(readlink "$t/srv/current")" = releases/r1 ] || fail "current moved by a refused rollback"
if grep -q "^r2 checksums BAD" <<<"$("$here/deploy.sh" --status)"; then ok "status flags the corrupted release"; else fail "status checksums"; fi
truncate -s -1 "$t/srv/releases/r2/core.db"
if "$here/deploy.sh" --rollback r1 >"$t/out" 2>&1; then fail "rollback onto current"; else ok "rollback onto the current release refused"; fi
if "$here/deploy.sh" --rollback ../etc >"$t/out" 2>&1; then fail "rollback to a path"; else ok "rollback id with a slash refused"; fi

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

"$here/deploy.sh" --rollback r2 >"$t/out" 2>&1 || { cat "$t/out"; fail "rollback to a named release"; }
if [ "$(readlink "$t/srv/current")" = releases/r2 ] && [ "$(readlink "$t/srv/previous")" = releases/r4 ]; then ok "rollback to a named older release"; else fail "named rollback links"; fi

if "$here/deploy.sh" --untested "$t/r5" >"$t/out" 2>&1 && [ "$(readlink "$t/srv/current")" = releases/r5 ]; then ok "--untested deploys without a pass"; else cat "$t/out"; fail "--untested"; fi

for i in 6 7 8 9 10 11; do
	cp -a "$t/r2" "$t/r$i"
	sleep 1
	"$here/deploy.sh" "$t/r$i" >"$t/out" 2>&1 || { cat "$t/out"; fail "deploy r$i"; }
done
n=$(find "$t/srv/releases" -mindepth 1 -maxdepth 1 | wc -l)
if [ "$n" = 6 ] && [ "$(cd "$t/srv/releases" && echo *)" = "r10 r11 r6 r7 r8 r9" ]; then ok "keeps six releases including current and previous"; else ls "$t/srv/releases"; fail "pruning kept $n"; fi

exec 8>"$t/srv/.lock"
flock 8
cp -a "$t/r2" "$t/r12"
if STABLE_LOCK_WAIT=1 "$here/deploy.sh" "$t/r12" >"$t/out" 2>&1; then fail "deploy while locked"; else ok "a held lock blocks a second deploy"; fi
exec 8>&-
grep -q 'another deploy holds' "$t/out" || { cat "$t/out"; fail "lock message"; }
[ "$(readlink "$t/srv/current")" = releases/r11 ] || fail "current moved while locked"

mk rlow 1-1 >/dev/null
tested rlow
if "$here/deploy.sh" "$t/rlow" >"$t/out" 2>&1; then fail "downgrade from the served release deployed"; else grep -q "backwards" "$t/out" && ok "release older than what the server serves is refused"; fi
if STABLE_ALLOW_DOWNGRADE=linux "$here/deploy.sh" "$t/rlow" >"$t/out" 2>&1; then ok "STABLE_ALLOW_DOWNGRADE lets a named pkgbase go back"; else cat "$t/out"; fail "allowed downgrade refused"; fi
mv "$t/bin/ssh" "$t/bin/ssh.off"
if STABLE_HOST=local "$here/deploy.sh" "$t/r12" >"$t/out" 2>&1 && [ "$(readlink "$t/srv/current")" = releases/r12 ]; then ok "STABLE_HOST=local deploys without ssh"; else cat "$t/out"; fail "local mode"; fi
mv "$t/bin/ssh.off" "$t/bin/ssh"
echo "$pass passed"
