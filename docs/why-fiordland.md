# Why Fiordland, if you already run CachyOS

CachyOS is a fast, well-run Arch distribution, and Fiordland uses its kernel and gaming packages. This page says what Fiordland does differently, so you can decide whether that matters to you. Where CachyOS does something better or equally well, it says so.

## What Fiordland adds

- **One install command that picks the source.** tawaki looks in the pacman repos, Flathub and the AUR at once and installs from the first that has the app, in that order. It skips a Flatpak that would pull in a large runtime you do not have yet when a prebuilt package exists. On CachyOS, Shelly (its default package manager) and the CachyOS Package Installer cover the repos and the AUR, and Flatpak once it is set up, but you choose the source yourself.
- **Flathub ready after install.** The installer adds Flatpak and the Flathub remote. The CachyOS installer does not add Flatpak, and on Arch you add it yourself.
- **System changes arrive with updates.** Fixes to an installed system (service defaults, timeouts, snapshot limits) ship as numbered migrations in `fiordland-base`. Each runs once, after the update or at boot, and is written to be safe twice. You never need to reinstall to get a newer ISO's defaults.
- **An optional stable channel.** `sudo fiordland-channel stable` pins the Arch core, extra and multilib repos to one date in the Arch Linux Archive and adds security updates from newer dates on top, each release tested in a container for install, upgrade and boot. Releases are done by hand, with no fixed schedule. Desktop installs start on rolling, like CachyOS.
- **Gaming packages from the start.** Steam, the CachyOS Proton and Wine builds, MangoHud and gamescope are installed unless you turn on the Low-end PC option. On CachyOS they are one click in CachyOS Hello.
- **Settings that pick themselves on weak hardware.** `fiordland-tune` detects machines with less than 4 GB of memory, two or fewer CPU threads or no GPU acceleration and uses lighter memory settings on its own. You can switch to `low-end`, `balanced` or `performance` by hand.
- **Its own tools.** The rawaru installer with 11 desktops and 13 window managers, the crest shell for Hyprland, kuaka for updates and weka to switch desktops.
- **More than one Hyprland and niri setup.** The installer can set up crest, Noctalia, Caelestia, illogical impulse, HyDE, ML4W, JaKooLit, Dux Shell or iNiR. The CachyOS installer sets up Noctalia for Hyprland and niri.
- **The stock Arch kernel next to the CachyOS one.** The installer offers the CachyOS kernel (the default), the Arch kernel, or the Fiordland kernel when `linux-fiord` is in the repository, and the Arch kernel is always installed as a backup boot entry.

## What both do

- The CachyOS kernel, sched_ext schedulers you can turn on (`fiordland-tune scx lavd` on Fiordland after installing `scx-scheds`, scx-manager on CachyOS), zram and the CachyOS Proton and Wine builds.
- Btrfs with a snapper snapshot before every pacman update, and older snapshots you can boot from the boot menu. Fiordland uses GRUB and `sudo fiordland-rollback`. CachyOS uses Limine by default.
- A graphical installer with a choice of desktops and window managers, and GPU driver detection.
- The ufw firewall on by default, Bluetooth and codecs.
- A bug report in one command: `fiordland report` on Fiordland, which replaces your user and host names and uploads nothing, and `cachyos-bugreport.sh` on CachyOS, which also removes IP and MAC addresses and WiFi names and asks before uploading.

## What CachyOS does that Fiordland does not

- **Packages built for newer CPUs.** CachyOS rebuilds the Arch repos for x86-64-v3, v4 and Zen 4, and its installer picks the right set for your CPU. Fiordland uses Arch's generic x86-64 packages everywhere.
- **ananicy-cpp with a large rules set**, enabled by default. Fiordland does not install it. ananicy-cpp is in the Arch repos and the CachyOS rules are in the CachyOS repo, if you want them.
- **systemd-oomd that acts.** CachyOS marks its system and user slices for systemd-oomd, so it can end a process group when memory pressure or swap use stays high. Fiordland enables systemd-oomd but no unit opts in, so it does not act.
- **Secure Boot.** CachyOS ships a helper to sign boot files with `sbctl`. Fiordland's boot files are not signed, so Secure Boot has to be off.
- **More kernels and a longer track record.** CachyOS has several kernel variants, including BORE, LTS, realtime and hardened builds, and years of users. Fiordland 1 is the first release out of beta.

Printing and firmware updates are set up by default on Fiordland. In the CachyOS installer printing is an option, and fwupd comes with the KDE and GNOME choices.

## Security notes

- The firewall (ufw) denies incoming connections by default. Its stock rules allow mDNS, so network printers still show up.
- AppArmor is available (`sudo pacman -S apparmor`). Turning it on needs `lsm=landlock,lockdown,yama,integrity,apparmor,bpf` on the kernel command line in `/etc/default/grub`, then `sudo grub-mkconfig -o /boot/grub/grub.cfg` and `sudo systemctl enable apparmor`. It is not on by default because most desktop apps ship no profiles.
- Encrypted DNS is one command away: `sudo fiordland dns tls`.
