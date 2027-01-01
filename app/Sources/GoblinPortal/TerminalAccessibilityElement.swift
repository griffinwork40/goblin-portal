//
//  TerminalAccessibilityElement.swift
//  The text area an assistive client reads: queries, geometry, change notifications.
//
//  Separate from the view because the view must stay out of the accessibility tree; see
//  GoblinPortalTerminalView+Accessibility.swift. Index arithmetic is in
//  TerminalAccessibilityText.swift, copying in +AccessibilitySnapshot.swift.
//
//  IDLE COST. Nothing here runs until a client reads text or VoiceOver starts. That turns on
//  SwiftTerm's `notifyUpdateChanges`, which makes each drawn frame call `contentDidChange()`.
//  If nobody reads for `unansweredLimit` notifications, and VoiceOver is off, it turns off.
//
//  LIFETIME. AppKit or a client can keep this element after its pane has closed, so the view
//  is weak and every query has an answer for "there is no terminal any more".
//

import AppKit

/// AppKit declares these overrides without an actor but calls them on
/// the main thread, so each goes through `onMain`, which traps on any other thread. All stored
/// state is `@MainActor`.
@MainActor
final class TerminalAccessibilityElement: NSAccessibilityElement {
    private weak var view: GoblinPortalTerminalView?
    private(set) var isWatching = false
    private(set) var cache = TerminalAXCache()
    /// Snapshots taken; the gate reads it to prove that output alone takes none.
    private(set) var captures = 0

    private var document: TerminalAXDocument?
    private var selection: NSRange?
    /// A block selection is not one range, so its text is kept beside the nearest range.
    private var blockText: String?
    private var capturedAt: TimeInterval = 0
    private var coalescer = TerminalAXCoalescer()
    private var speech = TerminalOutputSpeech()
    private var speechScheduled = false
    private var posted: (lines: [TerminalAXDocument.Line], firstRow: Int, selected: NSRange)?
    private var unanswered = 0

    static let unansweredLimit = 40
    /// Queries arrive in bursts that must agree with each other, so a snapshot is reused for
    /// this long before the terminal is looked at again.
    static let reuse: TimeInterval = 0.05

    init(view: GoblinPortalTerminalView) {
        self.view = view
        super.init()
    }

    /// Runs `body` with the view, or answers `detached` when the view is gone.
    private nonisolated func onMain<T>(
        _ detached: T, _ body: @MainActor (TerminalAccessibilityElement, GoblinPortalTerminalView) -> T
    ) -> T {
        nonisolated(unsafe) let element = self
        nonisolated(unsafe) var result = detached
        MainActor.assumeIsolated {
            if let view = element.view { result = body(element, view) }
        }
        return result
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: Snapshot

    private func refresh(_ view: GoblinPortalTerminalView) -> TerminalAXDocument {
        let result = view.captureAccessibilityDocument(cache: &cache)
        captures += 1
        document = result.document
        selection = result.selection
        blockText = result.blockText
        capturedAt = now
        return result.document
    }

    /// The snapshot for a client's query.
    private func text(_ view: GoblinPortalTerminalView) -> TerminalAXDocument {
        unanswered = 0
        watch(view)
        if let document, now - capturedAt < Self.reuse { return document }
        return refresh(view)
    }

    private func watch(_ view: GoblinPortalTerminalView) {
        guard !isWatching else { return }
        isWatching = true
        view.notifyUpdateChanges = true
    }

    /// A screen reader started. It may say nothing about this pane until something changes, so
    /// waiting for its first query could lose the next output. This also notes where the text
    /// ends now, so that only what follows is spoken.
    func screenReaderStarted() {
        guard let view else { return }
        watch(view)
        contentDidChange()
    }

    private var selectedRange: NSRange {
        selection ?? NSRange(location: document?.insertionIndex ?? 0, length: 0)
    }

    // MARK: Changes

    /// Called on main for each drawn frame while `isWatching` (GoblinPortalTerminalView).
    func contentDidChange() {
        guard isWatching else { return }
        switch coalescer.changed(at: now) {
        case .nothing: return
        case .now: postChanges()
        case .after(let delay):
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                self.coalescer.fired(at: self.now)
                self.postChanges()
            }
        }
    }

    private func postChanges() {
        guard let view else { return }
        let document = refresh(view)
        let selected = selectedRange
        let changed = posted.map { $0.lines != document.lines || $0.firstRow != document.firstRow } ?? true
        let moved = posted.map { $0.selected != selected } ?? true
        posted = (document.lines, document.firstRow, selected)
        if changed { NSAccessibility.post(element: self, notification: .valueChanged) }
        if moved { NSAccessibility.post(element: self, notification: .selectedTextChanged) }
        speak(document, changed: changed, in: view)
        guard changed || moved else { return }
        unanswered += 1
        if unanswered >= Self.unansweredLimit, !ScreenReader.shared.isRunning {
            isWatching = false
            view.notifyUpdateChanges = false
        }
    }

    private func speak(_ document: TerminalAXDocument, changed: Bool, in view: GoblinPortalTerminalView) {
        // Not allowed still updates `speech`, so output from that time is never spoken later.
        let allowed = TerminalOutputSpeech.isAllowed(
            screenReaderRunning: ScreenReader.shared.isRunning, isFocusedPane: isAccessibilityFocused())
        if let text = speech.update(document, changed: changed, isCurrentPane: allowed, at: now) {
            TerminalAnnouncer.post(text, view.window)
        }
        guard speech.isWaiting, !speechScheduled else { return }
        speechScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + TerminalOutputSpeech.quiet) { [weak self] in
            guard let self else { return }
            self.speechScheduled = false
            self.contentDidChange()  // the same limited path, so this adds no extra posts
        }
    }

    // MARK: Identity

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
    override func accessibilityIdentifier() -> String? { "terminal" }
    override func accessibilityLabel() -> String? {
        onMain("Terminal") { _, view in
            (view.processDelegate as? TerminalPane)?.accessibilityName ?? "Terminal"
        }
    }
    /// The nearest ancestor that is itself exposed. The view is not, so naming it would give a
    /// client a parent whose children it cannot list.
    override func accessibilityParent() -> Any? {
        onMain(nil) { _, view in NSAccessibility.unignoredAncestor(of: view) }
    }
    override func accessibilityWindow() -> Any? { onMain(nil) { _, view in view.window } }
    override func accessibilityTopLevelUIElement() -> Any? { onMain(nil) { _, view in view.window } }
    override func isAccessibilityEnabled() -> Bool { onMain(false) { _, _ in true } }
    override func isAccessibilityFocused() -> Bool {
        onMain(false) { _, view in view.window?.isKeyWindow == true && view.window?.firstResponder === view }
    }
    override func setAccessibilityFocused(_ focused: Bool) {
        if focused { onMain(()) { _, view in _ = view.window?.makeFirstResponder(view) } }
    }
    override func accessibilityFrame() -> NSRect {
        onMain(.zero) { _, view in Self.screenRect(view.bounds, in: view) }
    }
    /// True at a hidden-typing prompt. Read when asked; nothing polls for it.
    override func isAccessibilityProtectedContent() -> Bool {
        onMain(false) { _, view in view.isTypingHidden }
    }

    /// Read-only: text reaches a shell by typing, and setting a value has no meaning here.
    override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        let name = NSStringFromSelector(selector)
        if name.hasPrefix("setAccessibility") { return name == "setAccessibilityFocused:" }
        return super.isAccessibilitySelectorAllowed(selector)
    }

    // MARK: Text

    override func accessibilityValue() -> Any? { onMain("") { me, view in me.text(view).value } }
    override func accessibilityNumberOfCharacters() -> Int { onMain(0) { me, view in me.text(view).length } }
    override func accessibilityVisibleCharacterRange() -> NSRange { onMain(NSRange()) { me, view in me.text(view).visibleRange } }
    override func accessibilityInsertionPointLineNumber() -> Int { onMain(0) { me, view in me.text(view).cursorLine } }
    override func accessibilitySelectedTextRange() -> NSRange {
        onMain(NSRange()) { me, view in
            _ = me.text(view)
            return me.selectedRange
        }
    }
    override func accessibilitySelectedTextRanges() -> [NSValue]? {
        [NSValue(range: accessibilitySelectedTextRange())]
    }
    override func accessibilitySelectedText() -> String? {
        onMain(nil) { me, view in
            let document = me.text(view)
            return me.blockText ?? document.string(in: me.selectedRange)
        }
    }
    override func accessibilityLine(for index: Int) -> Int { onMain(0) { me, view in me.text(view).line(forIndex: index) } }
    override func accessibilityRange(forLine line: Int) -> NSRange {
        onMain(nil) { me, view in me.text(view).range(forLine: line) } ?? Self.nowhere
    }
    override func accessibilityString(for range: NSRange) -> String? { onMain(nil) { me, view in me.text(view).string(in: range) } }
    override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        accessibilityString(for: range).map { NSAttributedString(string: $0) }
    }
    override func accessibilityRange(for index: Int) -> NSRange {
        onMain(nil) { me, view in me.text(view).characterRange(at: index) } ?? Self.nowhere
    }

    // MARK: Geometry

    /// SwiftTerm's cell size is internal; the frame that fits the grid exactly is not.
    private static func cellSize(_ document: TerminalAXDocument, in view: GoblinPortalTerminalView) -> NSSize {
        let fit = view.getOptimalFrameSize().size
        return NSSize(width: fit.width / CGFloat(max(1, document.columns)),
                      height: fit.height / CGFloat(max(1, document.viewportRows)))
    }

    override func accessibilityFrame(for range: NSRange) -> NSRect {
        onMain(.zero) { me, view in
            let document = me.text(view)
            guard let cells = document.cells(for: range) else { return .zero }
            let size = Self.cellSize(document, in: view)
            // Unflipped view: row 0 is at the top of the bounds.
            return Self.screenRect(NSRect(
                x: CGFloat(cells.columns.lowerBound) * size.width,
                y: view.bounds.height - CGFloat(cells.rows.upperBound) * size.height,
                width: CGFloat(cells.columns.count) * size.width,
                height: CGFloat(cells.rows.count) * size.height), in: view)
        }
    }

    override func accessibilityRange(for point: NSPoint) -> NSRange {
        onMain(Self.nowhere) { me, view in
            let document = me.text(view)
            let size = Self.cellSize(document, in: view)
            guard size.width > 0, size.height > 0, let local = view.localPoint(fromScreen: point) else {
                return Self.nowhere
            }
            return document.range(atViewportRow: Int((view.bounds.height - local.y) / size.height),
                                  column: Int(local.x / size.width))
        }
    }

    private nonisolated static let nowhere = NSRange(location: NSNotFound, length: 0)

    private static func screenRect(_ rect: NSRect, in view: NSView) -> NSRect {
        guard let window = view.window else { return rect }
        return window.convertToScreen(view.convert(rect, to: nil))
    }
}
