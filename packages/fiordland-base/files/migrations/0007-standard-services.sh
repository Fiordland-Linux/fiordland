#!/usr/bin/env bash
set -euo pipefail
. /usr/lib/fiordland/lib.sh
enable_if_disabled bluetooth.service cups.socket avahi-daemon.service power-profiles-daemon.service \
  fwupd-refresh.timer paccache.timer plocate-updatedb.timer fstrim.timer snapper-cleanup.timer reflector.timer
other_firewall() {
  local u
  for u in firewalld.service nftables.service iptables.service ip6tables.service; do
    [ "$(systemctl is-enabled "$u" 2>/dev/null || true)" = enabled ] && return 0
  done
  return 1
}
unit_enabled() {
  [ "$(systemctl is-enabled "$1" 2>/dev/null || true)" = enabled ]
}
listen_ports() {
  awk -v fallback="${1:-}" '
    tolower($1) == "port" { print $2; ports = 1 }
    tolower($1) == "listenaddress" && ($2 ~ /^\[.*\]:[0-9]+$/ || $2 ~ /^[^:]+:[0-9]+$/) { sub(/.*:/, "", $2); print $2 }
    END { if (fallback && !ports) print fallback }
  '
}
ssh_ports() {
  local p s
  p=$(sshd -T 2>/dev/null | listen_ports || true)
  if [ -z "$p" ]; then
    p=$(cat /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null | listen_ports 22 || true)
  fi
  if unit_enabled sshd.socket; then
    s=$(systemctl show -P Listen sshd.socket 2>/dev/null | sed -nE 's/^.*:([0-9]+) \(Stream\)$/\1/p' || true)
    p=$p$'\n'$s
  fi
  printf '%s\n' "$p" | grep -E '^[0-9]+$' | sort -un | grep . || echo 22
}
if command -v ufw >/dev/null && [ -f /etc/ufw/ufw.conf ] && ! grep -q '^ENABLED=yes' /etc/ufw/ufw.conf && ! other_firewall; then
  if unit_enabled sshd.service || unit_enabled sshd.socket; then
    for port in $(ssh_ports); do
      ufw limit "$port/tcp" comment ssh >/dev/null
    done
  fi
  if [ -x /usr/bin/kdeconnectd ] || [ -x /usr/lib/kdeconnectd ]; then
    ufw allow 1714:1764/tcp comment kdeconnect >/dev/null
    ufw allow 1714:1764/udp comment kdeconnect >/dev/null
  fi
  set_conf /etc/ufw/ufw.conf ENABLED yes
  enable_if_disabled ufw.service
fi
if [ "$(findmnt -no FSTYPE / 2>/dev/null || true)" = btrfs ]; then
  enable_if_disabled btrfs-scrub@-.timer
fi
if [ -f /etc/nsswitch.conf ] && ! grep -q mdns_minimal /etc/nsswitch.conf; then
  sed -i -E '0,/^(hosts:.*)\bresolve\b/s//\1mdns_minimal [NOTFOUND=return] resolve/' /etc/nsswitch.conf
fi
