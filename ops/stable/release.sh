#!/usr/bin/env bash
set -euo pipefail

here=$(dirname "$(readlink -f "$0")")
cache=${STABLE_CACHE:-$HOME/.cache/fiordland-stable}
releases=${STABLE_RELEASES:-$cache/releases}
source_date=$(date -u -d yesterday +%Y/%m/%d)
tracker=${STABLE_TRACKER-https://security.archlinux.org/issues/all.json}
propose=1
container=1
sign_key=""
from=""

usage() {
	echo "usage: release.sh [--source YYYY/MM/DD] [--no-propose] [--from YYYY/MM/DD] [--no-container] [--sign-key KEYID]" >&2
	exit 2
}

while [ $# -gt 0 ]; do
	case $1 in
	--source) source_date=$2; shift 2 ;;
	--no-propose) propose=""; shift ;;
	--from) from=$2; shift 2 ;;
	--no-container) container=""; shift ;;
	--sign-key) sign_key=$2; shift 2 ;;
	*) usage ;;
	esac
done

ctl() { nice python3 -I "$here/stablectl.py" --cache "$cache" "$@"; }
base=$(sed -n 's/^base=//p' "$here/channel")
mkdir -p "$releases"

if [ -n "$propose" ]; then
	echo ":: fetch $base and $source_date"
	ctl fetch "$base" "$source_date"
	echo ":: propose security updates from $source_date"
	ctl propose --source "$source_date" ${tracker:+--tracker "$tracker"} --write
else
	src=$(sed -n 's/^source=//p' "$here/channel")
	ctl fetch "$base" ${src:+"$src"}
fi
git -C "$here" --no-pager diff --stat -- channel security-overrides || true

echo ":: resolve"
ctl resolve >"$releases/.resolve.txt"
awk -F'\t' '$4 != "requested"' "$releases/.resolve.txt" | cut -c1-160

id=$(date -u +%Y%m%d-%H%M%S)
while [ -e "$releases/$id" ]; do
	sleep 1
	id=$(date -u +%Y%m%d-%H%M%S)
done
out="$releases/$id"
prev=()
if [ -e "$releases/deployed" ]; then prev=(--prev "$releases/deployed"); fi
echo ":: build $out"
ctl build --out "$out" "${prev[@]}" ${sign_key:+--sign-key "$sign_key"}
cp "$releases/.resolve.txt" "$out/.resolve.txt"

if [ -n "$container" ]; then
	echo ":: container test"
	args=()
	if [ -n "$from" ]; then args=(--from "$from"); fi
	"$here/container-test.sh" "$out" "$cache/container" "${args[@]}"
fi

cat <<EOF

release ready: $out
next:
  1. commit ops/stable/channel and ops/stable/security-overrides
  2. optional VM test: ops/stable/test.sh $out
  3. deploy: ops/stable/deploy.sh $out
     deploy.sh refuses a release without a container-test PASS unless --untested is given
EOF
