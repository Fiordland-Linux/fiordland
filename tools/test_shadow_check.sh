#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fails=0
ok() { echo "ok - $1"; }
fail() { echo "FAIL - $1"; fails=$((fails + 1)); }

mkdir -p "$t/bin" "$t/p/sudo" "$t/p/mine" "$t/p/split"
cat > "$t/bin/pacman" <<'EOF'
#!/bin/sh
for a; do last=$a; done
case $last in
  extra/*) exit 1 ;;
  multilib/dbus) echo 2:1.0-1 ;;
  core/sudo) echo "$ARCH_SUDO" ;;
  *) exit 1 ;;
esac
EOF
cat > "$t/bin/vercmp" <<'EOF'
#!/usr/bin/env python3
import sys
def key(v):
    e, _, r = v.rpartition(":")
    return (int(e or 0), [int(x) if x.isdigit() else x for x in r.replace("-", ".").split(".")])
a, b = key(sys.argv[1]), key(sys.argv[2])
print((a > b) - (a < b))
EOF
chmod +x "$t/bin/pacman" "$t/bin/vercmp"
printf 'pkgname=sudo\npkgver=1.9.17.p2\npkgrel=7.2\n' > "$t/p/sudo/PKGBUILD"
printf 'pkgname=mine\npkgver=1\npkgrel=1\n' > "$t/p/mine/PKGBUILD"
printf 'pkgname=(split-a dbus)\nepoch=2\npkgver=1.0\npkgrel=2\n' > "$t/p/split/PKGBUILD"

run() { ARCH_SUDO=$1 PATH="$t/bin:$PATH" PACKAGES_DIR="$t/p" bash "$here/shadow-check.sh" > "$t/out" 2>&1; }

if run 1.9.17.p2-7 && grep -q '^ok sudo 1.9.17.p2-7.2 overrides Arch 1.9.17.p2-7$' "$t/out" && grep -q '^ok dbus 2:1.0-2' "$t/out" && ! grep -q mine "$t/out"; then ok "our newer builds pass and unrelated packages are ignored"; else fail "newer: $(cat "$t/out")"; fi
if ! run 1.9.17.p2-8 && grep -q '^FAIL sudo: Arch has 1.9.17.p2-8' "$t/out"; then ok "a newer Arch release fails the check"; else fail "older: $(cat "$t/out")"; fi
if ! run 1.9.18-1 && grep -q '^FAIL sudo' "$t/out"; then ok "a new upstream version fails the check"; else fail "upstream: $(cat "$t/out")"; fi
rm -r "$t/p/sudo" "$t/p/split"
if run x && grep -q 'no Arch packages are overridden' "$t/out"; then ok "no overrides is reported"; else fail "none: $(cat "$t/out")"; fi

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
