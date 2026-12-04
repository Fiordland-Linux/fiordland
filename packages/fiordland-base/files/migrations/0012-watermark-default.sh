#!/usr/bin/env bash
set -e
f=/etc/sysctl.d/99-fiordland.conf
[ -f "$f" ] || exit 0
grep -qx 'vm.watermark_scale_factor = 125' "$f" || exit 0
sed -i 's/^vm.watermark_scale_factor = 125$/vm.watermark_scale_factor = 10/' "$f"
sysctl -q -w vm.watermark_scale_factor=10 || true
