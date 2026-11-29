# Security policy

## Reporting a vulnerability

Report security problems privately through GitHub:
**Security → Report a vulnerability** on the affected repository
([fiordland](https://github.com/Fiordland-Linux/fiordland/security/advisories/new),
[tawaki](https://github.com/Fiordland-Linux/tawaki/security/advisories/new),
[rawaru](https://github.com/Fiordland-Linux/rawaru/security/advisories/new)).

Do not open a public issue, wiki page or talk page for a vulnerability. If GitHub is not an option, email fiordlandlinux@gmail.com or message `u5sk` on Discord and ask for a private channel; do not send details in the first message.

A useful report includes:

- what is affected (package, version, ISO date, URL)
- steps to reproduce, or a proof of concept
- what an attacker gains
- any suggested fix

## What to expect

- Acknowledgement within 7 days.
- An assessment and a planned fix date within 14 days.
- Fixes ship as package updates in the `[fiordland]` repo or, for Arch packages, through the stable channel's security overlay; ISO-level issues also get a rebuilt ISO.
- Reporters are credited in the advisory unless they ask not to be.

Please allow 90 days, or until a fix is released, before public disclosure.

## Scope

In scope:

- `rawaru` (installer), `tawaki` (package and app manager), `crest` (desktop shell)
- `fiordland-desktop`, `fiordland-keyring` and the other packages in this repository
- The live ISO and the defaults it installs (services, firewall, sudo, polkit, sysctl)
- Package signing, the repository database, the stable channel and the mirror sync script
- `fiordlandlinux.org`: the site, docs, wiki, `/repo` and `/iso`

Out of scope:

- Bugs in upstream Arch Linux or CachyOS packages; report those upstream
- Social engineering, physical attacks, or attacks that need root on the victim's machine already
- Volumetric denial of service, spam, and automated scanning that degrades the service
- Missing headers or best-practice notes with no demonstrated impact

## Testing rules

- Test against your own install or VM. Do not touch other users' machines or accounts.
- On the website and wiki: no denial of service, no mass account creation, no data destruction, and stop and report as soon as you reach data that is not yours.
- Do not publish working exploits for unfixed issues.

Good-faith research that follows these rules will not be pursued legally.

## Supported versions

Only the current packages in `[fiordland]`, the current stable and rolling channels, and the latest ISO at
[fiordlandlinux.org/iso](https://fiordlandlinux.org/iso/) are supported.

## Security updates on the stable channel

The stable channel serves Arch packages from a fixed snapshot of the Arch archive, so it would otherwise miss Arch security releases until the next promotion. Fiordland closes that gap with a security overlay:

- Browsers, mail clients, web engines, kernels, firmware, microcode, the NVIDIA driver, TLS, SSH, sudo, the container stack and other exposed packages always get Arch's newer release on stable. The list is `ops/stable/always-security` in the repository.
- Any other package gets the same treatment when it has a published security fix.
- The target is 48 hours from Arch shipping a fix to it reaching stable, and 7 days at most. Holidays or a failed test can delay a fix; the delay is posted on the [news page](https://fiordlandlinux.org/news/).
- A security update brings the whole Arch package, including every package built from the same source, plus the libraries and modules it needs and anything that would break without a rebuild. A stable system never gets half an update: if a fix cannot be brought over safely on its own, the whole snapshot moves forward early instead.
- Each update is tested before it ships: an install at the stable snapshot is upgraded in a container and checked with `pacman -Dk`, `pacman -Qk` and `ldd`.
- Every package is still the one Arch built and signed. Fiordland only chooses which version the stable channel offers.
- The full snapshot moves forward every two weeks, after the install, update and boot tests pass, and the overlay starts again from that snapshot.

`fiordlandlinux.org/stable/manifest.json` lists the snapshot date, every package the overlay changes and why. If a security fix is missing from stable after 48 hours, report it like any other security problem, or open a public issue if the fix is already public in Arch.

## Package signing

Packages, the repository database and the checksum file of each ISO (`fiordland-*.iso.sha256.sig`) are signed with:

```
Fiordland Build Key <build@fiordland.apollo44.lat>
11DC 7CDC CFD3 CB71 196E  BEF1 FD69 DE77 164F 4200
```

The key is shipped in `fiordland-keyring` and published at [fiordlandlinux.org/fiordland.gpg](https://fiordlandlinux.org/fiordland.gpg). The download page shows how to check an ISO with it. A package or database signed by any other key should be treated as compromised and reported.
