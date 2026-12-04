#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"
root=$PWD

PUBLISHED=${PUBLISHED:-https://fiordlandlinux.org/repo/x86_64}
export PUBLISHED
[ -n "${SKIP_AUR:-}" ] || tools/aurbuild.sh
for pkg in packages/*/; do
  case "$pkg" in packages/aur/) continue ;; esac
  (
    cd "$pkg"
    rm -f ./*.pkg.tar.zst
    reused=1
    for f in $(PKGEXT=.pkg.tar.zst makepkg --packagelist); do
      n=$(basename "$f")
      curl -fsSL -o "$n" "$PUBLISHED/$n" || { reused=0; break; }
    done
    if [ "$pkg" = packages/linux-fiord/ ]; then
      if [ "$reused" = 1 ] && [ -z "${REBUILD_KERNEL:-}" ]; then
        echo "reusing published linux-fiord"
      else
        echo "building linux-fiord, this takes hours; import keys/pgp/*.asc into gpg first"
        rm -f ./*.pkg.tar.zst
        PKGEXT=.pkg.tar.zst makepkg -fs --needed --noconfirm >/dev/null
      fi
    elif [ "$reused" = 1 ] && [ -z "${REBUILD:-}" ]; then
      echo "reusing published $(basename "$pkg")"
    else
      rm -f ./*.pkg.tar.zst
      PKGEXT=.pkg.tar.zst makepkg -fd --noconfirm >/dev/null
    fi
  )
done
mkdir -p repo/x86_64
rm -f repo/x86_64/*
cp packages/*/*.pkg.tar.zst packages/aur/out/*.pkg.tar.zst repo/x86_64/
rm -f repo/x86_64/*-debug-*.pkg.tar.zst
tools/fetch-published.sh repo/x86_64
export GNUPGHOME=${FIORD_GNUPGHOME:-$HOME/.local/share/fiordland/signing}
key=${FIORD_SIGN_KEY:-11DC7CDCCFD3CB71196EBEF1FD69DE77164F4200}
if gpg --list-secret-keys "$key" >/dev/null 2>&1; then
  for f in repo/x86_64/*.pkg.tar.zst; do gpg -q --batch --yes -u "$key" --detach-sign "$f"; done
  repo-add -q -s -k "$key" repo/x86_64/fiordland.db.tar.gz repo/x86_64/*.pkg.tar.zst
else
  echo "signing key $key not found, building an unsigned repo"
  repo-add -q repo/x86_64/fiordland.db.tar.gz repo/x86_64/*.pkg.tar.zst
fi
unset GNUPGHOME

rm -rf iso/airootfs/opt/fiordland/repo
mkdir -p iso/airootfs/opt/fiordland
cp -r repo/x86_64 iso/airootfs/opt/fiordland/repo

sed -i "s#^Server = file://.*#Server = file://$root/repo/x86_64#" iso/pacman.conf
trap 'sed -i "s#^Server = file://.*#Server = file://@REPO@#" iso/pacman.conf' EXIT

cleanwork() {
  findmnt -rn -o TARGET | grep -F "$root/work/" | sort -r | xargs -r -n1 sudo umount -R 2>/dev/null || true
  findmnt -rn -o TARGET | grep -F "$root/work/" | sort -r | xargs -r -n1 sudo umount -lR 2>/dev/null || true
  sudo rm -rf --one-file-system work
}

cleanwork
for f in repo/x86_64/*.pkg.tar.zst; do sudo rm -f "/var/cache/pacman/pkg/$(basename "$f")"; done
sudo bash -c '
  while kill -0 '"$$"' 2>/dev/null && sleep 2; do
    for p in /proc/[0-9]*; do
      case "$(readlink "$p/root" 2>/dev/null)" in
        "'"$root"'"/work/*)
          case "$(cat "$p/comm" 2>/dev/null)" in
            gpg-agent|dirmngr|keyboxd) kill "${p#/proc/}" 2>/dev/null ;;
          esac ;;
      esac
    done
  done' &
reaper=$!
sudo mkarchiso -v -w work -o out iso
sudo kill "$reaper" 2>/dev/null || true
cleanwork
sudo chown "$(id -u):$(id -g)" out/*.iso
ls -lh out/
