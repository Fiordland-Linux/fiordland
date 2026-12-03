# Choosing a kernel

The kernel is the part of the system that talks to your hardware. Fiordland boots its own kernel, `linux-fiord`, by default, and you can switch to another one at any time. The settings app has a Kernels page that does the same thing as the commands below.

| Name | `ID` | Where it comes from | Good for |
| --- | --- | --- | --- |
| Fiordland kernel | `fiord` | Fiordland repo | The default, tuned for everyday use and games. See [kernel.md](kernel.md). |
| CachyOS kernel | `cachyos` | CachyOS repo | Desktop and gaming tuning from the CachyOS project. |
| CachyOS Easy Anti-Cheat kernel | `cachyos-eac` | CachyOS repo | Games that use Easy Anti-Cheat, such as Fortnite. |
| Linux LTS | `lts` | Arch | A slow-moving kernel that makes a safe fallback. |
| Linux Zen | `zen` | Arch | A kernel tuned for responsiveness. |
| Linux (Arch) | `linux` | Arch | The standard Arch kernel. |

## See what you have

```
fiordland kernel list
```

`running` is the kernel you are using now. `first` is the one GRUB starts at the next restart. Programs can read the same list with `fiordland kernel list --json`.

## Switch

```
sudo fiordland kernel use lts
```

This installs the kernel and its headers if you do not have them yet, makes it the first entry in the GRUB menu and tells you when it is done. Restart to start using it. It asks once before it does anything; add `--yes` to skip the question.

Your previous kernel stays installed and stays in the GRUB menu under "Advanced options", so if the new kernel does not start you can pick the old one there. If anything goes wrong while switching, the boot menu is put back exactly as it was. The kernel you are running is never removed.

The choice survives kernel updates.

## Remove a kernel you no longer use

```
sudo fiordland kernel remove zen
```

You cannot remove the kernel you are running, the one that boots first, or the last kernel on the machine. Switch to another kernel and restart first.

## NVIDIA

Arch's `nvidia` and `nvidia-open` packages are built for one kernel only (`nvidia-lts` for LTS). If you use one of those and switch to a kernel it does not cover, `use` swaps it for the matching DKMS driver (`nvidia-dkms` or `nvidia-open-dkms`), which builds itself for every kernel, and installs headers for each kernel you have. The kernels list marks these cases with a note.

## CachyOS kernels

The first time you pick a CachyOS kernel, Fiordland adds the CachyOS repository:

- It downloads CachyOS's signing key and checks it against a fingerprint built into Fiordland (`882DCFE48E2051D48E2562ABF3B607488DB35A47`), then trusts it for this repository only.
- It adds a `[cachyos]` section at the very end of `/etc/pacman.conf`, after every Arch and Fiordland repository. Pacman takes a package from the first repository that has it, so CachyOS can only provide packages that exist nowhere else. It never replaces core system packages.
- Only the plain `x86_64` repository is used, not the v3 or v4 ones. Signature checking stays on.
- Adding it again does nothing.

To take the repository out again:

```
sudo fiordland kernel remove-cachyos-repo
```

It refuses while any installed package still comes from CachyOS. Remove those first, for example `sudo fiordland kernel remove cachyos`.

### Easy Anti-Cheat (Fortnite)

Easy Anti-Cheat only accepts a signed boot chain, which plain GRUB cannot give it. So `sudo fiordland kernel use cachyos-eac` does not change your default kernel. It runs `fiordland gaming eac-setup`, which sets the kernel up as a separate "Fiordland (EAC)" boot entry that starts through Secure Boot. Your normal kernel keeps booting by default, and you pick the EAC entry only when you want to play. This kernel loads only signed modules, so DKMS drivers do not work on it; for NVIDIA, `use` installs CachyOS's matching prebuilt driver for it instead. It needs Secure Boot and a TPM 2.0, see [secure-boot.md](secure-boot.md).

## If something looks wrong

- `sudo fiordland kernel use ID` says a package is not available: run `sudo pacman -Syu` and try again.
- The new kernel does not start: restart, choose "Advanced options for Arch Linux" in GRUB and start your old kernel, then run `sudo fiordland kernel default`.
