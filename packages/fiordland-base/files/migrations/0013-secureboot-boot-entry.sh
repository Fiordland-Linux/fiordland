#!/usr/bin/env bash
set -e
[ -d /sys/firmware/efi ] || exit 0
[ -f /var/lib/sbctl/keys/db/db.key ] || exit 0
command -v sbctl >/dev/null && command -v efibootmgr >/dev/null || exit 0
/usr/lib/fiordland/secureboot repair || echo "secureboot: the boot entry check did not finish, run: sudo fiordland secureboot repair"
