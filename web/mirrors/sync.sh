#!/bin/bash
set -euo pipefail

SRC="${FIORDLAND_SRC:-https://fiordlandlinux.org}"
DEST="${1:?usage: fiordland-mirror-sync /path/to/mirror}"
SKIP_ISO="${FIORDLAND_SKIP_ISO:-0}"
VERIFY_DAYS="${FIORDLAND_VERIFY_DAYS:-7}"

mkdir -p "$DEST/repo/x86_64" "$DEST/iso"
exec 9>"$DEST/.sync.lock"
flock -n 9 || exit 0

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
curl -fsS --retry 3 --max-time 60 "$SRC/mirrors/manifest.txt" -o "$work/manifest"

want=""
if [ "$SKIP_ISO" != 1 ] && meta=$(grep -E '^[0-9a-f]{64} [0-9]+ iso/latest\.json$' "$work/manifest"); then
  curl -fsS --retry 3 --max-time 60 "$SRC/iso/latest.json" -o "$work/latest.json"
  if [ "$(sha256sum "$work/latest.json" | cut -d' ' -f1)" = "${meta%% *}" ]; then
    want=$(sed -n 's/.*"file": *"\([^"]*\)".*/\1/p' "$work/latest.json")
    [[ "$want" =~ ^[A-Za-z0-9._+-]+\.iso$ ]] || want=""
  fi
  [ -n "$want" ] || { echo "latest.json changed during sync or is invalid, try again later" >&2; exit 1; }
fi
awk -v want="iso/$want" '$3 !~ /^iso\/.*\.iso$/ || $3 == want' "$work/manifest" > "$work/filtered"
mv "$work/filtered" "$work/manifest"

cache="$DEST/.verified"
mkdir -p "$cache"
valid='^(repo/x86_64/[A-Za-z0-9._+@:-]+|repo/lastupdate|iso/[A-Za-z0-9._+-]+)$'
for need in fiordland.db.tar.gz fiordland.db.tar.gz.sig; do
  grep -Eq " repo/x86_64/${need//./\\.}\$" "$work/manifest" || { echo "manifest looks wrong, aborting" >&2; exit 1; }
done

verified_recently() {
  local stamp="$1" rel="$2" jitter
  jitter=$(( $(printf '%s' "$rel" | cksum | cut -d' ' -f1) % 1440 ))
  [[ -n $(find "$stamp" -mmin "-$(( VERIFY_DAYS * 1440 + jitter ))" -print 2>/dev/null) ]]
}

download() {
  local sum="$1" rel="$2" target="$DEST/$2" rc
  for _ in 1 2; do
    rc=0
    curl -fsS --retry 3 --connect-timeout 30 --speed-limit 1024 --speed-time 120 -C - "$SRC/$rel" -o "$target.part" || rc=$?
    if [ "$rc" = 33 ]; then
      rm -f "$target.part"
      continue
    fi
    [ "$rc" = 0 ] || return "$rc"
    [ "$(sha256sum "$target.part" | cut -d' ' -f1)" = "$sum" ] && return 0
    rm -f "$target.part"
  done
  echo "checksum mismatch for $rel" >&2
  return 1
}

fetch() {
  local sum="$1" size="$2" rel="$3" target="$DEST/$3"
  local stamp="$cache/${rel//\//_}" identity
  if [[ ! -L $target ]] && [ -f "$target" ] && [ "$(stat -c %s "$target")" = "$size" ]; then
    identity=$(stat -c '%d %i %s %.9Y %.9Z' "$target")
    if [[ -f $stamp && $(<"$stamp") == "$sum $identity" ]] && verified_recently "$stamp" "$rel"; then
      return 0
    fi
    if [ "$(sha256sum "$target" | cut -d' ' -f1)" = "$sum" ]; then
      printf '%s %s\n' "$sum" "$identity" > "$stamp"
      return 0
    fi
  fi
  echo "fetching $rel"
  download "$sum" "$rel" || return 1
  mv -T "$target.part" "$target"
  printf '%s %s\n' "$sum" "$(stat -c '%d %i %s %.9Y %.9Z' "$target")" > "$stamp"
}

pass() {
  while read -r sum size rel; do
    [[ "$rel" =~ $valid ]] || continue
    [ "$SKIP_ISO" = 1 ] && [[ "$rel" == iso/*.iso ]] && continue
    case "$rel" in
      repo/x86_64/*.db*|repo/x86_64/*.files*|repo/lastupdate|iso/latest.json) [ "$1" = last ] || continue ;;
      *) [ "$1" = first ] || continue ;;
    esac
    fetch "$sum" "$size" "$rel"
  done < "$work/manifest"
}

pass first
pass last

awk '{print $3}' "$work/manifest" | sort > "$work/keep"
for dir in repo/x86_64 iso; do
  find "$DEST/$dir" -maxdepth 1 -type f ! -name '*.part' -printf "$dir/%f\n" | sort > "$work/have"
  find "$DEST/$dir" -maxdepth 1 -type f -name '*.part' -printf "$dir/%f\n" | while read -r part; do
    grep -qxF "${part%.part}" "$work/keep" && continue
    echo "removing $part"
    rm -f "$DEST/$part"
  done
  comm -13 "$work/keep" "$work/have" | while read -r stale; do
    [ "$SKIP_ISO" = 1 ] && [[ "$stale" == iso/* ]] && continue
    echo "removing $stale"
    rm -f "$DEST/$stale"
  done
done

for base in db files; do
  for suffix in "" .sig; do
    alias="repo/x86_64/fiordland.$base$suffix"
    source="fiordland.$base.tar.gz$suffix"
    grep -q " $alias\$" "$work/manifest" && continue
    [ -f "$DEST/repo/x86_64/$source" ] || continue
    ln -sfn "$source" "$DEST/$alias"
  done
done
for need in fiordland.db fiordland.db.sig; do
  [ -s "$DEST/repo/x86_64/$need" ] || { echo "mirror is missing repo/x86_64/$need" >&2; exit 1; }
done

latest=$(sed -n 's/.*"file": *"\([^"]*\)".*/\1/p' "$DEST/iso/latest.json" 2>/dev/null || true)
if [[ "$latest" =~ ^[A-Za-z0-9._+-]+\.iso$ ]] && [ -f "$DEST/iso/$latest" ]; then
  ln -sfn "$latest" "$DEST/iso/fiordland-latest.iso"
fi
echo "sync complete"
