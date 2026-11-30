#!/usr/bin/env bash
set -uo pipefail
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }
t() { local d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: got $2"; fi; }
resolved() { ldd /usr/bin/zstd | awk '/libzstd/ { print $3 }'; }
active=/usr/lib/fiordland-march/active/glibc-hwcaps

level=$(/usr/lib/ld-linux-x86-64.so.2 --help | grep -c 'x86-64-v[34] (supported')
echo "cpu supports $level of v3/v4, installed zstd $(pacman -Q zstd)"
[ "$(pacman -Q zstd | cut -d' ' -f2)" = "$VERSION" ] || { echo "image zstd is not $VERSION, rebuild the image"; exit 1; }

pacman -U --noconfirm /r/fiordland-march-1*.pkg.tar.zst >/dev/null
t "fiordland-march installs" pacman -Q fiordland-march
t "hooks are installed" test -f /usr/share/libalpm/hooks/10-fiordland-march.hook
eq "generic zstd before overlays" "$(resolved)" /usr/lib/libzstd.so.1

pacman -U --noconfirm /r/zstd-x86-64-v3-*.pkg.tar.zst /r/zstd-x86-64-v4-*.pkg.tar.zst /r/fiordland-march-v3-*.pkg.tar.zst /r/fiordland-march-v4-*.pkg.tar.zst >/dev/null
want=x86-64-v3
[ "$level" = 2 ] && want=x86-64-v4
case $(resolved) in
  */glibc-hwcaps/$want/libzstd.so.1) ok "overlay $want used after install" ;;
  *) bad "overlay $want used after install: $(resolved)" ;;
esac
t "zstd roundtrip with overlay" bash -c 'head -c 20000000 /usr/lib/libc.so.6 > /tmp/a; zstd -q -19 -f /tmp/a -o /tmp/a.zst && zstd -q -d -f /tmp/a.zst -o /tmp/b && cmp /tmp/a /tmp/b'
t "both levels linked" test -L "$active/x86-64-v3/libzstd.so.1" -a -L "$active/x86-64-v4/libzstd.so.1"
t "no initramfs drop-in without mkinitcpio" test ! -e /etc/mkinitcpio.conf.d/fiordland-march.conf

r=$(GLIBC_TUNABLES=glibc.cpu.hwcaps=-AVX512F,-AVX2 ldd /usr/bin/zstd | awk '/libzstd/ { print $3 }')
eq "older cpu falls back to the generic lib" "$r" /usr/lib/libzstd.so.1
t "older cpu still runs zstd" env GLIBC_TUNABLES=glibc.cpu.hwcaps=-AVX512F,-AVX2 zstd -q -d -f /tmp/a.zst -o /tmp/c
r=$(GLIBC_TUNABLES=glibc.cpu.hwcaps=-AVX512F ldd /usr/bin/zstd | awk '/libzstd/ { print $3 }')
case $r in */x86-64-v3/libzstd.so.1) ok "v3 cpu gets the v3 lib" ;; *) bad "v3 cpu gets the v3 lib: $r" ;; esac

out=$(fiordland-march status)
t "status lists zstd" grep -q zstd <<< "$out"

pacman -U --noconfirm /r/old-zstd.pkg.tar.zst >/dev/null 2>&1
echo "zstd is now $(pacman -Q zstd)"
eq "a zstd version change drops the overlay in the same transaction" "$(resolved)" /usr/lib/libzstd.so.1
t "no stale links" bash -c "! test -e $active/x86-64-v3/libzstd.so.1 && ! test -e $active/x86-64-v4/libzstd.so.1"
t "zstd works after the change" zstd -q -d -f /tmp/a.zst -o /tmp/d
t "overlay package itself stays installed" pacman -Q zstd-x86-64-v3

pacman -S --noconfirm zstd >/dev/null 2>&1
case $(resolved) in
  */glibc-hwcaps/*/libzstd.so.1) ok "back on the matching version the overlay is used again" ;;
  *) bad "matching version reactivates: $(resolved)" ;;
esac

pacman -S --noconfirm --needed mkinitcpio >/dev/null 2>&1
t "installing mkinitcpio writes the drop-in in the same transaction" grep -q '/usr/lib/libzstd.so.1' /etc/mkinitcpio.conf.d/fiordland-march.conf
if mkinitcpio -k none -A base -g /tmp/i.img >/tmp/mk.log 2>&1 || [ -s /tmp/i.img ]; then
  t "initramfs has the generic libzstd" grep -qx 'usr/lib/libzstd.so.1' < <(lsinitcpio /tmp/i.img)
  mkdir -p /tmp/ir && (cd /tmp/ir && lsinitcpio -x /tmp/i.img >/dev/null 2>&1)
  for b in /usr/bin/kmod /usr/bin/systemd-tmpfiles /usr/bin/zstd; do
    [ -x "/tmp/ir$b" ] || continue
    t "$b runs inside the initramfs" chroot /tmp/ir "$b" --version
  done
else
  bad "mkinitcpio: $(tail -3 /tmp/mk.log)"
fi

fiordland-march off >/dev/null
eq "off restores the generic lib" "$(resolved)" /usr/lib/libzstd.so.1
pacman -R --noconfirm fiordland-march-v4 fiordland-march-v3 zstd-x86-64-v4 zstd-x86-64-v3 fiordland-march >/dev/null
t "removal leaves no links" bash -c "! test -e /usr/lib/fiordland-march/active/glibc-hwcaps"
t "removal leaves no initramfs drop-in" bash -c "! test -e /etc/mkinitcpio.conf.d/fiordland-march.conf"
eq "generic after removal" "$(resolved)" /usr/lib/libzstd.so.1
exit "$fail"
