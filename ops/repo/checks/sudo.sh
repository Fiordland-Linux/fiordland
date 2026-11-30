#!/usr/bin/env bash
set -euo pipefail
[ -u /usr/bin/sudo ]
id gatesudo >/dev/null 2>&1 || useradd -m -G wheel gatesudo
echo gatesudo:gate-pw-1 | chpasswd
grep -rqs '^%wheel' /etc/sudoers /etc/sudoers.d || echo '%wheel ALL=(ALL:ALL) ALL' > /etc/sudoers.d/90-gate
[ "$(su gatesudo -c 'echo gate-pw-1 | sudo -S -p "" id -u' 2>/dev/null | tail -1)" = 0 ]
if su gatesudo -c 'sudo -k; echo wrong | sudo -S -p "" true' >/dev/null 2>&1; then exit 1; fi
if su gatesudo -c 'sudo -k; sudo -n true' >/dev/null 2>&1; then exit 1; fi
