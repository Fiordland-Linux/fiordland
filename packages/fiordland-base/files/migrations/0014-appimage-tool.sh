#!/usr/bin/env bash
set -e
command -v flatpak >/dev/null || exit 0
[ -e /var/lib/fiordland/gearlever-installed ] && exit 0
systemctl enable fiordland-appimage-tool.service
systemctl start --no-block fiordland-appimage-tool.service 2>/dev/null || true
