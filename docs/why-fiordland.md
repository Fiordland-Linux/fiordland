# Why Fiordland

Fiordland is an Arch-based desktop distribution with its own installer, package manager, update app, desktop switcher, Hyprland shell and kernel. It aims to be a system you install once and keep: fixes arrive with updates instead of new ISOs, snapshots let you undo a bad update from the boot menu, and the same install runs on a ten-year-old laptop and a current gaming desktop. This page says what that means in practice, and where other distributions still do more.

## What Fiordland is

- **Arch underneath.** Packages come from the Arch repos and the AUR, so the Arch Wiki applies. Fiordland adds one signed repository, `[fiordland]`, with its own tools, kernel and settings.
- **Its own kernel.** New installs boot `linux-fiord`: the BORE scheduler, a 1000 Hz timer, BBRv3 networking and NTSYNC built in, built for every x86-64 CPU. The stock Arch kernel is always installed as a backup boot entry. See [kernel.md](kernel.md).
- **Its own tools.** The rawaru installer with 11 desktops and 13 window managers, tawaki to install apps, kuaka for updates and weka to switch desktops.
- **Free and open source.** The source of every Fiordland tool and package is on GitHub.

## What Fiordland does

- **One install command that picks the source.** tawaki looks in the pacman repos, Flathub and the AUR at once and installs from the first that has the app, in that order. It skips a Flatpak that would pull in a large runtime you do not have yet when a prebuilt package exists.
- **Flathub ready after install.** The installer adds Flatpak and the Flathub remote.
- **System changes arrive with updates.** Fixes to an installed system (service defaults, timeouts, snapshot limits) ship as numbered migrations in `fiordland-base`. Each runs once, after the update or at boot, and is written to be safe twice. You never need to reinstall to get a newer ISO's defaults.
- **Undo for updates.** Btrfs with a snapper snapshot before every pacman update. Older snapshots show up in the GRUB menu, and `sudo fiordland-rollback` makes one the running system.
- **An optional stable channel.** `sudo fiordland-channel stable` pins the Arch core, extra and multilib repos to one date in the Arch Linux Archive and adds security updates from newer dates on top, each release tested in a container for install, upgrade and boot. Releases are done by hand, with no fixed schedule. Installs start on rolling.
- **Settings that pick themselves on weak hardware.** `fiordland-tune` detects machines with less than 4 GB of memory, two or fewer CPU threads or no GPU acceleration and uses lighter memory settings on its own. You can switch to `low-end`, `balanced` or `performance` by hand.
- **Out-of-memory handling that acts.** zram swap, and systemd-oomd watching the system and user slices, so a runaway app is stopped before the desktop freezes.
- **Gaming in one command.** `sudo fiordland gaming on` installs Steam, gamemode, MangoHud, gamescope, umu launcher and tuned Proton and Wine builds. The installer has a switch for it too. It is off by default, so a desktop that does not play games stays lean.
- **More than one Hyprland and niri setup.** The installer can set up Noctalia, Caelestia, illogical impulse, HyDE, ML4W, JaKooLit, Dux Shell or iNiR.
- **A bug report in one command.** `fiordland report` collects logs, replaces your user and host names and uploads nothing.
- **Safe defaults.** The ufw firewall is on, printing and firmware updates are set up, and GPU drivers are picked by the installer.

## What Fiordland does not do yet

- **Packages built for newer CPUs.** Some Arch-based distributions, CachyOS for example, rebuild the Arch repos for x86-64-v3, v4 and Zen 4. Fiordland uses Arch's generic x86-64 packages everywhere.
- **Process priority rules.** ananicy-cpp is not installed. It is in the Arch repos if you want it.
- **A signed installer.** The live USB is not signed, so Secure Boot has to be off while you install. An installed system can [boot with Secure Boot on](secure-boot.md) using your own key.
- **A long track record.** Fiordland 1 is the first release out of beta.

## Security notes

- The firewall (ufw) denies incoming connections by default. Its stock rules allow mDNS, so network printers still show up.
- AppArmor is available (`sudo pacman -S apparmor`). Turning it on needs `lsm=landlock,lockdown,yama,integrity,apparmor,bpf` on the kernel command line in `/etc/default/grub`, then `sudo grub-mkconfig -o /boot/grub/grub.cfg` and `sudo systemctl enable apparmor`. It is not on by default because most desktop apps ship no profiles.
- Encrypted DNS is one command away: `sudo fiordland dns tls`.
