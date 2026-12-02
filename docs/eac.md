# Easy Anti-Cheat (Fortnite and other EAC games)

Easy Anti-Cheat Linux v2 lets games like Fortnite run on Linux, but only on a locked down boot: Secure Boot on, a kernel and boot loader signed by a key Epic trusts, a TPM 2.0 that measured the boot, kernel lockdown, signed modules only and the IOMMU on. Fiordland sets all of that up with one command and keeps your normal boot untouched. The EAC boot is a separate entry you reboot into when you want to play.

## Which kernel

| Kernel | Signed by | Works with EAC games today |
| --- | --- | --- |
| `linux-cachyos-eac` (default) | CachyOS EAC CA | Yes, CachyOS ships it as signed with a key Epic trusts |
| `linux-fiord-eac` | Fiordland EAC CA | Not yet. Epic has to add the Fiordland key to its list first |

Both kernels are built the same way: lockdown in integrity mode, module signatures enforced with a key that only lives inside the kernel, BPF LSM on, hibernation and ACPI table overrides off, the IOMMU on by default. `fiordland eac status` tells you which one is in use. Until Epic trusts the Fiordland key, use the default.

The CachyOS kernel comes from the CachyOS repo, which Fiordland only turns on with `sudo fiordland gaming on`.

## Before you start

- A PC booted in UEFI mode, with a TPM 2.0 (Intel PTT or AMD fTPM) and VT-d or AMD-Vi turned on in the firmware settings.
- NVIDIA users: DKMS modules do not load in the EAC boot. The CachyOS kernel has prebuilt `linux-cachyos-eac-nvidia-open` and `-nvidia-580xx` packages, which setup picks for you. `linux-fiord-eac` has none yet.
- Windows with BitLocker asks for its recovery key once after the keys change. Have it ready.

## Set it up

1. `sudo pacman -S fiordland-eac`
2. `sudo fiordland gaming on`
3. Reboot into the firmware settings with `systemctl reboot --firmware-setup`. Under Secure Boot, pick **Reset to Setup Mode** (or **Clear all Secure Boot keys**). Leave Secure Boot **off** for now, save and boot Fiordland.
4. `sudo fiordland eac setup`. This enrolls your own Secure Boot keys, Microsoft's keys and the EAC keys, signs GRUB and your normal kernels with your key, installs the EAC kernel and a signed systemd-boot that only starts it, and adds a firmware boot entry.
5. Reboot into the firmware settings again and turn Secure Boot **on**.
6. `sudo fiordland eac boot` (or "Reboot into Easy Anti-Cheat" in the app menu) restarts into the EAC boot once. The next normal reboot goes back to your usual kernel.
7. In the EAC boot, run `sudo fiordland eac status`. Every line should say OK.

To try Fiordland's own kernel instead, run `sudo EAC_FLAVOR=fiordland fiordland eac setup`. The choice is saved in `/etc/fiordland/eac-flavor`.

## How it boots with GRUB

GRUB cannot pass the EAC checks itself, so the EAC boot skips it. The firmware starts a signed systemd-boot from `EFI/cachyos-eac` (or `EFI/fiordland-eac`) on the EFI system partition, which starts a copy of the EAC kernel kept next to it. A mkinitcpio hook keeps that copy up to date on every kernel update. Your normal boot still goes through GRUB, now signed with your own key.

Do not start the EAC kernel from the GRUB menu. It boots, but the checks fail because GRUB is not the signed path.

## Fixes

- **Status says the copy of the EAC kernel is out of date:** run `sudo fiordland eac setup` again.
- **A kernel has two signatures:** sbctl signed it with your key. Fiordland's sbctl hook skips EAC kernels. Reinstall the kernel package to restore the single signature.
- **The firmware recorded no certificate:** the firmware starts boot files without checking them. Look for "Image Execution Policy" or a "Secure Boot mode: Standard / Custom" setting and make it verify.
- **Want it gone:** delete the "CachyOS EAC" or "Fiordland EAC" entry with `efibootmgr`, remove the kernel package and `fiordland-eac`. Secure Boot can stay on, your normal boot is signed.

## Credit

The setup and status tools are adapted from CachyOS's `eac-setup` and `eac-status` (CachyOS-Settings, GPL), and the kernel options follow their `linux-cachyos-eac` package.
