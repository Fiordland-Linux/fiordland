#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
files=$here/packages/fiordland-base/files
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fails=0

check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    echo "FAIL $1: wanted [$2], got [$3]"
    fails=1
  fi
}

. "$files/lib.sh"

printf 'A=1\n#GRUB_TOP_LEVEL="/x"\nB=2\n' > "$T/grub"
chmod 640 "$T/grub"
set_conf "$T/grub" GRUB_TOP_LEVEL '"/boot/vmlinuz-linux-fiord"'
check "set_conf replaces a commented key in place" 'A=1
GRUB_TOP_LEVEL="/boot/vmlinuz-linux-fiord"
B=2' "$(cat "$T/grub")"
check "set_conf keeps the file mode" 640 "$(stat -c %a "$T/grub")"
set_conf "$T/grub" GRUB_TOP_LEVEL '"/y"'
check "set_conf is idempotent" 1 "$(grep -c GRUB_TOP_LEVEL "$T/grub")"
set_conf "$T/grub" NEW_KEY yes
check "set_conf appends a missing key" NEW_KEY=yes "$(tail -1 "$T/grub")"
unset_conf "$T/grub" GRUB_TOP_LEVEL
check "unset_conf removes the key" 0 "$(grep -c GRUB_TOP_LEVEL "$T/grub" || true)"
rc=0
set_conf "$T/grub" 'X;rm' 1 || rc=$?
check "set_conf rejects bad keys" 2 "$rc"

mk_migrate() {
  sed -e "s#^DIR=.*#DIR=$T/m#" -e "s#^STATE=.*#STATE=$T/state#" "$files/fiordland-migrate" > "$T/fiordland-migrate"
  mkdir -p "$T/m"
  local n
  for n in 0001-a 0005-b 0006-c 0010-d; do
    printf '#!/usr/bin/env bash\ntrue\n' > "$T/m/$n.sh"
  done
}
mk_migrate
bash "$T/fiordland-migrate" --stamp
check "--stamp covers only what the installer does" '0001-a
0005-b' "$(cat "$T/state")"
bash "$T/fiordland-migrate" --stamp
check "--stamp twice adds nothing" 2 "$(wc -l < "$T/state")"
check "--list shows pending migrations" 'applied  0001-a
applied  0005-b
pending  0006-c
pending  0010-d' "$(bash "$T/fiordland-migrate" --list)"

snap=$T/snapper
printf 'NUMBER_CLEANUP="yes"\nNUMBER_LIMIT="50"\nNUMBER_LIMIT_IMPORTANT="10"\nTIMELINE_CLEANUP="no"\n' > "$snap"
sed -e "s#^c=.*#c=$snap#" -e "s#^\. /usr/lib/fiordland/lib.sh#. $files/lib.sh#" \
  -e 's#^enable_if_disabled .*#true#' "$files/migrations/0008-snapper-cleanup.sh" > "$T/0008.sh"
bash "$T/0008.sh"
bash "$T/0008.sh"
check "snapper cleanup sets the number limit" 'NUMBER_LIMIT="10"' "$(grep '^NUMBER_LIMIT=' "$snap")"
check "snapper cleanup turns timeline cleanup on" 'TIMELINE_CLEANUP="yes"' "$(grep '^TIMELINE_CLEANUP=' "$snap")"
check "snapper cleanup adds a free space limit once" 1 "$(grep -c '^FREE_LIMIT=' "$snap")"
printf 'NUMBER_LIMIT="25"\n' > "$snap"
bash "$T/0008.sh"
check "snapper cleanup keeps a custom limit" 'NUMBER_LIMIT="25"' "$(grep '^NUMBER_LIMIT=' "$snap")"

cat > "$T/ldso" <<'SHIM'
#!/usr/bin/env bash
[ "$1" = --help ] || exit 1
for l in 4 3 2; do
  if [ "$l" -le "$FAKE_LEVEL" ]; then echo "  x86-64-v$l (supported, searched)"; else echo "  x86-64-v$l"; fi
done
SHIM
chmod +x "$T/ldso"
export LDSO=$T/ldso
check "march_level reads ld.so" 4 "$(FAKE_LEVEL=4 march_level)"
check "march_level on a v2 CPU" 2 "$(FAKE_LEVEL=2 march_level)"
check "march_level without ld.so" 1 "$(LDSO=/nonexistent march_level)"

pc=$T/pacman.conf
cat > "$pc" <<'CONF'
[options]
Architecture = auto

[fiordland]
SigLevel = Required
Server = https://fiordlandlinux.org/repo/$arch

[core]
Include = /etc/pacman.d/mirrorlist
CONF
add_march_repo "$pc"
add_march_repo "$pc"
check "march repo goes right after [fiordland]" '[fiordland]
[fiordland-march]
[core]' "$(grep '^\[' "$pc" | tail -3)"
check "march repo is added once" 1 "$(grep -c '^\[fiordland-march\]' "$pc")"
check "march repo requires signatures" 'SigLevel = Required' "$(sed -n '/^\[fiordland-march\]/{n;p}' "$pc")"
check "march repo server" "Server = https://fiordlandlinux.org/march/\$arch" "$(grep 'march/' "$pc")"
printf '[options]\n\n[core]\nInclude = /etc/pacman.d/mirrorlist\n' > "$pc"
add_march_repo "$pc"
check "without [fiordland] the march repo goes before [core]" '[fiordland-march]
[core]' "$(grep '^\[' "$pc" | tail -2)"

mkdir -p "$T/bin" "$T/etc"
cat > "$T/bin/stub" <<'SHIM'
#!/usr/bin/env bash
echo "$(basename "$0") $*" >> "$CALLS"
[ "$(basename "$0") $1" != "pacman -Q" ] || [ -n "${HAVE_MARCH:-}" ]
SHIM
export CALLS=$T/calls
chmod +x "$T/bin/stub"
for c in pacman systemd-run systemctl; do ln -sf stub "$T/bin/$c"; done
sed -e "s#/etc/fiordland/march#$T/etc/march#" -e "s#^\. /usr/lib/fiordland/lib.sh#. $files/lib.sh#" \
  -e 's#^booted || exit 0#true#' "$files/migrations/0011-march.sh" > "$T/0011.sh"
run11() { : > "$T/calls"; PATH=$T/bin:$PATH bash "$T/0011.sh"; grep -c '^systemd-run' "$T/calls" || true; }
check "0011 schedules the installer on a v3 CPU" 1 "$(FAKE_LEVEL=3 run11)"
check "0011 skips a v2 CPU" 0 "$(FAKE_LEVEL=2 run11)"
check "0011 skips when already installed" 0 "$(FAKE_LEVEL=4 HAVE_MARCH=1 run11)"
echo off > "$T/etc/march"
check "0011 respects off" 0 "$(FAKE_LEVEL=4 run11)"
rm "$T/etc/march"

pc=$T/pacman.conf
printf '[options]\n\n[fiordland]\nServer = x\n\n[core]\nInclude = y\n' > "$pc"
printf '0010-record-channel\n0011-march\n' > "$T/mstate"
sed -e "s#^CONF=.*#CONF=$pc#" -e "s#^STATE=.*#STATE=$T/mstate#" -e "s#^SETTING=.*#SETTING=$T/etc/march#" \
  -e "s#^LOG=.*#LOG=$T/march.log#" -e "s#^\. /usr/lib/fiordland/lib.sh#. $files/lib.sh#" \
  -e "s#/var/lib/pacman/db.lck#$T/db.lck#g" "$files/install-march" > "$T/install-march"
: > "$T/calls"
FAKE_LEVEL=4 PATH=$T/bin:$PATH bash "$T/install-march"
check "install-march syncs and installs v3 and v4" 'pacman -Sy --noconfirm
pacman -Su --noconfirm --needed fiordland-march-v3 fiordland-march-v4' "$(cat "$T/calls")"
check "install-march records the level" v4 "$(cat "$T/etc/march")"
check "install-march adds the repo" 1 "$(grep -c '^\[fiordland-march\]' "$pc")"
: > "$T/calls"
FAKE_LEVEL=3 PATH=$T/bin:$PATH bash "$T/install-march"
check "install-march on a v3 CPU installs only v3" 'pacman -Su --noconfirm --needed fiordland-march-v3' "$(tail -1 "$T/calls")"
printf '#!/usr/bin/env bash\nexit 1\n' > "$T/bin/pacman"
chmod +x "$T/bin/pacman"
rc=0
FAKE_LEVEL=3 PATH=$T/bin:$PATH bash "$T/install-march" || rc=$?
check "install-march failure exits 1" 1 "$rc"
check "install-march failure lets 0011 run again" 0010-record-channel "$(cat "$T/mstate")"
ln -sf stub "$T/bin/pacman"

for f in "$files"/migrations/*.sh; do
  if bash -n "$f"; then echo "ok   syntax $(basename "$f")"; else echo "FAIL syntax $f"; fails=1; fi
done
grep -L 'set -e' "$files"/migrations/*.sh | while read -r f; do echo "FAIL $f has no set -e"; done | grep . && fails=1

for f in "$files"/system/systemd/system.conf.d/*.conf "$files"/system/systemd/user.conf.d/*.conf; do
  grep -q '^\[Manager\]$' "$f" || { echo "FAIL $f has no [Manager] section"; fails=1; }
done
check "system stop timeout" DefaultTimeoutStopSec=10s "$(grep -h DefaultTimeoutStopSec "$files"/system/systemd/system.conf.d/*.conf)"
check "user stop timeout" DefaultTimeoutStopSec=5s "$(grep -h DefaultTimeoutStopSec "$files"/system/systemd/user.conf.d/*.conf)"

[ "$(id -u)" != 0 ] || { echo "FAIL run the migration chain test as a normal user"; exit 1; }
realid=$(command -v id)
sb=$T/chainbin
mkdir -p "$sb"
cat > "$sb/id" <<EOF
#!/bin/sh
[ "\$1" = -u ] && { echo 0; exit 0; }
exec $realid "\$@"
EOF
cat > "$sb/sudo" <<'EOF'
#!/bin/sh
echo "refused: sudo $*" >&2
exit 99
EOF
cat > "$sb/systemctl" <<'EOF'
#!/bin/sh
echo "systemctl $*" >> "$CALLS"
[ "$1" = is-enabled ] && { echo disabled; exit 1; }
exit 0
EOF
for c in ufw systemd-run grub-script-check; do
  cat > "$sb/$c" <<'EOF'
#!/bin/sh
echo "$(basename "$0") $*" >> "$CALLS"
EOF
done
cat > "$sb/grub-mkconfig" <<'EOF'
#!/bin/sh
[ "$1" = -o ] && echo "menuentry x {}" > "$2"
EOF
cat > "$sb/pacman" <<'EOF'
#!/bin/sh
[ "$1" = -Q ] && exit 1
echo "pacman $*" >> "$CALLS"
EOF
cat > "$sb/findmnt" <<'EOF'
#!/bin/sh
echo ext4
EOF
chmod +x "$sb"/*

relocate() {
  sed -E "s#(^|[^A-Za-z0-9_.\$!/-])/(etc|var|usr|boot|run)/#\1$R/\2/#g" "$1" > "$2"
}

pacman_conf() {
  cat <<'EOF'
[options]
HoldPkg = pacman glibc
Architecture = auto
SigLevel = Required DatabaseOptional

[fiordland]
Server = https://fiordlandlinux.org/repo/$arch

[core]
Include = /etc/pacman.d/mirrorlist

[extra]
Include = /etc/pacman.d/mirrorlist

#[core-testing]
#Include = /etc/pacman.d/mirrorlist

[multilib]
Include = /etc/pacman.d/mirrorlist
EOF
}

mkroot() {
  R=$T/root-$1
  rm -rf "$R"
  mkdir -p "$R"/etc/pacman.d "$R"/etc/snapper/configs "$R"/etc/ufw "$R"/etc/default "$R"/etc/systemd "$R"/etc/sysctl.d \
    "$R"/usr/lib/fiordland/migrations "$R"/usr/share/fiordland "$R"/usr/bin "$R"/var/lib "$R"/var/log "$R"/run "$R"/boot/grub
  local f
  for f in "$files"/migrations/*.sh; do
    relocate "$f" "$R/usr/lib/fiordland/migrations/${f##*/}"
  done
  relocate "$files/lib.sh" "$R/usr/lib/fiordland/lib.sh"
  for f in fiordland fiordland-migrate fiordland-channel; do
    relocate "$files/$f" "$R/usr/bin/$f"
    chmod +x "$R/usr/bin/$f"
  done
  cp "$files/fiordland-stable-mirrorlist" "$R/etc/pacman.d/fiordland-stable"
  echo "Server = https://mirror.example/\$repo/os/\$arch" > "$R/etc/pacman.d/mirrorlist"
  printf 'NUMBER_LIMIT="50"\n' > "$R/etc/snapper/configs/root"
  printf 'ENABLED=no\n' > "$R/etc/ufw/ufw.conf"
  printf 'GRUB_TIMEOUT=5\n' > "$R/etc/default/grub"
  printf 'menuentry old {}\n' > "$R/boot/grub/grub.cfg"
  printf 'PRETTY_NAME="Fiordland 1"\n' > "$R/usr/share/fiordland/os-release"
  cp "$R/usr/share/fiordland/os-release" "$R/usr/lib/os-release"
  mkdir -p "$R/var/lib/fiordland"
  pacman_conf > "$T/pacman.conf.in"
  relocate "$T/pacman.conf.in" "$R/etc/pacman.conf"
  chmod 640 "$R/etc/pacman.conf"
  CALLS=$R/calls
  export CALLS
}

in_root() {
  env -i PATH="$R/usr/bin:$sb:/usr/bin:/bin" CALLS="$CALLS" HOME="$T" "$@"
}

arch_includes() {
  awk '/^\[/{s=/^\[(core|extra|multilib)\]$/;next} s&&/^Include/' "$R/etc/pacman.conf" | sort -u
}

all=$(for f in "$files"/migrations/[0-9][0-9][0-9][0-9]-*.sh; do basename "$f" .sh; done)

mkroot fresh
check "fresh root starts on rolling with no channel recorded" "rolling (not recorded)" "$(in_root bash "$R/usr/bin/fiordland" status | sed -n 's/^channel *//p')"
in_root bash "$R/usr/bin/fiordland-migrate" > "$T/out" 2>&1
check "chain: every migration applies on a root with no state file" "$all" "$(cat "$R/var/lib/fiordland/migrations")"
check "chain: the Arch repos end up on the stable mirrors" "Include = $R/etc/pacman.d/fiordland-stable" "$(arch_includes)"
check "chain: only the Arch repo includes change in pacman.conf" "" "$(relocate "$T/pacman.conf.in" /dev/stdout | sed "s#^Include = $R/etc/pacman.d/mirrorlist#Include = $R/etc/pacman.d/fiordland-stable#" | diff - "$R/etc/pacman.conf" || true)"
check "chain: commented repos keep the rolling list" "#Include = $R/etc/pacman.d/mirrorlist" "$(grep -A1 '^#\[core-testing\]' "$R/etc/pacman.conf" | tail -1)"
check "chain: pacman.conf keeps its mode" 640 "$(stat -c %a "$R/etc/pacman.conf")"
check "chain: the channel is recorded" stable "$(cat "$R/etc/fiordland/channel")"
check "chain: the switch is logged" 1 "$(grep -c 'switched to stable, the default' "$R/var/log/fiordland-migrate.log")"
check "chain: fiordland status shows the channel" stable "$(in_root bash "$R/usr/bin/fiordland" status | sed -n 's/^channel *//p')"
check "chain: fiordland version shows the channel" "channel stable" "$(in_root bash "$R/usr/bin/fiordland" version | tail -1)"
check "chain: never asks for sudo" 0 "$(grep -c refused "$T/out" || true)"

mkroot stamped
cp -p "$R/etc/pacman.conf" "$T/before"
printf '%s\n' 0001-standard-services 0002-memory-tuning 0003-grub-snapshots 0004-stable-channel 0005-gaming > "$R/var/lib/fiordland/migrations"
in_root bash "$R/usr/bin/fiordland-migrate" > "$T/out" 2>&1
check "installer chose rolling: 0010 leaves pacman.conf alone" same "$(cmp -s "$T/before" "$R/etc/pacman.conf" && echo same)"
check "installer chose rolling: the Arch repos stay on rolling" "Include = $R/etc/pacman.d/mirrorlist" "$(arch_includes)"
check "installer chose rolling: no channel is recorded for it" no "$([ -e "$R/etc/fiordland/channel" ] && echo yes || echo no)"
check "installer chose rolling: 0010 logs how to switch" 1 "$(grep -c 'fiordland-channel stable' "$R/var/log/fiordland-migrate.log")"
check "installer chose rolling: 0004 is not run again" 1 "$(grep -c '^0004-' "$R/var/lib/fiordland/migrations")"
check "installer chose rolling: 0010 is applied" 1 "$(grep -c '^0010-' "$R/var/lib/fiordland/migrations")"

mkroot stamped-stable
sed -i "s#$R/etc/pacman.d/mirrorlist#$R/etc/pacman.d/fiordland-stable#" "$R/etc/pacman.conf"
cp -p "$R/etc/pacman.conf" "$T/before"
printf '%s\n' 0001-standard-services 0002-memory-tuning 0003-grub-snapshots 0004-stable-channel 0005-gaming > "$R/var/lib/fiordland/migrations"
in_root bash "$R/usr/bin/fiordland-migrate" > "$T/out" 2>&1
check "stamped stable install: 0010 records stable" stable "$(cat "$R/etc/fiordland/channel" 2>/dev/null)"
check "stamped stable install: pacman.conf is left alone" same "$(cmp -s "$T/before" "$R/etc/pacman.conf" && echo same)"

mkroot rolling
mkdir -p "$R/etc/fiordland"
echo rolling > "$R/etc/fiordland/channel"
cp -p "$R/etc/pacman.conf" "$T/before"
printf '%s\n' 0001-standard-services 0002-memory-tuning 0003-grub-snapshots 0004-stable-channel 0005-gaming > "$R/var/lib/fiordland/migrations"
in_root bash "$R/usr/bin/fiordland-migrate" > "$T/out" 2>&1
check "explicit rolling: pacman.conf is left alone" same "$(cmp -s "$T/before" "$R/etc/pacman.conf" && echo same)"
check "explicit rolling: the choice is kept" rolling "$(cat "$R/etc/fiordland/channel")"
check "explicit rolling: logged" 1 "$(grep -c 'keeping the rolling channel' "$R/var/log/fiordland-migrate.log")"

mkroot custom
sed -i "0,\#^Include = $R/etc/pacman.d/mirrorlist#s##Server = https://my.mirror/\$repo/os/\$arch#" "$R/etc/pacman.conf"
cp -p "$R/etc/pacman.conf" "$T/before"
in_root bash "$R/usr/bin/fiordland-migrate" > "$T/out" 2>&1
check "custom mirrors: fiordland-channel reports custom" custom "$(in_root bash "$R/usr/bin/fiordland-channel")"
check "custom mirrors: pacman.conf is left alone" same "$(cmp -s "$T/before" "$R/etc/pacman.conf" && echo same)"
check "custom mirrors: no channel is recorded" no "$([ -e "$R/etc/fiordland/channel" ] && echo yes || echo no)"
check "custom mirrors: the chain still finishes" "$all" "$(cat "$R/var/lib/fiordland/migrations")"
check "custom mirrors: logged" 2 "$(grep -c 'sets its own mirrors' "$R/var/log/fiordland-migrate.log")"

mkroot interrupted
sed -i "s#$R/etc/pacman.d/mirrorlist#$R/etc/pacman.d/fiordland-stable#" "$R/etc/pacman.conf"
in_root bash "$R/usr/bin/fiordland-migrate" > "$T/out" 2>&1
check "already stable but unrecorded: the channel is recorded" stable "$(cat "$R/etc/fiordland/channel")"
check "already stable but unrecorded: logged" 1 "$(grep -c 'recorded the stable channel the Arch repos were already on' "$R/var/log/fiordland-migrate.log")"

mkroot stamp
in_root bash "$R/usr/bin/fiordland-migrate" --stamp
check "--stamp covers the channel the installer chose, rolling included" "0001-standard-services
0002-memory-tuning
0003-grub-snapshots
0004-stable-channel
0005-gaming" "$(cat "$R/var/lib/fiordland/migrations")"
mkroot stamp-stable
mkdir -p "$R/etc/fiordland"
echo stable > "$R/etc/fiordland/channel"
in_root bash "$R/usr/bin/fiordland-migrate" --stamp
check "--stamp covers the channel when the installer recorded one" 1 "$(grep -c '^0004-' "$R/var/lib/fiordland/migrations")"
check "--stamp never covers 0010" 0 "$(grep -c '^0010-' "$R/var/lib/fiordland/migrations" || true)"

mkroot switch
in_root bash "$R/usr/bin/fiordland-channel" stable > /dev/null
in_root bash "$R/usr/bin/fiordland-channel" rolling > /dev/null
check "fiordland-channel rolling puts the Arch repos back" "Include = $R/etc/pacman.d/mirrorlist" "$(arch_includes)"
check "fiordland-channel rolling records it" rolling "$(cat "$R/etc/fiordland/channel")"
: > "$R/etc/pacman.d/fiordland-stable"
cp -p "$R/etc/pacman.conf" "$T/before"
rc=0
in_root bash "$R/usr/bin/fiordland-channel" stable > /dev/null 2>&1 || rc=$?
check "fiordland-channel refuses a stable list with no mirrors" 1 "$rc"
check "refused switch leaves pacman.conf alone" same "$(cmp -s "$T/before" "$R/etc/pacman.conf" && echo same)"
check "refused switch keeps the recorded channel" rolling "$(cat "$R/etc/fiordland/channel")"
check "fiordland-channel leaves no temp files" "" "$(find "$R/etc" -maxdepth 2 -name '*.??????' -newer "$T/before" || true)"

mkroot kernel
relocate "$files/kernel" "$R/usr/lib/fiordland/kernel"
: > "$R/boot/vmlinuz-linux-cachyos"
printf 'GRUB_TIMEOUT=5\nGRUB_TOP_LEVEL="/boot/vmlinuz-linux-fiord"\n' > "$R/etc/default/grub"
cp -p "$R/etc/default/grub" "$T/grub.before"
mkdir -p "$T/failbin"
printf '#!/bin/sh\nexit 1\n' > "$T/failbin/grub-mkconfig"
chmod +x "$T/failbin/grub-mkconfig"
rc=0
env -i PATH="$T/failbin:$R/usr/bin:$sb:/usr/bin:/bin" CALLS="$CALLS" HOME="$T" bash "$R/usr/lib/fiordland/kernel" default > /dev/null 2>&1 || rc=$?
check "kernel default fails when grub-mkconfig fails" 1 "$rc"
check "a failed kernel switch puts /etc/default/grub back" same "$(cmp -s "$T/grub.before" "$R/etc/default/grub" && echo same)"
check "a failed kernel switch keeps the boot menu" "menuentry old {}" "$(cat "$R/boot/grub/grub.cfg")"
in_root bash "$R/usr/lib/fiordland/kernel" default > /dev/null
check "kernel default boots the CachyOS kernel first" "GRUB_TOP_LEVEL=\"$R/boot/vmlinuz-linux-cachyos\"" "$(grep '^GRUB_TOP_LEVEL=' "$R/etc/default/grub")"
check "kernel default rebuilds the boot menu" "menuentry x {}" "$(cat "$R/boot/grub/grub.cfg")"

mkroot ssh
relocate "$files/migrations/0007-standard-services.sh" "$T/0007.sh"
mkdir -p "$T/sshbin" "$R/etc/ssh/sshd_config.d"
cat > "$T/sshbin/systemctl" <<'EOF'
#!/bin/sh
echo "systemctl $*" >> "$CALLS"
[ "$1 $2" = "is-enabled ${SSHD_UNIT:-sshd.service}" ] && { echo enabled; exit 0; }
[ "$1 $2 $3 $4" = "show -P Listen sshd.socket" ] && echo "[::]:2022 (Stream)"
[ "$1" = is-enabled ] && { echo disabled; exit 1; }
exit 0
EOF
cat > "$T/sshbin/sshd" <<'EOF'
#!/bin/sh
[ -n "$SSHD_PORTS" ] || exit 255
for p in $SSHD_PORTS; do echo "port $p"; done
for a in $SSHD_LISTEN; do echo "listenaddress $a"; done
echo "addressfamily any"
EOF
chmod +x "$T/sshbin"/*
ssh_run() {
  : > "$CALLS"
  printf 'ENABLED=no\n' > "$R/etc/ufw/ufw.conf"
  env -i PATH="$T/sshbin:$R/usr/bin:$sb:/usr/bin:/bin" CALLS="$CALLS" HOME="$T" SSHD_PORTS="$1" SSHD_UNIT="${2:-}" SSHD_LISTEN="${3:-}" bash "$T/0007.sh"
  grep '^ufw limit' "$CALLS" | LC_ALL=C sort || true
}
check "the firewall keeps ssh open on the port sshd reports" "ufw limit 2222/tcp comment ssh" "$(ssh_run 2222)"
check "the firewall keeps every ssh port open" "ufw limit 22/tcp comment ssh
ufw limit 2200/tcp comment ssh" "$(ssh_run "2200 22")"
printf '# Port 9\nPort 2201\n' > "$R/etc/ssh/sshd_config"
check "the firewall falls back to the Port in sshd_config" "ufw limit 2201/tcp comment ssh" "$(ssh_run "")"
rm -f "$R/etc/ssh/sshd_config"
check "the firewall falls back to port 22" "ufw limit 22/tcp comment ssh" "$(ssh_run "")"
check "the firewall keeps the sshd.socket port open" "ufw limit 2022/tcp comment ssh
ufw limit 22/tcp comment ssh" "$(ssh_run 22 sshd.socket)"
check "the firewall keeps a ListenAddress port open" "ufw limit 22/tcp comment ssh
ufw limit 2222/tcp comment ssh
ufw limit 2223/tcp comment ssh" "$(ssh_run 22 "" "192.0.2.1:2222 [2001:db8::1]:2223")"
printf 'ListenAddress 192.0.2.1:2224\nListenAddress [2001:db8::1]:2225\n' > "$R/etc/ssh/sshd_config"
check "the firewall falls back to the ListenAddress ports in sshd_config" "ufw limit 22/tcp comment ssh
ufw limit 2224/tcp comment ssh
ufw limit 2225/tcp comment ssh" "$(ssh_run "")"
printf 'ListenAddress ::1\nPort 2226\n' > "$R/etc/ssh/sshd_config"
check "an unbracketed v6 ListenAddress is not read as a port" "ufw limit 2226/tcp comment ssh" "$(ssh_run "")"
rm -f "$R/etc/ssh/sshd_config"
check "the migration still turns the firewall on" ENABLED=yes "$(cat "$R/etc/ufw/ufw.conf")"

exit "$fails"
