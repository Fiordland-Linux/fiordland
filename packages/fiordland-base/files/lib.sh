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
  [ -e "$b" ] && b=$(mktemp "$b.XXXX")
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
  command -v grub-mkconfig >/dev/null || return 1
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

CACHY_FPR=882DCFE48E2051D48E2562ABF3B607488DB35A47
CACHY_KEYSERVER=keyserver.ubuntu.com
CACHY_URL=https://mirror.cachyos.org/repo/x86_64/cachyos
PACCONF=/etc/pacman.conf

cachyos_repo_present() {
  grep -Eq '^\[cachyos\][[:space:]]*$' "$PACCONF"
}

cachyos_latest() {
  grep -oE "$1-[0-9][A-Za-z0-9._+:-]*-any\.pkg\.tar\.zst" <<<"$2" | sort -uV | tail -n1
}

cachyos_repo_ensure() {
  local noconfirm=() index kr ml saved
  [ "${1:-}" = --yes ] && noconfirm=(--noconfirm)
  if ! pacman-key --finger "$CACHY_FPR" >/dev/null 2>&1; then
    echo "Fetching the CachyOS signing key ($CACHY_FPR)."
    pacman-key --recv-keys "$CACHY_FPR" --keyserver "$CACHY_KEYSERVER" || { echo "couldn't fetch the CachyOS signing key" >&2; return 1; }
  fi
  if ! pacman-key --finger "$CACHY_FPR" 2>/dev/null | tr -d ' ' | grep -qx "$CACHY_FPR"; then
    echo "the CachyOS key did not match the expected fingerprint, nothing was changed" >&2
    return 1
  fi
  pacman-key --lsign-key "$CACHY_FPR" || { echo "couldn't trust the CachyOS signing key" >&2; return 1; }
  if [ ! -f /etc/pacman.d/cachyos-mirrorlist ] || ! pacman -Q cachyos-keyring >/dev/null 2>&1; then
    index=$(curl -fsL --max-time 60 "$CACHY_URL/") || { echo "couldn't reach the CachyOS mirror" >&2; return 1; }
    kr=$(cachyos_latest cachyos-keyring "$index")
    ml=$(cachyos_latest cachyos-mirrorlist "$index")
    [ -n "$kr" ] && [ -n "$ml" ] || { echo "couldn't find the CachyOS keyring on the mirror" >&2; return 1; }
    pacman -U --needed "${noconfirm[@]}" "$CACHY_URL/$kr" "$CACHY_URL/$ml" || { echo "couldn't install the CachyOS keyring and mirrorlist" >&2; return 1; }
  fi
  cachyos_repo_present && return 0
  saved=$(backup "$PACCONF")
  printf '\n[cachyos]\nSigLevel = Required DatabaseOptional\nInclude = /etc/pacman.d/cachyos-mirrorlist\n' >> "$PACCONF"
  if ! pacman -Sy; then
    cp -a "$saved" "$PACCONF"
    echo "couldn't sync the CachyOS repository, $PACCONF was put back as it was" >&2
    return 1
  fi
}

helper_lock() {
  [ "$(id -u)" -eq 0 ] || return 0
  [ -z "${FIORDLAND_HELPER_LOCKED:-}" ] || return 0
  install -d -m755 /run/lock
  exec 8>>/run/lock/fiordland-helper.lock
  flock -n 8 || die "Another Fiordland tool is changing the system right now. Wait for it to finish, then try again."
  export FIORDLAND_HELPER_LOCKED=1
}
