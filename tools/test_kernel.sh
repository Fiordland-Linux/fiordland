#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)

if [ "${1:-}" != inner ]; then
  engine=${CONTAINER_ENGINE:-}
  if [ -z "$engine" ]; then
    for e in podman docker; do
      command -v "$e" >/dev/null && { engine=$e; break; }
    done
  fi
  [ -n "$engine" ] || { echo "needs podman or docker" >&2; exit 2; }
  exec "$engine" run --rm -v "$here:/w:ro" docker.io/library/archlinux:latest bash /w/tools/test_kernel.sh inner
fi

files=/w/packages/fiordland-base/files
K=/usr/lib/fiordland/kernel
G=/etc/default/grub
passes=0
fails=0

check() {
  local name=$1
  shift
  if "$@"; then
    passes=$((passes + 1))
    echo "ok   $name"
  else
    fails=$((fails + 1))
    echo "FAIL $name"
  fi
}

pacman -Sy --noconfirm --needed grub mkinitcpio linux-lts python dkms >/dev/null 2>&1
pacman-key --init >/dev/null 2>&1
pacman-key --populate archlinux >/dev/null 2>&1
mkdir -p /usr/lib/fiordland /boot/grub
cp "$files/lib.sh" /usr/lib/fiordland/lib.sh
cp "$files/kernel" "$K"
chmod 755 "$K"

cat > /usr/bin/grub-probe <<'P'
#!/bin/sh
case "$*" in
  *--target=device*) echo /dev/sda1 ;;
  *--target=fs_uuid*) echo 1111-2222 ;;
  *--target=partmap*) echo msdos ;;
  *--target=abstraction*) ;;
  *--target=drive* | *--target=compatibility_hint*) echo "(hd0,msdos1)" ;;
  *) echo ext2 ;;
esac
P
chmod 755 /usr/bin/grub-probe

lts_rel=$(basename "$(find /usr/lib/modules -mindepth 1 -maxdepth 1 | head -1)")
setrun() {
  cat > /usr/local/bin/uname <<U
#!/bin/sh
[ "\$1" = -r ] && echo $1 || exec /usr/bin/uname "\$@"
U
  chmod 755 /usr/local/bin/uname
}
setrun "$lts_rel"
grub-mkconfig -o /boot/grub/grub.cfg >/dev/null 2>&1

field() {
  python3 -c 'import json,sys
d=json.load(sys.stdin)
print([k for k in d if k["id"]==sys.argv[1]][0][sys.argv[2]])' "$1" "$2"
}
j() {
  "$K" list --json
}
first_entry_has() {
  awk '/^menuentry /{f=1} f&&/^[[:space:]]*linux[[:space:]]/{print; exit}' /boot/grub/grub.cfg | grep -q "$1"
}
as_user() {
  setpriv --reuid=65534 --regid=65534 --clear-groups bash -c "$*"
}

echo ":: list"
check "json is valid" bash -c "$K list --json | python3 -m json.tool >/dev/null"
check "json has the six fixed ids in order" bash -c "[ \"\$($K list --json | python3 -c 'import json,sys;print(\",\".join(k[\"id\"] for k in json.load(sys.stdin)))')\" = fiord,cachyos,cachyos-eac,lts,zen,linux ]"
check "json fields and types are exact" python3 - <<PY
import json, subprocess
d = json.loads(subprocess.check_output(["$K", "list", "--json"]))
t = {"id": str, "name": str, "desc": str, "installed": bool, "running": bool, "default": bool, "source": str, "nvidia_ok": bool, "note": str}
assert all(set(k) == set(t) and all(isinstance(k[f], t[f]) for f in t) for k in d)
assert {k["source"] for k in d} == {"fiordland", "arch", "cachyos"}
PY
check "lts is installed, running and default" bash -c "[ \"\$($K list --json | python3 -c 'import json,sys;k=[x for x in json.load(sys.stdin) if x[\"id\"]==\"lts\"][0];print(k[\"installed\"],k[\"running\"],k[\"default\"])')\" = 'True True True' ]"
check "list works as a normal user" as_user "$K list --json | python3 -m json.tool >/dev/null"
check "list takes under a second" bash -c "s=\$(date +%s%N); $K list --json >/dev/null; [ \$(( (\$(date +%s%N) - s) / 1000000 )) -lt 1000 ]"
check "table prints" bash -c "$K list | grep -q 'Linux LTS'"
check "no args shows kernels" bash -c "$K | grep -q '^running'"

echo ":: root checks"
check "use says to run with sudo" bash -c "setpriv --reuid=65534 --regid=65534 --clear-groups $K use zen --yes 2>&1 | grep -q 'sudo fiordland kernel'"
check "use fails without root" bash -c "! setpriv --reuid=65534 --regid=65534 --clear-groups $K use zen --yes >/dev/null 2>&1"
check "unknown id fails" bash -c "! $K use nope --yes >/dev/null 2>&1"
check "no prompt without a terminal or --yes" bash -c "! $K use linux </dev/null >/dev/null 2>&1"

echo ":: use"
cp -a "$G" /tmp/grub.orig
out=$("$K" use linux --yes 2>&1) || { echo "$out"; fails=$((fails + 1)); }
check "use linux prints restart message" grep -q "Restart to start using Linux (Arch)." <<<"$out"
check "linux kernel and headers installed" bash -c "pacman -Q linux linux-headers >/dev/null"
check "top level is set" grep -q '^GRUB_TOP_LEVEL="/boot/vmlinuz-linux"$' "$G"
check "grub boots linux first" first_entry_has "/vmlinuz-linux "
check "lts stays as fallback" grep -q "vmlinuz-linux-lts" /boot/grub/grub.cfg
check "json default moved to linux" bash -c "[ \"\$($K list --json | python3 -c 'import json,sys;print([x for x in json.load(sys.stdin) if x[\"default\"]][0][\"id\"])')\" = linux ]"
check "default survives grub-mkconfig" bash -c "grub-mkconfig -o /boot/grub/grub.cfg >/dev/null 2>&1; awk '/^menuentry /{f=1} f&&/^[[:space:]]*linux[[:space:]]/{print; exit}' /boot/grub/grub.cfg | grep -q '/vmlinuz-linux '"
check "use again is a no-op" bash -c "$K use linux --yes | grep -q 'already boots first'"
check "backup of grub config kept" bash -c "ls /etc/default/grub.fiordland-* >/dev/null"

echo ":: rollback"
cp -a "$G" /tmp/grub.before
cp -a /usr/bin/grub-mkconfig /tmp/grub-mkconfig.real
printf '#!/bin/sh\nexit 1\n' > /usr/bin/grub-mkconfig
check "use fails when grub-mkconfig fails" bash -c "! $K use lts --yes >/dev/null 2>&1"
check "grub config is rolled back" cmp -s "$G" /tmp/grub.before
cp -a /tmp/grub-mkconfig.real /usr/bin/grub-mkconfig

echo ":: cachyos versioned deps"
cat > /tmp/deps.sh <<'SH'
PACCONF=/tmp/pc.conf
printf '[cachyos]\n' > $PACCONF
eval "$(sed -n '/^cachyos_repo_present()/,/^}/p' /usr/lib/fiordland/lib.sh)"
eval "$(sed -n '/^cachyos_deps()/,/^}/p;/^ver_ok()/,/^}/p' /usr/lib/fiordland/kernel)"
pacman() {
  case "$*" in
    "-Q pahole") [ -n "${HAVE:-}" ] && echo "pahole $HAVE" || return 1 ;;
    "-Q "*) return 1 ;;
    "-Si pahole") printf 'Repository      : extra\nVersion         : %s\n' "${ARCHV:-1:1.32-1}" ;;
    "-Si cachyos/pahole") printf 'Repository      : cachyos\nVersion         : 1:1.32-2\n' ;;
    "-Si cachyos/zlib") return 1 ;;
    "-Si zlib") printf 'Version         : 1:1.3.1-2\n' ;;
    "-Si linux-cachyos-headers") printf 'Name            : linux-cachyos-headers\nDepends On      : glibc  pahole  zlib\n                  linux-cachyos  pahole>=1:1.32-2  zlib>=1:1.3\nOptional Deps   : None\n' ;;
  esac
}
cachyos_deps linux-cachyos-headers
SH
check "picks cachyos/pahole when arch is too old (wrapped depends, epoch)" bash -c '[ "$(bash /tmp/deps.sh)" = cachyos/pahole ]'
check "nothing extra when the installed pahole is new enough" bash -c '[ -z "$(HAVE=1:1.32-2 bash /tmp/deps.sh)" ]'
check "nothing extra when arch catches up" bash -c '[ -z "$(ARCHV=1:1.33-1 bash /tmp/deps.sh)" ]'
check "cachyos copy picked over an old installed one" bash -c '[ "$(HAVE=1:1.32-1 bash /tmp/deps.sh)" = cachyos/pahole ]'
check "nothing extra without the cachyos repo" bash -c 'sed -i "s|printf .\[cachyos\]\\\\n.|: |" /tmp/deps.sh; [ -z "$(bash /tmp/deps.sh)" ]'

echo ":: saved default"
cp -a "$G" /tmp/grub.presaved
sed -i '/^GRUB_DEFAULT=/d; /^GRUB_SAVEDEFAULT=/d' "$G"
printf 'GRUB_DEFAULT=saved\nGRUB_SAVEDEFAULT=true\n' >> "$G"
cp -a /usr/bin/grub-editenv /tmp/grub-editenv.real
cat > /usr/bin/grub-editenv <<'SHIM'
#!/bin/sh
case $2 in
  unset) sed -i "/^$3=/d" "$1" ;;
  list) grep -v '^#' "$1" ;;
esac
SHIM
chmod 755 /usr/bin/grub-editenv
printf '# GRUB Environment Block\nsaved_entry=old-kernel\n' > /boot/grub/grubenv
check "use works with GRUB_DEFAULT=saved" bash -c "$K use lts --yes >/dev/null 2>&1"
check "GRUB_DEFAULT=saved kept" grep -q '^GRUB_DEFAULT=saved$' "$G"
check "GRUB_SAVEDEFAULT kept" grep -q '^GRUB_SAVEDEFAULT=true$' "$G"
check "saved entry cleared so the new kernel boots" bash -c "! grub-editenv /boot/grub/grubenv list | grep -q saved_entry"
check "prompt mentions waiting updates" grep -q "together with any waiting system updates" "$K"
cp -a /tmp/grub.presaved "$G"
cp -a /tmp/grub-editenv.real /usr/bin/grub-editenv
rm -f /boot/grub/grubenv
grub-mkconfig -o /boot/grub/grub.cfg >/dev/null 2>&1

echo ":: remove"
check "remove refuses the running kernel" bash -c "! $K remove lts --yes >/dev/null 2>&1"
check "remove refuses the default kernel" bash -c "! $K remove linux --yes >/dev/null 2>&1"
check "remove refuses a kernel that is not installed" bash -c "! $K remove zen --yes >/dev/null 2>&1"
check "default back to lts through legacy default" bash -c "$K default >/dev/null && ! grep -q '^GRUB_TOP_LEVEL=' $G"
check "remove linux works" bash -c "$K remove linux --yes >/dev/null && ! pacman -Q linux >/dev/null 2>&1 && ! pacman -Q linux-headers >/dev/null 2>&1"
check "removed kernel is out of the boot menu" bash -c "! grep -q '/vmlinuz-linux ' /boot/grub/grub.cfg"
setrun 9.9.9-1-zen
check "remove refuses the only kernel" bash -c "! $K remove lts --yes >/dev/null 2>&1"
setrun "$lts_rel"

echo ":: nvidia"
mkdir -p /var/lib/pacman/local/nvidia-open-1-1
printf '%%NAME%%\nnvidia-open\n\n%%VERSION%%\n1-1\n\n%%ARCH%%\nx86_64\n' > /var/lib/pacman/local/nvidia-open-1-1/desc
echo 9 > /var/lib/pacman/local/nvidia-open-1-1/files
check "nvidia-open covers only linux" bash -c "[ \"\$($K list --json | python3 -c 'import json,sys;print(\",\".join(x[\"id\"] for x in json.load(sys.stdin) if not x[\"nvidia_ok\"]))')\" = fiord,cachyos,cachyos-eac,lts,zen ]"
check "note mentions nvidia" bash -c "$K list --json | python3 -c 'import json,sys;print([x for x in json.load(sys.stdin) if x[\"id\"]==\"zen\"][0][\"note\"])' | grep -qi nvidia"
mkdir -p /tmp/real
mv /usr/bin/pacman /tmp/real/pacman
cat > /usr/bin/pacman <<'P'
#!/bin/bash
echo "$*" >> /tmp/pacman.log
case " $* " in
  *" nvidia-open-dkms "*) exit 0 ;;
esac
exec /tmp/real/pacman "$@"
P
chmod 755 /usr/bin/pacman
: > /tmp/pacman.log
"$K" use zen --yes >/tmp/zen.out 2>&1 || cat /tmp/zen.out
check "use zen asks pacman for nvidia-open-dkms with headers" bash -c "grep -q 'nvidia-open-dkms' /tmp/pacman.log && grep 'nvidia-open-dkms' /tmp/pacman.log | grep -q 'linux-zen-headers' && grep 'nvidia-open-dkms' /tmp/pacman.log | grep -q 'linux-lts-headers' && grep 'nvidia-open-dkms' /tmp/pacman.log | grep -q -- '--ask 4'"
check "zen is first" grep -q '^GRUB_TOP_LEVEL="/boot/vmlinuz-linux-zen"$' "$G"
rm -f /usr/bin/pacman
mv /tmp/real/pacman /usr/bin/pacman
pacman -Rdd --noconfirm nvidia-open nvidia-utils >/dev/null 2>&1 || true
rm -rf /var/lib/pacman/local/nvidia-open-*
check "nvidia ok again with no driver" bash -c "$K list --json | python3 -c 'import json,sys;import sys;sys.exit(0 if all(x[\"nvidia_ok\"] for x in json.load(sys.stdin)) else 1)'"
"$K" default >/dev/null

echo ":: cachyos"
check "repo absent at first" bash -c "! grep -q '^\[cachyos\]' /etc/pacman.conf"
out=$("$K" use cachyos --yes 2>&1) || { echo "$out" | tail -20; fails=$((fails + 1)); }
check "use cachyos prints restart message" grep -q "Restart to start using CachyOS kernel." <<<"$out"
check "key has the verified fingerprint" bash -c "pacman-key --finger 882DCFE48E2051D48E2562ABF3B607488DB35A47 | tr -d ' ' | grep -qx 882DCFE48E2051D48E2562ABF3B607488DB35A47"
check "key is locally signed" bash -c "pacman-key --list-sigs 882DCFE48E2051D48E2562ABF3B607488DB35A47 2>/dev/null | grep -q 'lsign\|Pacman Keyring Master Key\|local'"
check "repo section added once" bash -c "[ \$(grep -c '^\[cachyos\]' /etc/pacman.conf) = 1 ]"
check "repo is after core, extra and multilib-free arch repos" bash -c "[ \$(grep -n '^\[cachyos\]' /etc/pacman.conf | cut -d: -f1) -gt \$(grep -n '^\[extra\]' /etc/pacman.conf | cut -d: -f1) ]"
check "no v3 or v4 repos added" bash -c "! grep -Eq '^\[cachyos-.*(v3|v4|znver4)' /etc/pacman.conf"
check "signature checking stays on" bash -c "grep -A3 '^\[cachyos\]' /etc/pacman.conf | grep -q 'SigLevel = Required' && ! grep -v '^[[:space:]]*#' /etc/pacman.conf | grep -Eqi 'SigLevel.*(Never|TrustAll)'"
check "pacman -Sy works with signatures enforced" pacman -Sy
check "cachyos kernel installed" bash -c "pacman -Q linux-cachyos linux-cachyos-headers >/dev/null"
mkdir -p /usr/lib/fiordland
printf '#!/bin/sh\necho "$*" > /tmp/eac.args\n' > /usr/lib/fiordland/gaming
chmod 755 /usr/lib/fiordland/gaming
cp "$G" /tmp/grub.pre-eac
out=$("$K" use cachyos-eac --yes 2>&1) || echo "$out"
check "use cachyos-eac runs eac-setup with --yes" grep -qx 'eac-setup --yes' /tmp/eac.args
check "use cachyos-eac leaves grub alone" cmp -s "$G" /tmp/grub.pre-eac
check "use cachyos-eac mentions the separate entry" grep -q 'Fiordland (EAC)' <<<"$out"
check "eac note is the fortnite note" bash -c "$K list --json | python3 -c 'import json,sys;print([x for x in json.load(sys.stdin) if x[\"id\"]==\"cachyos-eac\"][0][\"note\"])' | grep -q 'Fortnite mode'"
check "eac package is visible from the repo" bash -c "pacman -Si linux-cachyos-eac >/dev/null"
check "cachyos boots first" grep -q '^GRUB_TOP_LEVEL="/boot/vmlinuz-linux-cachyos"$' "$G"
check "adding again is idempotent" bash -c "$K use cachyos --yes | grep -q 'already boots first'; [ \$(grep -c '^\[cachyos\]' /etc/pacman.conf) = 1 ]"
check "repo removal refused while a package is installed" bash -c "! $K remove-cachyos-repo >/dev/null 2>&1 && grep -q '^\[cachyos\]' /etc/pacman.conf"
"$K" use lts --yes >/dev/null
check "remove cachyos" bash -c "$K remove cachyos --yes >/dev/null && ! pacman -Q linux-cachyos >/dev/null 2>&1"
check "remove-cachyos-repo works once nothing uses it" bash -c "$K remove-cachyos-repo >/dev/null && ! grep -q 'cachyos' /etc/pacman.conf"
check "pacman -Sy still works after removal" pacman -Sy
check "remove-cachyos-repo is a no-op the second time" "$K" remove-cachyos-repo

echo
echo "$passes passed, $fails failed"
[ "$fails" -eq 0 ]
