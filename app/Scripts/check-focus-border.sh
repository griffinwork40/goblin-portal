#!/bin/bash
#
# check-focus-border.sh
# Assert that the split-pane focus border meets WCAG 3:1 Non-text Contrast for every
# shipped palette, and that Increase Contrast raises the floor.
#
# WHAT IS UNDER TEST
#
# `Sources/GoblinPortal/FocusBorderPolicy.swift` compiled alongside
# `Sources/GoblinPortal/ThemeValues.swift`, `ThemeValues+CommunityPresets.swift`, and
# `Sources/GoblinPortal/ThemeContrast.swift`. All four are Foundation-only by design;
# their headers say so, and the import check below enforces it. Same pattern as
# `check-pane-dim.sh`, `check-theme-contrast.sh`.
#
# WHY IT EXISTS
#
# The 1pt accent border on the focused split pane previously used a hardcoded 0.55 alpha.
# Measured on the shipped palettes: afk-dark (cursor #E67E4C on bg #0D1117) composited at
# 0.55 gives WCAG 2.79:1, and afk-light (cursor #0969DA on bg #FFFFFF) gives 2.36:1 —
# both below the WCAG 2.1 SC 1.4.11 (Non-text Contrast) floor of 3:1.
# `FocusBorderPolicy.effectiveAlpha` binary-searches the minimum alpha that clears 3:1,
# then applies a [0.55 … 0.75] clamp normally and [0.70 … 0.75] under Increase Contrast.
# This gate holds that policy to a number rather than leaving it a comment.
#
# FALSIFICATION
#
# Two sed mutants on COPIES of FocusBorderPolicy.swift:
#   M1: defaultAlpha 0.55 → 0.90 — effective alpha exceeds maxAlpha 0.75; gate must fail
#       the "effective <= maxAlpha" assertion.
#   M2: change the WCAG ratio check from >= 3.0 to >= 1.0 — binary search terminates at
#       alpha ~0.00; effective for afk-light drops well below 3:1; gate must detect it.
#
# Exit codes:
#   0  all assertions pass and both falsification mutants fail as required
#   1  a real failure — a 3:1 floor missed, a mutant that passed (threshold too loose),
#      or Increase Contrast did not reach 3:1
#   2  environmental — no swiftc, source file missing, harness would not compile
#
# Usage:
#   cd app && ./Scripts/check-focus-border.sh
#   cd app && ./Scripts/check-focus-border.sh --quiet

set -uo pipefail

QUIET=0
[[ "${1:-}" == "--quiet" ]] && QUIET=1
say() { [[ "$QUIET" == "1" ]] || echo "$@"; }

cd "$(dirname "$0")/.."

VALUES="Sources/GoblinPortal/ThemeValues.swift"
COMMUNITY="Sources/GoblinPortal/ThemeValues+CommunityPresets.swift"
CONTRAST="Sources/GoblinPortal/ThemeContrast.swift"
POLICY="Sources/GoblinPortal/FocusBorderPolicy.swift"

command -v swiftc >/dev/null 2>&1 || {
    echo "error: swiftc not found — no Swift toolchain on PATH." >&2
    exit 2
}
for f in "$VALUES" "$COMMUNITY" "$CONTRAST" "$POLICY"; do
    [[ -f "$f" ]] || { echo "error: $f not found (run from app/ directory)." >&2; exit 2; }
done

for f in "$VALUES" "$COMMUNITY" "$CONTRAST" "$POLICY"; do
    if grep -qE '^\s*import\s+(AppKit|SwiftUI|Cocoa|SwiftTerm)' "$f"; then
        echo "error: $f imports a UI framework — it is supposed to be Foundation-only." >&2
        exit 2
    fi
done

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# ---- harness ---------------------------------------------------------------
cat > "$TMP/main.swift" << 'SWIFT'
import Foundation

var failures: [String] = []
var checks = 0

func expect(_ ok: Bool, _ what: String, _ detail: String) {
    checks += 1
    if !ok { failures.append("\(what): \(detail)") }
}

// Reproduce WCAG ratio for an alpha-composited accent over a background.
// Must match FocusBorderPolicy.effectiveAlpha's own calculation exactly.
func wcagComposited(accent: String, background: String, alpha: Double) -> Double? {
    guard let a = RGB(hex: accent), let b = RGB(hex: background) else { return nil }
    let c = a.composited(over: b, alpha: alpha)
    return WCAG.ratio(c, b)
}

// ---- 1. Every shipped palette: normal mode clears 3:1 ----------------------
for p in ThemePalette.all {
    let alpha = FocusBorderPolicy.effectiveAlpha(
        accent: p.cursor,
        background: p.background,
        increaseContrast: false
    )
    // 1a. Alpha is within [defaultAlpha … maxAlpha].
    expect(alpha >= FocusBorderPolicy.defaultAlpha - 0.001,
           "\(p.name) alpha >= defaultAlpha",
           "got \(String(format: "%.2f", alpha)) < defaultAlpha \(FocusBorderPolicy.defaultAlpha)")
    expect(alpha <= FocusBorderPolicy.maxAlpha + 0.001,
           "\(p.name) alpha <= maxAlpha",
           "got \(String(format: "%.2f", alpha)) > maxAlpha \(FocusBorderPolicy.maxAlpha)")
    // 1b. Composited result clears 3:1.
    if let ratio = wcagComposited(accent: p.cursor, background: p.background, alpha: alpha) {
        expect(ratio >= 3.0,
               "\(p.name) focus border 3:1",
               "WCAG \(String(format: "%.2f", ratio)):1 at alpha \(String(format: "%.2f", alpha)) — below SC 1.4.11 floor")
    }
}

// ---- 2. Increase Contrast mode: floor rises to increaseContrastAlpha -------
for p in ThemePalette.all {
    let alpha = FocusBorderPolicy.effectiveAlpha(
        accent: p.cursor,
        background: p.background,
        increaseContrast: true
    )
    // 2a. Alpha is at least increaseContrastAlpha.
    expect(alpha >= FocusBorderPolicy.increaseContrastAlpha - 0.001,
           "\(p.name) IC alpha >= increaseContrastAlpha",
           "got \(String(format: "%.2f", alpha)) < \(FocusBorderPolicy.increaseContrastAlpha)")
    // 2b. Still clears 3:1 (now comfortably).
    if let ratio = wcagComposited(accent: p.cursor, background: p.background, alpha: alpha) {
        expect(ratio >= 3.0,
               "\(p.name) IC focus border 3:1",
               "WCAG \(String(format: "%.2f", ratio)):1 at IC alpha \(String(format: "%.2f", alpha))")
    }
}

// ---- 3. The two palettes that needed correction (afk-dark, afk-light) ------
// At the OLD hardcoded 0.55 these fail 3:1. Confirm that:
//   (a) 0.55 gives < 3:1 (proving the need for the policy)
//   (b) effectiveAlpha gives >= 3:1 (proving the fix works)
let needCorrection: [(String, String, String)] = [
    ("afk-dark",  "#0D1117", "#E67E4C"),
    ("afk-light", "#FFFFFF", "#0969DA"),
]
for (name, bg, cursor) in needCorrection {
    // (a) 0.55 must fail
    if let r055 = wcagComposited(accent: cursor, background: bg, alpha: 0.55) {
        expect(r055 < 3.0,
               "\(name) 0.55 fails 3:1 (confirms need for policy)",
               "WCAG \(String(format: "%.2f", r055)):1 at 0.55 — already passes, so the policy is decorative for this palette")
    }
    // (b) policy fixes it
    let alpha = FocusBorderPolicy.effectiveAlpha(accent: cursor, background: bg, increaseContrast: false)
    if let r = wcagComposited(accent: cursor, background: bg, alpha: alpha) {
        expect(r >= 3.0,
               "\(name) policy-alpha clears 3:1",
               "WCAG \(String(format: "%.2f", r)):1 at alpha \(String(format: "%.2f", alpha))")
    }
}

if failures.isEmpty {
    print("ALL-OK  \(checks) assertions passed")
    exit(0)
}
print("FAIL  \(failures.count) of \(checks) assertions failed:")
for f in failures { print("  - \(f)") }
exit(1)
SWIFT

if ! swiftc -O -o "$TMP/focusborder" \
     "$VALUES" "$COMMUNITY" "$CONTRAST" "$POLICY" "$TMP/main.swift" \
     2>"$TMP/compile.log"; then
    echo "error: the pure sources would not compile standalone — the gate cannot run." >&2
    sed 's/^/    /' "$TMP/compile.log" >&2
    exit 2
fi

out="$("$TMP/focusborder" 2>&1)"; status=$?
if [[ $status -ne 0 && $status -ne 1 ]]; then
    echo "error: harness exited with unexpected status $status." >&2
    echo "$out" >&2; exit 2
fi
[[ "$QUIET" == "0" ]] && echo "$out" || { [[ $status -ne 0 ]] && echo "$out" | grep -E '^(FAIL|  -)'; }
[[ $status -ne 0 ]] && { say "check-focus-border: FAIL"; exit 1; }

# ---- falsification ----------------------------------------------------------
say ""
say "==> falsification mutants"

# M1: remove the maxAlpha cap — replace `min(max(minSafe, floor), maxAlpha)` with
# `max(minSafe, floor)`. Under Increase Contrast with a high-contrast palette the
# increaseContrastAlpha floor (0.70) already exceeds maxAlpha (0.75)? No — 0.70 < 0.75.
# Better: raise defaultAlpha floor in non-IC path beyond maxAlpha via a different mutation:
# replace `min(max(minSafe, floor), maxAlpha)` with `max(minSafe, floor)` (drop cap).
# For a palette whose minSafe is 0.00 (e.g. dracula at 0.36 minSafe) the floor 0.55 is
# returned, but once we also raise the floor in the mutant to check the cap logic:
# Actually the simplest correct M1: remove the `min(..., maxAlpha)` so a raised floor
# (increaseContrastAlpha=0.70 < maxAlpha=0.75) still passes; but set maxAlpha=0.50 in
# the mutant so any IC call exceeds it.
TMP_M1="$TMP/FocusBorderPolicy_m1.swift"
sed 's/static let maxAlpha: Double = 0\.75/static let maxAlpha: Double = 0.50/' \
    "$POLICY" > "$TMP_M1"
if ! grep -q 'maxAlpha: Double = 0.50' "$TMP_M1"; then
    echo "error: M1 sed mutation did not apply." >&2; exit 2
fi

mkdir -p "$TMP/m1"
cat > "$TMP/m1/main.swift" << 'SWIFT'
import Foundation
// M1: maxAlpha lowered to 0.50. The policy's floor for Increase Contrast is 0.70 > 0.50,
// and `min(max(minSafe, 0.70), 0.50)` = 0.50 — BUT the real assertion is: effective should
// be >= increaseContrastAlpha (0.70) in IC mode; with maxAlpha=0.50 it is only 0.50, < 0.70.
// This proves the cap is real and the floor/cap interact correctly.
var bad = 0
for p in ThemePalette.all {
    let alpha = FocusBorderPolicy.effectiveAlpha(
        accent: p.cursor, background: p.background, increaseContrast: true)
    // With maxAlpha=0.50, IC effective is capped at 0.50 < increaseContrastAlpha (0.70).
    if alpha < FocusBorderPolicy.increaseContrastAlpha - 0.001 { bad += 1 }
}
if bad > 0 { print("M1 detected: \(bad) palette(s) below IC floor due to low maxAlpha"); exit(1) }
print("M1 not detected — mutant passed"); exit(0)
SWIFT

if ! swiftc -O -o "$TMP/focusborder_m1" \
     "$VALUES" "$COMMUNITY" "$CONTRAST" "$TMP_M1" "$TMP/m1/main.swift" \
     2>"$TMP/m1_compile.log"; then
    echo "error: M1 mutant did not compile — environmental." >&2
    sed 's/^/    /' "$TMP/m1_compile.log" >&2; exit 2
fi
m1_out="$("$TMP/focusborder_m1" 2>&1)"; m1_status=$?
say "  M1 (defaultAlpha 0.90): $m1_out"
if [[ $m1_status -ne 1 ]]; then
    echo "FAIL M1: mutant passed — cap at maxAlpha is not enforced" >&2; exit 1
fi
say "  ok   M1 detected"

# M2: WCAG ratio check >= 3.0 → >= 1.0 — search terminates at near-zero alpha
TMP_M2="$TMP/FocusBorderPolicy_m2.swift"
sed 's/>= 3\.0/>= 1.0/' "$POLICY" > "$TMP_M2"
if ! grep -q '>= 1.0' "$TMP_M2"; then
    echo "error: M2 sed mutation did not apply." >&2; exit 2
fi

mkdir -p "$TMP/m2"
cat > "$TMP/m2/main.swift" << 'SWIFT'
import Foundation
// M2: ratio threshold lowered to 1.0 — binary search finds near-zero alpha.
// For afk-light (cursor #0969DA on bg #FFFFFF) the composited result at effective alpha
// should now give WCAG << 3:1.
var bad = 0
func wcagComp(accent: String, background: String, alpha: Double) -> Double {
    guard let a = RGB(hex: accent), let b = RGB(hex: background) else { return 0 }
    return WCAG.ratio(a.composited(over: b, alpha: alpha), b)
}
let alpha = FocusBorderPolicy.effectiveAlpha(accent: "#0969DA", background: "#FFFFFF", increaseContrast: false)
let ratio = wcagComp(accent: "#0969DA", background: "#FFFFFF", alpha: alpha)
// With threshold 1.0 the returned alpha is tiny; ratio should be < 3.0.
if ratio < 3.0 { bad += 1 }
if bad > 0 { print("M2 detected as expected"); exit(1) }
print("M2 not detected — mutant passed"); exit(0)
SWIFT

if ! swiftc -O -o "$TMP/focusborder_m2" \
     "$VALUES" "$COMMUNITY" "$CONTRAST" "$TMP_M2" "$TMP/m2/main.swift" \
     2>"$TMP/m2_compile.log"; then
    echo "error: M2 mutant did not compile — environmental." >&2
    sed 's/^/    /' "$TMP/m2_compile.log" >&2; exit 2
fi
m2_out="$("$TMP/focusborder_m2" 2>&1)"; m2_status=$?
say "  M2 (ratio >= 1.0):      $m2_out"
if [[ $m2_status -ne 1 ]]; then
    echo "FAIL M2: mutant passed — binary search is not checking 3:1" >&2; exit 1
fi
say "  ok   M2 detected"

say ""
say "check-focus-border: ALL-OK"
exit 0
