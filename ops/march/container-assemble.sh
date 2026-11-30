#!/usr/bin/env bash
set -euo pipefail
usage() {
  echo "usage: march-assemble overlay PKGNAME LEVEL STAMP | meta LEVEL STAMP OVERLAY..." >&2
  exit 2
}
mode=${1:-}
shift || usage
in=/in
out=/out
url=https://fiordlandlinux.org/docs/optimized-libraries/

hwcap_of() {
  case $1 in
    v3) echo x86-64-v3 ;;
    v4) echo x86-64-v4 ;;
    *) echo "bad level $1" >&2; exit 2 ;;
  esac
}

field() {
  awk -v k="$1" '$1 == k && $2 == "=" { sub(/^[^=]*= /, ""); print }' "$2"
}

quote_list() {
  local x
  for x in "$@"; do printf "'%s' " "${x//\'/}"; done
}

build_pkg() {
  local dir=$1
  chown -R builder: "$dir"
  (cd "$dir" && runuser -u builder -- env PKGDEST="$dir/pkgs" makepkg --nodeps --noconfirm >/dev/null)
  mkdir -p "$out"
  install -m644 "$dir"/pkgs/*.pkg.tar.zst "$out/"
}

overlay() {
  local pkgname=${1:?} level=${2:?} stamp=${3:?} hwcap work stage vdir version file meta n=0 lic=() descs=() l
  [[ $pkgname =~ ^[a-z0-9@_+][a-z0-9@._+-]*$ ]] || { echo "bad pkgname $pkgname" >&2; exit 2; }
  [[ $stamp =~ ^[0-9]{8}\.[0-9]{6}$ ]] || { echo "bad stamp $stamp" >&2; exit 2; }
  hwcap=$(hwcap_of "$level")
  work=$(mktemp -d /tmp/assemble.XXXXXX)
  stage=$work/stage
  for vdir in "$in"/*/; do
    version=${vdir%/}
    version=${version##*/}
    meta=
    for file in "$vdir"*.pkg.tar.zst; do
      [ -e "$file" ] || continue
      bsdtar -xOf "$file" .PKGINFO > "$work/PKGINFO"
      [ "$(field pkgname "$work/PKGINFO")" = "$pkgname" ] || continue
      [ "$(field pkgver "$work/PKGINFO")" = "$version" ] || { echo "$file is not $pkgname $version" >&2; exit 3; }
      meta=$file
      break
    done
    [ -n "$meta" ] || { echo "no $pkgname package in $vdir" >&2; exit 3; }
    rm -rf "$work/x"
    mkdir -p "$work/x"
    bsdtar -xf "$meta" -C "$work/x" usr/lib usr/share/licenses 2>/dev/null || bsdtar -xf "$meta" -C "$work/x" usr/lib
    local dest=$stage/usr/lib/fiordland-march/$hwcap/$pkgname/$version found=0 so
    for file in "$work"/x/usr/lib/*; do
      [ -f "$file" ] && [ ! -L "$file" ] || continue
      so=$(readelf -d "$file" 2>/dev/null | sed -n 's/.*(SONAME).*Library soname: \[\(.*\)\]/\1/p')
      [ -n "$so" ] || continue
      [[ $so =~ ^[A-Za-z0-9._+-]+$ ]] || { echo "odd soname $so" >&2; exit 3; }
      install -Dm755 "$file" "$dest/$so"
      found=1
    done
    [ "$found" = 1 ] || { echo "$pkgname $version has no shared libraries in /usr/lib" >&2; exit 3; }
    [ -f "$vdir/BUILD" ] && install -Dm644 "$vdir/BUILD" "$dest/.BUILD"
    if [ -d "$work/x/usr/share/licenses/$pkgname" ]; then
      mkdir -p "$stage/usr/share/licenses/$pkgname-$hwcap"
      cp -a "$work/x/usr/share/licenses/$pkgname/." "$stage/usr/share/licenses/$pkgname-$hwcap/"
    fi
    while IFS= read -r l; do lic+=("$l"); done < <(field license "$work/PKGINFO")
    descs+=("$version")
    n=$((n + 1))
  done
  [ "$n" -gt 0 ] || { echo "nothing to assemble for $pkgname" >&2; exit 3; }
  mapfile -t lic < <(printf '%s\n' "${lic[@]}" | sort -u)
  cat > "$work/PKGBUILD" <<EOF
pkgname=$pkgname-$hwcap
pkgver=$stamp
pkgrel=1
pkgdesc="$pkgname ${descs[*]} shared libraries built with -march=$hwcap, used by glibc only on CPUs that support it"
arch=('x86_64')
url='$url'
license=($(quote_list "${lic[@]}"))
depends=('fiordland-march')
options=('!strip' '!debug' '!lto' '!emptydirs')

package() {
  cp -a "\$startdir/stage/." "\$pkgdir/"
}
EOF
  build_pkg "$work"
}

meta() {
  local level=${1:?} stamp=${2:?} hwcap work deps=() p
  shift 2
  [[ $stamp =~ ^[0-9]{8}\.[0-9]{6}$ ]] || { echo "bad stamp $stamp" >&2; exit 2; }
  hwcap=$(hwcap_of "$level")
  for p in "$@"; do
    [[ $p =~ ^[a-z0-9@_+][a-z0-9@._+-]*$ ]] || { echo "bad name $p" >&2; exit 2; }
    deps+=("$p")
  done
  [ "$level" = v4 ] && deps=(fiordland-march-v3 "${deps[@]}")
  work=$(mktemp -d /tmp/assemble.XXXXXX)
  cat > "$work/PKGBUILD" <<EOF
pkgname=fiordland-march-$level
pkgver=$stamp
pkgrel=1
pkgdesc="Shared libraries rebuilt for $hwcap CPUs, see $url"
arch=('any')
url='$url'
license=('MIT')
depends=('fiordland-march' $(quote_list "${deps[@]}"))
EOF
  build_pkg "$work"
}

case $mode in
  overlay) overlay "$@" ;;
  meta) meta "$@" ;;
  *) usage ;;
esac
