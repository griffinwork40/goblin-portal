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

    /// AppKit's window-level hit test starts at the deepest view, which is SwiftTerm's Metal
    /// surface, and answers with its nearest exposed ancestor: the window. Naming the text
    /// element as the parent of such bare drawing surfaces leads it to the text instead,
    /// without touching how the mouse is routed. The find bar has subviews and is left alone.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if !subview.isAccessibilityElement(), subview.subviews.isEmpty {
            subview.setAccessibilityParent(textElement)
        }
    }

    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        nonisolated(unsafe) var inside = false
        MainActor.assumeIsolated { inside = localPoint(fromScreen: point) != nil }
        guard inside else { return nil }
        // Something of its own under the pointer (the find bar, say), or else the text. AppKit
        // answers with this view or an ancestor when no subview claims the point.
        guard let hit = super.accessibilityHitTest(point) as AnyObject?, !(hit is NSWindow) else { return textElement }
        if let view = hit as? NSView, view === self || !view.isDescendant(of: self) { return textElement }
        return hit
    }

    /// `point` in this view, or nil when it is outside it.
    func localPoint(fromScreen point: NSPoint) -> NSPoint? {
        guard let window else { return nil }
        let local = convert(window.convertPoint(fromScreen: point), from: nil)
        return bounds.contains(local) ? local : nil
    }

    /// Echo off with line editing on: how `sudo`, `ssh` and `read -s` ask for a secret. Shell
    /// line editors (zsh, bash, fish) also turn echo off, but turn line mode off with it, so a
    /// prompt does not match. A program on the far side of ssh, or inside tmux, cannot be seen.
    var isTypingHidden: Bool {
        guard let process, process.running else { return false }
        var mode = termios()
        guard tcgetattr(process.childfd, &mode) == 0 else { return false }
        return mode.c_lflag & tcflag_t(ECHO) == 0 && mode.c_lflag & tcflag_t(ICANON) != 0
    }

    /// Asked of the first responder, which is this view when the terminal has focus.
    override var accessibilityFocusedUIElement: Any? { textElement }
}
