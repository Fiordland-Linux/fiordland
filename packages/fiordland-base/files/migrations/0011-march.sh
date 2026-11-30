#!/usr/bin/env bash
set -e
. /usr/lib/fiordland/lib.sh
[ "$(head -n1 /etc/fiordland/march 2>/dev/null)" = off ] && exit 0
[ "$(march_level)" -ge 3 ] || exit 0
pacman -Q fiordland-march-v3 >/dev/null 2>&1 && exit 0
booted || exit 0
systemctl reset-failed fiordland-march-install.service 2>/dev/null || true
systemd-run --quiet --collect --on-active=30 --property=TimeoutStopSec=2min --unit=fiordland-march-install /usr/lib/fiordland/install-march
