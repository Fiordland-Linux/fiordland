#!/usr/bin/env bash
set -euo pipefail
cand=${1:?usage: test.sh YYYY/MM/DD|RELEASE_DIR [BASE_YYYY/MM/DD|live]}
if [ -d "$cand" ]; then cand=$(readlink -f "$cand"); fi
cd "$(dirname "$(readlink -f "$0")")/../.."
base=${2:-$(curl -fsS https://fiordlandlinux.org/stable/date 2>/dev/null || true)}
archive() { printf "https://archive.archlinux.org/repos/%s/\$repo/os/\$arch" "$1"; }
if [ -d "$cand" ]; then
  port=${STABLE_TEST_PORT:-8745}
  python3 -I ops/stable/stablectl.py check "$cand"
  python3 -I ops/stable/serve.py "$cand" --port "$port" 2>vm/test-serve.log &
  serve_pid=$!
  trap 'kill "$serve_pid" 2>/dev/null || true' EXIT
  cand_server="http://10.0.2.2:$port/stable/\$repo/os/\$arch"
  cand_name="release $(basename "$cand")"
  base=${base:-$(cat "$cand/date")}
else
  cand_server=$(archive "$cand")
  cand_name=$cand
  base=${base:-$cand}
fi
if [ "$base" = live ]; then
  base_server="https://fiordlandlinux.org/stable/\$repo/os/\$arch"
  base="the live stable channel"
else
  base_server=$(archive "$base")
fi
vmc() { python3 tools/vmctl.py exec "$1"; }
log() { printf '\n== %s\n' "$*"; }

wait_guest() {
  for _ in $(seq 60); do timeout 10 python3 tools/vmctl.py exec true >/dev/null 2>&1 && return 0; sleep 5; done
  echo "guest agent never came up"; return 1
}

boot() {
  ./vm.sh --headless "$@" > vm/test-qemu.log 2>&1 &
  sleep 5
  wait_guest
}

halt() {
  vmc 'systemctl poweroff' >/dev/null 2>&1 || true
  for _ in $(seq 30); do pgrep -f "qemu-system-x86_64.*vm/disk.qcow2" >/dev/null || return 0; sleep 2; done
  pkill -f "qemu-system-x86_64.*vm/disk.qcow2" || true
}

install_at() {
  log "install from $2"
  boot --fresh
  vmc "printf %s '{\"disk\":\"/dev/vda\",\"username\":\"tester\",\"password\":\"test\",\"hostname\":\"stabletest\",\"desktop\":\"${DESKTOP:-plasma}\",\"autologin\":true,\"channel\":\"stable\",\"stable_server\":\"$1\"}' > /root/t.json; python3 /usr/lib/rawaru/engine.py /root/t.json > /root/t.log 2>&1; rc=\$?; tail -c 400 /root/t.log; exit \$rc"
  halt
}

check() {
  log "boot check: $1"
  boot --disk
  sleep 45
  local script
  script=$(cat <<'REMOTE'
f=$(systemctl --failed --no-legend --plain | grep -v "^$" || true); echo "kernel $(uname -r)"; echo "failed: ${f:-none}"; loginctl list-sessions --no-legend | grep -q tester || { echo "no desktop session"; exit 1; }; [ -z "$f" ]
REMOTE
)
  vmc "$script"
}

install_at "$base_server" "$base"
check "fresh install at $base"
log "update $base -> $cand_name"
vmc "echo 'Server = $cand_server' > /etc/pacman.d/fiordland-stable; pacman -Syu --noconfirm > /root/u.log 2>&1; rc=\$?; tail -5 /root/u.log; exit \$rc"
halt
check "after update to $cand_name"
halt
if [ -d "$cand" ]; then
  log "skip fresh install at $cand_name: the installer only takes https mirrors, run it after deploy"
elif [ "$base_server" != "$cand_server" ]; then
  install_at "$cand_server" "$cand_name"
  check "fresh install at $cand_name"
  halt
fi
log "PASS $cand_name"
