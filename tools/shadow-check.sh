#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."

dir=${PACKAGES_DIR:-packages}
failed=0
shadowed=0

ours() {
  bash -c '. "$1"; v=$pkgver-$pkgrel; [ -z "${epoch:-}" ] || v=$epoch:$v; for n in "${pkgname[@]}"; do printf "%s %s\n" "$n" "$v"; done' _ "$1"
}

for pkgbuild in "$dir"/*/PKGBUILD; do
  while read -r name ver; do
    arch=
    for repo in core extra multilib; do
      arch=$(pacman -Sddp --print-format %v -- "$repo/$name" 2>/dev/null) && break
      arch=
    done
    [ -n "$arch" ] || continue
    shadowed=1
    if [ "$(vercmp "$arch" "$ver")" -gt 0 ]; then
      echo "FAIL $name: Arch has $arch, our $ver hides it, drop or rebase $pkgbuild" >&2
      failed=1
    else
      echo "ok $name $ver overrides Arch $arch"
    fi
  done < <(ours "$pkgbuild")
done
[ "$shadowed" = 1 ] || echo "no Arch packages are overridden"
exit "$failed"
