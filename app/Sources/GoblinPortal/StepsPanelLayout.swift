//
//  StepsPanelLayout.swift
//  Where the Steps panel goes and which colours it uses: the two decisions that come down
//  to numbers. Foundation-only, gated by `check-steps-panel-policy.sh`.
//

import Foundation

enum StepsPanelPlacement: Equatable {
    /// Beside the terminal, on the right.
    case side(width: Double)
    /// Under it, when a side panel would leave the terminal too narrow.
    case below(height: Double)
    /// Under it, state line only: no room for a list.
    case stateOnly(height: Double)
    /// Not even room for that.
    case none

    /// About 57 columns at the default 14 pt font.
    static let minimumTerminalWidth = 480.0
    static let minimumTerminalHeight = 130.0
    static let sideWidth = 270.0
    static let minimumListHeight = 210.0

    /// `textScale` is 1 at the system's default text size. The panel grows with its text
    /// and the terminal's minimum does not shrink, so large text folds the panel sooner.
    static func choose(width: Double, height: Double, textScale: Double) -> StepsPanelPlacement {
        let side = (sideWidth * textScale).rounded()
        let list = (minimumListHeight * textScale).rounded()
        if width - side >= minimumTerminalWidth, height >= list { return .side(width: side) }
        let below = max(list, (height * 0.38).rounded())
        if height - below >= minimumTerminalHeight { return .below(height: below) }
        let line = (84 * textScale).rounded()
        return height - line >= minimumTerminalHeight ? .stateOnly(height: line) : .none
    }
}

/// Derived from the theme, then moved towards white or black until it is readable: the
/// default theme's quiet grey text is a choice for program output, not for this panel.
struct StepsPanelPalette {
    /// WCAG 2.1 ratios: main text, all other text, and non-text marks.
    static let mainRatio = 7.0, secondaryRatio = 4.5, markRatio = 3.0

    let background: RGB
    /// Behind the selected step and pressed buttons.
    let raised: RGB
    let main: RGB
    let secondary: RGB
    /// Focus outline and the selected step's edge.
    let accent: RGB

    init(background: RGB, foreground: RGB, accent: RGB) {
        self.background = background
        raised = background.blended(withFraction: 0.12, toward: foreground)
        let behind = [background, raised]
        main = Self.readable(foreground, on: behind, ratio: Self.mainRatio)
        secondary = Self.readable(foreground.blended(withFraction: 0.3, toward: background),
                                  on: behind, ratio: Self.secondaryRatio)
        self.accent = Self.readable(accent, on: behind, ratio: Self.markRatio)
    }

    private static func readable(_ colour: RGB, on backgrounds: [RGB], ratio: Double) -> RGB {
        let target = WCAG.ratio(.white, backgrounds[0]) > WCAG.ratio(.black, backgrounds[0]) ? RGB.white : .black
        for step in 0...20 {
            let candidate = colour.blended(withFraction: Double(step) / 20, toward: target)
            if backgrounds.allSatisfy({ WCAG.ratio(candidate, $0) >= ratio }) { return candidate }
        }
        return target
    }
}
