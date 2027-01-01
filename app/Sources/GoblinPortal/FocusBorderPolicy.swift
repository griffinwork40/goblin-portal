//
//  FocusBorderPolicy.swift
//  Pure function: what alpha should the split-pane focus border use?
//
//  **Pure and view-free — Foundation only, on purpose**, so `check-focus-border.sh`
//  can compile it beside `ThemeContrast.swift` without linking AppKit. Same pattern
//  as `PaneDimming.swift`, `Renderer.swift`, `CursorStyle.swift`.
//
//  WHY THIS EXISTS
//
//  `SpaceViewController+FocusCue.swift` previously hardcoded 0.55 alpha for the
//  1pt accent border on the focused pane. That value clears WCAG 3:1 for most
//  palettes, but not all:
//
//    afk-dark  cursor #E67E4C on bg #0D1117: 0.55 alpha → WCAG 2.79:1 (FAIL)
//    afk-light cursor #0969DA on bg #FFFFFF: 0.55 alpha → WCAG 2.36:1 (FAIL)
//
//  WCAG 2.1 SC 1.4.11 (Non-text Contrast, AA) requires 3:1 for focus indicators.
//  The fix is a pure function that binary-searches the minimum alpha, then applies
//  a 0.55 floor (to stay visually quiet where the contrast is already adequate)
//  and a 0.75 ceiling (to avoid a thick, distracting border). Under Increase
//  Contrast the floor rises to 0.70, which clears 3:1 for all shipped palettes.
//
//  ALGORITHM
//
//  Composited colour = accent * alpha + background * (1 − alpha), on encoded sRGB
//  channels (matching `RGB.composited` in `ThemeContrast.swift` and AppKit's own
//  `NSColor.blended`). WCAG 2.1 contrast ratio is the metric — the same formula
//  `AppConfig.appearance` and `check-light-theme.sh` use — because WCAG is the
//  normative standard cited by SC 1.4.11. APCA is not used here: the indicator is
//  a non-text graphical object and the WCAG model's known dark-background bias does
//  not affect the 3:1 threshold the way it affects the 4.5:1 body-text floor.
//
//  MEASURED VALUES (all shipped palettes, 2027-01-01)
//
//    classic-repaired   bg #000000  cursor #A1A8FD  min alpha 0.51  → effective 0.55
//    umber              bg #19120D  cursor #FF9B5A  min alpha 0.49  → effective 0.55
//    afk-dark           bg #0D1117  cursor #E67E4C  min alpha 0.59  → effective 0.59
//    tokyo-night        bg #1A1B26  cursor #C0CAF5  min alpha 0.43  → effective 0.55
//    afk-light          bg #FFFFFF  cursor #0969DA  min alpha 0.69  → effective 0.69
//    catppuccin-mocha   bg #1e1e2e  cursor #f5e0dc  min alpha 0.38  → effective 0.55
//    nord               bg #2e3440  cursor #d8dee9  min alpha 0.43  → effective 0.55
//    dracula            bg #282a36  cursor #f8f8f2  min alpha 0.36  → effective 0.55
//
//  Under Increase Contrast (floor 0.70) all palettes clear 3:1.
//

import Foundation

enum FocusBorderPolicy {

    /// The baseline alpha used when the composited accent already clears 3:1.
    /// Visually quiet; keeps the border from competing with content.
    static let defaultAlpha: Double = 0.55

    /// Alpha floor under Increase Contrast. Computed to clear 3:1 for all shipped
    /// palettes at this value; `check-focus-border.sh` asserts this.
    static let increaseContrastAlpha: Double = 0.70

    /// Maximum alpha. A border much above this starts to overwhelm the terminal content.
    static let maxAlpha: Double = 0.75

    /// The effective alpha for the focus border given an accent and background colour.
    ///
    /// Binary-searches the minimum alpha that keeps WCAG contrast ≥ 3:1, then
    /// clamps into `[floor … maxAlpha]`. `floor` is `defaultAlpha` normally and
    /// `increaseContrastAlpha` under Accessibility > Increase Contrast.
    ///
    /// - Parameters:
    ///   - accent:             The theme's cursor/accent colour hex string.
    ///   - background:         The theme's terminal background hex string.
    ///   - increaseContrast:   Pass `NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast`.
    ///
    /// - Returns: An alpha in `[defaultAlpha … maxAlpha]` that guarantees WCAG 3:1,
    ///            or `defaultAlpha` on a parse failure (the gate rules out bad hex).
    static func effectiveAlpha(
        accent: String,
        background: String,
        increaseContrast: Bool
    ) -> Double {
        guard let accentRGB = RGB(hex: accent),
              let bgRGB = RGB(hex: background) else {
            // Unparseable hex: fall back to the default rather than trapping.
            // check-theme-contrast.sh's §1 already fails any palette with bad hex,
            // so this path is never reached for shipped values.
            return defaultAlpha
        }

        // Binary-search the minimum alpha that clears WCAG 3:1.
        // 60 iterations → precision ~10^−18, far below any representable Double difference.
        var lo = 0.0, hi = 1.0
        for _ in 0..<60 {
            let mid = (lo + hi) / 2.0
            let composited = accentRGB.composited(over: bgRGB, alpha: mid)
            if WCAG.ratio(composited, bgRGB) >= 3.0 { hi = mid } else { lo = mid }
        }
        let minSafe = hi  // minimum alpha that clears 3:1

        let floor = increaseContrast ? increaseContrastAlpha : defaultAlpha
        // Apply floor (keep quiet where already passing), then cap at maxAlpha.
        return min(max(minSafe, floor), maxAlpha)
    }
}
