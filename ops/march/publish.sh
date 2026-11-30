#!/usr/bin/env bash
set -euo pipefail
repo=${FIORDLAND_MARCH_REPO:-$HOME/.cache/fiordland-march/repo}
dest=${FIORDLAND_MARCH_DEST:-main:/srv/fiordland/march/x86_64}
keep_days=${FIORDLAND_MARCH_KEEP_DAYS:-14}
key=${FIORD_SIGN_KEY:-11DC7CDCCFD3CB71196EBEF1FD69DE77164F4200}
export GNUPGHOME=${FIORD_GNUPGHOME:-$HOME/.local/share/fiordland/signing}
shopt -s nullglob

gpg --list-secret-keys "$key" >/dev/null 2>&1 || { echo "signing key $key not found, refusing to publish unsigned packages" >&2; exit 1; }
cd "$repo"
new=0
for f in *.pkg.tar.zst; do
  [ -f "$f.sig" ] && continue
  gpg -q --batch --yes -u "$key" --detach-sign "$f"
  new=$((new + 1))
done
for f in *.pkg.tar.zst; do
  gpg -q --batch --verify "$f.sig" "$f" 2>/dev/null || { echo "bad signature on $f" >&2; exit 1; }
done
latest=()
while IFS= read -r f; do latest+=("$f"); done < <(
  for f in *.pkg.tar.zst; do
    printf '%s %s\n' "$(bsdtar -xOf "$f" .PKGINFO | awk '$1 == "pkgname" { n = $3 } $1 == "pkgver" { v = $3 } END { print n, v }')" "$f"
  done | sort -k1,1 -k2,2V | awk '{ last[$1] = $3 } END { for (n in last) print last[n] }' | sort)
[ ${#latest[@]} -gt 0 ] || { echo "nothing to publish in $repo" >&2; exit 1; }
rm -f fiordland-march.db* fiordland-march.files*
repo-add -q -s -k "$key" fiordland-march.db.tar.gz "${latest[@]}"
echo ":: $new newly signed, ${#latest[@]} packages in the database"

now=$(date +%s)
for f in *.pkg.tar.zst; do
  printf '%s\n' "${latest[@]}" | grep -qxF "$f" && continue
  [ $(( now - $(stat -c %Y "$f") )) -gt $(( keep_days * 86400 )) ] && rm -f "$f" "$f.sig"
done

[[ $dest =~ ^([A-Za-z0-9._-]+:)?/[A-Za-z0-9._/-]+$ ]] || { echo "bad destination $dest" >&2; exit 2; }
rsync -a ./*.pkg.tar.zst ./*.pkg.tar.zst.sig "$dest/"
rsync -a --delay-updates fiordland-march.db.tar.gz fiordland-march.db.tar.gz.sig fiordland-march.files.tar.gz fiordland-march.files.tar.gz.sig "$dest/"
rsync -a --links fiordland-march.db fiordland-march.db.sig fiordland-march.files fiordland-march.files.sig "$dest/"
rsync -a --delete --include='*.pkg.tar.zst' --include='*.pkg.tar.zst.sig' --include='fiordland-march.*' --exclude='*' ./ "$dest/"
echo ":: published to $dest"
