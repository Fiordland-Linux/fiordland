#!/usr/bin/env bash
set -euo pipefail

usage() {
	echo "usage: $0 RELEASE_DIR WORK_DIR [--from YYYY/MM/DD] [--sign-home GNUPGHOME --sign-key KEYID] [--packages 'pkg ...'] [--port N] [--caddy IMAGE]" >&2
	exit 2
}

[ $# -ge 2 ] || usage
release=$(realpath "$1")
work=$(realpath -m "$2")
shift 2
sign_home=""
sign_key=""
port=8744
from=""
caddy=""
packages="base linux firefox nss gnutls openssh sudo podman runc nvidia-open nvidia-utils ffmpeg mpv nginx nginx-mod-brotli poppler-glib imagemagick"
image=${STABLE_TEST_IMAGE:-docker.io/library/archlinux:latest}
while [ $# -gt 0 ]; do
	case $1 in
	--sign-home) sign_home=$(realpath "$2"); shift 2 ;;
	--sign-key) sign_key=$2; shift 2 ;;
	--packages) packages=$2; shift 2 ;;
	--port) port=$2; shift 2 ;;
	--from) from=$2; shift 2 ;;
	--caddy) caddy=$2; shift 2 ;;
	*) usage ;;
	esac
done

here=$(dirname "$(realpath "$0")")
[ -f "$release/manifest.json" ] || { echo "no manifest.json in $release" >&2; exit 1; }
mkdir -p "$work/pkg" "$work/run"
run=$(mktemp -d "$work/run/XXXXXX")
cp -a "$release" "$run/rel"
mkdir "$run/t"

python3 -I - "$release/manifest.json" "$run/t/expect" "$run/t/base" <<'EOF'
import json, sys
m = json.load(open(sys.argv[1]))
with open(sys.argv[2], "w") as f:
    for n, p in sorted(m["packages"].items()):
        f.write(f"{n} {p['version']}\n")
open(sys.argv[3], "w").write(m["base"] + "\n")
EOF
if [ -n "$from" ]; then
	[[ $from =~ ^[0-9]{4}/[0-9]{2}/[0-9]{2}$ ]] || usage
	echo "$from" >"$run/t/base"
fi

if [ -n "$sign_key" ]; then
	[ -n "$sign_home" ] || usage
	cp -a "$release" "$run/signed"
	for f in "$run"/signed/*.db "$run"/signed/*.files "$run"/signed/*.tar.gz; do
		GNUPGHOME=$sign_home gpg --batch --yes --local-user "$sign_key" --detach-sign --no-armor -o "$f.sig" "$f"
	done
	GNUPGHOME=$sign_home gpg --batch --export --armor "$sign_key" >"$run/t/key.asc"
	echo "$sign_key" >"$run/t/keyid"
fi

cat >"$run/t/inner.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
port=$1
packages=$2
base=$(cat /t/base)
step() { printf '\n=== %s\n' "$*"; }
retry() {
	local i
	for i in 1 2 3; do
		"$@" && return 0
		echo "attempt $i of: $* failed" >&2
	done
	return 1
}
setserver() {
	printf 'Server = %s\n' "$1" >/etc/pacman.d/mirrorlist
}

sed -i -e '/^NoExtract/d' -e 's/^#\?ParallelDownloads.*/ParallelDownloads = 3/' /etc/pacman.conf
sed -i -e '/^\[options\]/a DisableSandbox' /etc/pacman.conf

step "install at snapshot $base"
setserver "https://archive.archlinux.org/repos/$base/\$repo/os/\$arch"
pacman-key --init >/dev/null 2>&1
pacman-key --populate archlinux >/dev/null 2>&1
retry pacman -Syyuu --noconfirm >/tmp/s1.log 2>&1 || { tail -40 /tmp/s1.log; exit 1; }
retry pacman -S --needed --noconfirm $packages >/tmp/s2.log 2>&1 || { tail -40 /tmp/s2.log; exit 1; }
mapfile -t extracted < <(pacman -Qq | while read -r p; do pacman -Qkq "$p" >/dev/null 2>&1 || echo "$p"; done)
if [ "${#extracted[@]}" -gt 0 ]; then retry pacman -S --noconfirm "${extracted[@]}" >/tmp/s2b.log 2>&1 || { tail -40 /tmp/s2b.log; exit 1; }; fi
pacman -Q firefox linux nss gnutls nvidia-utils 2>/dev/null || true

step "upgrade to overlaid stable"
setserver "http://127.0.0.1:$port/stable/\$repo/os/\$arch"
retry pacman -Syu --noconfirm >/tmp/s3.log 2>&1 || { tail -60 /tmp/s3.log; exit 1; }
echo "upgraded: $(grep -cE '\) upgrading ' /tmp/s3.log || true), installed: $(grep -cE '\) installing ' /tmp/s3.log || true), removed: $(grep -cE '\) removing ' /tmp/s3.log || true)"
grep -E 'downgrading|warning:' /tmp/s3.log || true

fail=0
step "pacman -Qu"
if pacman -Qu; then echo "FAIL: upgrades still pending"; fail=1; else echo "ok: nothing pending"; fi

step "pacman -Dk"
if pacman -Dk; then :; else echo "FAIL: pacman -Dk"; fail=1; fi

step "pacman -Qk"
pacman -Qk 2>&1 | grep -v ' 0 missing files$' >/tmp/qk.log || true
if [ -s /tmp/qk.log ]; then cat /tmp/qk.log; echo "FAIL: pacman -Qk"; fail=1; else echo "ok: $(pacman -Qq | wc -l) packages, 0 missing files"; fi

step "overlay versions"
n=0
while read -r name ver; do
	have=$(pacman -Q "$name" 2>/dev/null | cut -d' ' -f2) || continue
	n=$((n + 1))
	if [ "$have" != "$ver" ]; then echo "FAIL: $name $have, overlay has $ver"; fail=1; fi
done </t/expect
echo "checked $n installed overlay packages"
pacman -Q firefox linux nss gnutls nvidia-open nvidia-utils openssh sudo podman runc ffmpeg mpv nginx nginx-mod-brotli poppler imagemagick libjxl libplacebo 2>/dev/null || true

step "ldd"
: >/tmp/elf
pacman -Qlq | grep -E '^/usr/(bin|lib|lib32)/' | while read -r f; do
	[ -f "$f" ] && [ ! -L "$f" ] || continue
	[ "$(head -c4 "$f" 2>/dev/null | od -An -c | tr -d ' ')" = '177ELF' ] && echo "$f"
done | sort -u >/tmp/elf
total=$(wc -l </tmp/elf)
: >/tmp/ldd.bad
while read -r f; do
	out=$(ldd "$f" 2>&1) || continue
	if grep -qE 'not found' <<<"$out"; then
		printf '%s\n%s\n' "$f" "$(grep -E 'not found' <<<"$out")" >>/tmp/ldd.bad
	fi
done </tmp/elf
: >/tmp/lddr.bad
while read -r f; do
	case $f in /usr/bin/*) ;; *) continue ;; esac
	out=$(ldd -r "$f" 2>&1) || continue
	if grep -qE 'undefined symbol|not found' <<<"$out"; then
		printf '%s\n%s\n' "$f" "$(grep -E 'undefined symbol|not found' <<<"$out" | head -5)" >>/tmp/lddr.bad
	fi
done </tmp/elf
echo "elf files: $total"
if [ -s /tmp/ldd.bad ]; then head -60 /tmp/ldd.bad; echo "FAIL: ldd"; fail=1; else echo "ok: ldd clean"; fi
if [ -s /tmp/lddr.bad ]; then head -60 /tmp/lddr.bad; echo "FAIL: ldd -r on /usr/bin"; fail=1; else echo "ok: ldd -r clean on /usr/bin"; fi

if [ -f /t/key.asc ]; then
	step "signed dbs"
	pacman-key --add /t/key.asc >/dev/null 2>&1
	pacman-key --lsign-key "$(cat /t/keyid)" >/dev/null 2>&1
	sed -i -e 's/^SigLevel.*/SigLevel = Required DatabaseRequired/' /etc/pacman.conf
	setserver "http://127.0.0.1:$((port + 1))/stable/\$repo/os/\$arch"
	if pacman -Syy >/tmp/s4.log 2>&1; then echo "ok: signed dbs verify"; else cat /tmp/s4.log; echo "FAIL: signed dbs"; fail=1; fi
	setserver "http://127.0.0.1:$port/stable/\$repo/os/\$arch"
	if pacman -Syy >/tmp/s5.log 2>&1; then echo "FAIL: unsigned dbs accepted under DatabaseRequired"; fail=1; else echo "ok: unsigned dbs rejected"; fi
	sed -i -e 's/^SigLevel.*/SigLevel = Required DatabaseOptional/' /etc/pacman.conf
fi

step "result"
if [ "$fail" = 0 ]; then echo PASS; else echo FAIL; exit 1; fi
EOF

pids=()
names=()
trap 'kill "${pids[@]}" 2>/dev/null || true; [ "${#names[@]}" -eq 0 ] || podman rm -f "${names[@]}" >/dev/null 2>&1 || true' EXIT
serve() {
	if [ -n "$caddy" ]; then
		local name
		name="stable-test-$(basename "$run")-$2"
		printf '{\n\tadmin off\n\tauto_https off\n}\n:%s {\n\timport /etc/caddy/fiordland-stable.caddy\n\thandle /stable/* {\n\t\trespond 404\n\t}\n}\n' "$2" >"$run/Caddyfile-$2"
		podman run -d --rm --name "$name" --network=host \
			-v "$run/Caddyfile-$2:/etc/caddy/Caddyfile:ro" \
			-v "$here/fiordland-stable.caddy:/etc/caddy/fiordland-stable.caddy:ro" \
			-v "$1:/srv/fiordland/stable/current:ro" "$caddy" >/dev/null
		names+=("$name")
	else
		python3 -I "$here/serve.py" "$1" --port "$2" 2>"$run/serve-$2.log" &
		pids+=($!)
	fi
}
serve "$run/rel" "$port"
if [ -n "$sign_key" ]; then serve "$run/signed" $((port + 1)); fi
for _ in $(seq 30); do
	curl -fsS "http://127.0.0.1:$port/stable/date" >/dev/null 2>&1 && break
	sleep 1
done

nice podman run --rm --network=host --cpus=3 --memory=4g \
	-v "$work/pkg:/var/cache/pacman/pkg" \
	-v "$run/t:/t:ro" \
	"$image" bash /t/inner.sh "$port" "$packages" 2>&1 | tee "$run/log"
status=${PIPESTATUS[0]}
echo "log: $run/log"
exit "$status"
