# Fortnite on Fiordland

Fortnite runs on Linux since 2 December 2026, in beta, but only on PCs that pass Epic's boot checks. This guide gets a Fiordland PC through them step by step. You do not need to have opened your BIOS before. The same page is on the website at [fiordlandlinux.org/fortnite](https://fiordlandlinux.org/fortnite/).

## Read this first

This is a beta, and so is Epic's side of it. Epic says it works on Bazzite, CachyOS, Fedora, Omarchy and Ubuntu. Fiordland is not on that list, and Epic does not recognize the Fiordland kernel, `linux-fiord`. That is why this guide has you boot the CachyOS Easy Anti-Cheat kernel for Fortnite. Everything else keeps running on `linux-fiord`.

What this means in practice:

- You restart into a special boot entry every time you want to play Fortnite. Normal life stays on your normal kernel.
- The setup is long and the first run downloads about 40 GB. One reviewer needed about 40 minutes of setup on Bazzite.
- The Fiordland steps for the CachyOS kernel use CachyOS's own tool for GRUB systems. CachyOS calls its GRUB support experimental. We have not been able to promise it works on every PC.
- Steam Deck and SteamOS do not work. Do not follow this guide there.

## What you need

| You need | Why | Plain meaning |
| --- | --- | --- |
| UEFI boot | Everything below needs it | A PC from the last ten years or so. Fiordland's installer already uses it. |
| Secure Boot on | Epic checks it | A firmware feature that only starts signed boot files. |
| TPM 2.0 | Epic checks it | A small security chip, built into most PCs from 2018 on. Called fTPM on AMD and PTT on Intel. |
| IOMMU on | Epic checks it | A firmware feature that stops hardware from reading memory it should not. Called VT-d on Intel and AMD-Vi on AMD. |
| The CachyOS EAC kernel | Epic recognizes its signature | The kernel `linux-cachyos-eac`. |
| Kernel lockdown, no kexec, signed modules, BPF security module | Epic checks them | The EAC boot entry turns these on for you. |
| An NVIDIA card needs Maxwell (GTX 900) or newer | CachyOS's EAC kernel only has drivers for those | AMD and Intel graphics need nothing extra. |

Epic's full list is eight checks: a signed kernel and modules, Secure Boot, TPM 2.0, measured boot (the TPM records what started), IOMMU, kernel lockdown in integrity mode, kexec off and the BPF security module.

## Check your PC

Open a terminal and run:

```
fiordland gaming eac-check
```

It needs no password and no network, and it takes less than a second. Each line gets a tick or a cross. A cross comes with one sentence that says what to do. The Gaming page of the Fiordland Setup app shows the same list.

On a PC that has not been set up yet, expect crosses on most lines. That is normal. Work through the steps below, then run it again from the Fortnite boot entry. When every line has a tick, the PC is ready.

## The easy way: one command

```
sudo fiordland fortnite
```

`eac setup` does the same thing. The command is `eac setup` with a space; `eac-setup` with a dash is CachyOS's own tool and is not needed on Fiordland.

It works out where your PC is and does the next step for you: it shows a checklist, explains what to change in the BIOS, restarts into the BIOS when you say so, sets up Secure Boot with your own key, installs the CachyOS EAC kernel and its boot entry, and starts the Fortnite boot. Run it again after every restart and it picks up where you left off. `fiordland fortnite --status` only shows the checklist and changes nothing.

The steps below are what it does, for when you want to do them by hand or want to know what is going on.

## Step 1. Turn on the TPM and the IOMMU

Restart into your BIOS with:

```
systemctl reboot --firmware-setup
```

Names differ by maker and by model. These are the usual places. If you cannot find one, search the BIOS for the name in the last column.

**TPM**

| Maker | Where it usually is | What to look for |
| --- | --- | --- |
| ASUS | Advanced, then PCH-FW Configuration (Intel) or AMD fTPM configuration (AMD) | TPM Device Selection: Firmware TPM, or AMD CPU fTPM: Enabled |
| MSI | Settings, then Security, then Trusted Computing | Security Device Support: Enabled, and AMD fTPM or Intel PTT |
| Gigabyte | Settings, then Miscellaneous | Intel Platform Trust Technology (PTT) or AMD CPU fTPM: Enabled |
| ASRock | Advanced, then CPU Configuration, or Security | AMD fTPM switch or Intel PTT: Enabled |
| Lenovo | Security, then Security Chip | Security Chip: Enabled, type Intel PTT or AMD fTPM |
| HP | Security, then TPM Embedded Security | TPM Device: Available, TPM State: Enabled |
| Dell | Security, then TPM 2.0 Security | TPM 2.0 Security: On |
| Acer | Security, then TPM Configuration | TPM State or Trusted Platform Module: Enabled |

**IOMMU**

| Maker | Where it usually is | What to look for |
| --- | --- | --- |
| ASUS | Advanced, then CPU Configuration (Intel), or AMD CBS, NBIO Common Options (AMD) | Intel VT-d, or IOMMU: Enabled |
| MSI | Overclocking, then CPU Features (Intel), or Settings, Advanced (AMD) | Intel VT-D Tech, or IOMMU: Enabled |
| Gigabyte | Tweaker, then Advanced CPU Settings (Intel), or Settings, AMD CBS (AMD) | VT-d, or IOMMU: Enabled |
| ASRock | Advanced, then CPU Configuration | VT-d, or IOMMU: Enabled |
| Lenovo | Security, then Virtualization | Intel VT-d, or IOMMU: Enabled |
| HP | Advanced, then System Options | Virtualization Technology for Directed I/O (VTd) |
| Dell | Virtualization Support | VT for Direct I/O: Enabled |
| Acer | Advanced, or Main | VT-d, or IOMMU: Enabled |

Save and exit (usually F10). Run `fiordland gaming eac-check` again. The `tpm`, `measured-boot` and `iommu` lines should now have ticks, except that `iommu` may stay a cross until Step 4, because it also needs the EAC boot entry.

These tables list the common names. They are not checked against every model, and makers move things between BIOS versions.

## Step 2. Set up Secure Boot

Fiordland can use Secure Boot with a key made on your own PC. The full page is [Secure Boot](secure-boot.md). In short:

1. Restart into the BIOS (`systemctl reboot --firmware-setup`) and put Secure Boot into **Setup Mode**. That means "clear the keys so a new owner can add theirs". Leave Secure Boot itself off for now.

   | Maker | Where it usually is | What to pick |
   | --- | --- | --- |
   | ASUS | Boot, then Secure Boot | OS Type: Other OS, then Key Management: Clear Secure Boot Keys |
   | MSI | Settings, then Security, then Secure Boot | Secure Boot Mode: Custom, then Reset to Setup Mode or Delete all Secure Boot variables |
   | Gigabyte | Boot, then Secure Boot | Secure Boot Mode: Custom, then Reset to Setup Mode |
   | ASRock | Security, then Secure Boot | Secure Boot Mode: Custom, then Clear Secure Boot Keys or Delete all Secure Boot variables |
   | Lenovo | Security, then Secure Boot | Reset to Setup Mode, or Clear All Secure Boot Keys |
   | HP | Security or Advanced, then Secure Boot Configuration | Clear Secure Boot Keys. Turn off Legacy Support first if it is on. |
   | Dell | Boot Configuration, then Secure Boot | Secure Boot Mode: Deployed or Audit, then Expert Key Management: Enable Custom Mode and delete the Platform Key (PK) |
   | Acer | Security, then Boot | Set a Supervisor Password first, then Secure Boot Mode: Custom and Reset to Setup Mode or Erase Secure Boot keys |

2. Boot Fiordland and run:

   ```
   sudo fiordland secureboot setup
   ```

3. Restart into the BIOS once more and turn **Secure Boot** on (on some boards: Secure Boot Control: Enabled, or OS Type: Windows UEFI Mode). Save and exit.

4. Check: `sudo fiordland secureboot status` should say `secure boot  on`.

If you also run Windows with BitLocker, have its recovery key ready. Changing keys can make Windows ask for it once.

Some boards need an extra tweak. On MSI boards, CachyOS says the Secure Boot policy may need to be Deny Execute and Maximum Security. Do not switch back to Standard mode or restore factory keys, because that removes the key the setup added. On ASUS and Gigabyte boards, Fiordland already leaves out the firmware's built-in keys, which is what CachyOS advises for those boards too.

## Step 3. Switch to the CachyOS EAC kernel

```
sudo fiordland kernel use cachyos-eac
```

This adds the CachyOS repository if it is missing, installs `linux-cachyos-eac`, and sets up the special Fortnite boot entry. It also adds CachyOS's Easy Anti-Cheat certificate to your Secure Boot keys. That certificate is the only thing added to your keys besides your own key and Microsoft's.

Things to know:

- **linux-fiord stays installed.** Normal boots still use it. The EAC kernel is only for Fortnite.
- **Never sign the EAC kernel yourself.** Epic only accepts it with CachyOS's signature on it alone.
- **Modules built by DKMS do not load on this kernel.** VirtualBox, ZFS from DKMS and similar need your normal kernel. NVIDIA is swapped for CachyOS's `linux-cachyos-eac-nvidia-open` (Turing and newer) or `linux-cachyos-eac-nvidia-580xx` (Maxwell, Pascal, Volta).
- **Do not install `linux-cachyos-eac-headers`.**
- **An encrypted /boot is not supported** with GRUB by this method.
- **The kernel needs about 40 MiB** free on the EFI partition.

## Step 4. Start the Fortnite boot entry

Do not pick the EAC kernel in the GRUB menu. It does not pass Epic's checks from there. Instead run:

```
eac boot
```

It restarts once into the Fortnite boot entry. The restart after that is your normal Fiordland again. You can also open your PC's one-time boot menu while it powers on and choose **Fiordland (EAC)**. The key is usually F12, F11, F8 or Esc (Lenovo: F12 or Enter; HP: Esc, then F9; Dell: F12; Acer: F12).

Now run the check again:

```
fiordland gaming eac-check
```

Every line should have a tick and it should end with "This PC is ready for Fortnite on Linux." Restarting normally brings you back to your usual setup.

## Step 5. Install the Epic launcher and Fortnite

Epic's own route is the new Epic Games Launcher for Linux, which is still a Preview. Fortnite is installed from inside it. Epic's Linux Easy Anti-Cheat comes with the game.

1. Get the launcher from Epic. Epic officially supports it on Ubuntu 22.04 or newer, Fedora 43 or newer and Debian 12 or newer. Other distributions, Fiordland included, may work but Epic does not test them. Epic has said it will bring back an AppImage download.
2. If you want to install it with tawaki instead, an unofficial AUR package called `epic-games-launcher-bin` exists. Anyone can upload to the AUR, so read its PKGBUILD first:

   ```
   tawaki install epic-games-launcher-bin --from aur
   ```

3. Start the launcher from the Fortnite boot entry, sign in, and install Fortnite. The first start offers a one-time download of Proton (GE-Proton) so Windows games can run. Allow it.

We have not checked that Heroic or other third party launchers can run Fortnite with Easy Anti-Cheat v2, so this guide does not recommend them for it.

## If something does not work

| What you see | What to try |
| --- | --- |
| A cross on `uefi` | The PC started in the old BIOS mode. Reinstall in UEFI mode, or check the firmware for a CSM or Legacy option and turn it off. |
| A cross on `secureboot` | Turn Secure Boot on in the BIOS (Step 2). If it says Setup Mode, run `sudo fiordland secureboot setup`. |
| A cross on `tpm` or `measured-boot` | Turn on fTPM or PTT in the BIOS (Step 1). A TPM older than 2.0 cannot work. |
| A cross on `iommu` | Turn on VT-d or AMD-Vi in the BIOS (Step 1). If only this line fails on the EAC entry, make sure you booted Fiordland (EAC) and not the GRUB entry. |
| A cross on `lockdown`, `kexec`, `bpf-lsm` or `module-signing` | You are not in the Fortnite boot entry. Run `eac boot` (Step 4). |
| A cross on `kernel` or `boot-manager` | Same: you started the normal system. Run `eac boot`. |
| A cross on `eac-ca` | The certificate is not in your Secure Boot keys. Run `sudo fiordland kernel use cachyos-eac` again with Secure Boot keys set up first. |
| The PC says "Secure Boot Violation" | The firmware does not trust what it was asked to start. Do not sign the EAC kernel yourself, and on ASUS or Gigabyte do not restore the factory keys. Pick your normal entry to get back in. |
| The game says the system is not supported | All lines on the check must have a tick, and you must run the game from the Fiordland (EAC) boot. |
| With Secure Boot on, picking Fiordland only brings the boot menu back | Fiordland's firmware boot entry points at a partition that no longer exists, often after a reinstall, and the PC falls back to an unsigned copy of GRUB. Turn Secure Boot off or start the Fortnite entry, update with `tawaki up`, then run `eac repair` (or `sudo fiordland secureboot repair`). Updating to fiordland-base 1.1.0-18 or newer repairs it on its own. |
| Windows asks for a BitLocker key | Enter it once. Changing Secure Boot keys causes that. Disks locked to the TPM can ask for a passphrase too. |
| Something else | Run `fiordland report` and ask in the [Discord](https://discord.gg/gy4ANH2Q9V). |

Whether a game starts at all is Epic's decision and the game's. If every line has a tick and Fortnite still refuses, that is something for Epic's support.

## Go back to linux-fiord

You never left it. The Fortnite boot entry only applies to the boot you choose it for. A normal restart starts your usual kernel. To make sure linux-fiord is the first kernel again:

```
sudo fiordland kernel use fiord
```

To remove the EAC kernel completely:

```
sudo fiordland kernel remove cachyos-eac
```

This does not take CachyOS's certificate out of your firmware. You can leave it. It only matters to files CachyOS signed.

## About the beta

Epic calls this a beta. The list of keys Epic recognizes is managed by Epic and may change. Epic says any distribution that meets its requirements, including Secure Boot with a key it recognizes, should work. In practice, Fiordland depends on CachyOS's kernel and signing for this, and on the CachyOS tools that set it up. CachyOS calls GRUB support experimental. Nothing here is a promise that Fortnite will start on your PC.

## Sources

- Epic, [Introducing Easy Anti-Cheat Linux v2](https://onlineservices.epicgames.com/news/introducing-easy-anti-cheat-linux-v2) (the eight requirements, recognized keys)
- Epic, [EAC Linux v2 brings Fortnite to Linux in beta](https://onlineservices.epicgames.com/news/eac-linux-v2-brings-fortnite-to-linux-in-beta) (2 December 2026, tested distributions)
- CachyOS wiki, [Easy Anti-Cheat (Linux v2)](https://wiki.cachyos.org/configuration/easy_anti_cheat/) (packages, bootloaders, setup steps, limits)
- CachyOS wiki, [Secure Boot setup](https://wiki.cachyos.org/configuration/secure_boot_setup/)
- CachyOS, [`eac-setup` and `eac-status`](https://github.com/CachyOS/CachyOS-Settings/tree/master/usr/bin) (how the boot entry and the checks work)
- GamingOnLinux, [Epic Games Launcher Preview arrives with native Linux support](https://www.gamingonlinux.com/2026/10/epic-games-launcher-preview-arrives-native-linux-support-fortnite-for-linux-is-coming-and-upgraded-easy-anti-cheat/) (supported distributions, GE-Proton download)
- GamingOnLinux, [Epic Games comments on planned Linux distribution support](https://www.gamingonlinux.com/2026/11/epic-games-comments-on-planned-linux-distribution-support/) (AppImage, packaging)
- PCWorld, [Fortnite works in Linux now, but not SteamOS](https://www.pcworld.com/article/3304095/fortnite-works-in-linux-now-but-not-steamos.html) (hands-on setup experience)
- Linux kernel docs, [BPF LSM](https://docs.kernel.org/bpf/prog_lsm.html) and [module signing](https://www.kernel.org/doc/html/next/admin-guide/module-signing.html)
