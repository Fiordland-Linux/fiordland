#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
repo=$(cd "$here/../.." && pwd)
usage() {
  echo "usage: e2e.sh WORKDIR ZSTD_V3_BUILD_DIR ZSTD_V4_BUILD_DIR OLD_ZSTD_PKG" >&2
  echo "  build dirs come from build.sh (v3 and v4 zstd at the version the image serves)" >&2
  echo "  OLD_ZSTD_PKG is an older official zstd package, to test a version change" >&2
  exit 2
}
[ $# -eq 4 ] || usage
work=$(mkdir -p "$1" && cd "$1" && pwd)
v3=$(cd "$2" && pwd)
v4=$(cd "$3" && pwd)
old=$(readlink -f "$4")
image=localhost/fiordland-march-build:rolling
version=$(sed -n 's/^version=//p' "$v3/BUILD")
stamp=$(date -u +%Y%m%d.%H%M%S)
rm -rf "$work/repo" "$work/in3" "$work/in4"
mkdir -p "$work/repo" "$work/in3/$version" "$work/in4/$version"
cp "$v3"/*.pkg.tar.zst "$v3/BUILD" "$work/in3/$version/"
cp "$v4"/*.pkg.tar.zst "$v4/BUILD" "$work/in4/$version/"
for l in 3 4; do
  podman run --rm --mount "type=bind,source=$work/in$l,target=/in,ro" --mount "type=bind,source=$work/repo,target=/out" \
    "$image" march-assemble overlay zstd "v$l" "$stamp"
done
podman run --rm --mount "type=bind,source=$work/repo,target=/out" "$image" march-assemble meta v3 "$stamp" zstd-x86-64-v3
podman run --rm --mount "type=bind,source=$work/repo,target=/out" "$image" march-assemble meta v4 "$stamp" zstd-x86-64-v4
podman run --rm --mount "type=bind,source=$repo/packages/fiordland-march,target=/src,ro" --mount "type=bind,source=$work/repo,target=/out" "$image" \
  bash -c 'cp -r /src /tmp/p && chown -R builder: /tmp/p && cd /tmp/p && runuser -u builder -- env PKGDEST=/tmp/p/pkgs makepkg --noconfirm --nodeps >/dev/null && cp /tmp/p/pkgs/*.pkg.tar.zst /out/'
cp "$old" "$work/repo/old-zstd.pkg.tar.zst"
ls "$work/repo"
podman run --rm --mount "type=bind,source=$work/repo,target=/r,ro" --mount "type=bind,source=$here/e2e-inner.sh,target=/e2e,ro" \
  -e "VERSION=$version" "$image" bash /e2e
