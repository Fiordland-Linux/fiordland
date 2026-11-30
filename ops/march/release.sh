#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
out=${FIORDLAND_MARCH_OUT:-$HOME/.cache/fiordland-march}
repo=${FIORDLAND_MARCH_REPO:-$out/repo}
jobs=${FIORDLAND_MARCH_JOBS:-3}
levels=(v3 v4)
rolling_db=https://geo.mirror.pkgbuild.com
stable_db=https://fiordlandlinux.org/stable

usage() {
  cat <<USAGE
usage: release.sh [--levels v3,v4] [--no-stable]

Builds every curated package (ops/march/packages) at the exact versions the
stable and rolling channels serve, checks each rebuild against the official
Arch package, and assembles overlay and meta packages into $repo
(unsigned; sign them and run repo-add on the build machine).
USAGE
  exit "${1:-0}"
}

stable=1
while [ $# -gt 0 ]; do
  case $1 in
    --levels) IFS=, read -ra levels <<< "${2:?}"; shift 2 ;;
    --no-stable) stable=0; shift ;;
    -h|--help) usage ;;
    *) usage 2 ;;
  esac
done

stamp=$(date -u +%Y%m%d.%H%M%S)
dbs=$out/dbs/$stamp
mkdir -p "$dbs/rolling" "$dbs/stable" "$repo"
for r in core extra; do
  curl -fsSL -o "$dbs/rolling/$r.db" "$rolling_db/$r/os/x86_64/$r.db"
  if [ "$stable" = 1 ]; then
    curl -fsSL -o "$dbs/stable/$r.db" "$stable_db/$r/os/x86_64/$r.db" && [ -s "$dbs/stable/$r.db" ] || { echo "stable channel databases unavailable" >&2; exit 1; }
  fi
done
args=(--rolling "$dbs/rolling/core.db" "$dbs/rolling/extra.db")
[ "$stable" = 1 ] && args+=(--stable "$dbs/stable/core.db" "$dbs/stable/extra.db")
python3 "$here/marchctl.py" plan "${args[@]}" --json > "$dbs/plan.json"
python3 "$here/marchctl.py" plan "${args[@]}" > "$dbs/plan.txt"

fail=0
official() {
  local channel=$1 pkgbase=$2 version=$3 dest
  dest=$out/official/$channel/$pkgbase/$version
  if ! compgen -G "$dest/*.pkg.tar.zst" >/dev/null; then
    mkdir -p "$dest"
    curl -fsSL -o "$dest/$pkgbase-$version-x86_64.pkg.tar.zst" \
      "https://archive.archlinux.org/packages/${pkgbase:0:1}/$pkgbase/$pkgbase-$version-x86_64.pkg.tar.zst" || true
  fi
  echo "$dest"
}

verify() {
  local level=$1 built=$2 off=$3 pkg so name x
  x=$out/verify/$RANDOM
  mkdir -p "$x/new" "$x/old"
  for pkg in "$built"/*.pkg.tar.zst; do bsdtar -xf "$pkg" -C "$x/new" 'usr/lib/*.so*' 2>/dev/null || true; done
  for pkg in "$off"/*.pkg.tar.zst; do bsdtar -xf "$pkg" -C "$x/old" 'usr/lib/*.so*' 2>/dev/null || true; done
  local rc=0
  for so in "$x"/new/usr/lib/*.so.*; do
    [ -f "$so" ] && [ ! -L "$so" ] || continue
    name=${so##*/}
    if [ ! -f "$x/old/usr/lib/$name" ]; then echo "no official $name to compare" >&2; rc=1; continue; fi
    python3 "$here/marchctl.py" abi "$x/old/usr/lib/$name" "$so" || rc=1
    python3 "$here/marchctl.py" isa --level "$level" --generic "$x/old/usr/lib/$name" "$so" >/dev/null || rc=1
  done
  rm -rf "$x"
  return "$rc"
}

while read -r channel pkgbase version; do
  for level in "${levels[@]}"; do
    "$here/build.sh" -c "$channel" -o "$out" -j "$jobs" "$level" "$pkgbase=$version" || { fail=1; continue; }
    off=$(official "$channel" "$pkgbase" "$version")
    verify "$level" "$out/builds/$channel/$level/$pkgbase/$version" "$off" || { echo "$pkgbase $version $level failed verification" >&2; fail=1; touch "$out/builds/$channel/$level/$pkgbase/$version/REJECTED"; }
  done
done < "$dbs/plan.txt"

for level in "${levels[@]}"; do
  overlays=()
  changed=0
  mkdir -p "$out/state/$level"
  while IFS=' ' read -r name versions; do
    if [ "$(cat "$out/state/$level/$name" 2>/dev/null)" = "$versions" ] && compgen -G "$repo/$name-x86-64-$level-*.pkg.tar.zst" >/dev/null; then
      overlays+=("$name-x86-64-$level")
      continue
    fi
    in=$out/assemble/$stamp/$level/$name
    mkdir -p "$in"
    ok=1
    for version in $versions; do
      src=
      for d in "$out"/builds/*/"$level/$name/$version"; do [ -f "$d/BUILD" ] && { src=$d; break; }; done
      if [ -z "$src" ] || [ -e "$src/REJECTED" ]; then ok=0; break; fi
      mkdir -p "$in/$version"
      cp "$src"/*.pkg.tar.zst "$src/BUILD" "$in/$version/"
    done
    if [ "$ok" != 1 ]; then
      echo "skipping $name $level: a version is missing or rejected, the previous overlay stays" >&2
      fail=1
      compgen -G "$repo/$name-x86-64-$level-*.pkg.tar.zst" >/dev/null && overlays+=("$name-x86-64-$level")
      continue
    fi
    podman run --rm --mount "type=bind,source=$in,target=/in,ro" --mount "type=bind,source=$repo,target=/out" \
      localhost/fiordland-march-build:rolling march-assemble overlay "$name" "$level" "$stamp" || { fail=1; continue; }
    printf '%s\n' "$versions" > "$out/state/$level/$name"
    overlays+=("$name-x86-64-$level")
    changed=1
  done < <(python3 -c 'import json,sys; p=json.load(open(sys.argv[1])); [print(n, " ".join(v)) for n, v in p["overlays"].items()]' "$dbs/plan.json")
  [ "$changed" = 1 ] || [ "$(cat "$out/state/$level/.meta" 2>/dev/null)" != "${overlays[*]}" ] || continue
  [ ${#overlays[@]} -gt 0 ] && podman run --rm --mount "type=bind,source=$repo,target=/out" \
    localhost/fiordland-march-build:rolling march-assemble meta "$level" "$stamp" "${overlays[@]}" && printf '%s\n' "${overlays[*]}" > "$out/state/$level/.meta"
done
echo ":: packages in $repo (stamp $stamp), sign and add them with repo-add on the build machine"
exit "$fail"
