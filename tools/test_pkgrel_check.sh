#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fails=0
check() {
  if [ "$2" = "$3" ]; then echo "ok $1"; else echo "FAIL $1: wanted [$2], got [$3]"; fails=$((fails + 1)); fi
}
g() { git -C "$T" -c user.name=t -c user.email=t@t "$@"; }
run() { (cd "$T" && bash "$here/tools/pkgrel-check.sh" base >/dev/null 2>&1) && echo pass || echo fail; }

g init -q
mkdir -p "$T/packages/tool/files" "$T/packages/crest" "$T/crest/services" "$T/crest/tests"
printf 'pkgname=tool\npkgver=1\npkgrel=1\n' > "$T/packages/tool/PKGBUILD"
echo a > "$T/packages/tool/files/run"
printf 'pkgname=crest\npkgver=1\npkgrel=1\n' > "$T/packages/crest/PKGBUILD"
echo a > "$T/crest/services/Clip.qml"
echo a > "$T/crest/tests/t.qml"
g add -A && g commit -qm base && g tag base

check "nothing changed passes" pass "$(run)"
echo b > "$T/packages/tool/files/run"; g commit -qam change
check "a package file change without a bump fails" fail "$(run)"
sed -i 's/pkgrel=1/pkgrel=2/' "$T/packages/tool/PKGBUILD"; g commit -qam bump
check "a bumped pkgrel passes" pass "$(run)"
echo b > "$T/crest/tests/t.qml"; g commit -qam tests
check "a crest test change needs no bump" pass "$(run)"
echo b > "$T/crest/services/Clip.qml"; g commit -qam clip
check "a crest source change without a bump fails" fail "$(run)"
sed -i 's/pkgrel=1/pkgrel=2/' "$T/packages/crest/PKGBUILD"; g commit -qam bump2
check "a crest bump passes" pass "$(run)"
mkdir -p "$T/packages/new"; printf 'pkgname=new\npkgver=1\npkgrel=1\n' > "$T/packages/new/PKGBUILD"; g add -A; g commit -qm new
check "a new package passes" pass "$(run)"

[ "$fails" = 0 ] && echo ok
exit "$fails"
