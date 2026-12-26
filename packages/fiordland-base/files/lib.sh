#!/usr/bin/env bash

booted() {
  [ -d /run/systemd/system ]
}

booted_snapshot() {
  grep -Eq '[@.]snapshots/[0-9]+/snapshot' "${1:-/proc/cmdline}"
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

efi_loader_path() {
  local p=${2#"$1"}
  printf '%s\n' "${p//\//\\}"
}

boot_entry_scan() {
  local espuuid=$1 loader=$2 live line num lab dp uuid file
  local re_line=$'^Boot([0-9A-Fa-f]{4})\\*?[[:space:]]+([^\t]*)\t(.*)$'
  local re_hd='HD\([0-9]+,GPT,([0-9A-Fa-f-]{36})' re_file='(\\[^()[:space:]]+\.[eE][fF][iI])'
  live=" $(lsblk -rno PARTUUID 2>/dev/null | tr 'A-Z\n' 'a-z ') "
  while IFS= read -r line; do
    [[ $line =~ $re_line ]] || continue
    num=${BASH_REMATCH[1]^^}
    lab=${BASH_REMATCH[2]%"${BASH_REMATCH[2]##*[![:space:]]}"}
    dp=${BASH_REMATCH[3]}
    [[ $dp =~ $re_hd ]] || continue
    uuid=${BASH_REMATCH[1],,}
    file=
    [[ $dp =~ $re_file ]] && file=${BASH_REMATCH[1]}
    if [[ $live != *" $uuid "* ]]; then
      printf 'dead\t%s\t%s\n' "$num" "$lab"
    elif [ "$uuid" = "$espuuid" ] && [ "${file,,}" = "${loader,,}" ]; then
      printf 'mine\t%s\t%s\n' "$num" "$lab"
    elif [[ ${file,,} == *"\\cachyos-eac\\"* ]]; then
      printf 'eac\t%s\t%s\n' "$num" "$lab"
    else
      printf 'live\t%s\t%s\n' "$num" "$lab"
    fi
  done < <(efibootmgr -v 2>/dev/null)
}

boot_entry_ensure() {
  local esp=$1 file=$2 label=$3 loader dev disk part espuuid kind num lab mine='' o placed=0 order
  local -a cur=() new=()
  local -A good=()
  command -v efibootmgr >/dev/null || { echo "efibootmgr is not installed, the firmware boot entry was not checked"; return 1; }
  loader=$(efi_loader_path "$esp" "$file")
  dev=$(findmnt -no SOURCE "$esp") || return 1
  disk="/dev/$(lsblk -no PKNAME "$dev" | head -n1)"
  part=$(cat "/sys/class/block/$(basename "$dev")/partition") || return 1
  espuuid=$(lsblk -no PARTUUID "$dev" | head -n1)
  espuuid=${espuuid,,}
  [ -n "$espuuid" ] || { echo "the EFI system partition has no GPT partition id, the firmware boot entry was not checked"; return 1; }
  while IFS=$'\t' read -r kind num lab; do
    if [ "$kind" = dead ] && [ "${lab,,}" = "${label,,}" ]; then
      efibootmgr --quiet --bootnum "$num" --delete-bootnum && echo "removed the boot entry Boot$num '$lab', its partition no longer exists"
    fi
  done < <(boot_entry_scan "$espuuid" "$loader")
  while IFS=$'\t' read -r kind num lab; do
    [ "$kind" = mine ] && [ -z "$mine" ] && mine=$num
    [ "$kind" = live ] && good[$num]=1
  done < <(boot_entry_scan "$espuuid" "$loader")
  if [ -z "$mine" ]; then
    efibootmgr --quiet --create-only --disk "$disk" --part "$part" --label "$label" --loader "$loader" || { echo "could not create a firmware boot entry for $loader"; return 1; }
    while IFS=$'\t' read -r kind num lab; do
      [ "$kind" = mine ] && [ -z "$mine" ] && mine=$num
    done < <(boot_entry_scan "$espuuid" "$loader")
    [ -n "$mine" ] || { echo "the new firmware boot entry for $loader was not found"; return 1; }
    echo "added the boot entry Boot$mine '$label' for $loader"
  fi
  order=$(efibootmgr 2>/dev/null | sed -n 's/^BootOrder: //p')
  IFS=, read -r -a cur <<<"$order"
  for o in "${cur[@]}"; do
    o=${o^^}
    [ "$o" = "$mine" ] && continue
    if [ "$placed" -eq 0 ] && [ -z "${good[$o]:-}" ]; then
      new+=("$mine")
      placed=1
    fi
    new+=("$o")
  done
  [ "$placed" -eq 1 ] || new+=("$mine")
  order=$(IFS=,; printf '%s' "${new[*]}")
  if [ "$order" != "$(IFS=,; printf '%s' "${cur[*]^^}")" ]; then
    efibootmgr --quiet --bootorder "$order" || { echo "could not change the boot order"; return 1; }
    echo "the boot order now starts $label before any missing or Fortnite-only entry"
  fi
  return 0
}
