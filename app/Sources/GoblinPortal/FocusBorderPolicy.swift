//
//  FocusBorderPolicy.swift
//  Pure function: what alpha should the split-pane focus border use?
//
//  **Pure and view-free — Foundation only, on purpose**, so `check-focus-border.sh`
//  can compile it beside `ThemeContrast.swift` without linking AppKit. Same pattern
//  as `PaneDimming.swift`, `Renderer.swift`, `CursorStyle.swift`.
//
//  WHY THIS EXISTS. The 1pt accent border was drawn at a hardcoded 0.55 alpha. That is
//  below WCAG 2.1 SC 1.4.11's 3:1 for afk-dark (2.79:1) and afk-light (2.36:1).
//
//  WHAT IT IS MEASURED AGAINST. The theme background, which is the colour on both sides of
//  the line. Inside it is the focused pane's own padding. Outside, `focusBorderFrame` leaves
//  0.5pt of the same pane before the 1pt divider. A dimmed peer does not change that: its
//  background is the theme background faded over the theme background. NOT measured: the
//  divider hairline itself (foreground at 0.15), or a program that paints its own background
//  up to the pane's edge.
//
//  The accent is composited on encoded sRGB channels (`RGB.composited`), matching AppKit.
//

import Foundation

enum FocusBorderPolicy {

    /// The quiet baseline, used when it already gives enough contrast.
    static let defaultAlpha: Double = 0.55

    /// The baseline under Accessibility > Display > Increase contrast.
    static let increaseContrastAlpha: Double = 0.70

    /// The contrast to reach. SC 1.4.11's 3:1, or the 4.5:1 text ratio when more contrast was
    /// asked for, each with enough margin that 8-bit rounding cannot drop below it.
    static func targetRatio(increaseContrast: Bool) -> Double { increaseContrast ? 4.7 : 3.2 }

    /// The smallest alpha at or above the baseline that reaches `targetRatio`.
    ///
    /// There is no upper cap: a quiet border that cannot be seen is not worth having, and no
    /// shipped palette needs more than about 0.95. A user's own cursor colour may be too close
    /// to their background to reach the target at all; that returns 1, the best available.
    /// Unparseable hex returns the baseline (shipped palettes are gated against it).
    static func effectiveAlpha(accent: String, background: String, increaseContrast: Bool) -> Double {
        let baseline = increaseContrast ? increaseContrastAlpha : defaultAlpha
        guard let accentRGB = RGB(hex: accent), let bgRGB = RGB(hex: background) else { return baseline }
        let target = targetRatio(increaseContrast: increaseContrast)
        var lo = 0.0, hi = 1.0
        for _ in 0..<40 {
            let mid = (lo + hi) / 2
            if WCAG.ratio(accentRGB.composited(over: bgRGB, alpha: mid), bgRGB) >= target { hi = mid } else { lo = mid }
        }
        return max(hi, baseline)
    }
}
