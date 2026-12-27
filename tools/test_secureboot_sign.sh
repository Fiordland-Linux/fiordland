#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
passes=0
fails=0
check() {
  local name=$1
  shift
  if "$@"; then passes=$((passes + 1)); echo "ok   $name"; else fails=$((fails + 1)); echo "FAIL $name"; fi
}

mkdir -p "$t/bin" "$t/esp/EFI/fiordland" "$t/esp/EFI/BOOT" "$t/boot"
cat > "$t/bin/grub-install" <<'S'
#!/bin/sh
[ -n "${FAIL_INSTALL:-}" ] && { printf 'half' > "$ESPDIR/EFI/fiordland/grubx64.efi"; exit 1; }
printf 'GNU GRUB new' > "$ESPDIR/EFI/fiordland/grubx64.efi"
S
cat > "$t/bin/sbctl" <<'S'
#!/bin/sh
[ "$1" = sign ] || exit 0
shift
out=
while [ $# -gt 1 ]; do
  case $1 in -o) out=$2; shift 2 ;; *) shift ;; esac
done
f=$1
case "$f" in *"${FAIL_SIGN:-@@}"*) exit 1 ;; esac
[ -n "$out" ] || out=$f
c=$(cat "$f")
case $c in *" SIGNED") printf '%s' "$c" > "$out.x" ;; *) printf '%s SIGNED' "$c" > "$out.x" ;; esac
mv "$out.x" "$out"
S
chmod 755 "$t/bin/"*
export PATH="$t/bin:$PATH" ESPDIR="$t/esp"

sed -n '/^step()/,/^confirm()/p; /^is_grub()/,/^}/p; /^fix_fallback()/,/^}/p; /^sign_all()/,/^}/p' "$here/packages/fiordland-base/files/secureboot" \
  | sed '/^confirm()/d' > "$t/fn.sh"
sed -i "s#< <(kernels)#< <(find $t/boot -name 'vmlinuz-*' -print0)#" "$t/fn.sh"

setup() {
  printf 'GNU GRUB old SIGNED' > "$t/esp/EFI/fiordland/grubx64.efi"
  printf 'GNU GRUB old SIGNED' > "$t/esp/EFI/BOOT/BOOTX64.EFI"
  printf 'kernel-a' > "$t/boot/vmlinuz-linux"
  printf 'kernel-b SIGNED' > "$t/boot/vmlinuz-linux-lts"
}
run() {
  ( . "$t/fn.sh"
    signed() { grep -q ' SIGNED$' "$1"; }
    export GRUB_MODULES=x ESP=$t/esp GRUB=$t/esp/EFI/fiordland/grubx64.efi GRUB_ID=fiordland FALLBACK=$t/esp/EFI/BOOT/BOOTX64.EFI
    sign_all ) >/dev/null 2>&1
}

fails_with() { ! ( export "$1=$2"; run ); }

setup
check "sign works" run
check "grub is new and signed" grep -qx 'GNU GRUB new SIGNED' "$t/esp/EFI/fiordland/grubx64.efi"
check "fallback replaced and signed" grep -qx 'GNU GRUB new SIGNED' "$t/esp/EFI/BOOT/BOOTX64.EFI"
check "new kernel signed" grep -qx 'kernel-a SIGNED' "$t/boot/vmlinuz-linux"
check "signed kernel not signed twice" grep -qx 'kernel-b SIGNED' "$t/boot/vmlinuz-linux-lts"
check "no leftovers" bash -c "! ls $t/esp/EFI/*/*fiordland* $t/boot/*fiordland* 2>/dev/null | grep -q ."

setup
check "failed grub-install fails" fails_with FAIL_INSTALL 1
check "old signed grub put back after failed install" grep -qx 'GNU GRUB old SIGNED' "$t/esp/EFI/fiordland/grubx64.efi"
check "fallback untouched after failed install" grep -qx 'GNU GRUB old SIGNED' "$t/esp/EFI/BOOT/BOOTX64.EFI"

setup
check "failed grub sign fails" fails_with FAIL_SIGN grubx64
check "old signed grub put back after failed sign" grep -qx 'GNU GRUB old SIGNED' "$t/esp/EFI/fiordland/grubx64.efi"

setup
check "failed kernel sign fails" fails_with FAIL_SIGN vmlinuz-linux
check "kernel left intact after failed sign" grep -qx 'kernel-a' "$t/boot/vmlinuz-linux"
check "no staged kernel left" bash -c "! ls $t/boot/*fiordland-new 2>/dev/null | grep -q ."

{
  sed "s#/proc/cmdline#$t/cmdline#g" "$here/packages/fiordland-base/files/lib.sh"
  sed -n '/^die()/p; /^step()/p; /^check_system()/,/^}/p' "$here/packages/fiordland-base/files/secureboot" | sed "s#/proc/cmdline#$t/cmdline#g"
} > "$t/system.sh"
system_check() {
  echo "root=UUID=abcd rw rootflags=subvol=$1 quiet" > "$t/cmdline"
  bash -c "set -euo pipefail; . '$t/system.sh'; check_system" > "$t/out" 2>&1 || true
}
system_check /@snapshots/12/snapshot
check "stops on a snapshot boot" grep -q "This boot is a snapshot" "$t/out"
system_check /@
check "normal boot is not a snapshot" bash -c "! grep -q 'This boot is a snapshot' '$t/out'"

echo "$passes passed, $fails failed"
[ "$fails" -eq 0 ]
