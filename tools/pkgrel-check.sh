#!/usr/bin/env bash
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

base=${1:?usage: pkgrel-check.sh <base-ref>}
failed=0

sources() {
  case $1 in
    crest) echo crest ':!crest/tests' ;;
    crest-greeter) echo crest-greeter crest/theme crest/components crest/assets/wallpaper.webp crest/LICENSE ;;
    kereru) echo kereru ;;
  esac
}

version() {
  git show "$1:packages/$2/PKGBUILD" 2>/dev/null | grep -E '^(epoch|pkgver|pkgrel)=' || true
}

for dir in packages/*/; do
  pkg=${dir%/}
  pkg=${pkg#packages/}
  [ -f "packages/$pkg/PKGBUILD" ] || continue
  [ -n "$(version "$base" "$pkg")" ] || continue
  read -ra extra <<< "$(sources "$pkg")"
  git diff --quiet "$base" HEAD -- "packages/$pkg" ':!packages/'"$pkg"'/.SRCINFO' "${extra[@]}" && continue
  if [ "$(version "$base" "$pkg")" = "$(version HEAD "$pkg")" ]; then
    echo "FAIL $pkg: changed since $base without a pkgrel or pkgver bump" >&2
    failed=1
  fi
done
exit "$failed"
