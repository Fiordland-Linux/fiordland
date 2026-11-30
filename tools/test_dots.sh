#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
src=${DOTS_SCRIPT:-$here/packages/fiordland-desktop/files/fiordland-dots}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
pass=0
fail=0
realgit=$(command -v git)

check() {
  local name=$1
  shift
  if "$@"; then
    pass=$((pass + 1))
    echo "ok   $name"
  else
    fail=$((fail + 1))
    echo "FAIL $name"
  fi
}

block() {
  sed -n "/^declare -A $1=(/,/^)/p" "$2" | sed '1d;$d'
}

pin_lines=$(block pin "$src")
url_lines=$(block url "$src")
check "pins block exists once" test "$(grep -c '^declare -A pin=(' "$src")" = 1
check "every pin is a full commit or sha256" test -z "$(printf '%s\n' "$pin_lines" | grep -vE '^  \[[a-z0-9-]+\]=([0-9a-f]{40}|[0-9a-f]{64})$' || true)"
check "every source has a pin" test "$(printf '%s\n' "$url_lines" | sed 's/=.*//' | sort)" = "$(printf '%s\n' "$pin_lines" | sed 's/=.*//' | sort)"
check "no hashes outside the pins" test -z "$(sed '/^declare -A \(pin\|url\)=(/,/^)/d' "$src" | grep -E '[0-9a-f]{40}' || true)"
check "never pipes a download into a shell" test -z "$(grep -nE '\|[[:space:]]*(sudo[[:space:]]+)?(ba|z)?sh\b|<\([[:space:]]*(curl|wget)|sh -c "\$\((curl|wget)' "$src" || true)"
check "downloads only over https" test -z "$(printf '%s\n' "$url_lines" | grep -v '=https://' || true)"

export GIT_CONFIG_NOSYSTEM=1
cat >"$T/gitconfig" <<EOF
[user]
  name = t
  email = t@example.invalid
[init]
  defaultBranch = main
[advice]
  detachedHead = false
[uploadpack]
  allowAnySHA1InWant = true
[protocol "file"]
  allow = always
EOF
export GIT_CONFIG_GLOBAL=$T/gitconfig

declare -A first last
mkrepo() {
  local key=$1 upstream=$2 r=$T/repos/$1
  mkdir -p "$r"
  git -C "$r" init -q
  (cd "$r" && eval "$3")
  git -C "$r" add -A
  git -C "$r" commit -qm reviewed
  first[$key]=$(git -C "$r" rev-parse HEAD)
  echo moved >"$r/UPSTREAM_MOVED"
  git -C "$r" add -A
  git -C "$r" commit -qm moved
  last[$key]=$(git -C "$r" rev-parse HEAD)
  git config -f "$T/gitconfig" "url.file://$r.insteadOf" "$upstream"
}

cat >"$T/ran.sh" <<'EOF'
#!/bin/bash
printf "%s %s %s\n" "$(basename "$PWD")" "$(git rev-parse HEAD)" "$*" >"$HOME/ran"
EOF
chmod +x "$T/ran.sh"
mkrepo illogical-impulse https://github.com/end-4/dots-hyprland "cp -p '$T/ran.sh' setup"
mkrepo hyde https://github.com/HyDE-Project/HyDE "mkdir Scripts; cp -p '$T/ran.sh' Scripts/install.sh"
mkrepo inir https://github.com/snowarch/inir "cp -p '$T/ran.sh' setup"
mkrepo jakoolit-dots https://github.com/JaKooLit/Hyprland-Dots "echo dots >copy.sh"
mkrepo jakoolit https://github.com/JaKooLit/Arch-Hyprland "printf '%s\n' 'echo \"\$(git rev-parse HEAD) \$(git -C Hyprland-Dots rev-parse HEAD)\" >\"\$HOME/ran\"' >install.sh"
mkrepo ml4w-dotfiles https://github.com/mylinuxforwork/dotfiles "mkdir dotfiles; echo cfg >dotfiles/hypr.conf"
mkrepo ml4w-installer https://github.com/mylinuxforwork/ml4w-dotfiles-installer "mkdir bin; printf 'install:\n\tmkdir -p \$(HOME)/.local/bin\n\tinstall -m 755 bin/ml4w-dotfiles-installer \$(HOME)/.local/bin/\n' >Makefile; printf '%s\n' '#!/bin/bash' 's=\$(jq -r .source \"\$2\")' 'echo \"\$1 \$(git -C \"\$s\" rev-parse HEAD) tag=\$(jq -r \".tag // empty\" \"\$2\") \$s\" >\"\$HOME/ran\"' >bin/ml4w-dotfiles-installer"
mkrepo caelestia https://github.com/caelestia-dots/caelestia "echo 'packages = []' >manifest.toml"

printf '{"name":"ML4W","id":"com.ml4w.dotfiles.stable","source":"https://github.com/mylinuxforwork/dotfiles.git","subfolder":"dotfiles","tag":"2.17"}\n' >"$T/upstream.dotinst"
sed 's/2\.17/2.18/' "$T/upstream.dotinst" >"$T/tampered.dotinst"
dotinst_sum=$(sha256sum <"$T/upstream.dotinst")
dotinst_sum=${dotinst_sum%% *}

cp "$src" "$T/fiordland-dots"
for k in "${!first[@]}"; do
  sed -i "s|^  \[$k\]=[0-9a-f]\{40\}$|  [$k]=${first[$k]}|" "$T/fiordland-dots"
done
sed -i "s|^  \[ml4w-dotinst\]=[0-9a-f]\{64\}$|  [ml4w-dotinst]=$dotinst_sum|" "$T/fiordland-dots"
check "test copy carries every fixture pin" test "$(grep -cE "$(IFS='|'; echo "${first[*]}|$dotinst_sum")" "$T/fiordland-dots")" = 9
sed "s|^  \[hyde\]=[0-9a-f]\{40\}$|  [hyde]=main|" "$T/fiordland-dots" >"$T/unpinned-dots"

mkdir -p "$T/bin" "$T/badgit"
cat >"$T/bin/sudo" <<'EOF'
#!/bin/bash
[ "$1" = pacman ] || { echo "refused: sudo $*" >&2; exit 97; }
exec "$@"
EOF
cat >"$T/bin/pacman" <<'EOF'
#!/bin/bash
echo "$*" >>"$HOME/pacman.log"
EOF
cat >"$T/bin/clear" <<'EOF'
#!/bin/bash
EOF
cat >"$T/bin/sleep" <<'EOF'
#!/bin/bash
exit 1
EOF
cat >"$T/bin/curl" <<'EOF'
#!/bin/bash
echo "$*" >>"$HOME/curl.log"
for a; do [ "$a" = -fsI ] && exit 0; done
out=
while [ $# -gt 0 ]; do
  case $1 in
    -o) out=$2; shift ;;
  esac
  shift
done
[ -z "${FAIL_CURL:-}" ] || exit 22
cp "$DOTINST" "$out"
EOF
cat >"$T/bin/caelestia" <<'EOF'
#!/bin/bash
[ "$1" = install ] || exit 2
cfg=$HOME/.config/caelestia/cli.json
dots=$HOME/.local/state/caelestia/dots
read -r u b < <(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1]))["dots"]; print(d["url"], d["branch"])' "$cfg") || exit 1
rm -rf "$dots"
mkdir -p "${dots%/*}"
git clone -q --branch "$b" "$u" "$dots" || exit 1
echo caelestia >"$HOME/ran"
EOF
cat >"$T/badgit/git" <<EOF
#!/bin/bash
if [ "\$1" = -C ] && [ "\$3" = fetch ]; then
  set -- "\${@:1:\$#-1}" "\$MISMATCH_REV"
fi
exec $realgit "\$@"
EOF
if ! command -v jq >/dev/null; then
  cat >"$T/bin/jq" <<'EOF'
#!/usr/bin/env python3
import json, sys
a = sys.argv[1:]
src = None
if a[0] == "-e":
    src = a[3]
    expr, path = a[4], a[5]
else:
    expr, path = a[1], a[2]
d = json.load(open(path))
if expr == '.source = $src | del(.tag)':
    d["source"] = src
    d.pop("tag", None)
    print(json.dumps(d))
elif expr == ".source":
    print(d["source"])
elif expr == ".tag // empty":
    print(d.get("tag") or "")
else:
    sys.exit(3)
EOF
fi
chmod +x "$T"/bin/* "$T"/badgit/*

n=0
run_dots() {
  local script=$1 id=$2 rc=0
  shift 2
  n=$((n + 1))
  H=$T/home$n
  mkdir -p "$H"
  [ -z "${SETUP:-}" ] || (cd "$H" && eval "$SETUP")
  printf '\n\n\n' | env -i PATH="$T/bin:$PATH" HOME="$H" LANG=C.UTF-8 TERM=dumb \
    GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1 DOTINST="$T/upstream.dotinst" "$@" \
    bash "$script" --run "$id" >"$H/out" 2>&1 || rc=$?
  RC=$rc
}

head_of() {
  git -C "$1" rev-parse HEAD 2>/dev/null
}

none() {
  ! compgen -G "$1" >/dev/null
}

out_has() {
  grep -qF -- "$1" "$H/out"
}

SETUP='mkdir -p .config/fiordland && echo illogical-impulse >.config/fiordland/dots' run_dots "$T/fiordland-dots" illogical-impulse
check "end-4: installs" test "$RC" = 0
check "end-4: checkout is the reviewed commit, not upstream main" test "$(head_of "$H/.cache/dots-hyprland")" = "${first[illogical-impulse]}"
check "end-4: runs setup install from the reviewed checkout" test "$(cat "$H/ran")" = "dots-hyprland ${first[illogical-impulse]} install"
check "end-4: leaves no staging dir" none "$H/.cache/dots-hyprland.new.*"
check "end-4: clears the first-boot marker" test ! -e "$H/.config/fiordland/dots"
h1=$H
rm -f "$h1/ran"
printf '\n\n\n' | env -i PATH="$T/bin:$PATH" HOME="$h1" LANG=C.UTF-8 TERM=dumb GIT_CONFIG_GLOBAL="$T/gitconfig" \
  bash "$T/fiordland-dots" --run illogical-impulse >"$h1/out2" 2>&1
check "end-4 rerun: reuses a clean reviewed checkout" grep -qF "Using the existing reviewed copy" "$h1/out2"
check "end-4 rerun: makes no backup of it" none "$h1/.cache/dots-hyprland.backup-*"
check "end-4 rerun: runs setup again" test -s "$h1/ran"

SETUP='mkdir -p .cache/dots-hyprland && echo mine >.cache/dots-hyprland/notes.txt' run_dots "$T/fiordland-dots" illogical-impulse
bk=$(compgen -G "$H/.cache/dots-hyprland.backup-*" || true)
check "existing dir: installs" test "$RC" = 0
check "existing dir: is kept as one timestamped backup" test "$(printf '%s\n' "$bk" | grep -c .)" = 1
check "existing dir: backup holds the user's file" test "$(cat "$bk/notes.txt" 2>/dev/null)" = mine
check "existing dir: new checkout replaces it" test "$(head_of "$H/.cache/dots-hyprland")" = "${first[illogical-impulse]}"
check "existing dir: says where the old one went" out_has "Kept your existing"

cp "$T/gitconfig" "$T/gitconfig-broken"
git config -f "$T/gitconfig-broken" --unset-all "url.file://$T/repos/hyde.insteadOf"
git config -f "$T/gitconfig-broken" "url.file://$T/repos/missing.insteadOf" https://github.com/HyDE-Project/HyDE
SETUP='mkdir HyDE && echo mine >HyDE/notes.txt' run_dots "$T/fiordland-dots" hyde GIT_CONFIG_GLOBAL="$T/gitconfig-broken"
check "failed download: reports failure" test "$RC" = 1
check "failed download: says so" out_has "Couldn't download hyde"
check "failed download: existing dir untouched" test "$(cat "$H/HyDE/notes.txt")" = mine -a ! -e "$H/HyDE/.git"
check "failed download: no backup and no staging dir" none "$H/HyDE.*"
check "failed download: installer not run" test ! -e "$H/ran"

SETUP='mkdir HyDE && echo mine >HyDE/notes.txt' run_dots "$T/fiordland-dots" hyde PATH="$T/badgit:$T/bin:$PATH" MISMATCH_REV="${last[hyde]}"
check "wrong commit served: fails closed" test "$RC" = 1
check "wrong commit served: names the mismatch" out_has "not the reviewed ${first[hyde]}"
check "wrong commit served: existing dir untouched" test "$(cat "$H/HyDE/notes.txt")" = mine -a ! -e "$H/HyDE/.git"
check "wrong commit served: no backup and no staging dir" none "$H/HyDE.*"
check "wrong commit served: installer not run" test ! -e "$H/ran"

run_dots "$T/unpinned-dots" hyde
check "unpinned preset: refused" test "$RC" = 1
check "unpinned preset: says why" out_has "No reviewed commit is pinned for hyde"
check "unpinned preset: nothing created" test ! -e "$H/HyDE"

run_dots "$T/fiordland-dots" hyde
check "hyde: installs the reviewed commit" test "$RC" = 0 -a "$(cat "$H/ran")" = "Scripts ${first[hyde]} "

run_dots "$T/fiordland-dots" inir
check "inir: installs the reviewed commit" test "$RC" = 0 -a "$(cat "$H/ran")" = "inir ${first[inir]} install"

run_dots "$T/fiordland-dots" jakoolit
check "jakoolit: installs" test "$RC" = 0
check "jakoolit: Hyprland-Dots is pre-placed at its reviewed commit" test "$(cat "$H/ran")" = "${first[jakoolit]} ${first[jakoolit-dots]}"

run_dots "$T/fiordland-dots" ml4w
read -r _ ml4w_head ml4w_tag ml4w_src <"$H/ran" || true
check "ml4w: installs" test "$RC" = 0
check "ml4w: installer gets the reviewed dotfiles checkout" test "$ml4w_head" = "${first[ml4w-dotfiles]}"
check "ml4w: installer never clones a tag" test "$ml4w_tag" = tag=
check "ml4w: installs its own deps first" grep -qx -- "-S --needed --noconfirm git make curl jq" "$H/pacman.log"
check "ml4w: downloads the dotinst over https only" grep -qF -- "--proto =https" "$H/curl.log"
check "ml4w: cleans up its working dir" none "$H/.cache/fiordland-dots-ml4w.*"
check "ml4w: working dir was in the user's cache, not /tmp" test "${ml4w_src#"$H/.cache/fiordland-dots-ml4w."}" != "$ml4w_src"

run_dots "$T/fiordland-dots" ml4w DOTINST="$T/tampered.dotinst"
check "ml4w tampered dotinst: fails closed" test "$RC" = 1
check "ml4w tampered dotinst: says so" out_has "doesn't match its reviewed checksum"
check "ml4w tampered dotinst: installer never installed" test ! -e "$H/.local/bin/ml4w-dotfiles-installer" -a ! -e "$H/ran"

run_dots "$T/fiordland-dots" ml4w FAIL_CURL=1
check "ml4w failed download: fails closed" test "$RC" = 1 -a ! -e "$H/.local/bin/ml4w-dotfiles-installer"
check "ml4w failed download: says so" out_has "Couldn't download ml4w-dotinst"

SETUP='mkdir -p .config/caelestia && echo "{\"theme\": {\"x\": 1}}" >.config/caelestia/cli.json' run_dots "$T/fiordland-dots" caelestia
check "caelestia: installs" test "$RC" = 0
check "caelestia: dots come from the reviewed commit, not upstream main" test "$(head_of "$H/.local/state/caelestia/dots")" = "${first[caelestia]}"
check "caelestia: keeps the user's other settings" test "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["theme"]["x"])' "$H/.config/caelestia/cli.json")" = 1
check "caelestia: backs up the old cli.json" test "$(cat "$H"/.config/caelestia/cli.json.backup-* 2>/dev/null)" = '{"theme": {"x": 1}}'
check "caelestia: installs caelestia-cli first" grep -qx -- "-S --needed caelestia-cli" "$H/pacman.log"

SETUP='mkdir -p .config/caelestia && echo "{broken" >.config/caelestia/cli.json' run_dots "$T/fiordland-dots" caelestia
check "caelestia bad cli.json: fails closed" test "$RC" = 1 -a ! -e "$H/ran"
check "caelestia bad cli.json: left as it was" test "$(cat "$H/.config/caelestia/cli.json")" = "{broken"

for bad in "hyde ml4w" bogus ""; do
  rc=0
  env -i PATH="$T/bin:$PATH" HOME="$T" bash "$T/fiordland-dots" --run "$bad" >/dev/null 2>&1 </dev/null || rc=$?
  check "rejects the preset name [$bad]" test "$rc" = 2
done

echo "dots: $pass passed, $fail failed"
[ "$fail" = 0 ]
