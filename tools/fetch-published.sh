#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."
dest=$1
PUBLISHED=${PUBLISHED:-https://fiordlandlinux.org/repo/x86_64}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
gpg --dearmor < packages/fiordland-keyring/fiordland.gpg > "$tmp/keyring.gpg"
verify() {
  gpgv --keyring "$tmp/keyring.gpg" "$1.sig" "$1" 2>/dev/null
}
curl -fsSL -o "$tmp/fiordland.db" "$PUBLISHED/fiordland.db"
curl -fsSL -o "$tmp/fiordland.db.sig" "$PUBLISHED/fiordland.db.sig"
verify "$tmp/fiordland.db" || { echo "the published fiordland.db signature is not valid" >&2; exit 1; }
mkdir "$tmp/db"
tar -xzf "$tmp/fiordland.db" -C "$tmp/db"
have=$(for f in "$dest"/*.pkg.tar.zst; do [ -e "$f" ] || continue; tar -xOf "$f" .PKGINFO | awk -F' = ' '$1=="pkgname"{print $2}'; done | sort -u)
for desc in "$tmp"/db/*/desc; do
  name=$(awk '/^%NAME%$/{getline; print; exit}' "$desc")
  file=$(awk '/^%FILENAME%$/{getline; print; exit}' "$desc")
  sum=$(awk '/^%SHA256SUM%$/{getline; print; exit}' "$desc")
  grep -qxF -- "$name" <<<"$have" && continue
  case $file in */* | .* | "") echo "bad file name in the published db: $file" >&2; exit 1 ;; esac
  echo "adding published $name ($file)"
  curl -fsSL -o "$tmp/$file" "$PUBLISHED/$file"
  curl -fsSL -o "$tmp/$file.sig" "$PUBLISHED/$file.sig"
  verify "$tmp/$file" || { echo "the signature of $file is not valid" >&2; exit 1; }
  echo "$sum  $tmp/$file" | sha256sum -c --quiet - || { echo "$file does not match the signed repo list" >&2; exit 1; }
  got=$(tar -xOf "$tmp/$file" .PKGINFO | awk -F' = ' '$1=="pkgname"{print $2}')
  [ "$got" = "$name" ] || { echo "$file contains $got, not $name" >&2; exit 1; }
  mv "$tmp/$file" "$tmp/$file.sig" "$dest/"
done
