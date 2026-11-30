#!/usr/bin/env bash
set -euo pipefail

here=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
trap 'gpgconf --homedir "$T/gpg" --kill all >/dev/null 2>&1 || true; rm -rf "$T"' EXIT
export GNUPGHOME="$T/gpg"
mkdir -m 700 "$GNUPGHOME"
gpg -q --batch --passphrase '' --quick-gen-key "Test <t@example.invalid>" ed25519 sign never 2>/dev/null
gpg -q --batch --export > "$T/key.gpg"
gpg -q --batch --passphrase '' --quick-gen-key "Other <o@example.invalid>" ed25519 sign never 2>/dev/null
other=$(gpg --batch --list-keys --with-colons "o@example.invalid" | awk -F: '/^fpr/{print $10; exit}')

root="$T/root"
mkdir -p "$root/iso" "$root/site"
echo '<span id="dl-ver">old</span>' > "$root/site/index.html"
echo '<loc>https://fiordlandlinux.org/</loc><lastmod>2026-01-01</lastmod>' > "$root/site/sitemap.xml"
name=fiordland-2026.11.27-x86_64.iso
iso="$root/iso/$name"
truncate -s 600M "$iso"
printf 'fiordland' | dd of="$iso" conv=notrunc status=none
touch -d '-5 minutes' "$iso"

run() { FIORDLAND_ROOT="$root" FIORDLAND_KEYRING="$T/key.gpg" "$here/ops/site/release-iso" "$@" 2>&1; }
fail=0
expect() {
  local want=$1 msg=$2; shift 2
  local out rc=0
  out=$(run "$@") || rc=$?
  if [[ $want == ok && $rc -ne 0 ]] || [[ $want == fail && $rc -eq 0 ]] || [[ $out != *"$msg"* ]]; then
    echo "FAIL: $want '$msg' rc=$rc: $out"; fail=1
  else
    echo "ok: $msg"
  fi
}

expect fail "is missing" "$name"
sha=$(sha256sum "$iso" | cut -d' ' -f1)
printf '%s  %s\n' "$sha" "$name" > "$iso.sha256"
gpg -q --batch --yes -u "$other" --detach-sign -o "$iso.sha256.sig" "$iso.sha256"
expect fail "does not verify" "$name"
printf '%s  %s\n' "$(printf '0%.0s' {1..64})" "$name" > "$iso.sha256"
gpg -q --batch --yes -u t@example.invalid --detach-sign -o "$iso.sha256.sig" "$iso.sha256"
expect fail "does not match" "$name"
printf '%s  %s\n' "$sha" "$name" > "$iso.sha256"
gpg -q --batch --yes -u t@example.invalid --detach-sign -o "$iso.sha256.sig" "$iso.sha256"
mv "$iso.sha256.sig" "$T/real.sig"; ln -s "$T/real.sig" "$iso.sha256.sig"
expect fail "is missing" "$name"
rm "$iso.sha256.sig"; mv "$T/real.sig" "$iso.sha256.sig"
expect ok "Dry run" --dry-run "$name"
[[ ! -e $root/iso/latest.json ]] || { echo "FAIL: dry run wrote latest.json"; fail=1; }
for o in fiordland-2026.10.01-x86_64.iso fiordland-2026.11.01-x86_64.iso; do
  echo x > "$root/iso/$o"; echo x > "$root/iso/$o.sha256"; echo x > "$root/iso/$o.sha256.sig"
done
touch -d '-30 days' "$root/iso/fiordland-2026.10.01-x86_64.iso"
touch -d '-3 days' "$root/iso/fiordland-2026.11.01-x86_64.iso"
echo x > "$root/iso/notes.txt"
expect ok "Released" "$name"
[[ ! -e $root/iso/fiordland-2026.10.01-x86_64.iso && ! -e $root/iso/fiordland-2026.10.01-x86_64.iso.sha256.sig ]] || { echo "FAIL: oldest not pruned"; fail=1; }
[[ -e $root/iso/fiordland-2026.11.01-x86_64.iso && -e $root/iso/fiordland-2026.11.01-x86_64.iso.sha256 && -e $root/iso/notes.txt && -e $iso ]] || { echo "FAIL: pruned too much"; fail=1; }
grep -q "\"sha256\":\"$sha\"" "$root/iso/latest.json" || { echo "FAIL: latest.json"; fail=1; }
[[ $(readlink "$root/iso/fiordland-latest.iso") == "$name" ]] || { echo "FAIL: link"; fail=1; }
grep -q 'dl-ver">2026.11.27<' "$root/site/index.html" || { echo "FAIL: index"; fail=1; }
exit $fail
