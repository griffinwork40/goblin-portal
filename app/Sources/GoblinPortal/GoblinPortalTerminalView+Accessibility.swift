//
//  GoblinPortalTerminalView+Accessibility.swift
//  Makes the terminal reachable by assistive clients, through one child text element.
//
//  WHY A CHILD ELEMENT AND NOT THE VIEW ITSELF. SwiftTerm already posts value-changed on the
//  view for every drawn frame that has changes (AppleTerminalView.swift:4275), which is up to
//  the display's refresh rate under heavy output, and there is no public switch for it. AppKit
//  drops notifications posted for a view that is not an accessibility element, so leaving the
//  view out of the tree silences those, and `TerminalAccessibilityElement` posts its own at a
//  limited rate. `check-terminal-accessibility.sh` observes both through the real AX API.
//

import AppKit

extension GoblinPortalTerminalView {
    /// AppKit declares these overrides without an actor and calls them on the main thread.
    private nonisolated var textElement: Any {
        nonisolated(unsafe) var element: Any = self
        MainActor.assumeIsolated { element = accessibilityText }
        return element
    }

    override func isAccessibilityElement() -> Bool { false }

    /// The text element first, then whatever AppKit finds in the subviews (the find bar).
    override func accessibilityChildren() -> [Any]? {
        [textElement] + (super.accessibilityChildren() ?? [])
    }

    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        // No subview of its own (the find bar, say) under the pointer: it is the text.
        guard let hit = super.accessibilityHitTest(point) as AnyObject?,
              hit !== self, !(hit is TerminalClipView) else { return textElement }
        return hit
    }

    /// Asked of the first responder, which is this view when the terminal has focus.
    override var accessibilityFocusedUIElement: Any? { textElement }
}
