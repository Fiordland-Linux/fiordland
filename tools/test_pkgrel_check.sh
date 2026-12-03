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
mkdir -p "$T/packages/tool/files" "$T/packages/kereru" "$T/kereru/src"
printf 'pkgname=tool\npkgver=1\npkgrel=1\n' > "$T/packages/tool/PKGBUILD"
echo a > "$T/packages/tool/files/run"
printf 'pkgname=kereru\npkgver=1\npkgrel=1\n' > "$T/packages/kereru/PKGBUILD"
echo a > "$T/kereru/src/main.rs"
g add -A && g commit -qm base && g tag base

check "nothing changed passes" pass "$(run)"
echo b > "$T/packages/tool/files/run"; g commit -qam change
check "a package file change without a bump fails" fail "$(run)"
sed -i 's/pkgrel=1/pkgrel=2/' "$T/packages/tool/PKGBUILD"; g commit -qam bump
check "a bumped pkgrel passes" pass "$(run)"
echo b > "$T/kereru/src/main.rs"; g commit -qam src
check "a source change without a bump fails" fail "$(run)"
sed -i 's/pkgrel=1/pkgrel=2/' "$T/packages/kereru/PKGBUILD"; g commit -qam bump2
check "a source change with a bump passes" pass "$(run)"
mkdir -p "$T/packages/new"; printf 'pkgname=new\npkgver=1\npkgrel=1\n' > "$T/packages/new/PKGBUILD"; g add -A; g commit -qm new
check "a new package passes" pass "$(run)"

[ "$fails" = 0 ] && echo ok
exit "$fails"
