#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."
root=$PWD
chroot=$root/chroot
out=$root/packages/aur/out
mkdir -p "$out"

[ $# -gt 0 ] || exit 0
order=("$@")

sudo arch-nspawn "$chroot/root" pacman -Syu --noconfirm >/dev/null

for p in "${order[@]}"; do
  echo ":: $p"
  cd "$root/packages/aur/$p"
  rm -f ./*.pkg.tar.zst
  deps=()
  for f in "$out"/*.pkg.tar.zst; do [ -e "$f" ] && [[ $f != *-debug-* ]] && deps+=(-I "$f"); done
  makechrootpkg -c -r "$chroot" "${deps[@]}" -- --noconfirm --skippgpcheck
  rm -f ./*-debug-*.pkg.tar.zst
  for f in ./*.pkg.tar.zst; do
    name=$(tar -xOf "$f" .PKGINFO | awk -F' = ' '$1=="pkgname"{print $2}')
    rm -f "$out/$name"-[0-9r]*.pkg.tar.zst
    mv "$f" "$out/"
  done
done
ls -1 "$out"
