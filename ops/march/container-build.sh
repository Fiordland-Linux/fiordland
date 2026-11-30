#!/usr/bin/env bash
set -euo pipefail
pkgbase=${1:?usage: march-build PKGBASE VERSION LEVEL [check|nocheck]}
version=${2:?}
level=${3:?}
check=${4:-check}
jobs=${JOBS:-4}
out=/out

[[ $pkgbase =~ ^[a-z0-9@_+][a-z0-9@._+-]*$ ]] || { echo "bad pkgbase $pkgbase" >&2; exit 2; }
[[ $version =~ ^([0-9]+:)?[A-Za-z0-9._+]+-[0-9]+(\.[0-9]+)?$ ]] || { echo "bad version $version" >&2; exit 2; }
[[ $jobs =~ ^[0-9]+$ ]] || { echo "bad JOBS $jobs" >&2; exit 2; }
case $level in
  generic) march=x86-64 ;;
  v3) march=x86-64-v3 ;;
  v4) march=x86-64-v4 ;;
  *) echo "bad level $level" >&2; exit 2 ;;
esac
case $check in
  check) nocheck=() ;;
  nocheck|nocheck-host-cpu) nocheck=(--nocheck) ;;
  *) echo "bad check mode $check" >&2; exit 2 ;;
esac
tag=${version/:/-}

cat > /etc/makepkg.conf.d/zz-fiordland-march.conf <<EOF
MAKEFLAGS="-j$jobs"
CFLAGS="\${CFLAGS/-march=x86-64 /-march=$march }"
CXXFLAGS="\${CXXFLAGS/-march=x86-64 /-march=$march }"
FFLAGS="\${FFLAGS/-march=x86-64 /-march=$march }"
FCFLAGS="\${FCFLAGS/-march=x86-64 /-march=$march }"
RUSTFLAGS="\$RUSTFLAGS -C target-cpu=$march"
EOF

flags=$(
  . /etc/makepkg.conf
  [ -f /etc/makepkg.conf.d/fortran.conf ] && . /etc/makepkg.conf.d/fortran.conf
  [ -f /etc/makepkg.conf.d/rust.conf ] && . /etc/makepkg.conf.d/rust.conf
  . /etc/makepkg.conf.d/zz-fiordland-march.conf
  printf '%s\n' "$CFLAGS" "$CXXFLAGS" "$FFLAGS" "$RUSTFLAGS"
)
want=$(printf -- '-march=%s -mtune=generic' "$march")
while IFS= read -r line; do
  case $line in
    *"-C target-cpu=$march"*) ;;
    *"$want"*) ;;
    *) echo "makepkg flags do not carry $want: $line" >&2; exit 3 ;;
  esac
done <<< "$flags"

src=/home/builder/src
rm -rf "$src"
cd /home/builder
runuser -u builder -- git -c advice.detachedHead=false clone -q --depth 1 --branch "$tag" "https://gitlab.archlinux.org/archlinux/packaging/packages/$pkgbase.git" "$src"
cd "$src"
info=$(runuser -u builder -- makepkg --printsrcinfo)
got_ver=$(awk '$1 == "pkgver" { print $3; exit }' <<< "$info")
got_rel=$(awk '$1 == "pkgrel" { print $3; exit }' <<< "$info")
got_epoch=$(awk '$1 == "epoch" { print $3; exit }' <<< "$info")
got=${got_epoch:+$got_epoch:}$got_ver-$got_rel
[ "$got" = "$version" ] || { echo "tag $tag builds $got, not $version" >&2; exit 3; }
got_base=$(awk '$1 == "pkgbase" { print $3; exit }' <<< "$info")
[ "$got_base" = "$pkgbase" ] || { echo "repo $pkgbase is pkgbase $got_base" >&2; exit 3; }

if compgen -G "$src/keys/pgp/*.asc" >/dev/null; then
  runuser -u builder -- gpg -q --import "$src"/keys/pgp/*.asc
fi

pacman -Syu --noconfirm >/dev/null
runuser -u builder -- env PKGDEST="$src/pkgs" makepkg --syncdeps --noconfirm --cleanbuild "${nocheck[@]}"

mkdir -p "$out"
shopt -s nullglob
n=0
for f in "$src"/pkgs/*.pkg.tar.zst; do
  case ${f##*/} in *-debug-*) continue ;; esac
  install -m644 "$f" "$out/"
  n=$((n + 1))
done
[ "$n" -gt 0 ] || { echo "no packages built" >&2; exit 4; }
{
  printf 'pkgbase=%s\nversion=%s\nlevel=%s\nmarch=%s\ncheck=%s\n' "$pkgbase" "$version" "$level" "$march" "$check"
  printf 'commit=%s\n' "$(runuser -u builder -- git -C "$src" rev-parse HEAD)"
  printf 'image=%s\n' "$(paste -sd' ' /etc/fiordland-march-image)"
  printf 'gcc=%s\n' "$(pacman -Q gcc | cut -d' ' -f2)"
  printf 'glibc=%s\n' "$(pacman -Q glibc | cut -d' ' -f2)"
  printf 'cflags=%s\n' "$(head -1 <<< "$flags")"
} > "$out/BUILD"
