#!/bin/bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=$here/rootfs/usr/local/bin/fiordland-selkies
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
fail() { echo "FAIL: $*" >&2; exit 1; }

for tool in stat getent groupadd usermod chown; do
  cat > "$T/bin/$tool" <<SHIM
#!/bin/bash
echo "$tool \$*" >> "$T/calls"
case "$tool" in
  stat) echo "\${FAKE_GID:-4242}" ;;
  getent) exit 2 ;;
esac
SHIM
  chmod +x "$T/bin/$tool"
done
cat > "$T/bin/openssl" <<SHIM
#!/bin/bash
echo "umask \$(umask)" >> "$T/calls"
while [ \$# -gt 0 ]; do
  case "\$1" in
    -keyout) key=\$2; shift ;;
    -out) cert=\$2; shift ;;
  esac
  shift
done
echo "key \$RANDOM\$RANDOM" > "\$key"
echo "cert \$RANDOM\$RANDOM" > "\$cert"
SHIM
chmod +x "$T/bin/openssl"
export PATH="$T/bin:$PATH"

run_fn() {
  bash -c 'set -euo pipefail; source "$1"; shift; "$@"' _ "$script" "$@"
}

out=$(PASSWORD="" FIORDLAND_PROXY_AUTH=0 bash -c 'source "$1"; password=; require_auth' _ "$script" 2>&1) && fail "no password and no proxy opt-in was accepted"
grep -q "PASSWORD" <<<"$out" || fail "missing explanation: $out"
bash -c 'source "$1"; password=; FIORDLAND_PROXY_AUTH=0; require_auth' _ "$script" 2>/dev/null && fail "empty password accepted"
bash -c 'source "$1"; password=; FIORDLAND_PROXY_AUTH=yes; require_auth' _ "$script" 2>/dev/null && fail "loose proxy opt-in accepted"
bash -c 'source "$1"; password=; FIORDLAND_PROXY_AUTH=1; require_auth' _ "$script" 2>/dev/null || fail "explicit proxy opt-in rejected"
bash -c 'source "$1"; password=secret; FIORDLAND_PROXY_AUTH=0; require_auth' _ "$script" 2>/dev/null || fail "password rejected"
bash -c 'source "$1"; password=$'"'"'a\nb'"'"'; require_auth' _ "$script" 2>/dev/null && fail "multi-line password accepted"

PASSWORD="" FIORDLAND_PROXY_AUTH=0 bash "$script" >/dev/null 2>&1 && fail "script started without a password"
[ ! -e "$T/calls" ] || fail "script touched the system before checking auth: $(cat "$T/calls")"

dev=/dev/null
: > "$T/calls"
bash -c 'set -euo pipefail; source "$1"; user=fiord; gpu_groups "$2"; echo reached' _ "$script" "$dev" | grep -q reached \
  || fail "missing GPU group aborted the script"
grep -q "groupadd -g 4242 gpu4242" "$T/calls" || fail "fallback groupadd not run: $(cat "$T/calls")"
grep -q "usermod -aG gpu4242 fiord" "$T/calls" || fail "user not added to fallback group"

: > "$T/calls"
FAKE_GID=0 bash -c 'set -euo pipefail; source "$1"; user=fiord; gpu_groups "$2"' _ "$script" "$dev"
grep -qE "^(groupadd|usermod)" "$T/calls" && fail "root-owned device should be skipped"

tls=$T/tls
FIORDLAND_TLS_DIR=$tls bash -c 'set -euo pipefail; source "$1"; user=fiord; tls_files; printf "%s\n" "${tls[@]}"' _ "$script" > "$T/env"
[ "$(/usr/bin/stat -c %a "$tls/key.pem")" = 640 ] || fail "key mode is $(/usr/bin/stat -c %a "$tls/key.pem")"
[ "$(/usr/bin/stat -c %a "$tls/cert.pem")" = 644 ] || fail "cert mode is $(/usr/bin/stat -c %a "$tls/cert.pem")"
grep -q "chown root:fiord $tls/key.pem" "$T/calls" || fail "key not given to the service group"
grep -q "umask 0077" "$T/calls" || fail "key generated under a permissive umask"
grep -q "SELKIES_HTTPS_KEY=$tls/key.pem" "$T/env" || fail "tls env missing"
before=$(cat "$tls/key.pem")
FIORDLAND_TLS_DIR=$tls bash -c 'set -euo pipefail; source "$1"; user=fiord; tls_files' _ "$script"
[ "$(cat "$tls/key.pem")" = "$before" ] || fail "key regenerated on every start"

old=$T/old
mkdir -p "$old"
echo "old key" > "$old/key.pem"
echo "old cert" > "$old/cert.pem"
chmod 644 "$old/key.pem" "$old/cert.pem"
FIORDLAND_TLS_DIR=$old bash -c 'set -euo pipefail; source "$1"; user=fiord; tls_files' _ "$script"
grep -q "old key" "$old/key.pem" && fail "world-readable key from an affected image was kept"
[ "$(/usr/bin/stat -c %a "$old/key.pem")" = 640 ] || fail "rotated key mode is $(/usr/bin/stat -c %a "$old/key.pem")"

image=${FIORDLAND_TEST_IMAGE:-localhost/fiordland-xfce:latest}
if command -v podman >/dev/null && podman image exists "$image" 2>/dev/null; then
  cat > "$T/selkies" <<'FAKE'
#!/bin/bash
echo "args: $*"
echo "auth: ${SELKIES_ENABLE_BASIC_AUTH:-} user=${SELKIES_BASIC_AUTH_USER:-} pass=${SELKIES_BASIC_AUTH_PASSWORD:-}"
echo "leak: PASSWORD=${PASSWORD:-} PASSWD=${PASSWD:-}"
echo "key: $(stat -c '%a %U:%G' /etc/fiordland/tls/key.pem 2>/dev/null || echo none)"
echo "locked: $(passwd -S fiord | cut -d' ' -f2)"
FAKE
  chmod 755 "$T/selkies"
  pod() {
    podman run --rm --pull=never -v "$script:/usr/local/bin/fiordland-selkies:ro" -v "$T/selkies:/usr/bin/selkies:ro" \
      --entrypoint /usr/local/bin/fiordland-selkies "$@" "$image"
  }
  if pod >"$T/o1" 2>&1; then fail "container started without PASSWORD: $(cat "$T/o1")"; fi
  grep -q "Set PASSWORD" "$T/o1" || fail "container gave no hint: $(cat "$T/o1")"
  PASSWORD=hunter2 pod -e PASSWORD > "$T/o2" 2>&1 || fail "container with password failed: $(cat "$T/o2")"
  grep -q "auth: true user=fiord pass=hunter2" "$T/o2" || fail "basic auth not enabled: $(cat "$T/o2")"
  grep -q "leak: PASSWORD= PASSWD=" "$T/o2" || fail "password leaked to the session environment"
  grep -q -- "--public" "$T/o2" || fail "unexpected selkies args: $(cat "$T/o2")"
  PASSWORD=hunter2 pod -e PASSWORD -e SELKIES_ENABLE_HTTPS=1 > "$T/o3" 2>&1 || fail "container with https failed: $(cat "$T/o3")"
  grep -q "key: 640 root:fiord" "$T/o3" || fail "tls key permissions: $(cat "$T/o3")"
  pod -e FIORDLAND_PROXY_AUTH=1 > "$T/o4" 2>&1 || fail "proxy auth mode failed: $(cat "$T/o4")"
  grep -q "auth: false" "$T/o4" || fail "proxy mode should disable basic auth"
  grep -q "locked: L" "$T/o4" || fail "desktop account password should be locked in proxy mode: $(cat "$T/o4")"
else
  echo "podman image $image not present, skipping container run" >&2
fi
echo ok
