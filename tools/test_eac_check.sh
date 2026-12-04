#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
gaming=$(mktemp)
sed 's#^SYSROOT=$#SYSROOT=${FIORDLAND_SYSROOT:-}#' "$here/../packages/fiordland-base/files/gaming" > "$gaming"
t=$(mktemp -d)
trap 'rm -rf "$t" "$gaming"' EXIT
fails=0
ok() { echo "ok - $1"; }
fail() { echo "FAIL - $1"; fails=$((fails + 1)); }

build_ready() {
  local r=$1 ef=$1/sys/firmware/efi/efivars
  mkdir -p "$ef" "$r/sys/class/tpm/tpm0/pcr-sha256" "$r/sys/kernel/iommu_groups/0" "$r/sys/kernel/security" "$r/sys/module/module/parameters" "$r/proc/sys/kernel"
  printf '\007\000\000\000\001' > "$ef/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"
  printf '\007\000\000\000\000' > "$ef/SetupMode-8be4df61-93ca-11d2-aa0d-00e098032b8c"
  { printf '\007\000\000\000'; printf 'systemd-boot 258' | iconv -t UTF-16LE; } > "$ef/LoaderInfo-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f"
  { printf '\007\000\000\000'; printf 'xx CachyOS EAC CA xx'; } > "$ef/db-d719b2cb-3d3a-4596-a3bc-dad00e67656f"
  echo 2 > "$r/sys/class/tpm/tpm0/tpm_version_major"
  echo DMA > "$r/sys/kernel/iommu_groups/0/type"
  echo 'none [integrity] confidentiality' > "$r/sys/kernel/security/lockdown"
  echo 'landlock,lockdown,yama,integrity,bpf' > "$r/sys/kernel/security/lsm"
  echo Y > "$r/sys/module/module/parameters/sig_enforce"
  echo 1 > "$r/proc/sys/kernel/kexec_load_disabled"
  echo 7.3.6-1-cachyos-eac > "$r/proc/sys/kernel/osrelease"
}

validate() {
  python3 -I - "$1" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert list(d) == ["ready", "checks", "guide"]
assert d["guide"] == "https://fiordlandlinux.org/fortnite"
ids = [c["id"] for c in d["checks"]]
for need in ("uefi", "secureboot", "tpm", "iommu", "lockdown", "kexec", "kernel"):
    assert need in ids, need
for c in d["checks"]:
    assert list(c) == ["id", "label", "ok", "detail", "fix"]
    assert isinstance(c["ok"], bool)
    assert (c["fix"] == "") == c["ok"]
assert d["ready"] == all(c["ok"] for c in d["checks"])
PY
}

mkdir -p "$t/empty"
out=$(FIORDLAND_SYSROOT=$t/empty bash "$gaming" eac-check --json) && rc=0 || rc=$?
if [ "$rc" -eq 1 ] && validate "$out"; then ok "empty system is not ready, valid json, exit 1"; else fail "empty system"; fi

build_ready "$t/ready"
out=$(FIORDLAND_SYSROOT=$t/ready bash "$gaming" eac-check --json) && rc=0 || rc=$?
if [ "$rc" -eq 0 ] && validate "$out" && grep -q '"ready": true' <<<"$out"; then ok "ready system passes, exit 0"; else fail "ready system"; echo "$out"; fi

if FIORDLAND_SYSROOT=$t/ready bash "$gaming" eac-check | grep -q "ready for Fortnite"; then ok "human output says ready"; else fail "human output ready"; fi

break_case() {
  local name=$1 id=$2
  shift 2
  rm -rf "$t/b"
  cp -a "$t/ready" "$t/b"
  "$@"
  out=$(FIORDLAND_SYSROOT=$t/b bash "$gaming" eac-check --json) && rc=0 || rc=$?
  if [ "$rc" -eq 1 ] && validate "$out" && python3 -I -c '
import json, sys
d = json.loads(sys.argv[1])
bad = [c["id"] for c in d["checks"] if not c["ok"]]
sys.exit(0 if bad == [sys.argv[2]] else 1)' "$out" "$id"; then
    ok "$name fails only $id"
  else
    fail "$name expected only $id to fail"
    echo "$out"
  fi
}

break_case "secure boot off" secureboot bash -c "printf '\007\000\000\000\000' > $t/b/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"
break_case "setup mode" secureboot bash -c "printf '\007\000\000\000\001' > $t/b/sys/firmware/efi/efivars/SetupMode-8be4df61-93ca-11d2-aa0d-00e098032b8c"
break_case "tpm 1.2" tpm bash -c "echo 1 > $t/b/sys/class/tpm/tpm0/tpm_version_major"
break_case "no pcr bank" measured-boot rmdir "$t/b/sys/class/tpm/tpm0/pcr-sha256"
break_case "iommu passthrough" iommu bash -c "echo identity > $t/b/sys/kernel/iommu_groups/0/type; mkdir -p $t/b/sys/kernel/iommu_groups/0/devices/0000:00:1f.0; echo 0x8086 > $t/b/sys/kernel/iommu_groups/0/devices/0000:00:1f.0/vendor; echo 0x060100 > $t/b/sys/kernel/iommu_groups/0/devices/0000:00:1f.0/class"
break_case "no lockdown" lockdown bash -c "echo '[none] integrity confidentiality' > $t/b/sys/kernel/security/lockdown"
break_case "kexec allowed" kexec bash -c "echo 0 > $t/b/proc/sys/kernel/kexec_load_disabled"
break_case "no bpf lsm" bpf-lsm bash -c "echo landlock,lockdown,yama,integrity > $t/b/sys/kernel/security/lsm"
break_case "unsigned modules" module-signing bash -c "echo N > $t/b/sys/module/module/parameters/sig_enforce"
break_case "other kernel" kernel bash -c "echo 7.3.6-1-cachyos > $t/b/proc/sys/kernel/osrelease"
break_case "grub started it" boot-manager bash -c "{ printf '\007\000\000\000'; printf 'GRUB 2.12' | iconv -t UTF-16LE; } > $t/b/sys/firmware/efi/efivars/LoaderInfo-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f"
break_case "no eac ca" eac-ca bash -c "printf '\007\000\000\000other' > $t/b/sys/firmware/efi/efivars/db-d719b2cb-3d3a-4596-a3bc-dad00e67656f"

rm -rf "$t/b"
cp -a "$t/ready" "$t/b"
mkdir -p "$t/b/sys/kernel/iommu_groups/0/devices/0000:03:00.0"
echo identity > "$t/b/sys/kernel/iommu_groups/0/type"
echo 0x1002 > "$t/b/sys/kernel/iommu_groups/0/devices/0000:03:00.0/vendor"
echo 0x030000 > "$t/b/sys/kernel/iommu_groups/0/devices/0000:03:00.0/class"
if FIORDLAND_SYSROOT=$t/b bash "$gaming" eac-check >/dev/null; then ok "amd gpu in an identity group is tolerated"; else fail "amd gpu identity group"; fi

out=$(bash "$gaming" eac-check --bogus 2>&1) && rc=0 || rc=$?
if [ "$rc" -eq 2 ]; then ok "bad option exits 2"; else fail "bad option"; fi

[ "$fails" -eq 0 ]
