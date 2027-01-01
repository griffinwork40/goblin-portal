//
//  SpaceViewController+FocusCue.swift
//  Accent-border focus cue for split panes — the visible complement to hollow cursor.
//
//  WHY THIS EXISTS
//
//  Under the default theme (classic-repaired) unfocused panes are practically not dimmed:
//  body text sits just above the Lc 45 floor, so `PaneDimming.effectiveOpacity` returns
//  0.99. SwiftTerm's hollow unfocused cursor would then be the sole split-focus cue, which
//  is subtle enough to be missed. This file supplies a second cue that never touches text
//  contrast: a 1pt border layer on the focused pane's TerminalClipView, coloured from
//  `config.effectiveAccent` at the alpha `FocusBorderPolicy.effectiveAlpha` picks to reach
//  3:1 (4.5:1 under Increase Contrast) against the theme background.
//
//  DESIGN CHOICE — always show when split, not only when dimming is ineffective
//
//  The cue is shown whenever a tab has ≥ 2 panes, regardless of the effective opacity.
//  Rationale: dimming and a border address different perceptual channels. Dimming draws
//  the eye away from unfocused panes; the border draws it toward the focused one. They
//  are complementary, not substitutes. Showing the border only when opacity == 1.0 would
//  make its behaviour theme-dependent (visible under classic-repaired, absent under
//  umber), which is harder to reason about and harder to test than "always with splits".
//  A user who finds the border redundant may want a `showFocusBorder: false` config key
//  to disable it — no such key exists in `ConfigFile`/`AppConfig` yet; wire only if
//  daily-drive reveals the demand (tracked in #249).
//
//  IMPLEMENTATION
//
//  A `CALayer` named `"goblin.focusBorder"` is added to the focused pane's
//  `TerminalClipView.layer`. It is sized to the clip view's bounds with an inset of
//  0.5pt so the 1pt stroke is entirely INSIDE the pane — it never overlaps the divider
//  or a neighbouring pane's pixel row, and it never covers a terminal cell (it is drawn
//  on the inside face of the clip, where the cell grid has already ended). The layer is
//  removed from every non-focused pane. CALayer add/remove is used rather than
//  `alphaValue` because the clip view's own `alphaValue` is already managed by
//  `updateSplitDimming`; stacking two opacity-animated properties on the same view
//  produces unpredictable compositing.
//
//  RESIZE TRACKING
//
//  `SplitContainerView.layout()` resizes pane frames on every window resize and divider
//  drag without re-running `updateFocusCue`, so `TerminalClipView.layout()` re-frames
//  the border on every layout pass. The layer name and the inset rule both live on
//  `TerminalClipView` (`focusBorderLayerName`, `focusBorderFrame(in:)`) so this file and
//  the view cannot disagree about either.
//
//  `update(focusCue:accentColor:)` is called from `updateSplitDimming` after the
//  dimming pass, so a single code path drives both effects for every focus-change event:
//  ⌘⇧H/J/K/L, clicks, splits, collapse, tab switch, and ⌘R reload.
//
//  LIVE ACCENT-COLOUR REFRESH (#249)
//
//  When no theme is set (`"preset": "classic"`), `effectiveAccent` falls back to
//  `NSColor.controlAccentColor` (Config+Chrome.swift:102) — a dynamic catalog colour.
//  `.cgColor` on a catalog colour resolves for the current appearance at the moment of
//  the call, so a System Settings accent-colour change made mid-session was only
//  reflected at the next `apply(config:)` call. The observer added in
//  `subscribeToSystemColorChanges()` catches `NSColor.systemColorsDidChangeNotification`
//  and re-runs `updateSplitDimming` so the border colour updates immediately.
//
//  Increase Contrast changes the border's alpha, and NSWorkspace announces that on its OWN
//  notification centre, so the same subscription observes
//  `accessibilityDisplayOptionsDidChangeNotification` there too.
//
//  `SpaceViewController.viewDidLoad()` calls `subscribeToSystemColorChanges()` once.
//  `systemColorObserver` holds a `DisplayObservers`, which removes both observations when
//  it is released: by `unsubscribeFromSystemColorChanges()` or with the controller.
//
//  WHAT IS NOT VERIFIED
//
//  Rendering is unverified by an automated gate — the border is a CALayer mutation and
//  requires a live window. Visual correctness (border visible, correct colour, animates
//  on focus change, disappears after collapse) is documented in
//  `.afk/verification/focus-cue-checklist.md` for daily-drive confirmation.
//  Case K (border tracks resize) is gated mechanically by `check-focus-cue.sh`.
//

import AppKit

extension SpaceViewController {

    // MARK: - System accent-colour subscription

    /// Subscribe to `NSColor.systemColorsDidChangeNotification` so that a mid-session
    /// System Settings accent-colour change is reflected in the focus border immediately,
    /// without requiring a `⌘R` config reload.
    ///
    /// The colour half only matters when `effectiveAccent` resolves to `NSColor.controlAccentColor` —
    /// i.e. when `"preset": "classic"` is active or the theme has no cursor colour.
    /// Under a real theme the colour is a fixed hex value and the notification fires
    /// harmlessly (re-running `updateSplitDimming` is cheap and idempotent).
    ///
    /// Called once from `viewDidLoad()`.
    func subscribeToSystemColorChanges() {
        // Re-resolve the accent and repaint the focus border. A no-op without a split.
        //
        // `MainActor.assumeIsolated` is safe because `queue: .main` (below) guarantees the
        // closure arrives on the main thread — the same guarantee `AppearanceObserver.swift`
        // relies on for its NSApp KVO callback. Not `DispatchQueue.main.async`, which would
        // leave a frame where the old colour is still painted.
        let repaint: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let active = self.activeDocument else { return }
                self.updateSplitDimming(for: active)
            }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        systemColorObserver = DisplayObservers([
            (.default, NotificationCenter.default.addObserver(
                forName: NSColor.systemColorsDidChangeNotification,
                object: nil, queue: .main, using: repaint)),
            (workspace, workspace.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                object: nil, queue: .main, using: repaint)),
        ])
    }

    /// Remove the system-colour observer. Called when the Space is torn down.
    ///
    /// Releasing the `DisplayObservers` is what removes both observations.
    func unsubscribeFromSystemColorChanges() {
        systemColorObserver = nil
    }

    // MARK: - Focus cue (accent border on the focused pane)

    /// Update the 1pt accent border that marks the focused pane.
    ///
    /// Called from `updateSplitDimming` after the opacity pass. `leaves` and
    /// `focusedView` are the same values already computed there — passed in to
    /// avoid repeating `gatherLeaves` and `firstResponder` queries.
    ///
    /// - Parameters:
    ///   - leaves:      All visible leaf panes for the current tab.
    ///   - focusedView: The `documentView` (`TerminalClipView`) of the focused pane,
    ///                  or `nil` when no pane has focus yet.
    ///   - accentColor: `config.effectiveAccent` — the theme's cursor/accent colour.
    func updateFocusCue(
        leaves: [LeafPane],
        focusedView: NSView?,
        accentColor: NSColor
    ) {
        guard leaves.count > 1 else {
            // Single-pane tab: remove any stale border (e.g. after collapse).
            removeFocusBorder(from: leaves.first?.view)
            return
        }

        // Resolve the accent CGColor once. `.cgColor` resolves a dynamic catalog
        // colour (like `NSColor.controlAccentColor`) for the current appearance at
        // the moment of call — which is correct now that `subscribeToSystemColorChanges()`
        // re-runs this path whenever the system accent changes mid-session (#249).
        let policyAlpha = FocusBorderPolicy.effectiveAlpha(
            accent: config.effectiveAccent.hexString,
            background: config.effectiveBackground.hexString,
            increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        )
        let borderCGColor = accentColor.withAlphaComponent(policyAlpha).cgColor

        for leaf in leaves {
            if leaf.view === focusedView {
                addFocusBorder(to: leaf.view, color: borderCGColor)
            } else {
                removeFocusBorder(from: leaf.view)
            }
        }
    }

    // MARK: - Private layer helpers

    /// Add (or update) the focus border layer on `view`.
    ///
    /// If the layer already exists (e.g. after a resize or theme reload), its
    /// frame and colour are refreshed in place rather than replaced, to avoid
    /// the implicit animation a layer-tree mutation would trigger.
    private func addFocusBorder(to view: NSView?, color: CGColor) {
        guard let hostLayer = view?.layer else { return }

        let border: CALayer
        if let existing = hostLayer.sublayers?.first(where: { $0.name == TerminalClipView.focusBorderLayerName }) {
            border = existing
        } else {
            let newLayer = CALayer()
            newLayer.name = TerminalClipView.focusBorderLayerName
            newLayer.zPosition = 1000   // above cell content; below any overlay views
            hostLayer.addSublayer(newLayer)
            border = newLayer
        }

        // Disable the implicit position/bounds/colour animations that CALayer applies
        // by default: the border should snap with focus, not lag behind it. The frame
        // is set here too; TerminalClipView.layout() keeps it current on every resize.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        border.frame = TerminalClipView.focusBorderFrame(in: hostLayer.bounds)
        border.borderWidth = 1.0
        border.borderColor = color
        CATransaction.commit()
    }

    /// Remove the focus border layer from `view` if one is present.
    private func removeFocusBorder(from view: NSView?) {
        guard let sublayers = view?.layer?.sublayers else { return }
        for layer in sublayers where layer.name == TerminalClipView.focusBorderLayerName {
            layer.removeFromSuperlayer()
        }
    }
}

/// Notification observations that end when this object is released. One object rather than a
/// second stored token because the two live on different notification centres, and
/// `SpaceViewController.deinit` only knows the default one.
private final class DisplayObservers: NSObject {
    private let tokens: [(NotificationCenter, any NSObjectProtocol)]
    init(_ tokens: [(NotificationCenter, any NSObjectProtocol)]) { self.tokens = tokens }
    deinit { for (centre, token) in tokens { centre.removeObserver(token) } }
}
