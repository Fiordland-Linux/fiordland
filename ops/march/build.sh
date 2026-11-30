#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
channel=rolling
out=${FIORDLAND_MARCH_OUT:-$HOME/.cache/fiordland-march}
jobs=3
check=check
refresh=0
force=0
max_age=${FIORDLAND_MARCH_IMAGE_AGE:-21600}
memory=${FIORDLAND_MARCH_MEMORY:-8g}
rolling_server="https://geo.mirror.pkgbuild.com/\$repo/os/\$arch"
stable_server="https://fiordlandlinux.org/stable/\$repo/os/\$arch"

usage() {
  cat <<USAGE
usage: build.sh [-c rolling|stable] [-o DIR] [-j N] [--nocheck] [--refresh] [--force] LEVEL PKGBASE[=VERSION]...

Rebuilds Arch packages from their official packaging repo at the exact tag,
in a clean container, with only -march changed. LEVEL is generic, v3 or v4.
Without =VERSION the version the channel serves right now is built.
Results go to DIR/builds/CHANNEL/LEVEL/PKGBASE/VERSION/.
USAGE
  exit "${1:-0}"
}

while [ $# -gt 0 ]; do
  case $1 in
    -c|--channel) channel=${2:?}; shift 2 ;;
    -o|--out) out=${2:?}; shift 2 ;;
    -j|--jobs) jobs=${2:?}; shift 2 ;;
    --nocheck) check=nocheck; shift ;;
    --refresh) refresh=1; shift ;;
    --force) force=1; shift ;;
    -h|--help) usage ;;
    --) shift; break ;;
    -*) usage 2 ;;
    *) break ;;
  esac
done
[ $# -ge 2 ] || usage 2
level=$1
shift
case $level in generic|v3|v4) ;; *) usage 2 ;; esac
case $channel in
  rolling) server=${FIORDLAND_MARCH_ROLLING:-$rolling_server} ;;
  stable) server=${FIORDLAND_MARCH_STABLE:-$stable_server} ;;
  *) usage 2 ;;
esac
[[ $jobs =~ ^[1-9][0-9]*$ ]] || usage 2
if [ "$check" = check ] && [ "$level" != generic ] && ! /usr/lib/ld-linux-x86-64.so.2 --help 2>/dev/null | grep -q "x86-64-$level (supported"; then
  echo ":: this CPU cannot run x86-64-$level code, building without check(); run the checks on a CPU that can" >&2
  check=nocheck-host-cpu
fi

image=localhost/fiordland-march-build:$channel
age() {
  local created
  created=$(podman image inspect --format '{{.Created.Unix}}' "$image" 2>/dev/null) || { echo 999999999; return; }
  echo $(( $(date +%s) - created ))
}
tools=$(cat "$here/Containerfile" "$here/container-build.sh" "$here/container-assemble.sh" | sha256sum | cut -c1-16)
have=$(podman image inspect --format '{{index .Labels "fiordland.march.tools"}}' "$image" 2>/dev/null || true)
if [ "$refresh" = 1 ] || [ "$have" != "$tools" ] || [ "$(age)" -gt "$max_age" ]; then
  echo ":: building $image from $server"
  podman build --pull=newer -q -t "$image" --label "fiordland.march.tools=$tools" \
    --build-arg "SERVER=$server" --build-arg "STAMP=$(date -u +%Y%m%dT%H%M%SZ)" \
    -f "$here/Containerfile" "$here" >/dev/null
fi

served_version() {
  podman run --rm "$image" pacman -Si "$1" 2>/dev/null | awk '$1 == "Version" { print $3; exit }'
}

failed=0
for spec in "$@"; do
  pkgbase=${spec%%=*}
  version=
  [ "$spec" != "$pkgbase" ] && version=${spec#*=}
  [[ $pkgbase =~ ^[a-z0-9@_+][a-z0-9@._+-]*$ ]] || { echo "bad pkgbase $pkgbase" >&2; exit 2; }
  [ -n "$version" ] || version=$(served_version "$pkgbase")
  [ -n "$version" ] || { echo "$channel does not serve $pkgbase" >&2; failed=1; continue; }
  dest=$out/builds/$channel/$level/$pkgbase/$version
  if [ "$force" = 0 ] && [ -f "$dest/BUILD" ] && compgen -G "$dest/*.pkg.tar.zst" >/dev/null; then
    echo ":: $pkgbase $version $level already built"
    continue
  fi
  rm -rf "$dest"
  mkdir -p "$dest"
  echo ":: $pkgbase $version $level ($channel, $check)"
  start=$(date +%s)
  if nice -n 19 podman run --rm --cpus="$jobs" --memory="$memory" -e "JOBS=$jobs" \
      --mount "type=bind,source=$dest,target=/out" "$image" march-build "$pkgbase" "$version" "$level" "$check" > "$dest.log" 2>&1; then
    mv "$dest.log" "$dest/log"
    echo "   built in $(( $(date +%s) - start ))s"
  else
    echo "   FAILED after $(( $(date +%s) - start ))s, see $dest.log" >&2
    rm -rf "$dest"
    failed=1
  fi
done
exit "$failed"
