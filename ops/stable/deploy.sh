#!/usr/bin/env bash
set -euo pipefail

host=${STABLE_HOST:-main}
url=${STABLE_URL:-https://fiordlandlinux.org/stable}
root=${STABLE_ROOT:-/srv/fiordland/stable}
caddyfile=${STABLE_CADDY:-/etc/caddy/fiordland-stable.caddy}
lockwait=${STABLE_LOCK_WAIT:-900}
here=$(dirname "$(readlink -f "$0")")

usage() {
	echo "usage: deploy.sh [--untested] RELEASE_DIR | --rollback [RELEASE_ID] | --status" >&2
	exit 2
}

script=$(cat <<'REMOTE'
set -euo pipefail
root=$1
caddyfile=$2
wait=$3
mode=$4
id=${5:-}
mkdir -p "$root/releases"
cd "$root"
exec 9>"$root/.lock"
flock -w "$wait" 9 || { echo "another deploy holds $root/.lock"; exit 1; }

stamp() {
	touch "releases/$1" "releases/$1"/*.db "releases/$1"/*.files "releases/$1"/*.tar.gz "releases/$1/date" "releases/$1/manifest.json"
	for s in "releases/$1"/*.sig; do
		if [ -e "$s" ]; then touch "$s"; fi
	done
}

point() {
	ln -sfn "releases/$2" "$1.new"
	mv -T "$1.new" "$1"
}

target() {
	readlink "$1" 2>/dev/null | sed 's|^releases/||' || true
}

verify() {
	[ -f "releases/$1/.SHA256SUMS" ] && (cd "releases/$1" && sha256sum --quiet --strict -c .SHA256SUMS)
}

reload() {
	caddy validate --config /etc/caddy/Caddyfile >/dev/null 2>&1 && systemctl reload caddy
}

case $mode in
status)
	echo "current: $(readlink current 2>/dev/null || echo none)"
	echo "previous: $(readlink previous 2>/dev/null || echo none)"
	for r in $(ls -1t releases | grep -v '^\.' || true); do
		if verify "$r" >/dev/null 2>&1; then v=ok; else v=BAD; fi
		echo "$r checksums $v base $(cat "releases/$r/date" 2>/dev/null || echo ?)"
	done
	;;
current)
	if [ -e current/core.db ]; then tar -C current -chf - core.db extra.db multilib.db; fi
	;;
upload)
	rm -rf "releases/.incoming-$id"
	mkdir "releases/.incoming-$id"
	tar --no-same-owner --no-same-permissions -xf - -C "releases/.incoming-$id"
	chmod -R u=rwX,go=rX "releases/.incoming-$id"
	;;
install)
	inc="releases/.incoming-$id"
	[ -d "$inc" ] || { echo "nothing uploaded for $id"; exit 1; }
	[ ! -e "releases/$id" ] || { echo "releases/$id already exists"; rm -rf "$inc"; exit 1; }
	(cd "$inc" && sha256sum --quiet --strict -c .deploy/SHA256SUMS) || { echo "checksum mismatch, upload discarded"; rm -rf "$inc"; exit 1; }
	mkdir -p .staging
	mv "$inc/.deploy/fiordland-stable.caddy" ".staging/caddy-$id"
	mv "$inc/.deploy/SHA256SUMS" "$inc/.SHA256SUMS"
	rm -rf "$inc/.deploy"
	mv "$inc" "releases/$id"
	stamp "$id"
	prev=$(target current)
	oldprev=$(target previous)
	point current "$id"
	if [ -n "$prev" ]; then point previous "$prev"; fi
	if ! cmp -s ".staging/caddy-$id" "$caddyfile"; then
		if [ -f "$caddyfile" ]; then cp -a "$caddyfile" "$caddyfile.prev"; fi
		cp ".staging/caddy-$id" "$caddyfile.new"
		mv "$caddyfile.new" "$caddyfile"
		if ! reload; then
			if [ -f "$caddyfile.prev" ]; then mv "$caddyfile.prev" "$caddyfile"; else rm -f "$caddyfile"; fi
			if [ -n "$prev" ]; then stamp "$prev"; point current "$prev"; else rm -f current; fi
			if [ -n "$oldprev" ]; then point previous "$oldprev"; else rm -f previous; fi
			systemctl reload caddy || true
			rm -rf "releases/$id" ".staging/caddy-$id"
			echo "caddy rejected the new config, kept ${prev:-the old setup}"
			exit 1
		fi
		echo "caddy config updated"
	fi
	rm -f ".staging/caddy-$id"
	keep=$(printf '%s\n%s\n' "$(target current)" "$(target previous)")
	ls -1t releases | grep -v '^\.' | tail -n +7 | while read -r old; do
		grep -qxF "$old" <<<"$keep" || rm -rf "releases/${old:?}"
	done
	echo "stable: ${prev:-none} -> $id"
	;;
rollback)
	cur=$(target current)
	to=${id:-$(target previous)}
	[ -n "$to" ] && [ -d "releases/$to" ] || { echo "no release ${to:-previous} to go back to"; exit 1; }
	[ "$to" != "$cur" ] || { echo "$to is already current"; exit 1; }
	verify "$to" || { echo "releases/$to does not match its checksums, not switching"; exit 1; }
	stamp "$to"
	point current "$to"
	if [ -n "$cur" ]; then point previous "$cur"; fi
	echo "stable: ${cur:-none} -> $to (rolled back)"
	;;
*)
	exit 2
	;;
esac
REMOTE
)

remote() {
	if [ "$host" = local ]; then
		bash -c "$script" remote "$root" "$caddyfile" "$lockwait" "$@"
		return
	fi
	local b64 args ssh=(ssh "$host")
	b64=$(printf '%s\n' "$script" | base64 -w0)
	printf -v args ' %q' "$root" "$caddyfile" "$lockwait" "$@"
	"${ssh[@]}" "bash -c \"\$(echo $b64 | base64 -d)\" remote$args"
}

check_live() {
	local rel=$1 f want got bad=0
	for f in core.db extra.db multilib.db core.files extra.files multilib.files; do
		want=$(sha256sum "$rel/$f" | cut -d' ' -f1)
		got=$(curl -fsS -H 'Cache-Control: no-cache' "$url/${f%%.*}/os/x86_64/$f" | sha256sum | cut -d' ' -f1) || got=unreachable
		if [ "$got" != "$want" ]; then echo "warning: $url ${f%%.*}/os/x86_64/$f is $got, expected $want" >&2; bad=1; fi
	done
	got=$(curl -fsS -H 'Cache-Control: no-cache' "$url/date") || got=unreachable
	if [ "$got" != "$(cat "$rel/date")" ]; then echo "warning: $url/date is $got" >&2; bad=1; fi
	return "$bad"
}

untested=""
case ${1:-} in
--status) [ $# -eq 1 ] || usage; remote status; exit ;;
--rollback)
	[ $# -le 2 ] || usage
	if [ $# -eq 2 ]; then [[ $2 =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]] || usage; fi
	remote rollback "${2:-}"
	exit
	;;
--untested) untested=1; shift ;;
esac
[ $# -eq 1 ] || usage
case $1 in -*) usage ;; esac

rel=$(readlink -f "$1")
id=$(basename "$rel")
[[ $id =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]] || { echo "release dir name must be [A-Za-z0-9._+-]" >&2; exit 2; }
python3 -I "$here/stablectl.py" check "$rel"
if [ -z "$untested" ]; then
	want="manifest=$(sha256sum "$rel/manifest.json" | cut -d' ' -f1)"
	grep -qxF "$want" "$rel/.tested" 2>/dev/null || { echo "$rel has no container-test PASS for this manifest, run container-test.sh or pass --untested" >&2; exit 1; }
fi
meta=$(mktemp -d)
trap 'rm -rf "$meta"' EXIT
mkdir "$meta/.deploy" "$meta/live"
remote current | tar --no-same-owner --no-same-permissions -xf - -C "$meta/live" core.db extra.db multilib.db 2>/dev/null || true
if [ -s "$meta/live/core.db" ]; then
	allow=()
	for b in ${STABLE_ALLOW_DOWNGRADE:-}; do allow+=(--allow-downgrade "$b"); done
	python3 -I "$here/stablectl.py" check "$rel" --prev "$meta/live" "${allow[@]}" || { echo "$id would take packages backwards from what $host serves now, set STABLE_ALLOW_DOWNGRADE to the pkgbases that may go back" >&2; exit 1; }
fi
(cd "$rel" && find . -maxdepth 1 -type f ! -name '.*' -printf '%P\n' | sort | xargs sha256sum) >"$meta/.deploy/SHA256SUMS"
cp "$here/fiordland-stable.caddy" "$meta/.deploy/"
tar -C "$rel" --exclude='./.*' -cf - . -C "$meta" .deploy | remote upload "$id"
remote install "$id"
ln -sfn "$rel" "$(dirname "$rel")/deployed"

if [ -n "${STABLE_NO_VERIFY:-}" ]; then exit 0; fi
for _ in 1 2 3; do
	if check_live "$rel"; then echo "verified: $url serves $id"; exit 0; fi
	sleep 5
done
echo "$url does not serve $id, check Caddy and any CDN cache, or roll back with: deploy.sh --rollback" >&2
exit 3
