# The testing repo

New Fiordland packages can land in `[fiordland-testing]` before they reach `[fiordland]`. Every package in either repo is signed with the [build key](signing-key.md), and before upload it has to pass a gate in a clean Fiordland container. The gate checks that:

- a full `pacman -Syu` with the new package works
- the package installs at the expected version
- `pacman -Qk` reports no missing files
- every ELF file in the package resolves its libraries
- `visudo -c` passes
- the package's own checks in `ops/repo/checks/` pass

## Opting in

Add this to `/etc/pacman.conf` above `[fiordland]`, then run `sudo pacman -Syu`:

```
[fiordland-testing]
SigLevel = Required
Server = https://fiordlandlinux.org/repo/testing/$arch
```

To go back, remove the section. Packages you already have from testing stay installed until `[fiordland]` ships the same or a newer version.

## Publishing (maintainers)

```
ops/repo/publish.sh --testing pkg.pkg.tar.zst
ops/repo/publish.sh pkg.pkg.tar.zst
```

The first command puts a package in testing. Running it again without `--testing` promotes the same file to `[fiordland]`. `--no-upload` runs everything except the upload. `--skip-gate REASON` is only for emergencies and prints the reason. Before an upload, the live database is backed up to `repo-backup/` on the server, outside the public repo.
