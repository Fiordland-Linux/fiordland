#!/usr/bin/env bash
set -euo pipefail

usage() {
	echo "usage: $0 RELEASE_DIR WORK_DIR [--from YYYY/MM/DD | --prev-release DIR] [--sign-home GNUPGHOME --sign-key KEYID] [--packages 'pkg ...'] [--port N] [--caddy IMAGE | --no-caddy] [--no-boot] [--no-fresh]" >&2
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
prev_release=""
caddy=${STABLE_TEST_CADDY:-docker.io/library/caddy@sha256:fc9cbc100585871d18d4e451cca7021785c90a7006087427ae5ceb3e4efe6424}
boot=1
fresh=1
packages="base linux firefox nss gnutls openssh sudo podman runc nvidia-open nvidia-utils ffmpeg mpv nginx nginx-mod-brotli poppler-glib imagemagick"
image=${STABLE_TEST_IMAGE:-docker.io/library/archlinux@sha256:bddb91b7a73f31ed6be307fc8ec75e5dd59ff8ccf6c5a1bbb8205f14702c6b4a}
while [ $# -gt 0 ]; do
	case $1 in
	--sign-home) sign_home=$(realpath "$2"); shift 2 ;;
	--sign-key) sign_key=$2; shift 2 ;;
	--packages) packages=$2; shift 2 ;;
	--port) port=$2; shift 2 ;;
	--from) from=$2; shift 2 ;;
	--prev-release) prev_release=$(realpath "$2"); shift 2 ;;
	--caddy) caddy=$2; shift 2 ;;
	--no-caddy) caddy=""; shift ;;
	--no-boot) boot=""; shift ;;
	--no-fresh) fresh=""; shift ;;
	*) usage ;;
	esac
done
[ -z "$from" ] || [ -z "$prev_release" ] || usage

here=$(dirname "$(realpath "$0")")
[ -f "$release/manifest.json" ] || { echo "no manifest.json in $release" >&2; exit 1; }
rm -f "$release/.tested"
mkdir -p "$work/pkg" "$work/run"
run=$(mktemp -d "$work/run/XXXXXX")
id=$(basename "$run" | tr '[:upper:]' '[:lower:]')
mkdir "$run/t" "$run/out"

layout() {
	mkdir -p "$run/srv-$1/releases"
	cp -a "$2" "$run/srv-$1/releases/r"
	find "$run/srv-$1/releases/r" -exec touch -d "$3" {} +
	ln -s releases/r "$run/srv-$1/current"
}
layout new "$release" now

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
start="archive snapshot $(cat "$run/t/base")"
if [ -n "$prev_release" ]; then
	[ -f "$prev_release/manifest.json" ] || { echo "no manifest.json in $prev_release" >&2; exit 1; }
	layout prev "$prev_release" "1 day ago"
	echo "http://127.0.0.1:$((port + 2))/stable/\$repo/os/\$arch" >"$run/t/start"
	start="release $(basename "$prev_release")"
fi

if [ -n "$sign_key" ]; then
	[ -n "$sign_home" ] || usage
	layout signed "$release" now
	for f in "$run"/srv-signed/releases/r/*.db "$run"/srv-signed/releases/r/*.files "$run"/srv-signed/releases/r/*.tar.gz; do
		GNUPGHOME=$sign_home gpg --batch --yes --local-user "$sign_key" --detach-sign --no-armor -o "$f.sig" "$f"
	done
	GNUPGHOME=$sign_home gpg --batch --export --armor "$sign_key" >"$run/t/key.asc"
	echo "$sign_key" >"$run/t/keyid"
fi

cat >"$run/t/inner.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
mode=$1
port=$2
packages=${3:-}
trap 'cp /tmp/*.log /tmp/*.tsv /var/log/pacman.log /out/ 2>/dev/null || true' EXIT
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
release="http://127.0.0.1:$port/stable/\$repo/os/\$arch"

prepare() {
	sed -i -e '/^NoExtract/d' -e 's/^#\?ParallelDownloads.*/ParallelDownloads = 3/' /etc/pacman.conf
	sed -i -e '/^\[options\]/a DisableSandbox' /etc/pacman.conf
	pacman-key --init >/dev/null 2>&1
	pacman-key --populate archlinux >/dev/null 2>&1
}

install_set() {
	retry pacman -Syyuu --noconfirm >/tmp/s1.log 2>&1 || { tail -40 /tmp/s1.log; exit 1; }
	retry pacman -S --needed --noconfirm $packages >/tmp/s2.log 2>&1 || { tail -40 /tmp/s2.log; exit 1; }
	mapfile -t extracted < <(pacman -Qq | while read -r p; do pacman -Qkq "$p" >/dev/null 2>&1 || echo "$p"; done)
	if [ "${#extracted[@]}" -gt 0 ]; then retry pacman -S --noconfirm "${extracted[@]}" >/tmp/s2b.log 2>&1 || { tail -40 /tmp/s2b.log; exit 1; }; fi
}

bootable() {
	echo stabletest >/etc/hostname
	echo LANG=C.UTF-8 >/etc/locale.conf
	ln -sf /usr/share/zoneinfo/UTC /etc/localtime
	systemd-machine-id-setup >/dev/null 2>&1 || true
	local u
	for u in sshd.service nginx.service podman.socket; do
		if [ -e "/usr/lib/systemd/system/$u" ]; then systemctl enable "$u" >/dev/null 2>&1; fi
	done
}

symbols() {
	pacman -Qlq | grep -E '^/usr/(bin|lib|lib32)/' | sort -u | while read -r f; do
		[ -f "$f" ] && [ ! -L "$f" ] || continue
		if [ "$(head -c4 "$f" 2>/dev/null | od -An -c | tr -d ' ')" = '177ELF' ]; then echo "$f"; fi
	done >/tmp/elf.list
	rm -rf /tmp/sym.d && mkdir /tmp/sym.d
	xargs -a /tmp/elf.list -d '\n' -r -P3 -n40 sh -c 'o=$(mktemp /tmp/sym.d/XXXXXX); for f; do ldd -r "$f" 2>&1 | sed -n -e "s/^[[:space:]]*undefined symbol: \([^[:space:]]*\).*/U\t\1/p" -e "s/^[[:space:]]*\([^[:space:]]*\) => not found.*/N\t\1/p" -e "s/^.*: version \([^[:space:]]*\) not found (required by \([^)]*\)).*/V\t\1 \2/p" | sed "s|^|$f\t|"; done >"$o"' sh
	cat /tmp/sym.d/* 2>/dev/null | awk -F'\t' '!($2 == "U" && $1 ~ /^\/usr\/lib\/python3[^\/]*\/.*\.so$/ && $3 ~ /^_?Py/)' | sort -u >"$1"
	echo "$(wc -l </tmp/elf.list) elf files, $(wc -l <"$1") unresolved entries"
}

normalize() {
	awk -F'\t' -v OFS='\t' '{ gsub(/[0-9]+([.][0-9]+)+/, "VER", $1); if ($2 == "V") { n = index($3, " "); p = substr($3, n + 1); gsub(/[0-9]+([.][0-9]+)+/, "VER", p); $3 = substr($3, 1, n) p } print }' "$1" | sort -u
}

checks() {
	fail=0
	step "pacman -Qu"
	if pacman -Qu; then echo "FAIL: upgrades still pending"; fail=1; else echo "ok: nothing pending"; fi

	step "pacman -Dk"
	if pacman -Dk; then :; else echo "FAIL: pacman -Dk"; fail=1; fi

	step "pacman -Qk"
	pacman -Qk 2>&1 | grep -v ' 0 missing files$' >/tmp/qk.log || true
	if [ -s /tmp/qk.log ]; then cat /tmp/qk.log; echo "FAIL: pacman -Qk"; fail=1; else echo "ok: $(pacman -Qq | wc -l) packages, 0 missing files"; fi

	step "overlay versions"
	local n=0 name ver have
	while read -r name ver; do
		have=$(pacman -Q "$name" 2>/dev/null | cut -d' ' -f2) || continue
		n=$((n + 1))
		if [ "$have" != "$ver" ]; then echo "FAIL: $name $have, overlay has $ver"; fail=1; fi
	done </t/expect
	echo "checked $n installed overlay packages"
	pacman -Q linux firefox nss gnutls openssh sudo nvidia-utils ffmpeg glib2 zstd 2>/dev/null || true

	step "ldd -r over every installed ELF file, against the starting install"
	symbols /tmp/after.tsv
	normalize /t/before.tsv >/tmp/before.norm
	normalize /tmp/after.tsv >/tmp/after.norm
	cut -f2,3 /tmp/before.norm | sort -u >/tmp/before.keys
	awk -F'\t' 'NR==FNR { seen[$1 "\t" $2] = 1; next } !(($2 "\t" $3) in seen) || $2 != "U"' /tmp/before.keys /tmp/after.norm | sort -u >/tmp/new.tsv
	comm -13 /tmp/before.norm /tmp/new.tsv >/tmp/lddr.bad.tsv
	if [ -s /tmp/lddr.bad.tsv ]; then head -60 /tmp/lddr.bad.tsv; echo "FAIL: $(wc -l </tmp/lddr.bad.tsv) new unresolved symbols or libraries"; fail=1; else echo "ok: no new unresolved symbols or libraries"; fi
}

case $mode in
install)
	prepare
	start=$(cat /t/start 2>/dev/null || echo "https://archive.archlinux.org/repos/$(cat /t/base)/\$repo/os/\$arch")
	step "install from $start"
	setserver "$start"
	install_set
	bootable
	pacman -Q linux firefox nss gnutls openssh sudo nvidia-utils ffmpeg glib2 zstd 2>/dev/null || true
	step "ldd -r baseline"
	symbols /tmp/before.tsv
	;;
upgrade)
	step "upgrade to the release"
	setserver "$release"
	mark=$(wc -l </var/log/pacman.log)
	retry pacman -Syu --noconfirm >/tmp/s3.log 2>&1 || { tail -60 /tmp/s3.log; exit 1; }
	tail -n +"$((mark + 1))" /var/log/pacman.log >/tmp/s3.alpm.log
	count() { grep -c "\[ALPM\] $1 " /tmp/s3.alpm.log || true; }
	echo "upgraded: $(count upgraded), installed: $(count installed), removed: $(count removed), downgraded: $(count downgraded)"
	grep -E 'downgrading|warning:' /tmp/s3.log || true
	checks
	if [ -f /t/key.asc ]; then
		step "signed dbs"
		pacman-key --add /t/key.asc >/dev/null 2>&1
		pacman-key --lsign-key "$(cat /t/keyid)" >/dev/null 2>&1
		sed -i -e 's/^SigLevel.*/SigLevel = Required DatabaseRequired/' /etc/pacman.conf
		setserver "http://127.0.0.1:$((port + 1))/stable/\$repo/os/\$arch"
		if pacman -Syy >/tmp/s4.log 2>&1; then echo "ok: signed dbs verify"; else cat /tmp/s4.log; echo "FAIL: signed dbs"; fail=1; fi
		setserver "$release"
		if pacman -Syy >/tmp/s5.log 2>&1; then echo "FAIL: unsigned dbs accepted under DatabaseRequired"; fail=1; else echo "ok: unsigned dbs rejected"; fi
		sed -i -e 's/^SigLevel.*/SigLevel = Required DatabaseOptional/' /etc/pacman.conf
		setserver "$release"
		pacman -Syy >/dev/null 2>&1 || true
	fi
	step "upgrade result"
	if [ "$fail" = 0 ]; then echo PASS; else echo FAIL; exit 1; fi
	;;
fresh)
	prepare
	step "fresh install from the release"
	setserver "$release"
	install_set
	checks
	step "fresh install result"
	if [ "$fail" = 0 ]; then echo PASS; else echo FAIL; exit 1; fi
	;;
esac
EOF

pids=()
trap '[ "${#pids[@]}" -eq 0 ] || kill "${pids[@]}" 2>/dev/null; rm -rf "$run"/srv-*; podman ps -aq --filter "name=^st-$id-" | xargs -r podman rm -f -t 2 >/dev/null 2>&1; podman images -q --filter "reference=localhost/st-$id-*" | xargs -r podman rmi -f >/dev/null 2>&1; true' EXIT

serve() {
	if [ -n "$caddy" ]; then
		local name="st-$id-caddy-$2"
		printf '{\n\tadmin off\n\tauto_https off\n}\n:%s {\n\tbind 127.0.0.1\n\timport /etc/caddy/fiordland-stable.caddy\n\thandle /stable/* {\n\t\trespond 404\n\t}\n}\n' "$2" >"$run/Caddyfile-$2"
		podman run -d --rm --name "$name" --network=host \
			-v "$run/Caddyfile-$2:/etc/caddy/Caddyfile:ro" \
			-v "$here/fiordland-stable.caddy:/etc/caddy/fiordland-stable.caddy:ro" \
			-v "$1:/srv/fiordland/stable:ro" "$caddy" >/dev/null
	else
		python3 -I "$here/serve.py" "$1/current" --port "$2" 2>"$run/serve-$2.log" &
		pids+=($!)
	fi
	local _
	for _ in $(seq 30); do
		curl -fsS "http://127.0.0.1:$2/stable/date" >/dev/null 2>&1 && return 0
		sleep 1
	done
	echo "server on port $2 never came up" >&2
	return 1
}

routes() {
	local u="http://127.0.0.1:$port/stable" f got want loc
	for f in core.db extra.db multilib.db core.files extra.files.tar.gz; do
		got=$(curl -fsS "$u/${f%%.*}/os/x86_64/$f" | sha256sum | cut -d' ' -f1)
		want=$(sha256sum "$release/$f" | cut -d' ' -f1)
		[ "$got" = "$want" ] || { echo "FAIL: $f served $got, release has $want"; return 1; }
	done
	[ "$(curl -fsS "$u/date")" = "$(cat "$release/date")" ] || { echo "FAIL: /stable/date"; return 1; }
	curl -fsS "$u/manifest.json" | cmp -s - "$release/manifest.json" || { echo "FAIL: /stable/manifest.json"; return 1; }
	curl -fsSI "$u/core/os/x86_64/core.db" | tr -d '\r' | grep -qix 'cache-control: no-cache' || { echo "FAIL: core.db is cacheable"; return 1; }
	loc=$(curl -sS -o /dev/null -w '%{http_code} %{redirect_url}' "$u/core/os/x86_64/linux-7.3.6.arch1-1-x86_64.pkg.tar.zst")
	[ "$loc" = "302 https://archive.archlinux.org/packages/l/linux/linux-7.3.6.arch1-1-x86_64.pkg.tar.zst" ] || { echo "FAIL: package redirect: $loc"; return 1; }
	for f in core/os/x86_64/manifest.json core/os/x86_64/../../../etc/passwd other extra/os/x86_64/Bad-1-1-x86_64.pkg.tar.zst; do
		got=$(curl -sS -o /dev/null -w '%{http_code}' --path-as-is "$u/$f")
		[ "$got" = 404 ] || { echo "FAIL: $u/$f gave $got"; return 1; }
	done
	echo "ok: routes serve the release, no-cache on dbs, packages redirect, the rest 404"
}

container() {
	local name="st-$id-$1" img=$2 status
	shift 2
	mkdir -p "$run/out/$name"
	set +e
	nice podman run --name "$name" --network=host --cpus=3 --memory=4g \
		-v "$work/pkg:/var/cache/pacman/pkg" \
		-v "$run/t:/t:ro" \
		-v "$run/out/$name:/out" \
		"$img" bash /t/inner.sh "$@" 2>&1 | tee -a "$run/log"
	status=${PIPESTATUS[0]}
	set -e
	return "$status"
}

snapshot() {
	local img="localhost/st-$id-$2"
	podman commit -q "st-$id-$1" "$img" >/dev/null
	podman rm -f "st-$id-$1" >/dev/null
	echo "$img"
}

boot_state() {
	local img=$1 tag=$2 name="st-$id-boot-$2" state="" _
	podman run -d --name "$name" --systemd=always --network=none --cpus=2 --memory=2g "$img" /usr/lib/systemd/systemd >/dev/null
	for _ in $(seq 90); do
		state=$(podman exec "$name" systemctl is-system-running 2>/dev/null) || true
		case $state in running | degraded) break ;; esac
		sleep 2
	done
	podman exec "$name" systemctl list-units --failed --plain --no-legend 2>/dev/null | awk '{print $1}' | sort >"$run/out/failed.$tag"
	podman exec "$name" systemctl list-units --type=service,socket --state=active --plain --no-legend 2>/dev/null | awk '{print $1}' | sort >"$run/out/active.$tag"
	podman rm -f -t 3 "$name" >/dev/null 2>&1 || true
	echo "$tag boot: ${state:-no answer}, $(wc -l <"$run/out/active.$tag") active units, failed: $(tr '\n' ' ' <"$run/out/failed.$tag")"
	case $state in running | degraded) return 0 ;; *) return 1 ;; esac
}

result=0
note() { printf '\n=== %s\n' "$*" | tee -a "$run/log"; }

serve "$run/srv-new" "$port"
if [ -n "$sign_key" ]; then serve "$run/srv-signed" $((port + 1)); fi
if [ -n "$prev_release" ]; then serve "$run/srv-prev" $((port + 2)); fi
if [ -n "$caddy" ]; then
	note "caddy $(podman run --rm "$caddy" caddy version | cut -d' ' -f1) with fiordland-stable.caddy"
	if ! podman run --rm -v "$run/Caddyfile-$port:/etc/caddy/Caddyfile:ro" -v "$here/fiordland-stable.caddy:/etc/caddy/fiordland-stable.caddy:ro" "$caddy" caddy validate --config /etc/caddy/Caddyfile >"$run/validate.log" 2>&1; then
		cat "$run/validate.log"
		result=1
	fi
	tail -1 "$run/validate.log" | tee -a "$run/log"
fi
if ! routes 2>&1 | tee -a "$run/log"; then result=1; fi

note "start: $start, image $image"
container a "$image" install "$port" "$packages"
cp "$run/out/st-$id-a/before.tsv" "$run/t/before.tsv"
base_img=$(snapshot a base)

if [ -n "$boot" ]; then
	note "boot the starting install"
	if ! boot_state "$base_img" before 2>&1 | tee -a "$run/log"; then result=1; fi
fi

if container b "$base_img" upgrade "$port"; then :; else result=1; fi

if [ -n "$boot" ] && [ "$result" = 0 ]; then
	upg_img=$(snapshot b upgraded)
	note "boot after the upgrade"
	if boot_state "$upg_img" after 2>&1 | tee -a "$run/log"; then
		comm -13 "$run/out/failed.before" "$run/out/failed.after" >"$run/out/failed.new"
		comm -23 "$run/out/active.before" "$run/out/active.after" >"$run/out/active.lost"
		if [ -s "$run/out/failed.new" ] || [ -s "$run/out/active.lost" ]; then
			echo "FAIL: units failing only after the upgrade: $(tr '\n' ' ' <"$run/out/failed.new")" | tee -a "$run/log"
			echo "FAIL: units no longer active: $(tr '\n' ' ' <"$run/out/active.lost")" | tee -a "$run/log"
			result=1
		else
			echo "ok: no unit failed or stopped that was fine before the upgrade" | tee -a "$run/log"
		fi
	else
		result=1
	fi
fi

if [ -n "$fresh" ]; then
	if container c "$image" fresh "$port" "$packages"; then :; else result=1; fi
fi

note "result"
if [ "$result" = 0 ]; then
	{
		echo "manifest=$(sha256sum "$release/manifest.json" | cut -d' ' -f1)"
		echo "image=$image"
		echo "start=$start"
		echo "caddy=${caddy:-serve.py}"
		echo "boot=${boot:+yes}"
		echo "fresh=${fresh:+yes}"
		echo "date=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
		echo "log=$run/log"
	} >"$release/.tested"
	echo "PASS, wrote $release/.tested" | tee -a "$run/log"
else
	echo "FAIL" | tee -a "$run/log"
fi
echo "log: $run/log"
exit "$result"
