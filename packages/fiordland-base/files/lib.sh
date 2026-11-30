#!/usr/bin/env bash

booted() {
  [ -d /run/systemd/system ]
}

enable_if_disabled() {
  local u st
  for u in "$@"; do
    st=$(systemctl is-enabled "$u" 2>/dev/null || true)
    if [ "$st" = disabled ]; then
      systemctl enable "$u" || true
    fi
  done
}

backup() {
  local f=$1 b
  b="$f.fiordland-$(date +%Y%m%d%H%M%S)"
  [ -f "$f" ] && cp -a "$f" "$b"
  printf '%s\n' "$b"
}

set_conf() {
  local file=$1 key=$2 value=$3 tmp
  [[ $key =~ ^[A-Z_][A-Z0-9_]*$ ]] || return 2
  tmp=$(mktemp "$file.XXXXXX")
  awk -v k="$key" -v v="$value" '
    BEGIN { done = 0 }
    $0 ~ "^[[:space:]]*#?[[:space:]]*" k "=" && !done { print k "=" v; done = 1; next }
    $0 ~ "^[[:space:]]*" k "=" { next }
    { print }
    END { if (!done) print k "=" v }
  ' "$file" > "$tmp"
  chmod --reference="$file" "$tmp"
  mv -f "$tmp" "$file"
}

unset_conf() {
  local file=$1 key=$2 tmp
  [[ $key =~ ^[A-Z_][A-Z0-9_]*$ ]] || return 2
  tmp=$(mktemp "$file.XXXXXX")
  grep -v -E "^[[:space:]]*$key=" "$file" > "$tmp" || true
  chmod --reference="$file" "$tmp"
  mv -f "$tmp" "$file"
}

grub_regen() {
  local cfg=/boot/grub/grub.cfg new
  [ -f "$cfg" ] || return 0
  command -v grub-mkconfig >/dev/null || return 0
  new=$(mktemp /boot/grub/.grub.cfg.XXXXXX)
  if ! grub-mkconfig -o "$new"; then
    rm -f "$new"
    return 1
  fi
  if command -v grub-script-check >/dev/null && ! grub-script-check "$new"; then
    rm -f "$new"
    return 1
  fi
  if ! grep -q "menuentry " "$new"; then
    rm -f "$new"
    return 1
  fi
  cp -a "$cfg" "$cfg.fiordland-old"
  chmod --reference="$cfg" "$new"
  mv -f "$new" "$cfg"
}

apply_default_channel() {
  local state=/etc/fiordland/channel now
  if [ -f "$state" ]; then
    echo "channel: keeping the $(cat "$state") channel recorded in $state"
    return 0
  fi
  now=$(fiordland-channel)
  if [ "$now" = custom ]; then
    echo "channel: pacman.conf sets its own mirrors for the Arch repos, leaving it as it is"
    return 0
  fi
  if [ "${1:-switch}" = record ] && [ "$now" != stable ]; then
    echo "channel: the Arch repos are on $now and no channel was recorded, leaving them as they are. To pin the Arch repos to the stable snapshot: fiordland-channel stable"
    return 0
  fi
  if ! fiordland-channel stable >/dev/null; then
    echo "channel: couldn't switch to stable, staying on $now"
    return 0
  fi
  if [ "$now" = stable ]; then
    echo "channel: recorded the stable channel the Arch repos were already on"
  else
    echo "channel: no channel was recorded and the Arch repos were on $now, switched to stable, the default. To go back: fiordland-channel rolling"
  fi
}

march_level() {
  local out n=1 l
  out=$("${LDSO:-/usr/lib/ld-linux-x86-64.so.2}" --help 2>/dev/null) || { echo 1; return; }
  for l in 2 3 4; do
    grep -q "x86-64-v$l (supported" <<< "$out" && n=$l
  done
  echo "$n"
}

add_march_repo() {
  local conf=$1 tmp
  grep -q '^\[fiordland-march\]' "$conf" && return 0
  tmp=$(mktemp "$conf.XXXXXX")
  awk '
    function emit() { print "[fiordland-march]"; print "SigLevel = Required"; print "Server = https://fiordlandlinux.org/march/$arch"; print ""; done = 1 }
    /^\[/ && infiord && !done { emit() }
    /^\[/ { infiord = ($0 == "[fiordland]") }
    /^\[(core|core-testing)\]$/ && !done { emit() }
    { print }
    END { if (!done) { print ""; emit() } }
  ' "$conf" > "$tmp"
  chmod --reference="$conf" "$tmp"
  mv -f "$tmp" "$conf"
}
