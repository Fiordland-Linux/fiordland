#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
files=$here/../packages/fiordland-base/files
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fails=0
ok() { echo "ok - $1"; }
fail() { echo "FAIL - $1"; fails=$((fails + 1)); }
check() { local name=$1; shift; if "$@"; then ok "$name"; else fail "$name"; fi; }

root=$t/root
bin=$t/bin
state=$t/state
mkdir -p "$bin" "$state"

sed "s#/boot/grub#$root/boot/grub#g; s#^PACCONF=.*#PACCONF=$root/etc/pacman.conf#" "$files/lib.sh" > "$t/lib.sh"
sed "s#/usr/lib/fiordland/lib.sh#$t/lib.sh#; s#^R=\$#R=\${FIORDLAND_SYSROOT:-}#" "$files/eac" > "$t/eac"

cat > "$bin/pacman" <<'EOF'
#!/usr/bin/env bash
echo "pacman $*" >> "$STATE/calls.log"
r=$FIORDLAND_SYSROOT
case $1 in
  -Q) grep -qx "$2" "$STATE/installed" 2>/dev/null ;;
  -Qq) cat "$STATE/installed" 2>/dev/null || true ;;
  -Qqo) exit 1 ;;
  -T | -Sy | -U) exit 0 ;;
  -S | -Syu)
    [ ! -e "$STATE/pacman-fail" ] || { echo "error: failed retrieving file" >&2; exit 1; }
    mkdir -p "$r/boot" "$r/usr/lib/systemd/boot/efi" "$r/usr/share/cachyos-eac"
    printf 'CACHYOS-KERNEL-%s' "$(cat "$STATE/kver" 2>/dev/null || echo 1)" > "$r/boot/vmlinuz-linux-cachyos-eac"
    printf 'INITRAMFS-%s' "$(cat "$STATE/kver" 2>/dev/null || echo 1)" > "$r/boot/initramfs-linux-cachyos-eac.img"
    printf 'CACHYOS-SDBOOT' > "$r/usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed"
    if [ -e "$STATE/bad-ca" ]; then printf 'CA-EVIL' ; else printf 'CA-CACHY'; fi > "$r/usr/share/cachyos-eac/cachyos-eac-ca.crt"
    printf '%s\n' linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-signing-key >> "$STATE/installed"
    ;;
  -Rns)
    shift
    for p in "$@"; do sed -i "/^$p\$/d" "$STATE/installed"; done
    rm -f "$r/boot/vmlinuz-linux-cachyos-eac" "$r/boot/initramfs-linux-cachyos-eac.img"
    ;;
esac
EOF

cat > "$bin/efibootmgr" <<'EOF'
#!/usr/bin/env bash
echo "efibootmgr $*" >> "$STATE/calls.log"
f=$STATE/efi
touch "$f"
[ -e "$STATE/order" ] || echo 0001 > "$STATE/order"
case ${1:-} in
  "")
    echo "BootCurrent: 0001"
    [ ! -s "$STATE/next" ] || echo "BootNext: $(cat "$STATE/next")"
    echo "BootOrder: $(cat "$STATE/order")"
    cat "$f"
    ;;
  --quiet)
    case $2 in
      --create-only)
        loader=
        label=
        while [ $# -gt 0 ]; do
          case $1 in --label) label=$2 ;; --loader) loader=$2 ;; esac
          shift
        done
        printf 'Boot0007  %s\tHD(1,GPT,partuuid-1234,0x800,0x100000)/File(%s)\n' "$label" "$loader" >> "$f"
        ;;
      --bootnum)
        case $4 in
          --active) sed -i "s/^Boot$3  /Boot$3* /" "$f" ;;
          --delete-bootnum) sed -i "/^Boot$3/d" "$f" ;;
        esac
        ;;
      --bootnext) echo "$3" > "$STATE/next" ;;
      --delete-bootnext) : > "$STATE/next" ;;
    esac
    ;;
esac
exit 0
EOF

cat > "$bin/sbctl" <<'EOF'
#!/usr/bin/env bash
echo "sbctl $*" >> "$STATE/calls.log"
args=("$@")
case ${args[0]} in
  --disable-landlock)
    d=
    for ((i = 0; i < ${#args[@]}; i++)); do [ "${args[i]}" = --dir ] && d=${args[i + 1]}; done
    mkdir -p "$d/DB"
    cp "$STATE"/db/* "$d/DB/" 2>/dev/null || true
    ;;
  enroll-keys) cp "$FIORDLAND_SYSROOT/usr/share/cachyos-eac/cachyos-eac-ca.crt" "$STATE/db/ca.der" ;;
  list-files) cat "$STATE/sbctl-files" 2>/dev/null || true ;;
  remove-file) grep -vxF "$2" "$STATE/sbctl-files" > "$STATE/sbctl-files.new" || true; mv "$STATE/sbctl-files.new" "$STATE/sbctl-files" ;;
  sign) exit 1 ;;
esac
exit 0
EOF

cat > "$bin/sbverify" <<'EOF'
#!/usr/bin/env bash
case $1 in
  --cert) head -c 6 "$3" | grep -q CACHYO ;;
  --list) echo "signature 1" ;;
esac
EOF

cat > "$bin/openssl" <<'EOF'
#!/usr/bin/env bash
case " $* " in
  *" -fingerprint "*) grep -qx CA-CACHY "$3" && echo "sha256 Fingerprint=2D:EC:B6:43:0E:3A:D1:22:1A:4E:6F:D3:20:00:29:7F:13:BE:51:DC:76:AB:76:F4:1F:26:FE:44:C5:E8:36:AD" || echo "sha256 Fingerprint=00:11" ;;
  *) cp "$3" "$7" ;;
esac
EOF

cat > "$bin/bootctl" <<'EOF'
#!/usr/bin/env bash
echo "$FIORDLAND_SYSROOT/efi"
EOF

cat > "$bin/findmnt" <<'EOF'
#!/usr/bin/env bash
case " $* " in
  *" --target "*) echo /dev/vda2 ;;
  *) echo /dev/vda1 ;;
esac
EOF

cat > "$bin/lsblk" <<'EOF'
#!/usr/bin/env bash
case " $* " in
  *" -sno "*) echo part ;;
  *PARTUUID*) echo partuuid-1234 ;;
  *PKNAME*) echo vda ;;
esac
EOF

cat > "$bin/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "$STATE/calls.log"
EOF

cat > "$bin/pacman-key" <<'EOF'
#!/usr/bin/env bash
echo "882D CFE4 8E20 51D4 8E25  62AB F3B6 0748 8DB3 5A47"
EOF

cat > "$bin/grub-mkconfig" <<'EOF'
#!/usr/bin/env bash
out=$2
top=$(sed -n 's/^GRUB_TOP_LEVEL="\(.*\)"$/\1/p' "$FIORDLAND_SYSROOT/etc/default/grub")
{
  [ -z "$top" ] || printf "menuentry 'top' {\n  linux %s root=x\n}\n" "$top"
  for k in $(ls "$FIORDLAND_SYSROOT"/boot/vmlinuz-* | sort -r); do
    printf "menuentry '%s' {\n  linux /boot/%s root=x\n}\n" "$(basename "$k")" "$(basename "$k")"
  done
} > "$out"
EOF
chmod +x "$bin"/*

reset_root() {
  rm -rf "$root" "$state"
  mkdir -p "$state/db" "$root/efi/EFI/GRUB" "$root/sys/firmware/efi/efivars" "$root/sys/class/tpm/tpm0" "$root/sys/firmware/acpi/tables" "$root/sys/class/block/vda1" "$root/proc" "$root/etc/default" "$root/etc/pacman.d/hooks" "$root/boot/grub" "$root/var/lib/sbctl/keys/db" "$root/var/lib/sbctl/keys/KEK"
  : > "$root/efi/EFI/GRUB/grubx64.efi"
  printf '\007\000\000\000\000' > "$root/sys/firmware/efi/efivars/SetupMode-8be4df61-93ca-11d2-aa0d-00e098032b8c"
  printf '\007\000\000\000\001' > "$root/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"
  echo 2 > "$root/sys/class/tpm/tpm0/tpm_version_major"
  : > "$root/sys/firmware/acpi/tables/DMAR"
  echo 1 > "$root/sys/class/block/vda1/partition"
  echo 'BOOT_IMAGE=/vmlinuz-linux root=UUID=abcd rw rootflags=subvol=@ quiet initrd=/initramfs-linux.img' > "$root/proc/cmdline"
  echo deadbeefcafe > "$root/etc/machine-id"
  printf '[core]\n[cachyos]\nInclude = /etc/pacman.d/cachyos-mirrorlist\n' > "$root/etc/pacman.conf"
  : > "$root/etc/pacman.d/cachyos-mirrorlist"
  echo 'GRUB_TIMEOUT=5' > "$root/etc/default/grub"
  echo 'KERNEL-NORMAL' > "$root/boot/vmlinuz-linux"
  echo 'INITRAMFS-NORMAL' > "$root/boot/initramfs-linux.img"
  echo 'menuentry x {' > "$root/boot/grub/grub.cfg"
  echo cachyos-keyring > "$state/installed"
  echo DB-OWN > "$root/var/lib/sbctl/keys/db/db.pem"
  : > "$root/var/lib/sbctl/keys/db/db.key"
  : > "$root/var/lib/sbctl/keys/KEK/KEK.key"
  echo DB-OWN > "$state/db/db.der"
}

run() {
  local sub=$1
  shift
  FIORDLAND_SYSROOT=$root STATE=$state PATH=$bin:$PATH bash "$t/eac" "$sub" "$@"
}

refuses() {
  local out
  if out=$(run setup --yes 2>&1); then
    fail "$1 (setup did not stop)"
  elif grep -q "$2" <<<"$out"; then
    ok "$1"
  else
    fail "$1 (wrong message)"
  fi
}

calls() { local n; n=$(grep -c "$1" "$state/calls.log" 2>/dev/null) || true; echo "${n:-0}"; }
esp=$root/efi
kdir=$esp/deadbeefcafe/linux-cachyos-eac

reset_root
rm -rf "$root/var/lib/sbctl"
if out=$(run setup --yes 2>&1); then fail "setup without sbctl keys must stop"; else
  if grep -q "sudo fiordland secureboot setup" <<<"$out" && [ ! -e "$esp/EFI/cachyos-eac" ] && [ "$(calls '^pacman -S')" -eq 0 ]; then ok "no sbctl keys: friendly error, nothing installed"; else fail "no sbctl keys"; echo "$out"; fi
fi

reset_root
rm "$root/sys/class/tpm/tpm0/tpm_version_major"
refuses "no TPM: friendly error" "TPM 2.0"

reset_root
rm "$root/sys/firmware/acpi/tables/DMAR"
refuses "no IOMMU: friendly error" "IOMMU"

for path in /@snapshots/12/snapshot @snapshots/12/snapshot @/.snapshots/12/snapshot; do
  reset_root
  echo "BOOT_IMAGE=/vmlinuz-linux root=UUID=abcd rw rootflags=subvol=$path quiet" > "$root/proc/cmdline"
  refuses "booted from $path: stops" "This boot is a snapshot"
done

reset_root
printf '\007\000\000\000\001' > "$root/sys/firmware/efi/efivars/SetupMode-8be4df61-93ca-11d2-aa0d-00e098032b8c"
refuses "Setup Mode: tells to run secureboot setup" "secureboot setup"

reset_root
rm "$state/db/db.der"
refuses "own key not enrolled: tells to run secureboot setup" "secureboot setup"

reset_root
touch "$state/pacman-fail"
if out=$(run setup --yes 2>&1); then fail "setup with failing pacman must fail"; else
  if [ ! -e "$esp/EFI/cachyos-eac" ] && [ ! -e "$kdir" ] && [ ! -s "$state/efi" ] && [ "$(calls '^efibootmgr')" -eq 0 ] && [ "$(calls '^sbctl enroll-keys')" -eq 0 ] && [ ! -e "$esp/loader" ] && [ "$(cat "$root/etc/default/grub")" = GRUB_TIMEOUT=5 ]; then ok "network failure: boot setup untouched"; else fail "failure left changes"; fi
fi

reset_root
if out=$(run setup --yes 2>&1); then ok "setup succeeds"; else fail "setup"; echo "$out"; fi
check "signed systemd-boot on the ESP" cmp -s "$root/usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed" "$esp/EFI/cachyos-eac/systemd-bootx64.efi"
check "kernel copied to the ESP" cmp -s "$root/boot/vmlinuz-linux-cachyos-eac" "$kdir/vmlinuz"
check "initramfs copied to the ESP" cmp -s "$root/boot/initramfs-linux-cachyos-eac.img" "$kdir/initramfs"
entry=$esp/loader/entries/cachyos-eac.conf
check "loader entry has the root options" grep -q '^options .*root=UUID=abcd rw rootflags=subvol=@ quiet ' "$entry"
check "loader entry drops BOOT_IMAGE and initrd=" bash -c "! grep -qE 'BOOT_IMAGE|initrd=' '$entry'"
check "loader entry has the EAC options" grep -q 'lockdown=integrity lsm=landlock,lockdown,yama,integrity,bpf iommu.passthrough=0 intel_iommu=on module.sig_enforce=1 sysctl.kernel.kexec_load_disabled=1$' "$entry"
check "loader entry points at the ESP copy" grep -q '^linux   /deadbeefcafe/linux-cachyos-eac/vmlinuz' "$entry"
check "loader.conf boots EAC without a menu" grep -q '^timeout 0' "$esp/loader/loader.conf"
check "firmware entry created once" test "$(grep -c 'Fiordland (EAC)' "$state/efi")" -eq 1
check "BootOrder untouched" test "$(cat "$state/order")" = 0001
check "CA appended once" test "$(calls '^sbctl enroll-keys')" -eq 1
check "CA in db next to the own key" test "$(find "$state/db" -type f | wc -l)" -eq 2
check "sync hook written" test -f "$root/etc/pacman.d/hooks/99-fiordland-eac-sync.hook"
check "remove hook written" test -f "$root/etc/pacman.d/hooks/99-fiordland-eac-remove.hook"
check "GRUB default kernel pinned away from EAC" grep -q '^GRUB_TOP_LEVEL="/boot/vmlinuz-linux"' "$root/etc/default/grub"
check "sbctl never signs" test "$(calls '^sbctl sign')" -eq 0
check "GRUB untouched" test ! -s "$root/efi/EFI/GRUB/grubx64.efi"
check "no BootNext set by setup" test ! -s "$state/next"

before=$(grep -c . "$state/calls.log")
if out=$(run setup --yes 2>&1); then ok "setup rerun succeeds"; else fail "rerun"; echo "$out"; fi
check "rerun: no second firmware entry" test "$(grep -c 'Fiordland (EAC)' "$state/efi")" -eq 1
check "rerun: no second enroll" test "$(calls '^sbctl enroll-keys')" -eq 1
check "rerun: no second create-only" test "$(calls '^efibootmgr.*create-only')" -eq 1
check "rerun: one GRUB_TOP_LEVEL line" test "$(grep -c '^GRUB_TOP_LEVEL' "$root/etc/default/grub")" -eq 1
check "rerun: loader entry same" grep -q 'module.sig_enforce=1 sysctl.kernel.kexec_load_disabled=1$' "$entry"
[ "$before" -gt 0 ]

echo 2 > "$state/kver"
printf 'CACHYOS-KERNEL-2' > "$root/boot/vmlinuz-linux-cachyos-eac"
printf 'INITRAMFS-2' > "$root/boot/initramfs-linux-cachyos-eac.img"
run hook-sync >/dev/null
check "hook-sync copies an updated kernel" cmp -s "$root/boot/vmlinuz-linux-cachyos-eac" "$kdir/vmlinuz"
check "hook-sync copies an updated initramfs" cmp -s "$root/boot/initramfs-linux-cachyos-eac.img" "$kdir/initramfs"
run hook-sync >/dev/null
check "hook-sync twice is fine" cmp -s "$root/boot/initramfs-linux-cachyos-eac.img" "$kdir/initramfs"

printf 'CACHYOS-KERNEL-3' > "$root/boot/vmlinuz-linux-cachyos-eac"
if run boot --no-reboot >/dev/null 2>&1; then ok "eac-boot --no-reboot"; else fail "eac-boot"; fi
check "eac-boot sets BootNext to the EAC entry" test "$(cat "$state/next")" = 0007
check "eac-boot refreshes the ESP kernel" cmp -s "$root/boot/vmlinuz-linux-cachyos-eac" "$kdir/vmlinuz"
check "eac-boot leaves BootOrder alone" test "$(cat "$state/order")" = 0001
check "eac-boot --no-reboot does not reboot" test "$(calls '^systemctl')" -eq 0
run boot --yes >/dev/null 2>&1 || fail "boot --yes"
check "eac-boot reboots with --yes" test "$(calls '^systemctl reboot')" -eq 1

if out=$(run remove --yes 2>&1); then ok "eac-remove succeeds"; else fail "remove"; echo "$out"; fi
check "remove: firmware entry gone" test ! -s "$state/efi"
check "remove: BootNext cleared" test ! -s "$state/next"
check "remove: ESP kernel gone" test ! -e "$esp/deadbeefcafe"
check "remove: ESP systemd-boot gone" test ! -e "$esp/EFI/cachyos-eac"
check "remove: loader entry and conf gone" test ! -e "$esp/loader"
check "remove: hooks gone" test -z "$(ls "$root/etc/pacman.d/hooks")"
check "remove: GRUB_TOP_LEVEL gone" bash -c "! grep -q GRUB_TOP_LEVEL '$root/etc/default/grub'"
check "remove: packages removed" bash -c "! grep -q linux-cachyos-eac '$state/installed'"
check "remove: EAC kernel gone from the GRUB menu" bash -c "! grep -q vmlinuz-linux-cachyos-eac '$root/boot/grub/grub.cfg'"
check "remove: GRUB still there" test -f "$esp/EFI/GRUB/grubx64.efi"
check "remove: CA left in db and said so" grep -q "stays in your Secure Boot keys" <<<"$out"
check "remove: state dir gone" test ! -e "$root/var/lib/fiordland/eac"

if run remove --yes >/dev/null 2>&1; then ok "eac-remove twice is fine"; else fail "remove twice"; fi

reset_root
run setup --yes >/dev/null 2>&1
sed -i '/^linux-cachyos-eac$/d' "$state/installed"
run hook-remove >/dev/null 2>&1
check "hook-remove cleans up after the kernel is removed" test ! -e "$esp/EFI/cachyos-eac" -a ! -s "$state/efi" -a ! -e "$root/etc/pacman.d/hooks/99-fiordland-eac-sync.hook"

reset_root
echo 'GRUB_TOP_LEVEL="/boot/vmlinuz-mine"' >> "$root/etc/default/grub"
echo x > "$root/boot/vmlinuz-mine"
run setup --yes >/dev/null 2>&1
check "own GRUB_TOP_LEVEL left alone" test "$(grep -c '^GRUB_TOP_LEVEL' "$root/etc/default/grub")" -eq 1 -a ! -e "$root/var/lib/fiordland/eac/grub-top-level"

reset_root
rm -f "$state/db/ca.der"
touch "$state/bad-ca"
if out=$(run setup --yes 2>&1); then fail "swapped CA accepted"; else ok "swapped CA refused"; fi
check "swapped CA: says why" grep -q "is not the CachyOS EAC CA Fiordland expects" <<<"$out"
check "swapped CA: not enrolled" test ! -e "$state/db/ca.der"
check "swapped CA: nothing on the ESP" test ! -e "$esp/EFI/cachyos-eac"
rm -f "$state/bad-ca"

echo "$fails failed"
[ "$fails" -eq 0 ]
