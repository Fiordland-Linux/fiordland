#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fails=0
ok() { echo "ok - $1"; }
fail() { echo "FAIL - $1"; fails=$((fails + 1)); }
mkdir -p "$t/bin"
printf '#!/bin/sh\necho 0\n' > "$t/bin/id"
chmod +x "$t/bin/id"
sed "s#/run/lock#$t/lock#g" "$here/../packages/fiordland-base/files/lib.sh" > "$t/lib.sh"
holder() { PATH=$t/bin:$PATH bash -c ". '$t/lib.sh'; die() { echo \"\$*\" >&2; exit 1; }; helper_lock; touch '$t/held'; sleep 3"; }
second() { PATH=$t/bin:$PATH bash -c ". '$t/lib.sh'; die() { echo \"\$*\" >&2; exit 1; }; helper_lock; echo got-lock"; }
holder &
for _ in $(seq 50); do [ -e "$t/held" ] && break; sleep 0.1; done
if out=$(second 2>&1); then fail "second run got the lock"; else ok "second run refused while the first holds it"; fi
if grep -q "Another Fiordland tool" <<<"$out"; then ok "says why"; else fail "message: $out"; fi
out=$(PATH=$t/bin:$PATH FIORDLAND_HELPER_LOCKED=1 bash -c ". '$t/lib.sh'; helper_lock; echo nested-ok" 2>&1)
if [ "$out" = nested-ok ]; then ok "nested call inside a locked run passes"; else fail "nested: $out"; fi
wait
if [ "$(second 2>&1)" = got-lock ]; then ok "lock free after the first exits"; else fail "lock not released"; fi
out=$(bash -c ". '$t/lib.sh'; helper_lock; echo user-ok" 2>&1)
if [ "$out" = user-ok ]; then ok "non-root runs skip the lock"; else fail "non-root: $out"; fi
echo "$fails failed"
[ "$fails" -eq 0 ]
