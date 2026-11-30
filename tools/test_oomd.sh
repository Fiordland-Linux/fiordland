#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
sys=$here/packages/fiordland-base/files/system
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

want=(
  "-.slice.d/10-fiordland-oomd.conf|Slice|ManagedOOMSwap|kill"
  "user.slice.d/10-fiordland-oomd.conf|Slice|ManagedOOMSwap|kill"
  "user@.service.d/10-fiordland-oomd.conf|Service|ManagedOOMMemoryPressure|kill"
)

pkg_files() {
  local pkg=$1 out=$T/pkg-$1 p
  mkdir -p "$out"
  (
    cd "$sys"
    while IFS= read -r -d '' p; do
      case "$p" in ./modprobe.d/fiordland-nvidia.conf) [ "$pkg" = fiordland-server ] && continue ;; esac
      install -Dm644 "$p" "$out/usr/lib/${p#./}"
    done < <(find . -type f -print0)
  )
}

for pkg in fiordland-base fiordland-server; do
  grep -q 'find \. -type f -print0' "$here/packages/$pkg/PKGBUILD" || { echo "FAIL $pkg does not install the system tree"; fails=1; }
  pkg_files "$pkg"
  for w in "${want[@]}"; do
    IFS='|' read -r rel _ _ _ <<< "$w"
    f=$T/pkg-$pkg/usr/lib/systemd/system/$rel
    if [ -f "$f" ] && [ "$(stat -c %a "$f")" = 644 ]; then
      echo "ok   $pkg installs $rel"
    else
      echo "FAIL $pkg does not install $rel"
      fails=1
    fi
  done
done

for w in "${want[@]}"; do
  IFS='|' read -r rel section key value <<< "$w"
  got=$(python3 - "$sys/systemd/system/$rel" <<'PY'
import configparser, sys
c = configparser.RawConfigParser(strict=True, delimiters=("=",))
c.optionxform = str
c.read(sys.argv[1])
for s in c.sections():
    for k, v in c.items(s):
        print(f"{s}|{k}|{v}")
PY
)
  check "$rel parses to one setting" "$section|$key|$value" "$got"
done

if command -v systemd-analyze >/dev/null; then
  u=$T/units
  mkdir -p "$u"
  cp -r "$sys"/systemd/system/-.slice.d "$sys"/systemd/system/user.slice.d "$sys"/systemd/system/user@.service.d "$u/"
  printf '[Slice]\n' > "$u/-.slice"
  printf '[Slice]\n' > "$u/user.slice"
  printf '[Service]\nExecStart=/bin/true\n' > "$u/user@.service"
  out=$(systemd-analyze verify "$u/user@.service" "$u/user.slice" "$u/-.slice" 2>&1 || true)
  bad=$(printf '%s\n' "$out" | grep -F "$u" || true)
  check "systemd-analyze verify reports nothing for the oomd drop-ins" "" "$bad"
  printf '[Service]\nManagedOOMBogus=kill\n' > "$u/user@.service.d/99-bad.conf"
  out=$(systemd-analyze verify "$u/user@.service" 2>&1 || true)
  check "systemd-analyze verify catches an unknown key" 1 "$(printf '%s\n' "$out" | grep -c 'ManagedOOMBogus' || true)"
else
  echo "skip systemd-analyze verify: not installed"
fi

exit "$fails"
