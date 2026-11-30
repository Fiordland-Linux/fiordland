# Stable channel

Installs read Arch packages from `https://fiordlandlinux.org/stable/$repo/os/$arch`. That URL serves a release: package databases for `core`, `extra` and `multilib` that Fiordland builds from two Arch archive snapshots.

- `base` is the snapshot stable is frozen at. It only moves when a release promotes a newer snapshot.
- `source` is a newer snapshot. Each pkgbase listed in `security-overrides` comes from `source`, along with everything it needs.

Package files are not stored here. Caddy answers `*.pkg.tar.zst` requests with a redirect to `archive.archlinux.org/packages/`, which keeps every version Arch has published. Arch's packager signatures are in the databases, and `stablectl.py check` refuses a release with a package entry that has none, so pacman verifies every package against `archlinux-keyring` exactly as it would on Arch.

## Files

| File | What it is |
| --- | --- |
| `channel` | `base=` and `source=` archive dates in the repo; `auto.sh` keeps its own copy in its state dir |
| `security-overrides` | pkgbases served from `source`: name, date added, reason (tab separated) |
| `always-security` | name globs that are always security relevant: browsers, kernels, drivers, TLS, SSH, sudo, containers and so on |
| `stablectl.py` | fetches snapshot databases, proposes overrides, computes the closure, builds and checks releases |
| `auto.sh` | one unattended run: security lane or promotion, build, container test, deploy |
| `fiordland-stable-auto.service`, `.timer` | runs `auto.sh` once a day, only once someone installs and enables them |
| `release.sh` | propose, build and container-test a release by hand |
| `promote.sh` | move `base` forward to a new snapshot by hand, then run `release.sh` |
| `container-test.sh` | install, upgrade, boot and fresh-install checks in Arch containers, writes `.tested` on PASS |
| `serve.py` | serves a release dir the way Caddy does, for tests |
| `test.sh` | VM install, update and boot test, from a date or a release dir |
| `deploy.sh` | uploads a tested release and switches to it atomically, rolls back, or shows status |
| `fiordland-stable.caddy` | the Caddy routes for `/stable/`, installed by `deploy.sh` |

## How a release is built

`stablectl.py resolve` starts from the requested pkgbases and adds more until the result is consistent:

- every package built from the same pkgbase is swapped together, and packages the newer pkgbase dropped are removed
- a package name that moved to another pkgbase brings that pkgbase too
- a dependency nothing in the release satisfies brings the `source` package that provides it
- a versioned dependency that breaks (`nvidia-utils=620.73.04`, `libjxl.so=0.13-64`) brings the newer version of the package that needs it
- a library dependency (a `.so` dependency, or a package that ships `.so` files) that is newer in `source` comes along, because the overlay package was built against it and may use symbols the base version lacks even when the soname is the same
- a dependency rebuilt in `source` with a new soname brings that dependency, and then every package that depends on the old soname or on the old package name or its provides
- packages that install into a versioned directory the update removes (kernel modules under `usr/lib/modules/7.3.4-arch1-2/`) come along
- a new conflict brings the newer version of the other side

A pkgbase is only added when `source` has a newer version. If something cannot be satisfied, or the closure passes 250 pkgbases, the build stops and the whole snapshot has to be promoted instead. `stablectl.py resolve` prints every added pkgbase with the reason.

`build` writes the databases, `manifest.json` (dates, overrides with reasons, every changed package, checksums, any new packager key, build time) and `date`, then runs `check`: checksums, every package entry has a packager signature, every dependency satisfiable, file names sane, and with `--prev` no package version goes backwards. The database files are byte-for-byte reproducible from the two snapshots and the overrides file; `manifest.json` is not, because it records the build time. `stablectl.py same A B` compares two releases by their database checksums.

## Where proposals come from

`propose` lists every pkgbase that is newer in `source` and matches `always-security`, plus every package that the Arch security tracker (`https://security.archlinux.org/issues/all.json`) lists as fixed in a version `source` has. If the tracker cannot be fetched or parsed, it warns and uses the globs alone. When checked on 2026-11-29 the tracker answered but its newest advisory group was from 2023, so in practice the globs decide what goes in. A fix in a package the globs do not match only reaches stable when someone adds it to `security-overrides` by hand, or at the next promotion.

## Automation

`auto.sh` does one run and exits. Nothing runs it until `fiordland-stable-auto.timer` is installed and enabled; the timer starts it once a day at 06:00 UTC plus up to 30 minutes. Each run:

1. takes a lock in the state dir (`STABLE_STATE`, default `/var/lib/fiordland-stable`) and skips the run if another holds it
2. works on copies of the state dir's `channel` and `security-overrides`, seeded from the repo on the first run
3. picks the mode: promotion when `base` is at least `STABLE_PROMOTE_DAYS` (14) days old, the security lane otherwise; `--promote` and `--security` force one
4. security lane: fetches `base` and yesterday's snapshot and runs `propose --write` with it as `source`; promotion: runs `prune` with yesterday's snapshot as the new `base`
5. resolves; if the security closure passes the size cap, it promotes instead
6. builds with `--prev` set to the deployed release, and stops if the databases are the same as the deployed ones
7. runs `container-test.sh`, upgrading from the deployed release (or from `base` when nothing is deployed yet); a FAIL stops the run and keeps the release for inspection
8. runs `deploy.sh`, then saves `channel` and `security-overrides` back to the state dir and points `releases/deployed` at the new release

It never commits to git or posts news. The state dir's `channel` and `security-overrides` describe what is live; copy them into the repo when you want the repo to match. A promotion is only gated by the container test, not by the VM test in `test.sh`.

The shipped unit runs on the server itself with `STABLE_HOST=local`. It needs `python3`, `podman` (rootful is fine), `curl`, `flock`, network access to `archive.archlinux.org` and `docker.io`, and disk in the state dir for snapshot databases (about 60 MB per date) and the container package cache (1.7 GB for the default package set when tested).

## container-test.sh

`container-test.sh RELEASE WORK_DIR` touches the copies it serves the way `deploy.sh` does (the older release one day earlier), so pacman's If-Modified-Since check sees the release as new. It serves the release with the pinned `caddy` image and `fiordland-stable.caddy` mounted in the same `releases/<id>` plus `current` layout the server uses (`--no-caddy` uses `serve.py`). It first checks the routes: each database matches the release, databases carry `Cache-Control: no-cache`, package names redirect to the archive, everything else under `/stable/` is a 404. Then, in the pinned `archlinux` image:

1. **install**: installs the package set from the starting point (`--prev-release DIR` serves an older release; otherwise the release's `base` snapshot or `--from DATE`), records every unresolved symbol, missing library and missing symbol version `ldd -r` reports over every ELF file under `/usr/bin`, `/usr/lib` and `/usr/lib32`, and boots the result with systemd in a container
2. **upgrade**: `pacman -Syu` to the release, then `pacman -Qu`, `pacman -Dk`, `pacman -Qk`, every installed overlay package at the manifest version, and `ldd -r` again; any missing library or symbol version, or any unresolved symbol that was not already unresolved somewhere before, fails. Version numbers in file names are ignored in this comparison, so a library that was already missing for `libnvidia-pkcs11.so.620.70.06` is not new for `libnvidia-pkcs11.so.620.73.04`. Python C API symbols in Python extension modules are left out, because the interpreter provides them at import time and `ldd -r` cannot see that. With `--sign-key` it also checks that signed databases verify and that unsigned ones are refused under `DatabaseRequired`. Then it boots the upgraded system and fails if a unit fails, or stops being active, that was fine before
3. **fresh**: installs the package set straight from the release and runs the same checks (`--no-fresh` skips it)

On PASS it writes `RELEASE/.tested` with the manifest checksum, images and starting point. The container boot is not a hardware or VM boot: there is no kernel, initramfs, bootloader or display manager in it. `test.sh` does that in a VM.

## Deploy

`deploy.sh RELEASE_DIR` runs `stablectl.py check`, refuses a release whose `.tested` does not name its current manifest (`--untested` overrides this), uploads it over `ssh main` (or runs locally with `STABLE_HOST=local`) into `/srv/fiordland/stable/releases/<id>` and checks it against the checksums it sent, keeping them as `.SHA256SUMS` in the release. Under a lock on `/srv/fiordland/stable/.lock` it points `current` at it with an atomic rename, keeps the old one as `previous`, installs `fiordland-stable.caddy` if it changed (validate, reload, and put the config, the links and the upload back if Caddy refuses it), and keeps the six newest releases plus `current` and `previous`. Then it fetches all six databases and `date` from `https://fiordlandlinux.org/stable/` and exits 3 if they do not match. `deploy.sh --status` lists `current`, `previous` and whether each release still matches its checksums.

What clients see during the switch: each database is one file read through the `current` link, so a single download is always one whole release. A client that runs `pacman -Sy` at the moment of the switch can get `core.db` from the old release and `extra.db` from the new one. pacman then works from that mix until its next `-Sy`. A versioned dependency the mix cannot satisfy fails with a dependency error, but an unversioned one can install a newer overlay package next to an older library it needs newer symbols from. The window is one request wide, and the next `pacman -Syu` sees one release.

### Rollback

```
ops/stable/deploy.sh --rollback [RELEASE_ID]
```

Without an id this goes back to `previous`; with one, to any release still on the server. It refuses a release that no longer matches its `.SHA256SUMS`, swaps the links and touches the database files so pacman's If-Modified-Since check downloads them again. Clients that already upgraded keep their newer packages: `pacman -Syu` only warns that they are newer. A system that has to match the old release exactly can run `pacman -Syuu`.

## Signing

Releases are unsigned unless `--sign-key` is passed to `stablectl.py build` or `release.sh`, and clients use `SigLevel = Required DatabaseOptional`. A database signature that is present must verify, so signing with a key the clients do not trust breaks every client. Without database signatures, someone who controls the server or the CDN can serve old or mixed databases and hold clients back on old packages; they still cannot make pacman install a package Arch did not sign.

## Manual runbook

```
ops/stable/release.sh
```

It fetches `base` and yesterday's snapshot (`--source YYYY/MM/DD` for another date), runs `propose --write` against the repo's `channel` and `security-overrides`, prints the closure, builds `~/.cache/fiordland-stable/releases/<id>` with `--prev` set to `releases/deployed`, and runs `container-test.sh` from `base` (`--from DATE` for another start). Review the change to `channel` and `security-overrides`, commit it, and run `ops/stable/deploy.sh ~/.cache/fiordland-stable/releases/<id>`.

```
ops/stable/test.sh YYYY/MM/DD
ops/stable/promote.sh YYYY/MM/DD
```

`promote.sh` fetches the new base, drops overrides it already covers (or all of them and `source`, when `source` is not newer), builds a release, and container-tests the upgrade from the old base. Then commit and deploy as above.

## Reporting

A security fix that has been in Arch for days but is not in stable is a bug. Report it as SECURITY.md says, or open a public issue when the fix is already public in Arch. `https://fiordlandlinux.org/stable/manifest.json` shows what the live release contains.
