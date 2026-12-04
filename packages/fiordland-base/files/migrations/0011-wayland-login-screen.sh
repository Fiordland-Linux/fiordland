#!/usr/bin/env bash
set -euo pipefail
systemctl is-enabled -q sddm.service 2>/dev/null || exit 0
command -v kwin_wayland >/dev/null || exit 0
[ -f /usr/share/wayland-sessions/plasma.desktop ] || exit 0
if pacman -Qqs '^nvidia(-[0-9a-z]+)?-utils$' >/dev/null 2>&1 || [ -d /sys/module/nvidia ]; then
  [ "$(cat /sys/module/nvidia_drm/parameters/modeset 2>/dev/null || true)" = Y ] || exit 0
fi
grep -qs '^[[:space:]]*DisplayServer[[:space:]]*=' /etc/sddm.conf /etc/sddm.conf.d/*.conf && exit 0
install -Dm644 /dev/stdin /etc/sddm.conf.d/09-fiordland-wayland.conf <<'CONF'
[General]
DisplayServer=wayland
GreeterEnvironment=QT_WAYLAND_SHELL_INTEGRATION=layer-shell

[Wayland]
CompositorCommand=kwin_wayland --drm --no-lockscreen --no-global-shortcuts --locale1
CONF
