//
//  TabMarkPolicy.swift
//  What a tab's status mark and progress bar look like apart from their colour, and the
//  least contrast either may have.
//
//  **Pure and view-free — Foundation only, on purpose**, so `check-tab-marks.sh` can
//  compile it beside `ThemeContrast.swift`. Drawing lives in
//  `DocumentTabStrip+Affordances.swift` / `+Progress.swift`, which only trace these values.
//
//  WHY SHAPE. Until 2027-01-01 running, succeeded, failed and attention were the same 7pt
//  dot in four colours, so red-versus-blue was the only thing separating "it broke" from
//  "it wants you". WCAG 2.1 SC 1.4.1 (Use of Colour) asks for a second channel; VoiceOver
//  already had one (`DocumentStatus.accessibilityDescription`), sighted readers did not.
//
//  WHY THESE SHAPES. They share one 15pt box with two existing glyphs and must not be
//  mistaken for either: the close button is a bare ×, so failed is a triangle and not a
//  cross; the unsaved marker is a plain 7pt dot, so attention is a larger disc with an
//  exclamation mark cut out of it and not a plain dot.
//

import Foundation

/// The non-idle states a tab can mark. Mirrors `DocumentStatus`, which cannot be used here:
/// it is declared beside `NSView`-typed protocol members.
enum TabMark: CaseIterable {
    case running, succeeded, failed, attention

    enum Shape: CaseIterable { case ring, check, triangle, exclamationDisc }

    var shape: Shape {
        switch self {
        case .running: return .ring
        case .succeeded: return .check
        case .failed: return .triangle
        case .attention: return .exclamationDisc
        }
    }
}

enum TabMarkContrast {
    /// WCAG 2.1 SC 1.4.11 (Non-text Contrast).
    static let minimum: Double = 3.0

    /// What `legible` aims for. The excess absorbs 8-bit rounding and colour matching, so
    /// a mark computed at the floor does not land a hair under it on screen.
    static let target: Double = 3.2

    /// The soft disc behind a mark on an inactive tab, as an alpha of the mark's own colour.
    static let haloAlpha: Double = 0.22

    /// `preferred` at `alpha` over `backdrop`, pushed toward white or black only as far as
    /// it takes to clear `target`. Returns an OPAQUE colour: the alpha is already applied.
    ///
    /// With `halo`, the mark must clear the floor against the halo as well as the tab. The
    /// halo is tinted by the mark, so it is recomputed at every step.
    static func legible(_ preferred: RGB, alpha: Double, over backdrop: RGB, halo: Bool) -> RGB {
        let start = preferred.composited(over: backdrop, alpha: alpha)
        let pole: RGB = WCAG.ratio(.white, backdrop) >= WCAG.ratio(.black, backdrop) ? .white : .black
        for step in 0...50 {
            let colour = start.blended(withFraction: Double(step) / 50, toward: pole)
            if worstRatio(colour, over: backdrop, halo: halo) >= target { return colour }
        }
        return pole
    }

    /// The lower of the mark's contrast against the tab and against its own halo.
    static func worstRatio(_ colour: RGB, over backdrop: RGB, halo: Bool) -> Double {
        let plain = WCAG.ratio(colour, backdrop)
        guard halo else { return plain }
        return min(plain, WCAG.ratio(colour, colour.composited(over: backdrop, alpha: haloAlpha)))
    }
}

/// How the 2pt OSC 9;4 bar is broken up, so that error and paused are not told apart by
/// red versus yellow alone.
enum ProgressBarPattern: Equatable {
    case solid
    case broken(on: Double, off: Double)

    /// Long dashes: something interrupted this.
    static let error = ProgressBarPattern.broken(on: 12, off: 4)
    /// Short dots: still there, not moving.
    static let paused = ProgressBarPattern.broken(on: 3, off: 3)

    /// The painted runs, as x offsets, for a bar `width` points long.
    func runs(width: Double) -> [ClosedRange<Double>] {
        guard width > 0 else { return [] }
        guard case .broken(let on, let off) = self, on > 0, off >= 0 else { return [0...width] }
        return stride(from: 0, to: width, by: on + off).map { $0...min($0 + on, width) }
    }
}
