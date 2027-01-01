//
//  DocumentStatus+Presentation.swift
//  How a `DocumentStatus` looks in the tab strip: one mark in one colour, or nothing.
//
//  Its own file, rather than riding along in `DocumentTabStrip+Drawing.swift`, because
//  it extends a DIFFERENT type. `DocumentStatus` is declared in `SpaceDocument.swift`
//  and belongs to the document seam, not to the strip; this is the strip's chosen
//  presentation of it. Keeping it separate makes the direction of the dependency
//  legible — the strip renders the status enum, the status enum knows nothing about the
//  strip — and it means the next surface that wants to show status (an overflow-menu
//  badge, a Space-level indicator) extends this file instead of reaching into a
//  drawing routine.
//
//  The shape per state and the contrast floor are decided in `TabMarkPolicy.swift`, where
//  a headless gate can reach them. This file only supplies the preferred colours.
//

import AppKit

// MARK: - Status presentation

// Internal rather than private: the caller is `drawTab` in `DocumentTabStrip+Drawing.swift`,
// and Swift's `private` stops at this file's edge.
extension DocumentStatus {
    /// Which mark to draw, or nil for "draw nothing". The state is carried by the mark's
    /// SHAPE; the colour below only reinforces it.
    var tabMark: TabMark? {
        switch self {
        case .idle: return nil
        case .running: return .running
        case .succeeded: return .succeeded
        case .failed: return .failed
        case .attention: return .attention
        }
    }

    /// The mark's colour over `backdrop` (the tab's own fill), or nil for "draw nothing".
    ///
    /// System colours, not hex literals: they adapt to Increase Contrast and to the
    /// window's effective appearance. They do not adapt to the THEME, though, and dimmed
    /// foreground does not guarantee contrast either, so the preferred colour goes through
    /// `TabMarkContrast.legible`, which leaves it alone when it already clears 3:1.
    ///
    /// `fallback` is the terminal's own foreground, used for `.succeeded`: green would
    /// be the obvious choice and is the wrong one — a green mark on a tab is the same
    /// "there is news" weight as a red one, and a finished command is not a problem.
    /// The neutral mark says "this changed" and leaves red for the case that earned it.
    ///
    /// Call while drawing: dynamic system colours resolve for the current appearance.
    func dotColour(fallback: NSColor, backdrop: NSColor, isActive: Bool) -> NSColor? {
        let preferred: NSColor
        let alpha: Double
        switch self {
        case .idle:
            return nil
        case .running:
            // Set by OSC 133 C (TerminalPane+ShellIntegration.swift). A running command
            // is the *least* remarkable non-idle state, so it asks for the dimmest mark.
            (preferred, alpha) = (fallback, isActive ? 0.55 : 0.45)
        case .succeeded:
            (preferred, alpha) = (fallback, isActive ? 0.9 : 0.8)
        case .failed:
            (preferred, alpha) = (.systemRed, 1)
        case .attention:
            // The platform's "something wants you" colour (unread badges, sidebar dots),
            // and it does not read as a warning, which a waiting prompt is not.
            (preferred, alpha) = (.controlAccentColor, 1)
        }
        return preferred.legibleTabMark(alpha: alpha, over: backdrop, halo: !isActive)
    }
}

extension NSColor {
    /// `TabMarkContrast.legible` for AppKit callers. The hex crossing is the same one
    /// `effectiveSelectionColors()` uses, and converts catalog colours to sRGB first.
    func legibleTabMark(alpha: Double, over backdrop: NSColor, halo: Bool) -> NSColor {
        guard let colour = RGB(hex: hexString), let back = RGB(hex: backdrop.hexString) else {
            return withAlphaComponent(alpha)
        }
        let c = TabMarkContrast.legible(colour, alpha: alpha, over: back, halo: halo)
        return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1)
    }
}
