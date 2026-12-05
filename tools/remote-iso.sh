#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."
host=${FIORD_HOST:-main}
key=${FIORD_SIGN_KEY:-11DC7CDCCFD3CB71196EBEF1FD69DE77164F4200}
image=fiordland-isobuilder
work=/root/fl-iso

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/isorepo"
tools/fetch-published.sh "$stage/isorepo"
GNUPGHOME=${FIORD_GNUPGHOME:-$HOME/.local/share/fiordland/signing} \
  repo-add -q -s -k "$key" "$stage/isorepo/fiordland.db.tar.gz" "$stage/isorepo"/*.pkg.tar.zst

cat > "$stage/Dockerfile" <<'EOF'
FROM archlinux:latest
RUN pacman -Syu --noconfirm --needed archiso curl && \
    base=https://mirror.cachyos.org/repo/x86_64/cachyos && \
    for p in cachyos-keyring cachyos-mirrorlist; do \
      f=$(curl -fsSL "$base/" | grep -oE "$p-[0-9][^\"<>]*-any\.pkg\.tar\.zst" | sort -V | tail -1) && \
      curl -fsSL -o "/tmp/$f" "$base/$f" && pacman -U --noconfirm "/tmp/$f" && rm "/tmp/$f"; \
    done && \
    pacman-key --init && pacman-key --populate archlinux cachyos && \
    pacman -Scc --noconfirm
EOF

cat > "$stage/build.sh" <<'EOF'
set -euo pipefail
pacman -Sy --noconfirm >/dev/null
cd /b
mkdir -p iso/airootfs/opt/fiordland
rm -rf iso/airootfs/opt/fiordland/repo
cp -r isorepo iso/airootfs/opt/fiordland/repo
sed -i "s#^Server = file://.*#Server = file:///b/isorepo#" iso/pacman.conf
mkarchiso -w /tmp/work -o /b/out iso > /b/build.log 2>&1 || { tail -40 /b/build.log; exit 1; }
EOF

ssh "$host" "rm -rf $work && mkdir -p $work /var/cache/fiordland-pkg"
tar czf - iso -C "$stage" isorepo Dockerfile build.sh | ssh "$host" "tar xzf - -C $work"
ssh "$host" "REBUILD_IMAGE=${REBUILD_IMAGE:-}; cd $work && { [ -n \"\${REBUILD_IMAGE:-}\" ] || ! docker image inspect $image >/dev/null 2>&1 || [ \$(( \$(date +%s) - \$(date -d \"\$(docker image inspect -f '{{.Created}}' $image)\" +%s) )) -gt 604800 ]; } && docker build -q --network host -t $image . >/dev/null; \
  docker run --rm --privileged --network host -v $work:/b -v /var/cache/fiordland-pkg:/var/cache/pacman/pkg $image bash /b/build.sh"
name=$(ssh "$host" "ls $work/out" | grep -E '^fiordland-.*\.iso$' | head -1)
echo "built $name on $host:$work/out"
echo "release: ssh $host mv $work/out/$name /srv/fiordland/iso/ && tools/sign-iso $name && ssh $host release-iso $name"
