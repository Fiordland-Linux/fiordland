#!/usr/bin/env bash
set -euo pipefail

host=${STABLE_HOST:-main}
ssh=(ssh "$host")
url=${STABLE_URL:-https://fiordlandlinux.org/stable}
here=$(dirname "$(readlink -f "$0")")

usage() {
	echo "usage: deploy.sh RELEASE_DIR | --rollback | --status" >&2
	exit 2
}

remote() {
	local b64
	b64=$(printf '%s\n' "$script" | base64 -w0)
	"${ssh[@]}" "bash -c \"\$(echo $b64 | base64 -d)\" remote $*"
}

script=$(cat <<'REMOTE'
set -euo pipefail
root=${STABLE_ROOT:-/srv/fiordland/stable}
caddyfile=${STABLE_CADDY:-/etc/caddy/fiordland-stable.caddy}
mode=$1
id=${2:-}
mkdir -p "$root"
cd "$root"

stamp() {
	touch "releases/$1"/*.db "releases/$1"/*.files "releases/$1"/*.tar.gz "releases/$1/date" "releases/$1/manifest.json"
	for s in "releases/$1"/*.sig; do
		if [ -e "$s" ]; then touch "$s"; fi
	done
}

point() {
	ln -sfn "releases/$2" "$1.new"
	mv -T "$1.new" "$1"
}

reload() {
	caddy validate --config /etc/caddy/Caddyfile >/dev/null 2>&1 && systemctl reload caddy
}

case $mode in
status)
	echo "current: $(readlink current 2>/dev/null || echo none)"
	echo "previous: $(readlink previous 2>/dev/null || echo none)"
	ls -1 releases 2>/dev/null | grep -v '^\.' || true
	;;
install)
	inc="releases/.incoming-$id"
	[ ! -e "releases/$id" ] || { echo "releases/$id already exists"; rm -rf "$inc"; exit 1; }
	(cd "$inc" && sha256sum --quiet -c .deploy/SHA256SUMS) || { echo "checksum mismatch, upload discarded"; rm -rf "$inc"; exit 1; }
	newcaddy="$inc/.deploy/fiordland-stable.caddy"
	mkdir -p .staging
	mv "$newcaddy" ".staging/caddy-$id"
	rm -rf "$inc/.deploy"
	mv "$inc" "releases/$id"
	stamp "$id"
	prev=$(readlink current 2>/dev/null | sed 's|^releases/||' || true)
	oldprev=$(readlink previous 2>/dev/null | sed 's|^releases/||' || true)
	point current "$id"
	if [ -n "$prev" ]; then point previous "$prev"; fi
	if ! cmp -s ".staging/caddy-$id" "$caddyfile"; then
		if [ -f "$caddyfile" ]; then cp -a "$caddyfile" "$caddyfile.prev"; fi
		cp ".staging/caddy-$id" "$caddyfile.new"
		mv "$caddyfile.new" "$caddyfile"
		if ! reload; then
			if [ -f "$caddyfile.prev" ]; then mv "$caddyfile.prev" "$caddyfile"; fi
			if [ -n "$prev" ]; then point current "$prev"; fi
			if [ -n "$oldprev" ]; then point previous "$oldprev"; fi
			systemctl reload caddy || true
			echo "caddy rejected the new config, kept ${prev:-the old setup}"
			exit 1
		fi
		echo "caddy config updated"
	fi
	rm -f ".staging/caddy-$id"
	keep=$( (readlink current; readlink previous) 2>/dev/null | sed 's|^releases/||' || true)
	ls -1t releases | grep -v '^\.' | tail -n +7 | while read -r old; do
		grep -qxF "$old" <<<"$keep" || rm -rf "releases/${old:?}"
	done
	echo "stable: ${prev:-none} -> $id"
	;;
rollback)
	cur=$(readlink current | sed 's|^releases/||')
	prev=$(readlink previous 2>/dev/null | sed 's|^releases/||' || true)
	[ -n "$prev" ] && [ -d "releases/$prev" ] || { echo "no previous release to go back to"; exit 1; }
	stamp "$prev"
	point current "$prev"
	point previous "$cur"
	echo "stable: $cur -> $prev (rolled back)"
	;;
upload)
	mkdir -p releases
	rm -rf "releases/.incoming-$id"
	mkdir "releases/.incoming-$id"
	tar -xf - -C "releases/.incoming-$id"
	;;
esac
REMOTE
)

[ $# -eq 1 ] || usage
case $1 in
--status) remote status; exit ;;
--rollback) remote rollback; exit ;;
-*) usage ;;
esac

rel=$(readlink -f "$1")
id=$(basename "$rel")
[[ $id =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]] || { echo "release dir name must be [A-Za-z0-9._+-]" >&2; exit 2; }
python3 -I "$here/stablectl.py" check "$rel"
meta=$(mktemp -d)
trap 'rm -rf "$meta"' EXIT
mkdir "$meta/.deploy"
(cd "$rel" && find . -maxdepth 1 -type f ! -name '.*' -printf '%P\n' | sort | xargs sha256sum) >"$meta/.deploy/SHA256SUMS"
cp "$here/fiordland-stable.caddy" "$meta/.deploy/"
tar -C "$rel" --exclude='./.*' -cf - . -C "$meta" .deploy | remote upload "$id"
remote install "$id"
ln -sfn "$rel" "$(dirname "$rel")/deployed"

want=$(sha256sum "$rel/core.db" | cut -d' ' -f1)
if command -v curl >/dev/null && [ -z "${STABLE_NO_VERIFY:-}" ]; then
	got=$(curl -fsS "$url/core/os/x86_64/core.db" | sha256sum | cut -d' ' -f1) || got=unreachable
	if [ "$got" = "$want" ]; then echo "verified: $url serves $id"; else echo "warning: $url core.db is $got, expected $want" >&2; exit 1; fi
fi
