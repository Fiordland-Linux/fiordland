#!/usr/bin/env bash
set -euo pipefail
here=$(dirname "$(readlink -f "$0")")
cache=${STABLE_CACHE:-$HOME/.cache/fiordland-stable}
cand=${1:?usage: promote.sh YYYY/MM/DD}
[[ $cand =~ ^[0-9]{4}/[0-9]{2}/[0-9]{2}$ ]] || { echo "date must be YYYY/MM/DD"; exit 2; }
old=$(sed -n 's/^base=//p' "$here/channel")
ctl() { nice python3 -I "$here/stablectl.py" --cache "$cache" "$@"; }
src=$(sed -n 's/^source=//p' "$here/channel")
echo ":: fetch $cand${src:+ $src}"
ctl fetch "$cand" ${src:+"$src"}
echo ":: prune overrides that $cand already covers"
ctl prune "$cand"
"$here/release.sh" --no-propose --from "$old"
