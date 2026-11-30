#!/usr/bin/env bash
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "usage: sudo tools/test_rollback.sh SCRATCH_DIR (needs loop and device-mapper)" >&2; exit 2; }
here=$(cd "$(dirname "$0")/.." && pwd)
script=${ROLLBACK_SCRIPT:-$here/packages/fiordland-desktop/files/fiordland-rollback}
scratch=$(realpath -m "${1:?usage: sudo tools/test_rollback.sh SCRATCH_DIR}")
case $scratch in
  */*-scratch | */*-scratch/*) ;;
  *) echo "SCRATCH_DIR must be a *-scratch directory" >&2; exit 2 ;;
esac
mkdir -p "$scratch"
work=$(mktemp -d "$scratch/rollback.XXXXXX")
img=$work/disk.img
base=$work/base.img
dm=fiordland-rollback-test-$$
dev=/dev/mapper/$dm
loop=
size=
fails=0
passes=0

mounts_under() {
  findmnt -rn -o TARGET | awk -v w="$work/" 'index($0, w) == 1' | sort -r
}

unmount_all() {
  local m
  for m in $(mounts_under); do
    umount "$m" 2>/dev/null || umount -l "$m"
  done
}

detach() {
  unmount_all
  if dmsetup info "$dm" >/dev/null 2>&1; then
    dmsetup remove "$dm"
  fi
  if [ -n "$loop" ]; then
    losetup -d "$loop"
    loop=
  fi
  btrfs device scan --forget >/dev/null 2>&1 || true
}

cleanup() {
  detach
  if [ -z "$(mounts_under)" ]; then
    rm -rf -- "$work"
  else
    echo "left $work in place: still mounted" >&2
  fi
}
trap cleanup EXIT

attach() {
  loop=$(losetup --show -f "$img")
  size=$(blockdev --getsz "$loop")
  dmsetup create "$dm" --table "0 $size linear $loop 0"
  udevadm settle 2>/dev/null || true
}

check() {
  if "$@"; then
    passes=$((passes + 1))
  else
    fails=$((fails + 1))
    echo "FAIL ($label): $*" >&2
    sed 's/^/    /' "$work/out" >&2
  fi
}

make_root() {
  local r=$1 marker=$2 grub=$3
  mkdir -p "$r"/{etc,boot/grub/x86_64-efi,usr/lib/systemd,usr/lib/modules/6.18.1-arch1-1,var/lib/pacman/local,var/lib}
  echo 'NAME="Fiordland Linux"' >"$r/usr/lib/os-release"
  ln -sfn ../usr/lib/os-release "$r/etc/os-release"
  echo 'UUID=test / btrfs rw,subvol=/@ 0 0' >"$r/etc/fstab"
  printf '#!/bin/sh\n' >"$r/usr/lib/systemd/systemd"
  chmod 755 "$r/usr/lib/systemd/systemd"
  echo linux >"$r/usr/lib/modules/6.18.1-arch1-1/pkgbase"
  echo kernel >"$r/usr/lib/modules/6.18.1-arch1-1/vmlinuz"
  echo kernel >"$r/boot/vmlinuz-linux"
  echo initramfs >"$r/boot/initramfs-linux.img"
  echo 'menuentry Fiordland {}' >"$r/boot/grub/grub.cfg"
  echo "$grub" >"$r/boot/grub/x86_64-efi/normal.mod"
  echo 9 >"$r/var/lib/pacman/local/ALPM_DB_VERSION"
  : >"$r/var/lib/pacman/db.lck"
  echo "$marker" >"$r/etc/marker"
  head -c 4M /dev/urandom >"$r/var/lib/blob"
}

snapshot() {
  local m=$1 n=$2
  mkdir -p "$m/@snapshots/$n"
  btrfs subvolume snapshot -r "$m/@" "$m/@snapshots/$n/snapshot" >/dev/null
  printf '<snapshot>\n  <num>%s</num>\n  <date>2026-11-2%s 10:00:00</date>\n  <description>test %s</description>\n</snapshot>\n' "$n" "$n" "$n" >"$m/@snapshots/$n/info.xml"
}

build_base() {
  local m=$work/build
  truncate -s 1G "$img"
  mkfs.btrfs -q -f "$img"
  attach
  mkdir -p "$m"
  mount -o subvolid=5 "$dev" "$m"
  btrfs subvolume create "$m/@" >/dev/null
  btrfs subvolume create "$m/@home" >/dev/null
  btrfs subvolume create "$m/@snapshots" >/dev/null
  make_root "$m/@" snap1 grub-old
  snapshot "$m" 1
  rm "$m/@/usr/lib/os-release" "$m/@/etc/os-release"
  snapshot "$m" 2
  make_root "$m/@" snap3 grub-old
  rm "$m/@/usr/lib/modules/6.18.1-arch1-1/pkgbase"
  snapshot "$m" 3
  make_root "$m/@" original grub-new
  echo kept >"$m/@/since-snapshot"
  btrfs subvolume create "$m/@/var/lib/machines" >/dev/null
  echo machine >"$m/@/var/lib/machines/data"
  echo home >"$m/@home/file"
  umount "$m"
  detach
  cp --sparse=always "$img" "$base"
}

fresh() {
  detach
  cp --sparse=always "$base" "$img"
  attach
}

shims() {
  local s=$work/shim c
  mkdir -p "$s"
  for c in btrfs mv rm cp; do
    cat >"$s/$c" <<EOF
#!/usr/bin/env bash
real=$(command -v "$c")
for a in "\$@"; do
  case \$a in
    /*) case \$a in "$work"/*) ;; *) echo "shim refused path outside the test dir: \$a" >&2; kill -KILL -- -"\$(cat "$work/pid")"; exit 99 ;; esac ;;
  esac
done
if [ "\${SHIM_FAIL_EXCHANGE:-}" = 1 ] && [ "$c" = mv ] && [ "\$1" = --exchange ]; then
  case \${*: -2:1} in */@) exit 1 ;; esac
fi
n=\$(( \$(cat "$work/count") + 1 ))
echo "\$n" >"$work/count"
echo "\$n $c \$*" >>"$work/steps"
if [ "\$n" = "\${KILL_AT:-0}" ] && [ "\$KILL_MODE" = before ]; then
  kill -KILL -- -"\$(cat "$work/pid")"
  exit 137
fi
"\$real" "\$@"
rc=\$?
if [ "\$n" = "\${KILL_AT:-0}" ]; then
  if [ "\$KILL_MODE" = power ]; then
    dmsetup suspend --nolockfs --noflush "$dm"
    dmsetup load "$dm" --table "0 $size error"
    dmsetup resume "$dm"
  fi
  kill -KILL -- -"\$(cat "$work/pid")"
fi
exit \$rc
EOF
    chmod 755 "$s/$c"
  done
}

run() {
  echo 0 >"$work/count"
  : >"$work/steps"
  mkdir -p "$work/tmp"
  local rc=0
  { (setsid -w env PATH="$work/shim:$PATH" TMPDIR="$work/tmp" FIORDLAND_ROLLBACK_DEVICE="$dev" FIORDLAND_ROLLBACK_RUN="$work" \
    bash -c "echo \$\$ >'$work/pid'; exec bash \"\$@\"" bash "$script" "$@" >"$work/out" 2>&1 </dev/null); } 2>/dev/null || rc=$?
  return $rc
}

after_crash() {
  local tries=0
  while pgrep -g "$(cat "$work/pid")" >/dev/null 2>&1 && [ $tries -lt 50 ]; do
    sleep 0.1
    tries=$((tries + 1))
  done
  unmount_all
  if [ "$(dmsetup table "$dm" | awk '{print $3}')" = error ]; then
    dmsetup remove "$dm"
    dmsetup create "$dm" --table "0 $size linear $loop 0"
    udevadm settle 2>/dev/null || true
  fi
  btrfs device scan --forget >/dev/null 2>&1 || true
}

look() {
  mkdir -p "$work/look"
  mount -o subvolid=5 "$dev" "$work/look"
}

unlook() {
  umount "$work/look"
}

is_subvol() {
  [ -d "$1" ] && [ "$(stat -c %i "$1")" = 256 ]
}

valid_root() {
  local r=$1
  is_subvol "$r" && [ -e "$r/usr/lib/os-release" ] && [ -s "$r/etc/fstab" ] && [ -x "$r/usr/lib/systemd/systemd" ] &&
    [ -e "$r/boot/vmlinuz-linux" ] && [ -s "$r/boot/grub/grub.cfg" ]
}

marker() {
  cat "$1/etc/marker" 2>/dev/null || echo none
}

rolled_back() {
  local r=$1
  [ "$(marker "$r")" = snap1 ] && [ ! -e "$r/var/lib/pacman/db.lck" ] && [ "$(cat "$r/boot/grub/x86_64-efi/normal.mod")" = grub-new ]
}

original_kept() {
  local m=$1 s
  for s in "$m/@" "$m"/@rollback-backup-* "$m"/@rollback-new-*; do
    if [ "$(marker "$s")" = original ] && [ -e "$s/since-snapshot" ] && [ "$(cat "$s/var/lib/machines/data" 2>/dev/null)" = machine ]; then
      return 0
    fi
  done
  return 1
}

count() {
  local n=0 s
  for s in "$1"/$2; do
    [ -e "$s" ] && n=$((n + 1))
  done
  echo $n
}

fsck() {
  btrfs check --readonly "$dev" >"$work/fsck" 2>&1
}

shims
build_base

label="happy path"
fresh
check run -y 1
look
check valid_root "$work/look/@"
check rolled_back "$work/look/@"
check original_kept "$work/look"
check [ "$(count "$work/look" '@rollback-backup-*')" = 1 ]
check [ "$(count "$work/look" '@rollback-new-*')" = 0 ]
check [ "$(cat "$work/look/@home/file")" = home ]
check [ "$(cat "$work/look/@snapshots/1/snapshot/boot/grub/x86_64-efi/normal.mod")" = grub-old ]
unlook
total=$(cat "$work/count")
steps=$(cat "$work/steps")

label="clean keeps a mounted backup"
look
bk=$(basename "$(echo "$work/look"/@rollback-backup-*)")
unlook
mkdir -p "$work/inuse"
mount -o subvol="$bk" "$dev" "$work/inuse"
check run -y --clean
check grep -q "Keeping $bk" "$work/out"
look
check [ "$(count "$work/look" '@rollback-backup-*')" = 1 ]
unlook
umount "$work/inuse"
label="clean deletes unused backups with nested subvolumes"
check run -y --clean
look
check [ "$(count "$work/look" '@rollback-backup-*')" = 0 ]
check rolled_back "$work/look/@"
unlook

label="broken snapshot refused"
fresh
check [ "$(run -y 2 && echo ok || echo refused)" = refused ]
check grep -q "no os-release" "$work/out"
look
check [ "$(marker "$work/look/@")" = original ]
check [ "$(count "$work/look" '@rollback-*')" = 0 ]
unlook

label="kernel without modules refused"
fresh
check [ "$(run -y 3 && echo ok || echo refused)" = refused ]
check grep -q "has no modules" "$work/out"
look
check [ "$(marker "$work/look/@")" = original ]
check [ "$(count "$work/look" '@rollback-*')" = 0 ]
unlook

label="failed exchange keeps the original"
fresh
check [ "$(SHIM_FAIL_EXCHANGE=1 run -y 1 && echo ok || echo failed)" = failed ]
look
check [ "$(marker "$work/look/@")" = original ]
check [ "$(count "$work/look" '@rollback-*')" = 0 ]
unlook

for mode in before after power; do
  for k in $(seq 1 "$total"); do
    label="$mode step $k/$total: $(sed -n "${k}p" <<<"$steps" | cut -d' ' -f2-4)"
    fresh
    KILL_AT=$k KILL_MODE=$mode run -y 1 || true
    after_crash
    check fsck
    look
    check valid_root "$work/look/@"
    check original_kept "$work/look"
    m=$(marker "$work/look/@")
    check test "$m" = original -o "$m" = snap1
    [ "$m" = snap1 ] && check rolled_back "$work/look/@"
    unlook
    check run -y 1
    look
    check valid_root "$work/look/@"
    check rolled_back "$work/look/@"
    check original_kept "$work/look"
    check [ "$(count "$work/look" '@rollback-new-*')" = 0 ]
    unlook
  done
done

echo "rollback: $passes passed, $fails failed, $total steps x 3 interruption modes"
[ $fails = 0 ]
