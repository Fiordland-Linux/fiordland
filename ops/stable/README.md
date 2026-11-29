# Stable channel

Installs read Arch packages from `https://fiordlandlinux.org/stable/$repo/os/$arch`. That URL serves a release: package databases for `core`, `extra` and `multilib` that Fiordland builds from two Arch archive snapshots.

- `base` is the snapshot stable is frozen at. It moves forward every two weeks.
- `source` is a newer snapshot. Each pkgbase listed in `security-overrides` comes from `source`, along with everything it needs.

Package files are not stored here. Caddy answers `*.pkg.tar.zst` requests with a redirect to `archive.archlinux.org/packages/`, which keeps every version Arch has published. Arch's packager signatures are still in the databases, so pacman verifies every package exactly as it would on Arch.

## Files

| File | What it is |
| --- | --- |
| `channel` | `base=` and `source=` archive dates of the current release |
| `security-overrides` | pkgbases served from `source`: name, date added, reason (tab separated) |
| `always-security` | name globs that are always security relevant: browsers, kernels, drivers, TLS, SSH, sudo, containers and so on |
| `stablectl.py` | fetches snapshot databases, proposes overrides, computes the closure, builds and checks releases |
| `release.sh` | propose, build and container-test a release on the build machine |
| `promote.sh` | move `base` forward to a new snapshot, then run `release.sh` |
| `container-test.sh` | installs the base snapshot in an Arch container, upgrades to a release and checks the result |
| `serve.py` | serves a release dir locally the way Caddy does, for the VM test |
| `test.sh` | VM install, update and boot test, from a date or a release dir |
| `deploy.sh` | uploads a release to the server and switches to it atomically, or rolls back |
| `fiordland-stable.caddy` | the Caddy routes for `/stable/`, installed by `deploy.sh` |

## How a release is built

`stablectl.py resolve` starts from the requested pkgbases and adds more until the result is consistent:

- every package built from the same pkgbase is swapped together, and packages the newer pkgbase dropped are removed
- a package name that moved to another pkgbase brings that pkgbase too
- a dependency nothing in the release satisfies brings the `source` package that provides it
- a versioned dependency that breaks (`nvidia-utils=620.73.04`, `libjxl.so=0.13-64`) brings the newer version of the package that needs it
- a dependency rebuilt in `source` with a new soname (`ffmpeg` built against a newer `libjxl`) brings that dependency, and then everything that linked the old soname
- packages that install into a versioned directory the update removes (kernel modules under `usr/lib/modules/7.3.4-arch1-2/`) come along
- a new conflict brings the newer version of the other side

A pkgbase is only added when `source` has a newer version. If something cannot be satisfied, or the closure passes 250 pkgbases, the build stops: promote the whole snapshot instead. `stablectl.py resolve` prints every added pkgbase with the reason.

`build` writes the databases, `manifest.json` (dates, overrides with reasons, every changed package, checksums, any new packager key) and `date`, then runs `check`: checksums, every dependency satisfiable, file names sane, and with `--prev` no package version goes backwards. Output is byte-for-byte reproducible from the two snapshots and the overrides file.

## Cadence

- **Security**: check daily, or as soon as Arch ships a security release of something important. The target is 48 hours from the Arch release to stable, 7 days at most. Run `release.sh`, review the proposal and closure, deploy.
- **Promotion**: every two weeks, after `test.sh` passes for the candidate snapshot. Run `promote.sh YYYY/MM/DD`, which prunes the overrides the new base already covers.

## Runbook

All of this runs on the build machine with the repo checked out. Only `deploy.sh` talks to the server.

### Security release

```
ops/stable/release.sh
```

1. It fetches the base and yesterday's archive snapshot (`--source YYYY/MM/DD` for another date), runs `propose --write`, and shows the change to `channel` and `security-overrides`. Read it. Add pkgbases by hand with a reason when an advisory names something the globs miss, or remove a line to hold something back.
2. It prints every pkgbase the closure added and why. A long chain usually means a soname bump in `source`. Look for anything surprising.
3. It builds `~/.cache/fiordland-stable/releases/<id>` with `--prev` set to the release that was last deployed, so a version going backwards stops the build.
4. It runs `container-test.sh`: install at the base snapshot, `pacman -Syu` to the release, then `pacman -Qu`, `pacman -Dk`, `pacman -Qk`, `ldd` over every ELF file, `ldd -r` over `/usr/bin`, and every installed package at the version the manifest says. It must print `PASS`.
5. Optional, for larger changes: `ops/stable/test.sh ~/.cache/fiordland-stable/releases/<id>` for the VM install, update and boot test.
6. Commit `channel` and `security-overrides`.
7. `ops/stable/deploy.sh ~/.cache/fiordland-stable/releases/<id>`.

To sign the databases, pass `--sign-key` to `release.sh` on the machine that holds the Fiordland build key. Clients use `SigLevel = Required DatabaseOptional`, so signed and unsigned databases both work; once every release is signed the clients can move to `DatabaseRequired`.

### Promotion

```
ops/stable/test.sh YYYY/MM/DD
ops/stable/promote.sh YYYY/MM/DD
```

`promote.sh` fetches the new base, drops overrides it already covers (or all of them and `source`, when `source` is not newer), builds a release, and container-tests the upgrade from the old base. Then commit and deploy as above.

### Deploy

`deploy.sh RELEASE_DIR` runs `stablectl.py check`, uploads the release over `ssh main` into `/srv/fiordland/stable/releases/<id>`, checks it against the checksums it sent, points `current` at it with an atomic rename, keeps the old one as `previous`, installs `fiordland-stable.caddy` if it changed (validate, reload, put everything back if Caddy refuses it), keeps the six newest releases, and checks that `https://fiordlandlinux.org/stable/core/os/x86_64/core.db` matches. `deploy.sh --status` shows what is live.

The first deploy switches the server from the old redirect config to this layout. `caddy.snippet` is unchanged.

### Rollback

```
ops/stable/deploy.sh --rollback
```

This swaps `current` and `previous` and touches the database files, so pacman's If-Modified-Since check downloads them again. Clients that already upgraded keep their newer packages: `pacman -Syu` only warns that they are newer, and that is fine. A system that has to match the old release exactly can run `pacman -Syuu`.

## Reporting

A security fix that has been in Arch for more than 48 hours but is not in stable is a bug. Report it as SECURITY.md says, or open a public issue when the fix is already public in Arch. `https://fiordlandlinux.org/stable/manifest.json` shows what the live release contains.
