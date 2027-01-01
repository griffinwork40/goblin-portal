//
//  check-tab-marks-harness.swift
//  Assertions for check-tab-marks.sh, compiled against the SHIPPED TabMarkPolicy.swift (or a
//  mutant copy). The exit code is the verdict; "FAIL <case>" lines name the case.
//

import Foundation

var bad = 0, checks = 0
func expect(_ ok: Bool, _ name: String, _ detail: String) {
    checks += 1
    if !ok { bad += 1; print("FAIL \(name): \(detail)") }
}

expect(Set(TabMark.allCases.map(\.shape)).count == TabMark.allCases.count, "S1-one-shape-each",
       "\(TabMark.allCases.map { "\($0)=\($0.shape)" })")

// Representative system colours: both appearances' reds, the progress colours, and every
// accent a user can pick, because `.controlAccentColor` is theirs and not ours. AppKit owns
// the exact values; check-tab-marks-render.sh measures the live ones.
let system = ["#FF3B30", "#FF453A", "#FF383C", "#FF4245", "#007AFF", "#0A84FF", "#AF52DE", "#FF2D55",
              "#FF9500", "#FFCC00", "#28CD41", "#34C759", "#8E8E93", "#FFD60A"]
var lowest = Double.infinity
for p in ThemePalette.all {
    let bg = RGB(hex: p.background)!, fg = RGB(hex: p.chromeForeground)!
    // `contentIsDark` / `railBackground` in DocumentTabStrip+Drawing.swift; the 0.07 is held to
    // the shipped file by check-theme-contrast.sh's drift guard.
    let rail = bg.blended(withFraction: 0.07, toward: max(bg.r, bg.g, bg.b) < 0.5 ? .white : .black)
    let inks = [(fg, 0.55), (fg, 0.45), (fg, 0.9), (fg, 0.8)]
        + system.flatMap { [(RGB(hex: $0)!, 1.0), (RGB(hex: $0)!, 0.7)] }
    for (ink, alpha) in inks {
        for (tab, halo) in [(bg, false), (rail, true), (rail, false)] {
            // Rounded to 8 bits first: that is what reaches the screen.
            let c = RGB(hex: TabMarkContrast.legible(ink, alpha: alpha, over: tab, halo: halo).hex)!
            let ratio = TabMarkContrast.worstRatio(c, over: tab, halo: halo)
            lowest = min(lowest, ratio)
            expect(ratio >= TabMarkContrast.minimum, "C1-contrast",
                   "\(p.name) \(ink.hex)@\(alpha) halo \(halo) drew \(c.hex), \(ratio):1")
        }
    }
}
expect(TabMarkContrast.minimum >= 3, "C2-floor", "the floor is SC 1.4.11's 3:1, not \(TabMarkContrast.minimum)")
// A colour that is already legible is left alone.
expect(TabMarkContrast.legible(.white, alpha: 1, over: .black, halo: false).hex == "#FFFFFF",
       "C3-untouched", "white on black was altered")

let error = ProgressBarPattern.error.runs(width: 120), paused = ProgressBarPattern.paused.runs(width: 120)
expect(ProgressBarPattern.solid.runs(width: 120).count == 1, "P1-solid", "solid has gaps")
expect(error.count >= 3 && paused.count >= 2 * error.count, "P2-patterns",
       "error \(error.count) runs, paused \(paused.count)")
expect((error + paused).allSatisfy { $0.lowerBound >= 0 && $0.upperBound <= 120 }, "P3-in-bounds", "a run leaves the bar")
expect(ProgressBarPattern.paused.runs(width: 0).isEmpty, "P4-empty", "0% paused painted something")

print(bad == 0 ? "ALL-OK \(checks) assertions, lowest contrast \(String(format: "%.2f", lowest)):1" : "\(bad) of \(checks) failed")
exit(bad == 0 ? 0 : 1)
