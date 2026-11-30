#!/bin/bash
set -euo pipefail
here=$(cd "$(dirname "$0")/../.." && pwd)
T=$(mktemp -d)
port=$((20000 + RANDOM % 20000))
trap 'kill $srv 2>/dev/null; rm -rf "$T"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
gpg --batch --dearmor < "$here/packages/fiordland-keyring/fiordland.gpg" | cmp - "$here/ops/mirrors/fiordland.gpg"

publish() {
  FIORDLAND_ROOT="$1" STATE_DIRECTORY="$T/state" python3 - "$here" <<'PYTHON'
import runpy
import sys
runpy.run_path(sys.argv[1] + "/ops/mirrors/mirrors.py")["build_manifest"]()
PYTHON
  cp "$1/site/mirrors/manifest.txt" "$1/mirrors/"
}

mkdir -p "$T/src/repo/x86_64" "$T/src/iso" "$T/src/mirrors"
cd "$T/src"
echo db > repo/x86_64/fiordland.db.tar.gz
echo dbsig > repo/x86_64/fiordland.db.tar.gz.sig
echo files > repo/x86_64/fiordland.files.tar.gz
echo filessig > repo/x86_64/fiordland.files.tar.gz.sig
ln -s fiordland.db.tar.gz repo/x86_64/fiordland.db
ln -s fiordland.db.tar.gz.sig repo/x86_64/fiordland.db.sig
ln -s fiordland.files.tar.gz repo/x86_64/fiordland.files
ln -s fiordland.files.tar.gz.sig repo/x86_64/fiordland.files.sig
ln -s /etc/passwd repo/x86_64/outside.db
printf 'GOODISO1' > iso/f.iso
printf '{"file": "f.iso"}' > iso/latest.json
publish "$T/src"
for want in fiordland.db fiordland.db.sig fiordland.files fiordland.files.sig fiordland.db.tar.gz.sig; do
  grep -q " repo/x86_64/$want\$" mirrors/manifest.txt || fail "publisher omitted $want"
done
grep -q outside.db mirrors/manifest.txt && fail "publisher followed a symlink out of the repo"

mkdir -p "$T/shim" "$T/dest/iso"
cat > "$T/shim/sha256sum" <<SHIM
#!/bin/bash
echo "\$*" >> "$T/hashes"
exec /usr/bin/sha256sum "\$@"
SHIM
chmod +x "$T/shim/sha256sum"
python3 -m http.server "$port" -b 127.0.0.1 -d "$T/src" >/dev/null 2>&1 &
srv=$!
for _ in $(seq 50); do curl -fs "http://127.0.0.1:$port/mirrors/manifest.txt" >/dev/null && break; sleep 0.1; done
sync() {
  PATH="$T/shim:$PATH" FIORDLAND_SRC="http://127.0.0.1:$port" bash "$here/web/mirrors/sync.sh" "$1" >/dev/null
}

printf 'EVILISO1' > "$T/dest/iso/f.iso"
sync "$T/dest"
[ "$(cat "$T/dest/iso/f.iso")" = GOODISO1 ] || fail "same-size tampered iso kept"
for name in fiordland.db fiordland.db.sig fiordland.files fiordland.files.sig; do
  [ -s "$T/dest/repo/x86_64/$name" ] || fail "mirror lacks $name"
done
cmp "$T/dest/repo/x86_64/fiordland.db" repo/x86_64/fiordland.db.tar.gz
cmp "$T/dest/repo/x86_64/fiordland.db.sig" repo/x86_64/fiordland.db.tar.gz.sig

: > "$T/hashes"
sync "$T/dest"
direct=$(grep -c "$T/dest" "$T/hashes" || true)
[ "$direct" = 0 ] || fail "unchanged files were rehashed on a second run ($direct)"

same=0
for _ in $(seq 10); do
  printf 'short' > "$T/dest/iso/f.iso"
  sync "$T/dest"
  before=$(stat -c %Z "$T/dest/iso/f.iso")
  printf 'BADISO22' > "$T/dest/iso/f.iso"
  [ "$(stat -c %Z "$T/dest/iso/f.iso")" = "$before" ] && { same=1; break; }
done
[ "$same" = 1 ] || fail "could not rewrite the iso within the second it was stamped"
sync "$T/dest"
cmp "$T/dest/iso/f.iso" iso/f.iso || fail "same-size tamper within the stamp's second kept"

printf 'XXXXXXXX' > "$T/dest/iso/f.iso"
touch -r iso/f.iso "$T/dest/iso/f.iso"
: > "$T/hashes"
sync "$T/dest"
cmp "$T/dest/iso/f.iso" iso/f.iso || fail "same-size same-mtime tamper kept"

: > "$T/hashes"
find "$T/dest/.verified" -type f -exec touch -d '30 days ago' {} +
sync "$T/dest"
rehashed=$(grep -c "$T/dest" "$T/hashes" || true)
[ "$rehashed" -ge 5 ] || fail "old stamps did not trigger a full verify ($rehashed)"
: > "$T/hashes"
sync "$T/dest"
[ "$(grep -c "$T/dest" "$T/hashes" || true)" = 0 ] || fail "full verify did not refresh the stamps"

rm "$T/src/repo/x86_64/fiordland.db" "$T/src/repo/x86_64/fiordland.db.sig" "$T/src/repo/x86_64/fiordland.files" "$T/src/repo/x86_64/fiordland.files.sig"
publish "$T/src"
for gone in fiordland.db fiordland.db.sig; do
  grep -q " repo/x86_64/$gone\$" "$T/src/mirrors/manifest.txt" && fail "fixture still lists $gone"
done
sync "$T/fresh"
for name in fiordland.db fiordland.db.sig fiordland.files fiordland.files.sig; do
  [ -s "$T/fresh/repo/x86_64/$name" ] || fail "sync did not create the $name alias for an old manifest"
done
cmp "$T/fresh/repo/x86_64/fiordland.db" "$T/src/repo/x86_64/fiordland.db.tar.gz"

printf 'OLDISO11' > "$T/src/iso/old.iso"
printf 'NEWISO22' > "$T/src/iso/g.iso"
printf '{"file": "g.iso"}' > "$T/src/iso/latest.json"
publish "$T/src"
grep -q ' iso/old.iso$' "$T/src/mirrors/manifest.txt" && fail "publisher listed an iso latest.json does not name"
grep -q ' iso/f.iso$' "$T/src/mirrors/manifest.txt" && fail "publisher listed the previous iso"
grep -q ' iso/g.iso$' "$T/src/mirrors/manifest.txt" || fail "publisher omitted the latest iso"
printf 'OLDISO11 9.9 iso/old.iso\n' | awk '{print "'"$(sha256sum "$T/src/iso/old.iso" | cut -d' ' -f1)"' 8 iso/old.iso"}' >> "$T/src/mirrors/manifest.txt"
printf 'partial' > "$T/dest/iso/old.iso.part"
printf 'partial' > "$T/dest/iso/g.iso.part"
sync "$T/dest"
[ -e "$T/dest/iso/old.iso" ] && fail "sync fetched an iso that is not the latest"
[ -e "$T/dest/iso/f.iso" ] && fail "sync kept the previous iso"
[ -e "$T/dest/iso/old.iso.part" ] && fail "sync kept a partial download of an old iso"
cmp "$T/dest/iso/g.iso" "$T/src/iso/g.iso" || fail "sync did not fetch the latest iso"
[ "$(readlink "$T/dest/iso/fiordland-latest.iso")" = g.iso ] || fail "latest link does not point at the new iso"
printf '{"file": "old.iso"}' > "$T/src/iso/latest.json"
if sync "$T/dest" 2>/dev/null; then fail "sync accepted a latest.json that does not match the manifest"; fi
printf '{"file": "g.iso"}' > "$T/src/iso/latest.json"

grep -v 'fiordland.db.tar.gz.sig$' "$T/src/mirrors/manifest.txt" > "$T/src/mirrors/manifest.bad"
mv "$T/src/mirrors/manifest.bad" "$T/src/mirrors/manifest.txt"
if sync "$T/bad" 2>/dev/null; then fail "sync accepted a manifest without the database signature"; fi
echo "ok"
