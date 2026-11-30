#!/usr/bin/env bash
set -euo pipefail

here=$(dirname "$(readlink -f "$0")")
state=${STABLE_STATE:-/var/lib/fiordland-stable}
promote_days=${STABLE_PROMOTE_DAYS:-14}
tracker=${STABLE_TRACKER-https://security.archlinux.org/issues/all.json}
keep=${STABLE_KEEP:-4}
today=${STABLE_TODAY:-$(date -u +%Y/%m/%d)}
force=""
dry=""

usage() {
	echo "usage: auto.sh [--promote | --security] [--dry-run]" >&2
	exit 2
}
while [ $# -gt 0 ]; do
	case $1 in
	--promote) force=promote; shift ;;
	--security) force=security; shift ;;
	--dry-run) dry=1; shift ;;
	*) usage ;;
	esac
done

cache=$state/cache
releases=$state/releases
mkdir -p "$cache" "$releases"
exec 9>"$state/.lock"
flock -n 9 || { echo "another auto.sh run holds $state/.lock"; exit 0; }
[ -f "$state/channel" ] || cp "$here/channel" "$state/channel"
[ -f "$state/security-overrides" ] || cp "$here/security-overrides" "$state/security-overrides"

source_date=$(date -u -d "${today//\//-} - 1 day" +%Y/%m/%d)
keepdates=$(sed -n 's/^\(base\|source\)=//p' "$state/channel" | tr / -)
find "$cache" -mindepth 1 -maxdepth 1 -type d -name '20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]' -mtime +7 | while read -r d; do
	grep -qxF "$(basename "$d")" <<<"$keepdates" || rm -rf "$d"
done
if [ -d "$cache/container/run" ]; then find "$cache/container/run" -mindepth 1 -maxdepth 1 -type d -mtime +14 -exec rm -rf {} +; fi
if [ -d "$cache/container/pkg" ]; then find "$cache/container/pkg" -type f -atime +30 -delete; fi
work=$(mktemp -d "$state/.run-XXXXXX")
trap 'rm -rf "$work"' EXIT
cp "$state/channel" "$state/security-overrides" "$work/"
ctl() { nice python3 -I "$here/stablectl.py" --cache "$cache" --channel "$work/channel" --overrides "$work/security-overrides" --max-bases "${STABLE_MAX_BASES:-250}" "$@"; }

base=$(sed -n 's/^base=//p' "$work/channel")
age=$(( ($(date -u -d "${today//\//-}" +%s) - $(date -u -d "${base//\//-}" +%s)) / 86400 ))
mode=${force:-security}
if [ -z "$force" ] && [ "$age" -ge "$promote_days" ]; then mode=promote; fi
echo ":: base $base is $age days old, mode $mode, source $source_date"

promote() {
	cp "$state/channel" "$state/security-overrides" "$work/"
	src=$(sed -n 's/^source=//p' "$work/channel")
	ctl fetch "$base" "$source_date" ${src:+"$src"}
	ctl prune "$source_date"
	mode=promote
}

if [ "$mode" = promote ]; then
	promote
else
	ctl fetch "$base" "$source_date"
	ctl propose --source "$source_date" ${tracker:+--tracker "$tracker"} --write
fi

if ! ctl resolve >"$work/resolve.txt" 2>"$work/resolve.err"; then
	cat "$work/resolve.err" >&2
	if [ "$mode" = security ] && grep -q 'promote the whole snapshot instead' "$work/resolve.err"; then
		echo ":: security closure too big, promoting $source_date instead"
		promote
		ctl resolve >"$work/resolve.txt"
	else
		exit 1
	fi
fi
tail -1 "$work/resolve.err" 2>/dev/null || true

id=$(date -u +%Y%m%d-%H%M%S)
while [ -e "$releases/$id" ]; do
	sleep 1
	id=$(date -u +%Y%m%d-%H%M%S)
done
out=$releases/$id
prev=()
deployed=""
if [ -e "$releases/deployed" ]; then
	deployed=$(readlink -f "$releases/deployed")
	prev=(--prev "$deployed")
fi
echo ":: build $out"
ctl build --out "$out" "${prev[@]}"
cp "$work/resolve.txt" "$out/.resolve.txt"

if [ -n "$deployed" ] && ctl same "$deployed" "$out"; then
	echo ":: $id has the same dbs as the deployed $(basename "$deployed"), nothing to do"
	rm -rf "${out:?}"
	cp "$work/channel" "$work/security-overrides" "$state/"
	exit 0
fi

from=(--from "$base")
if [ -n "$deployed" ]; then from=(--prev-release "$deployed"); fi
echo ":: container test"
if ! "$here/container-test.sh" "$out" "$cache/container" "${from[@]}"; then
	echo ":: $id failed the container test, not deploying, kept $out for inspection" >&2
	exit 1
fi

if [ -n "$dry" ]; then
	echo ":: dry run, $out passed and is not deployed"
	exit 0
fi

echo ":: deploy $id"
rc=0
"$here/deploy.sh" "$out" || rc=$?
case $rc in
0 | 3)
	cp "$work/channel" "$work/security-overrides" "$state/"
	ln -sfn "$id" "$releases/deployed.new"
	mv -T "$releases/deployed.new" "$releases/deployed"
	;;
*)
	echo ":: deploy of $id failed" >&2
	exit "$rc"
	;;
esac

deployed=$(readlink -f "$releases/deployed")
find "$releases" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -printf '%T@ %p\n' | sort -rn | cut -d' ' -f2- | tail -n +"$((keep + 1))" | while read -r d; do
	[ "$d" = "$deployed" ] || rm -rf "$d"
done
echo ":: done, mode $mode, deployed $id"
exit "$rc"
