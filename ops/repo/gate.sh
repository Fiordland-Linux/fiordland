#!/usr/bin/env bash
set -euo pipefail
repo=$1
shift
fail() { echo "GATE FAIL: $*" >&2; exit 1; }

pacman-key --init >/dev/null 2>&1
pacman-key --populate archlinux fiordland >/dev/null 2>&1 || fail "could not load the keyrings"

if [ "$repo" = fiordland ]; then
  sed -i '/^\[fiordland\]/,/^Server/ s#^Server = \(.*\)#Server = file:///gate-repo\nServer = \1#' /etc/pacman.conf
else
  sed -i "s#^\[fiordland\]#[fiordland-testing]\nSigLevel = Required\nServer = file:///gate-repo\nServer = https://fiordlandlinux.org/repo/testing/\$arch\n\n[fiordland]#" /etc/pacman.conf
fi

echo "-- full upgrade with the candidate repo"
pacman -Syu --noconfirm > /tmp/up.log 2>&1 || { tail -20 /tmp/up.log; fail "pacman -Syu"; }
for n in "$@"; do
  pacman -S --noconfirm "$repo/$n" > /tmp/in.log 2>&1 || { tail -20 /tmp/in.log; fail "install $n"; }
  want=$(pacman -Si "$repo/$n" | sed -n 's/^Version *: //p')
  have=$(pacman -Q "$n" | cut -d' ' -f2)
  [ "$want" = "$have" ] || fail "$n is $have, expected $want"
  echo "ok $n $have"
done

echo "-- file and library checks"
pacman -Qk "$@" > /tmp/qk.log 2>&1 || { grep -v " 0 missing files" /tmp/qk.log; fail "missing files"; }
missing=""
while read -r f; do
  [ -f "$f" ] && [ ! -L "$f" ] || continue
  [ "$(head -c4 "$f" | od -An -c | tr -d ' ')" = '177ELF' ] || continue
  out=$(ldd "$f" 2>/dev/null | grep "not found" || true)
  [ -z "$out" ] || missing+="$f: $out"$'\n'
done < <(pacman -Qlq "$@")
[ -z "$missing" ] || { printf '%s' "$missing"; fail "unresolved libraries"; }
echo "ok libraries"

if command -v visudo >/dev/null; then visudo -c >/dev/null || fail "visudo -c"; fi
for n in "$@"; do
  if [ -f "/gate-checks/$n.sh" ]; then
    bash "/gate-checks/$n.sh" || fail "check $n"
    echo "ok check $n"
  fi
done
echo "GATE PASS"
