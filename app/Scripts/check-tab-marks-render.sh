#!/bin/bash
#
# check-tab-marks-render.sh
# Offscreen GUI, local only: does the REAL tab strip draw a different SHAPE for running,
# finished, failed, needs-attention and unsaved, once colour and brightness are removed?
#
# The harness draws the shipped DocumentTabStrip into a bitmap under umber, the default theme
# and afk-light, at 1x and 2x, on active and inactive tabs. Each mark is reduced to greyscale
# distance from the tab and cut at half its own peak, so the old "same dot, other colour" is
# no difference at all. No window is shown and no focus is taken.
#
#   S-shape      every pair of marks (and the × on an active tab) differs in >= 30% of pixels
#   U-unsaved    the same, for the unsaved dot against needs-attention
#   C-contrast   the strongest pixel of every mark and progress bar is >= 3:1 on its tab
#   G-inside-box nothing outside the 15pt close box changes, so geometry did not move
#   P-progress   error is dashed, paused is dotted, unknown is solid
#
# --falsify: one APFS clone of app/, one mutant at a time, each counted only if ITS case fails.
#   m1 attention drawn as a ring          -> S-shape
#   m2 attention is a plain 7pt dot       -> U-unsaved
#   m3 colours no longer corrected        -> C-contrast
#   m4 the ring outgrows the box          -> G-inside-box
#   m5 error and paused bars drawn solid  -> P-progress
# --png DIR: also write status-<theme>-<scale>x.png contact sheets to DIR.
#
# CANNOT SEE: whether a person recognises the shapes at a glance, displays other than sRGB, or
# accent colours other than this Mac's (check-tab-marks.sh covers those by arithmetic).
#
# Exit: 0 pass; 1 real failure or missed mutant; 2 environmental. The exit code is the verdict.
set -uo pipefail
FALSIFY=0; PNG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --falsify) FALSIFY=1 ;;
    --png) PNG="$(cd "${2:?--png needs a directory}" && pwd)" || exit 2; shift ;;
    *) echo "usage: $0 [--falsify] [--png DIR]" >&2; exit 2 ;;
  esac
  shift
done
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
command -v swiftc >/dev/null 2>&1 || { echo "error: swiftc not found." >&2; exit 2; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

if [[ $FALSIFY -eq 1 ]]; then
  VENDOR="$(cd "$ROOT/.." && pwd)/vendor"
  cp -cR "$ROOT" "$TMP/app" 2>/dev/null || cp -R "$ROOT" "$TMP/app" || { echo "error: clone failed." >&2; exit 2; }
  ln -s "$VENDOR" "$TMP/vendor"
  S=Sources/GoblinPortal
  MUTANTS=(
    "m1|$S/TabMarkPolicy.swift|s/case \.attention: return \.exclamationDisc/case .attention: return .ring/|S-shape"
    "m2|$S/DocumentTabStrip+Affordances.swift|s/path\.appendOval\(in: rect\(-5\.5.*?\n.*?\n.*?\n/path.appendOval(in: rect(-3.5, -3.5, 7, 7))\n/|U-unsaved"
    "m3|$S/TabMarkPolicy.swift|s/for step in 0\.\.\.50 \{/for step in 0...0 { return start;/|C-contrast"
    "m4|$S/DocumentTabStrip+Affordances.swift|s/rect\(-4, -4, 8, 8\)/rect(-8, -8, 16, 16)/|G-inside-box"
    "m5|$S/TabMarkPolicy.swift|s/guard case \.broken\(let on, let off\) = self/guard width < 0, case .broken(let on, let off) = self/|P-progress"
  )
  missed=0
  for m in "${MUTANTS[@]}"; do
    IFS='|' read -r label file subst want <<<"$m"
    perl -0pi -e "$subst" "$TMP/app/$file"
    cmp -s "$ROOT/$file" "$TMP/app/$file" && { echo "error: $label no longer applies to $file." >&2; exit 2; }
    st=0; out="$("$TMP/app/Scripts/check-tab-marks-render.sh" 2>&1)" || st=$?
    [[ $st -eq 0 || $st -eq 1 ]] || { echo "error: $label could not be judged (exit $st)." >&2; tail -5 <<<"$out" >&2; exit 2; }
    if [[ $st -eq 1 ]] && grep -q "^FAIL $want " <<<"$out"; then
      echo "  ok   $label caught by $want: $(grep -m1 "^FAIL $want " <<<"$out")"
    else
      echo "  MISS $label (exit $st): $want did not fail"; missed=1
    fi
    cp "$ROOT/$file" "$TMP/app/$file"; touch "$TMP/app/$file"
  done
  exit $missed
fi

BFLAGS=(); swift build --help 2>&1 | grep -q -- '--build-system' && BFLAGS=(--build-system swiftbuild)
swift build "${BFLAGS[@]}" >"$TMP/build.log" 2>&1 || {
  echo "error: swift build failed." >&2; grep error "$TMP/build.log" | head -5 >&2; exit 2; }
PRODUCTS="$ROOT/.build/out/Products/Debug"
TOBJ="$(find "$ROOT/.build/out/Intermediates.noindex" -type d \
  -path '*/Debug/GoblinPortal-p.build/Objects-normal/*' 2>/dev/null -print -quit)"
[[ -n "$TOBJ" && -f "$TOBJ/DocumentTabStrip.o" && -e "$PRODUCTS/SwiftTerm.o" ]] || {
  echo "error: GoblinPortal objects not found under .build/out." >&2; exit 2; }
cp Scripts/check-tab-marks-render-harness.swift "$TMP/main.swift"
OBJS=$(ls "$TOBJ"/*.o | grep -v '/main\.o$' | tr '\n' ' ')
BIN="gp-tab-marks-check-$$"   # its own UserDefaults domain, never the app's
swiftc -o "$TMP/$BIN" "$TMP/main.swift" -I "$TOBJ" -I "$PRODUCTS" -I "$PRODUCTS/include" \
  -L "$PRODUCTS" $OBJS "$PRODUCTS/SwiftTerm.o" -framework AppKit 2>"$TMP/compile.log" || {
  echo "error: the harness would not compile." >&2; grep error "$TMP/compile.log" | head -8 >&2; exit 2; }
st=0; "$TMP/$BIN" ${PNG:+"$PNG"} || st=$?
[[ $st -eq 0 || $st -eq 1 ]] || { echo "error: harness died (exit $st)." >&2; exit 2; }
exit $st
