#!/bin/bash
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
script=$here/packages/fiordland-server/files/fiordland-reinstall
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
mkdir -p "$T/bin" "$T/iso" "$T/state"

printf 'iso bytes' > "$T/iso/fiordland-server-2026.11.29-x86_64.iso"
sum=$(sha256sum "$T/iso/fiordland-server-2026.11.29-x86_64.iso" | cut -d' ' -f1)
printf '{"file":"fiordland-server-2026.11.29-x86_64.iso","sha256":"%s","size":9}' "$sum" > "$T/iso/server.json"

cat > "$T/lib.sh" <<LIB
grub_regen() {
  echo regen >> "$T/regen"
  [ ! -e "$T/regen-fails" ]
}
LIB
printf '#!/bin/sh\necho 0\n' > "$T/bin/id"
printf '#!/bin/sh\necho btrfs\n' > "$T/bin/findmnt"
printf '#!/bin/sh\necho "grub-probe-uuid-1234"\n' > "$T/bin/grub-probe"
cat > "$T/bin/grub-mkrelpath" <<'SHIM'
#!/bin/sh
echo "/rel$1" | sed 's|^/rel/.*/state|/state|'
SHIM
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH"
export FIORDLAND_LIB="$T/lib.sh" FIORDLAND_ISO_BASE="file://$T/iso" FIORDLAND_REINSTALL_DIR="$T/state/reinstall" FIORDLAND_REINSTALL_GRUBD="$T/09_reinstall"
pattern='^[A-HJ-NP-Z2-9]{4}(-[A-HJ-NP-Z2-9]{4}){2}$'

bash "$script" status | grep -q "not prepared" || fail "status before prepare"
if bash "$script" claim 2>/dev/null; then fail "claim code offered before prepare"; fi

bash "$script" prepare > "$T/out" 2>&1 || fail "prepare failed: $(cat "$T/out")"
code=$(bash "$script" claim)
[[ $code =~ $pattern ]] || fail "claim code has the wrong shape: $code"
[ "$(stat -c %a "$FIORDLAND_REINSTALL_DIR/claim-code")" = 600 ] || fail "claim code file is not private"
[ "$(stat -c %a "$FIORDLAND_REINSTALL_DIR")" = 700 ] || fail "state directory is not private"
grep -q "$code" "$T/out" || fail "prepare did not show the code"
bash "$script" status | grep -q '^ready' || fail "status after prepare"
bash "$script" status | grep -q "$code" && fail "status must not reveal the claim code"

sh "$T/09_reinstall" > "$T/grub.cfg"
grep -q "fiordland.reinstall=1 fiordland.claim=$code\$" "$T/grub.cfg" || fail "boot entry lacks the claim code: $(cat "$T/grub.cfg")"
grep -q "$FIORDLAND_REINSTALL_DIR\|/state/reinstall" "$T/09_reinstall" || fail "grub script does not point at the state directory"

bash "$script" prepare > /dev/null 2>&1
second=$(bash "$script" claim)
[ "$second" != "$code" ] || fail "claim code was reused for a new arming"

touch "$T/regen-fails"
if bash "$script" prepare >/dev/null 2>&1; then fail "prepare ignored a boot menu failure"; fi
[ ! -e "$FIORDLAND_REINSTALL_DIR/claim-code" ] || fail "claim code left behind after a failed arming"
[ ! -e "$FIORDLAND_REINSTALL_DIR/armed" ] || fail "armed file left behind after a failed arming"
rm "$T/regen-fails"

bash "$script" prepare >/dev/null 2>&1
rm "$FIORDLAND_REINSTALL_DIR/claim-code"
if bash "$script" claim 2>/dev/null; then fail "claim printed for an arming without a code"; fi
bash "$script" prepare >/dev/null 2>&1
bash "$script" cancel >/dev/null 2>&1
[ ! -e "$FIORDLAND_REINSTALL_DIR/claim-code" ] || fail "cancel left the claim code"
if bash "$script" claim 2>/dev/null; then fail "claim offered after cancel"; fi
echo ok
