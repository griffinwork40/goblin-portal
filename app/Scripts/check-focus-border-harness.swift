//
//  check-focus-border-harness.swift
//  Assertions for check-focus-border.sh, compiled against the SHIPPED FocusBorderPolicy.swift
//  (or a mutant copy of it). The exit code is the verdict; "FAIL <case>" lines name the case.
//

import Foundation

var bad = 0, checks = 0
func expect(_ ok: Bool, _ name: String, _ detail: String) {
    checks += 1
    if !ok { bad += 1; print("FAIL \(name): \(detail)") }
}

/// Contrast of the border as DRAWN: composited, then rounded to 8-bit channels.
func drawn(_ accent: String, _ background: String, _ alpha: Double) -> Double {
    let bg = RGB(hex: background)!
    return WCAG.ratio(RGB(hex: RGB(hex: accent)!.composited(over: bg, alpha: alpha).hex)!, bg)
}

for p in ThemePalette.all {
    for more in [false, true] {
        let alpha = FocusBorderPolicy.effectiveAlpha(
            accent: p.cursor, background: p.background, increaseContrast: more)
        let ratio = drawn(p.cursor, p.background, alpha)
        let label = "\(p.name) alpha \(alpha) gives \(ratio):1"
        expect(ratio >= (more ? 4.5 : 3), more ? "B2-increased-4.5" : "B1-normal-3", label)
        expect(alpha >= (more ? 0.70 : 0.55) && alpha <= 1, "B3-baseline", label)
        // A dimmed peer's background is the theme background over itself, so it is the same
        // neighbour. Stated as arithmetic rather than left as a claim in a comment.
        let bg = RGB(hex: p.background)!
        expect(bg.composited(over: bg, alpha: 0.7).hex == bg.hex, "B4-dimmed-peer", p.name)
        print(String(format: "  %@ %@ alpha %.2f  %.2f:1", p.name, more ? "increased" : "normal", alpha, ratio))
    }
}
// The two palettes the old constant failed. If they passed, the policy would be decoration.
expect(drawn("#E67E4C", "#0D1117", 0.55) < 3, "B5-old-constant", "afk-dark passes at 0.55")
expect(drawn("#0969DA", "#FFFFFF", 0.55) < 3, "B5-old-constant", "afk-light passes at 0.55")
// A user cursor colour that needs more than the old 0.75 cap, and one that cannot get there.
let grey = FocusBorderPolicy.effectiveAlpha(accent: "#6A6A6A", background: "#000000", increaseContrast: false)
expect(drawn("#6A6A6A", "#000000", grey) >= 3, "B6-dim-accent", "alpha \(grey)")
expect(FocusBorderPolicy.effectiveAlpha(accent: "#202020", background: "#000000", increaseContrast: false) > 0.99,
       "B7-unreachable", "must fall back to full strength")
expect(FocusBorderPolicy.effectiveAlpha(accent: "nope", background: "#000000", increaseContrast: false) == 0.55,
       "B8-bad-hex", "must fall back to the baseline")
print(bad == 0 ? "ALL-OK \(checks) assertions" : "\(bad) of \(checks) failed")
exit(bad == 0 ? 0 : 1)
