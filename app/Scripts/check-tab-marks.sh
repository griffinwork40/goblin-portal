#!/bin/bash
#
# check-tab-marks.sh
# Headless: does every tab status have its own shape, and does every mark and progress bar
# clear 3:1 against the tab it is drawn on, in every shipped palette?
#
# Compiles the SHIPPED TabMarkPolicy.swift with the theme files (all Foundation-only).
# What the strip really paints is check-tab-marks-render.sh's job (needs AppKit, local only).
#
# FALSIFICATION (always runs): perl edits of a COPY of the policy, each counted only if ITS
# declared case fails.
#   m1 attention drawn as a ring too          -> S1-one-shape-each
#   m2 colours no longer corrected            -> C1-contrast
#   m3 halo ignored when measuring            -> C1-contrast
#   m4 paused bar uses the error bar's dashes -> P2-patterns
#
# Exit: 0 pass; 1 real failure or missed mutant; 2 environmental (no swiftc, missing file,
# will not compile, mutant pattern no longer applies). --quiet prints failures only.
set -uo pipefail
QUIET=0; [[ "${1:-}" == "--quiet" ]] && QUIET=1
say() { [[ "$QUIET" == "1" ]] || echo "$@"; }
cd "$(dirname "$0")/.."

S=Sources/GoblinPortal
POLICY="$S/TabMarkPolicy.swift"
THEME=("$S/ThemeValues.swift" "$S/ThemeValues+CommunityPresets.swift" "$S/ThemeContrast.swift")
HARNESS=Scripts/check-tab-marks-harness.swift
command -v swiftc >/dev/null 2>&1 || { echo "error: swiftc not found." >&2; exit 2; }
for f in "${THEME[@]}" "$POLICY" "$HARNESS"; do
  [[ -f "$f" ]] || { echo "error: $f not found." >&2; exit 2; }
done
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
cp "$HARNESS" "$TMP/main.swift"

run() {  # policy file -> sets out, status
  swiftc -o "$TMP/check" "${THEME[@]}" "$1" "$TMP/main.swift" 2>"$TMP/log" || {
    echo "error: $1 would not compile standalone." >&2; head -5 "$TMP/log" >&2; exit 2; }
  status=0; out="$("$TMP/check" 2>&1)" || status=$?
}

run "$POLICY"
[[ $status -eq 0 || $status -eq 1 ]] || { echo "error: harness died ($status)." >&2; exit 2; }
if [[ $status -eq 1 ]]; then grep -E '^FAIL|failed' <<<"$out"; exit 1; fi
say "$out"

MUTANTS=(
  "m1|s/case \.attention: return \.exclamationDisc/case .attention: return .ring/|S1-one-shape-each"
  "m2|s/for step in 0\.\.\.50 \{/for step in 0...0 { return start;/|C1-contrast"
  "m3|s/worstRatio\(colour, over: backdrop, halo: halo\)/worstRatio(colour, over: backdrop, halo: false)/|C1-contrast"
  "m4|s/\.broken\(on: 3, off: 3\)/.broken(on: 12, off: 4)/|P2-patterns"
)
for m in "${MUTANTS[@]}"; do
  IFS='|' read -r label subst want <<<"$m"
  perl -pe "$subst" "$POLICY" > "$TMP/policy-$label.swift"
  cmp -s "$POLICY" "$TMP/policy-$label.swift" && {
    echo "error: $label no longer applies to $POLICY." >&2; exit 2; }
  run "$TMP/policy-$label.swift"
  if [[ $status -eq 1 ]] && grep -q "^FAIL $want" <<<"$out"; then
    say "  ok   $label caught by $want"
  else
    echo "FAIL $label was not caught by $want (exit $status)"; exit 1
  fi
done
say "check-tab-marks: ALL-OK"
