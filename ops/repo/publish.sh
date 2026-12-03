#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "usage: $0 [--testing] [--no-upload] [--skip-gate REASON] PKG.pkg.tar.zst..." >&2
  exit 2
}

here=$(dirname "$(readlink -f "$0")")
host=${REPO_HOST:-main}
srv=${REPO_SRV:-/srv/fiordland/repo}
base=${REPO_URL:-https://fiordlandlinux.org/repo}
key=${FIORD_SIGN_KEY:-11DC7CDCCFD3CB71196EBEF1FD69DE77164F4200}
keyring=${FIORD_KEYRING:-$here/../mirrors/fiordland.gpg}
image=${GATE_IMAGE:-ghcr.io/fiordland-linux/fiordland-xfce:latest}
cache=${GATE_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/fiordland/gate-pkg}
export GNUPGHOME=${FIORD_GNUPGHOME:-$HOME/.local/share/fiordland/signing}

repo=fiordland
sub=x86_64
upload=1
skip=""
while [ $# -gt 0 ]; do
  case $1 in
    --testing) repo=fiordland-testing; sub=testing/x86_64; shift ;;
    --no-upload) upload=""; shift ;;
    --skip-gate) skip=${2:?}; shift 2 ;;
    -h|--help) usage ;;
    -*) usage ;;
    *) break ;;
  esac
done
[ $# -gt 0 ] || usage

work=$(mktemp -d "${TMPDIR:-/tmp}/fiordland-publish.XXXXXX")
trap 'rm -rf "${work:?}"' EXIT
mkdir "$work/repo"

names=()
for p in "$@"; do
  [[ $p == *.pkg.tar.zst ]] && [ -f "$p" ] || { echo "not a package: $p" >&2; exit 2; }
  n=$(bsdtar -xOf "$p" .PKGINFO | sed -n 's/^pkgname = //p')
  [ -n "$n" ] || { echo "no pkgname in $p" >&2; exit 2; }
  names+=("$n")
  cp "$p" "$work/repo/"
done

echo "== fetch $repo db"
remote() {
  local b64 args ssh=(ssh "$host")
  b64=$(printf '%s\n' "$1" | base64 -w0)
  printf -v args ' %q' "${@:2}"
  "${ssh[@]}" "bash -c \"\$(echo $b64 | base64 -d)\" remote$args"
}

fetch=$(cat <<'SH'
cd "$1" 2>/dev/null && tar -cf - "$2".db* "$2".files*
SH
)
backup=$(cat <<'SH'
mkdir -p "$1" "$3" && { cp -a "$1/$2".db* "$1/$2".files* "$3/" 2>/dev/null || true; }
SH
)
unpack=$(cat <<'SH'
tar --no-same-owner -xf - -C "$1" && chown -R --reference="$2" "$1"
SH
)

if ! remote "$fetch" "$srv/$sub" "$repo" 2>/dev/null | tar -xf - -C "$work/repo"; then
  [ "$repo" = fiordland-testing ] || { echo "could not fetch the live db" >&2; exit 1; }
  echo "no $repo db yet, starting a new one"
fi

echo "== sign and add ${names[*]}"
for p in "$work"/repo/*.pkg.tar.zst; do
  gpg -q --batch --yes -u "$key" --detach-sign "$p"
done
repo-add -q -s -k "$key" "$work/repo/$repo.db.tar.gz" "$work"/repo/*.pkg.tar.zst
for f in "$work"/repo/*.pkg.tar.zst "$work/repo/$repo.db.tar.gz" "$work/repo/$repo.files.tar.gz"; do
  gpgv -q --keyring "$keyring" "$f.sig" "$f" 2>/dev/null || { echo "bad signature: $f" >&2; exit 1; }
done

if [ -n "$skip" ]; then
  echo "== gate skipped: $skip"
else
  echo "== gate in $image"
  mkdir -p "$cache"
  nice -n 19 podman run --rm -i \
    -v "$work/repo:/gate-repo:ro" \
    -v "$here/checks:/gate-checks:ro" \
    -v "$cache:/var/cache/pacman/pkg" \
    --entrypoint /bin/bash "$image" -s "$repo" "${names[@]}" < "$here/gate.sh" | tee "$work/gate.log"
  [ "$(tail -n1 "$work/gate.log")" = "GATE PASS" ] || { echo "gate did not pass, nothing uploaded" >&2; exit 1; }
fi

[ -n "$upload" ] || { echo "== not uploading (--no-upload)"; exit 0; }

echo "== upload to $host:$srv/$sub"
ts=$(date -u +%Y%m%d-%H%M%S)
bak=${srv%/*}/repo-backup/$ts-$repo
remote "$backup" "$srv/$sub" "$repo" "$bak"
(cd "$work/repo" && tar -cf - --dereference -- *.pkg.tar.zst *.pkg.tar.zst.sig "$repo".db* "$repo".files*) |
  remote "$unpack" "$srv/$sub" "$srv/x86_64"

live=$(curl -fsS -H "Cache-Control: no-cache" "$base/$sub/$repo.db.tar.gz" | tar -tzf -)
for p in "$work"/repo/*.pkg.tar.zst; do
  v=$(bsdtar -xOf "$p" .PKGINFO | awk -F' = ' '$1=="pkgname"{n=$2} $1=="pkgver"{v=$2} END{print n"-"v}')
  grep -qx "$v/" <<<"$live" || { echo "live db is missing $v" >&2; exit 1; }
  echo "live $v"
done
echo "== done, backup in $bak"
