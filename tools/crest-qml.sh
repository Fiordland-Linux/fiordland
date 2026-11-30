#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."
root="$PWD"

qtbin() {
  local name="$1" p
  for p in "/usr/lib/qt6/bin/$name" "$(command -v "$name" 2>/dev/null || true)"; do
    if [ -n "$p" ] && [ -x "$p" ]; then
      printf '%s\n' "$p"
      return 0
    fi
  done
  echo "missing $name" >&2
  return 1
}

assemble() {
  local which="$1" dest="$2"
  mkdir -p "$dest"
  if [ "$which" = crest ]; then
    cp -r "$root/crest/." "$dest/"
  else
    cp -r "$root/crest-greeter/." "$dest/"
    cp -r "$root/crest/theme" "$root/crest/components" "$dest/"
    mkdir -p "$dest/assets"
    cp "$root/crest/assets/wallpaper.webp" "$dest/assets/wallpaper.webp"
  fi
}

write_qmldirs() {
  local base="$1" dir rel module f name
  while IFS= read -r -d '' dir; do
    rel="${dir#"$base"}"
    rel="${rel#/}"
    module="qs"
    [ -n "$rel" ] && module="qs.${rel//\//.}"
    {
      printf 'module %s\n' "$module"
      for f in "$dir"/*.qml; do
        [ -e "$f" ] || continue
        name="$(basename "$f" .qml)"
        [[ $name =~ ^[A-Z] ]] || continue
        if grep -q '^pragma Singleton' "$f"; then
          printf 'singleton %s 1.0 %s.qml\n' "$name" "$name"
        else
          printf '%s 1.0 %s.qml\n' "$name" "$name"
        fi
      done
    } > "$dir/qmldir"
  done < <(find "$base" -type d -not -path '*/tests*' -not -path '*/assets*' -print0)
}

overlay() {
  local dest="$1" src=/usr/lib/qt6/qml/Quickshell f
  mkdir -p "$dest"
  [ -d "$src" ] || return 0
  cp -r "$src" "$dest/"
  while IFS= read -r -d '' f; do
    sed -i '/^prefer /d' "$f"
  done < <(find "$dest/Quickshell" -name qmldir -print0)
  local hypr="$dest/Quickshell/Hyprland" sub
  [ -d "$hypr" ] || return 0
  for sub in "$hypr"/_*/; do
    for f in "$sub"*.qmltypes; do
      [ -e "$f" ] || continue
      sed -E 's#"Quickshell\.Hyprland\._[A-Za-z]+/#"Quickshell.Hyprland/#g' "$f" > "$hypr/$(basename "$f")"
      printf 'typeinfo %s\n' "$(basename "$f")" >> "$hypr/qmldir"
    done
  done
  sed -i '/^import Quickshell\.Hyprland\._/d' "$hypr/qmldir"
  printf '%s\n' 'depends Quickshell' 'depends QtQuick' >> "$hypr/qmldir"
  echo ":: hyprland overlay qmldir"
  cat "$hypr/qmldir"
}

lint() {
  local work rc=0 which qmllint
  qmllint="$(qtbin qmllint)"
  work="$(mktemp -d)"
  trap 'rm -rf "$work"' RETURN
  overlay "$work/overlay"
  for which in crest crest-greeter; do
    [ -d "$root/$which" ] || continue
    assemble "$which" "$work/$which/qs"
    write_qmldirs "$work/$which/qs"
    mapfile -d '' files < <(find "$work/$which/qs" -name '*.qml' -not -path '*/tests/*' -print0)
    echo ":: qmllint $which (${#files[@]} files)"
    "$qmllint" -I "$work/$which" -I "$work/overlay" -I /usr/lib/qt6/qml --max-warnings 0 \
      --uncreatable-type disable --unused-imports info --import info --unresolved-type info \
      "${files[@]}" || rc=1
  done
  return "$rc"
}

unit() {
  local runner
  runner="$(qtbin qmltestrunner)"
  QT_QPA_PLATFORM=offscreen "$runner" -input "$root/crest/tests/unit"
}

render() {
  local out="$1" work which rc=0
  mkdir -p "$out"
  out="$(readlink -f "$out")"
  work="$(mktemp -d)"
  trap 'rm -rf "$work"' RETURN
  for which in crest crest-greeter; do
    [ -f "$root/$which/tests/render/Harness.qml" ] || continue
    assemble "$which" "$work/$which"
    cp "$root/$which/tests/render/Harness.qml" "$work/$which/shell.qml"
    mkdir -p "$work/run-$which"
    chmod 700 "$work/run-$which"
    echo ":: render $which"
    env XDG_RUNTIME_DIR="$work/run-$which" HOME="$work/run-$which" \
      CREST_DEMO=1 CREST_RENDER_OUT="$out" CREST_RENDER_SCHEME="${CREST_RENDER_SCHEME:-}" QS_ICON_THEME=Papirus-Dark \
      QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software \
      timeout -k 5 240 qs -p "$work/$which/shell.qml" --no-color || rc=1
  done
  ls -l "$out"
  return "$rc"
}

clip() {
  local work s rc=0 out pass fail
  work="$(mktemp -d)"
  trap 'rm -rf "$work"' RETURN
  assemble crest "$work/crest"
  cp "$root/crest/tests/clip/Harness.qml" "$work/crest/shell.qml"
  mkdir -p "$work/bin"
  cat > "$work/bin/cliphist" <<'EOF'
#!/bin/sh
db=$CLIP_DB
line() { printf '%s\t[[ binary data 1 KiB png 2x2 ]]\n' "$1"; }
case "$1" in
  list)
    echo list >> "$CLIP_LOG"
    out=$(ls "$db" | sort -rn | while read -r id; do line "$id"; done)
    [ -n "${CLIP_EXTRA:-}" ] && out=$(line "$CLIP_EXTRA"; printf '%s' "$out")
    d=${CLIP_LIST_DELAY:-0}
    [ -e "$db.written" ] && d=${CLIP_LIST_DELAY_AFTER_WRITE:-$d}
    sleep "$d"
    [ -n "$out" ] && printf '%s\n' "$out"
    exit 0
    ;;
  decode)
    echo "decode $2" >> "$CLIP_LOG"
    data=$(cat "$db/$2" 2>/dev/null)
    ok=$?
    sleep "${CLIP_DECODE_DELAY:-0}"
    [ "$ok" = 0 ] || exit 1
    printf '%s' "$data"
    ;;
  wipe)
    echo wipe >> "$CLIP_LOG"
    find "$db" -mindepth 1 -delete
    touch "$db.written"
    ;;
  delete)
    IFS= read -r l
    echo "delete ${l%%	*}" >> "$CLIP_LOG"
    rm -f "$db/${l%%	*}"
    touch "$db.written"
    ;;
esac
EOF
  printf '#!/bin/sh\nexit 0\n' > "$work/bin/wl-paste"
  chmod +x "$work/bin/cliphist" "$work/bin/wl-paste"
  pass=0 fail=0
  for s in wipe-last stale-list busy-thumbs broken-decode remove; do
    local run="$work/run-$s"
    mkdir -p "$run/home" "$run/xdg" "$run/db"
    chmod 700 "$run/xdg"
    case "$s" in
      broken-decode) printf img5 > "$run/db/5" ;;
      busy-thumbs) printf img5 > "$run/db/5"; printf img6 > "$run/db/6"; printf img7 > "$run/db/7" ;;
      wipe-last) printf img5 > "$run/db/5" ;;
      *) printf img5 > "$run/db/5"; printf img6 > "$run/db/6" ;;
    esac
    local extra=()
    case "$s" in
      wipe-last) extra=(CLIP_LIST_DELAY_AFTER_WRITE=2) ;;
      stale-list) extra=(CLIP_LIST_DELAY=1.5) ;;
      busy-thumbs) extra=(CLIP_DECODE_DELAY=1) ;;
      broken-decode) extra=(CLIP_EXTRA=9) ;;
      remove) extra=(CLIP_LIST_DELAY_AFTER_WRITE=2) ;;
    esac
    out="$(env PATH="$work/bin:$PATH" HOME="$run/home" XDG_RUNTIME_DIR="$run/xdg" \
      XDG_CONFIG_HOME="$run/home/.config" XDG_STATE_HOME="$run/home/.local/state" XDG_CACHE_HOME="$run/home/.cache" \
      CLIP_SCENARIO="$s" CLIP_DB="$run/db" CLIP_LOG="$run/log" "${extra[@]}" \
      QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software \
      timeout -k 5 60 qs -p "$work/crest/shell.qml" --no-color 2>&1 || true)"
    if [ "$s" = stale-list ] || [ "$s" = busy-thumbs ]; then
      local late
      late="$(awk '/^wipe$/{w=1; next} w && /^decode/' "$run/log" | tr '\n' ' ')"
      if [ "$s" = stale-list ] && [ -n "$late" ]; then
        out+=$'\n'"CLIPTEST FAIL $s: nothing is decoded after the wipe ($late)"
      elif [ "$s" = stale-list ]; then
        out+=$'\n'"CLIPTEST PASS $s: nothing is decoded after the wipe"
      fi
    fi
    grep -o 'CLIPTEST \(PASS\|FAIL\) .*' <<<"$out" || true
    if ! grep -q "CLIPTEST DONE $s" <<<"$out"; then
      echo "CLIPTEST FAIL $s: harness did not finish"
      printf '%s\n' "$out" | tail -20
      fail=$((fail + 1))
    fi
    pass=$((pass + $(grep -c 'CLIPTEST PASS' <<<"$out" || true)))
    fail=$((fail + $(grep -c 'CLIPTEST FAIL' <<<"$out" || true)))
  done
  echo "clip: $pass passed, $fail failed"
  [ "$fail" -eq 0 ] || rc=1
  return "$rc"
}

case "${1:-}" in
  lint) lint ;;
  unit) unit ;;
  render) render "${2:-render-out}" ;;
  clip) clip ;;
  *) echo "usage: $0 lint|unit|clip|render [dir]" >&2; exit 2 ;;
esac
