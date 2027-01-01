#!/bin/bash
#
# check-focus-border.sh
# Does the split-pane focus border reach WCAG 3:1 against the theme background in every
# shipped palette, and 4.5:1 under Increase Contrast?
#
# Compiles the SHIPPED FocusBorderPolicy.swift with the theme files (all Foundation-only) and
# check-focus-border-harness.swift. The old constant (0.55) failed for afk-dark and afk-light.
#
# FALSIFICATION (always runs): each mutant is a perl edit of a COPY of the policy, run through
# the same harness, and counts only if ITS declared case fails.
#   m1 target 3.2 -> 1.0                 -> B1-normal-3
#   m2 Increase Contrast target ignored  -> B2-increased-4.5
#   m3 the old 0.75 cap restored         -> B6-dim-accent
#
# CANNOT SEE: the layer on screen, or whether FocusCue.swift calls this. check-focus-cue.sh
# K4 drives the real view and both system notifications.
#
# Exit: 0 pass; 1 real failure or missed mutant; 2 environmental (no swiftc, missing file,
# will not compile, mutant pattern no longer applies). --quiet prints failures only.
set -uo pipefail
QUIET=0; [[ "${1:-}" == "--quiet" ]] && QUIET=1
say() { [[ "$QUIET" == "1" ]] || echo "$@"; }
cd "$(dirname "$0")/.."

S=Sources/GoblinPortal
POLICY="$S/FocusBorderPolicy.swift"
THEME=("$S/ThemeValues.swift" "$S/ThemeValues+CommunityPresets.swift" "$S/ThemeContrast.swift")
HARNESS=Scripts/check-focus-border-harness.swift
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
  "m1|s/4\.7 : 3\.2/4.7 : 1.0/|B1-normal-3"
  "m2|s/4\.7 : 3\.2/3.2 : 3.2/|B2-increased-4.5"
  "m3|s/return max\(hi, baseline\)/return min(max(hi, baseline), 0.75)/|B6-dim-accent"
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
say "check-focus-border: ALL-OK"
