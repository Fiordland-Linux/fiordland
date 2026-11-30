# Optimized libraries

Arch builds every package for the x86-64 baseline, so the same package runs on a 2005 Athlon 64 and on a 2025 Ryzen. Newer CPUs have instructions the baseline cannot use: x86-64-v3 adds AVX2, FMA, BMI2 and MOVBE (Intel Haswell from 2013, AMD Excavator and every Zen), and x86-64-v4 adds AVX-512 (Intel Skylake-X, Ice Lake, Tiger Lake, Sapphire Rapids and later Xeons, AMD Zen 4 and Zen 5).

Fiordland rebuilds a short list of Arch libraries for v3 and v4 and installs them next to the normal Arch packages on CPUs that support them. Your system keeps the Arch packages. The rebuilt copy is only used when it is a build of exactly the version you have installed.

## What is rebuilt

| Library | Used by, for example |
| --- | --- |
| zstd, xz, lz4, zlib-ng | pacman, the kernel package and initramfs tools, btrfs tools, archivers, browsers |
| dav1d | AV1 video in mpv, VLC, Firefox and GStreamer |
| libjpeg-turbo, libpng, libwebp | image viewers, browsers, thumbnailers |
| flac, opus | music players, voice chat |
| openssl | anything that uses TLS |
| sqlite | browsers, pacman tools, many desktop apps |
| python | Python programs that use the system interpreter |

How much faster each one is depends on the CPU and on the work, and some may make no measurable difference. The measurements, with the method and raw numbers, will be published in [ops/march/bench](https://github.com/Fiordland-Linux/fiordland/tree/main/ops/march/bench), and libraries without a measured benefit will be taken off this list. Programs that do not spend their time in these libraries do not get faster.

## How it works

Each rebuild is made from Arch's own packaging, at the tag of the exact version Arch ships, in a clean container with the same compiler and flags as Arch. The only change is `-march=x86-64-v3` or `-march=x86-64-v4` instead of `-march=x86-64`. The v3 builds run the package's full test suite. Rebuilding zstd for the baseline the same way gave a library byte for byte identical to Arch's, so the build matches Arch's apart from the flag.

The rebuilds are separate packages, such as `zstd-x86-64-v3`, in the `[fiordland-march]` repository, signed with the Fiordland key. They install their libraries under `/usr/lib/fiordland-march/` and never replace a file from an Arch package. The `fiordland-march` package then links each one into a `glibc-hwcaps` directory, where the dynamic loader prefers it, but only if:

- it was built from exactly the installed Arch version, for example `zstd 1.6.0-1`,
- the CPU supports its level,
- the normal Arch library is installed, and the loader can load the rebuilt one.

These checks run before and after every pacman transaction and at every boot.

## Updates and security

pacman still installs `zstd`, `openssl` and the rest from Arch's `[core]` and `[extra]`, so an Arch update, including a security fix, arrives at the same time as on any Arch system. When Arch updates a library, Fiordland's rebuild of the old version is switched off in the same transaction, and the updated Arch library is used. The rebuild of the new version is switched on when it arrives, usually within a few hours. Until then you run exactly what Arch ships.

On the stable channel the versions are fixed until the next stable date, and the rebuilds for them are ready when that date is published.

## Moving the disk to another computer

The dynamic loader checks the CPU every time a program starts and ignores rebuilds the CPU cannot run, so the system boots and works normally on an older CPU. At the next boot `fiordland-march` also removes those links and leaves a note in `/var/lib/fiordland/march-notice`.

## Turning it on or off

New installs and updated systems on a v3 or v4 CPU get this automatically. To check:

```
fiordland-march status
```

To use the normal Arch libraries everywhere, immediately:

```
sudo fiordland-march off
```

The rebuilt packages stay installed but unused. To remove them as well:

```
sudo pacman -Rs fiordland-march-v4 fiordland-march-v3
```

To use them again, or to install them on a system that did not get them:

```
sudo fiordland-march on
```

The setting lives in `/etc/fiordland/march` (`auto`, `off`, or a level such as `v3` to stay below what the CPU supports). The installer has the same choice.

## Compared with CachyOS

CachyOS rebuilds its whole repository for v3, v4 and Zen 4, and its packages replace the Arch ones. That covers far more software than Fiordland's list. It also means a CachyOS user gets an Arch update only once CachyOS has rebuilt it. Fiordland rebuilds only a short list of libraries, and keeps Arch's packages in charge, so the rebuilds can lag without holding anything back.
