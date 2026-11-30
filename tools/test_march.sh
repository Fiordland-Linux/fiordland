#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
cli=$here/packages/fiordland-march/fiordland-march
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

cat > "$T/ldso" <<'SHIM'
#!/usr/bin/env bash
case $1 in
  --help)
    for l in 4 3 2; do
      if [ "$l" -le "$FAKE_LEVEL" ]; then echo "  x86-64-v$l (supported, searched)"; else echo "  x86-64-v$l"; fi
    done
    ;;
  --list)
    grep -q BROKEN "$2" && { echo "	libmissing.so.9 => not found"; exit 0; }
    echo "	libc.so.6 => /usr/lib/libc.so.6"
    ;;
esac
SHIM
printf '#!/usr/bin/env bash\necho "$*" >> "%s/ldconfig.log"\n' "$T" > "$T/ldconfig"
chmod +x "$T/ldso" "$T/ldconfig"

R=$T/root
export FIORDLAND_MARCH_ROOT=$R FIORDLAND_MARCH_LDSO=$T/ldso FIORDLAND_MARCH_LDCONFIG=$T/ldconfig FAKE_LEVEL=4
fm() { bash "$cli" "$@"; }

installed() {
  rm -rf "$R/var/lib/pacman/local/$1"-*
  mkdir -p "$R/var/lib/pacman/local/$1-$2"
  printf '%%NAME%%\n%s\n\n%%VERSION%%\n%s\n\n' "$1" "$2" > "$R/var/lib/pacman/local/$1-$2/desc"
}
overlay() {
  local d=$R/usr/lib/fiordland-march/$1/$2/$3
  mkdir -p "$d"
  printf '%s %s %s\n' "$@" > "$d/$4"
}
links() {
  (cd "$R/usr/lib/fiordland-march/active/glibc-hwcaps" 2>/dev/null && find . -type l -printf '%P -> %l\n' | sort) || true
}

mkdir -p "$R/usr/lib/fiordland-march/active" "$R/etc/mkinitcpio.conf.d"
touch "$R/usr/lib/libzstd.so.1" "$R/usr/lib/liblzma.so.5" "$R/usr/lib/libz-ng.so.2"
installed zstd 1.6.0-1
installed xz 5.8.4-1
installed zlib-ng 2.3.3-1
overlay x86-64-v3 zstd 1.6.0-1 libzstd.so.1
overlay x86-64-v4 zstd 1.6.0-1 libzstd.so.1
overlay x86-64-v3 xz 5.8.3-1 liblzma.so.5
overlay x86-64-v3 zlib-ng 2.3.3-1 libz-ng.so.2
echo BROKEN >> "$R/usr/lib/fiordland-march/x86-64-v3/zlib-ng/2.3.3-1/libz-ng.so.2"

fm sync --quiet
check "sync links only exact version matches that load" "x86-64-v3/libzstd.so.1 -> /usr/lib/fiordland-march/x86-64-v3/zstd/1.6.0-1/libzstd.so.1
x86-64-v4/libzstd.so.1 -> /usr/lib/fiordland-march/x86-64-v4/zstd/1.6.0-1/libzstd.so.1" "$(links)"
check "sync runs ldconfig on the target root" "-r $R" "$(cat "$T/ldconfig.log")"
check "sync lists generic libraries for the initramfs" "FILES+=(
  /usr/lib/libzstd.so.1
)" "$(cat "$R/etc/mkinitcpio.conf.d/fiordland-march.conf")"
check "status explains a stale overlay" "  x86-64-v3/xz: not used: built for 5.8.3-1 but 5.8.4-1 is installed" "$(fm status | grep 'x86-64-v3/xz')"
check "status explains a library that does not load" "  x86-64-v3/zlib-ng: not used: libz-ng.so.2 does not load on this system" "$(fm status | grep 'zlib-ng')"

: > "$T/ldconfig.log"
fm sync --quiet
check "a second sync changes nothing and skips ldconfig" "" "$(cat "$T/ldconfig.log")"

overlay x86-64-v3 xz 5.8.4-1 liblzma.so.5
fm sync --quiet
check "an overlay for the installed version activates" 1 "$(links | grep -c liblzma)"

echo xz | fm pre
check "pre deactivates the links of a changing package" 0 "$(links | grep -c liblzma)"
check "pre leaves other packages alone" 2 "$(links | grep -c libzstd)"
installed xz 5.8.5-1
fm sync --quiet
check "after an Arch update without a matching rebuild the generic library is used" 0 "$(links | grep -c liblzma)"

echo zstd-x86-64-v4 | fm pre
check "pre on an overlay package removes only its level" "x86-64-v3/libzstd.so.1 -> /usr/lib/fiordland-march/x86-64-v3/zstd/1.6.0-1/libzstd.so.1" "$(links)"
fm sync --quiet

rm -rf "$R/usr/lib/fiordland-march/x86-64-v4/zstd"
fm sync --quiet
check "removing an overlay package removes its link" 0 "$(links | grep -c x86-64-v4)"
overlay x86-64-v4 zstd 1.6.0-1 libzstd.so.1
fm sync --quiet

ln -s /usr/lib/fiordland-march/x86-64-v3/gone/1/libgone.so.1 "$R/usr/lib/fiordland-march/active/glibc-hwcaps/x86-64-v3/libgone.so.1"
fm sync --quiet
check "sync removes dangling or foreign links" 0 "$(links | grep -c libgone)"

rm "$R/usr/lib/libzstd.so.1"
fm sync --quiet
check "a soname the base package no longer ships is not activated" "" "$(links)"
check "with no active links the initramfs drop-in is removed" no "$([ -e "$R/etc/mkinitcpio.conf.d/fiordland-march.conf" ] && echo yes || echo no)"
touch "$R/usr/lib/libzstd.so.1"
fm sync --quiet

FAKE_LEVEL=3 fm sync --quiet
check "a v3 CPU drops the v4 links" "x86-64-v3/libzstd.so.1 -> /usr/lib/fiordland-march/x86-64-v3/zstd/1.6.0-1/libzstd.so.1" "$(links)"
FAKE_LEVEL=2 fm sync --quiet
check "a v2 CPU uses no optimized libraries" "" "$(links)"
check "level reports the CPU" v2 "$(FAKE_LEVEL=2 fm level)"

mkdir -p "$R/etc/fiordland"
echo v4 > "$R/etc/fiordland/march"
FAKE_LEVEL=3 fm boot 2> "$T/boot.err"
check "boot lowers a recorded level the CPU lacks" v3 "$(cat "$R/etc/fiordland/march")"
check "boot leaves a notice" 1 "$(grep -c 'set up for x86-64-v4 but this CPU only supports v3' "$R/var/lib/fiordland/march-notice")"
check "boot warns about unusable installed levels" 1 "$(grep -c 'v4 are installed but this CPU cannot use them' "$T/boot.err")"
check "boot still activates what the CPU supports" 1 "$(links | grep -c x86-64-v3)"
FAKE_LEVEL=4 fm sync --quiet
check "a recorded v3 keeps v4 off on a v4 CPU" 0 "$(links | grep -c x86-64-v4)"
check "status offers the higher level" 1 "$(fm status | grep -c "supports v4, run 'sudo fiordland-march on'")"

mkdir -p "$T/bin"
printf '#!/usr/bin/env bash\nprintf "core\\nfiordland-march\\n"\n' > "$T/bin/pacman-conf"
printf '#!/usr/bin/env bash\necho "pacman $*" >> "%s/pacman.log"\n' "$T" > "$T/bin/pacman"
chmod +x "$T/bin/"*
PATH=$T/bin:$PATH fm on > /dev/null
check "on records the CPU level" v4 "$(cat "$R/etc/fiordland/march")"
check "on installs the set for the CPU" "pacman -S --needed fiordland-march-v3 fiordland-march-v4" "$(cat "$T/pacman.log")"
check "on activates v4" 1 "$(links | grep -c x86-64-v4)"
fm off > /dev/null
check "off removes every link" "" "$(links)"
fm sync --quiet
check "sync keeps off" "" "$(links)"
rc=0
FAKE_LEVEL=2 fm on 2>/dev/null || rc=$?
check "on refuses a CPU below v3" 1 "$rc"

echo v4 > "$R/etc/fiordland/march"
fm sync --quiet
echo fiordland-march | fm pre
check "removing fiordland-march removes every link" "" "$(links)"

echo garbage > "$R/etc/fiordland/march"
fm sync --quiet
check "an unknown setting means auto" 2 "$(links | wc -l)"

exit "$fails"
