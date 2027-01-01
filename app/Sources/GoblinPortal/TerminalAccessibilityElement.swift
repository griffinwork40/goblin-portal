//
//  TerminalAccessibilityElement.swift
//  The text area an assistive client reads: queries, geometry, change notifications.
//
//  Separate from the view because the view must stay out of the accessibility tree; see
//  GoblinPortalTerminalView+Accessibility.swift. Index arithmetic is in
//  TerminalAccessibilityText.swift, copying in +AccessibilitySnapshot.swift.
//
//  IDLE COST. Nothing here runs until a client reads text. The first read turns on
//  SwiftTerm's `notifyUpdateChanges`, which makes each drawn frame call `contentDidChange()`.
//  If nobody reads for `unansweredLimit` notifications, and VoiceOver is off, it turns off.
//

import AppKit

/// AppKit declares these overrides without an actor but calls them on
/// the main thread, so each goes through `onMain`, which traps on any other thread. All stored
/// state is `@MainActor`.
@MainActor
final class TerminalAccessibilityElement: NSAccessibilityElement {
    private unowned let view: GoblinPortalTerminalView
    private(set) var isWatching = false
    private(set) var cache = TerminalAXCache()
    /// Snapshots taken; the gate reads it to prove that output alone takes none.
    private(set) var captures = 0

    private var document: TerminalAXDocument?
    private var selection: NSRange?
    private var isBlockSelection = false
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
        setAccessibilityParent(view)
    }

    private nonisolated func onMain<T>(_ body: @MainActor (TerminalAccessibilityElement) -> T) -> T {
        nonisolated(unsafe) let element = self
        nonisolated(unsafe) var result: T?
        MainActor.assumeIsolated { result = body(element) }
        return result!
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: Snapshot

    private func refresh() -> TerminalAXDocument {
        let result = view.captureAccessibilityDocument(cache: &cache)
        captures += 1
        document = result.document
        selection = result.selection
        isBlockSelection = result.isBlockSelection
        capturedAt = now
        return result.document
    }

    /// The snapshot for a client's query.
    private var text: TerminalAXDocument {
        unanswered = 0
        if !isWatching {
            isWatching = true
            view.notifyUpdateChanges = true
        }
        if let document, now - capturedAt < Self.reuse { return document }
        return refresh()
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
        let document = refresh()
        let selected = selectedRange
        let changed = posted.map { $0.lines != document.lines || $0.firstRow != document.firstRow } ?? true
        let moved = posted.map { $0.selected != selected } ?? true
        posted = (document.lines, document.firstRow, selected)
        if changed { NSAccessibility.post(element: self, notification: .valueChanged) }
        if moved { NSAccessibility.post(element: self, notification: .selectedTextChanged) }
        speak(document, changed: changed)
        guard changed || moved else { return }
        unanswered += 1
        if unanswered >= Self.unansweredLimit, !NSWorkspace.shared.isVoiceOverEnabled {
            isWatching = false
            view.notifyUpdateChanges = false
        }
    }

    private func speak(_ document: TerminalAXDocument, changed: Bool) {
        if let text = speech.update(document, changed: changed,
                                    isCurrentPane: isAccessibilityFocused(), at: now) {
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
        onMain { me in (me.view.processDelegate as? TerminalPane)?.accessibilityName } ?? "Terminal"
    }
    override func accessibilityWindow() -> Any? { onMain { me in me.view.window } }
    override func accessibilityTopLevelUIElement() -> Any? { onMain { me in me.view.window } }
    override func isAccessibilityEnabled() -> Bool { true }
    override func isAccessibilityFocused() -> Bool {
        onMain { me in me.view.window?.isKeyWindow == true && me.view.window?.firstResponder === me.view }
    }
    override func setAccessibilityFocused(_ focused: Bool) {
        if focused { onMain { me in _ = me.view.window?.makeFirstResponder(me.view) } }
    }
    override func accessibilityFrame() -> NSRect { onMain { me in me.screenRect(me.view.bounds) } }

    /// Read-only: text reaches a shell by typing, and setting a value has no meaning here.
    override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        let name = NSStringFromSelector(selector)
        if name.hasPrefix("setAccessibility") { return name == "setAccessibilityFocused:" }
        return super.isAccessibilitySelectorAllowed(selector)
    }

    // MARK: Text

    override func accessibilityValue() -> Any? { onMain { me in me.text.value } }
    override func accessibilityNumberOfCharacters() -> Int { onMain { me in me.text.length } }
    override func accessibilityVisibleCharacterRange() -> NSRange { onMain { me in me.text.visibleRange } }
    override func accessibilityInsertionPointLineNumber() -> Int { onMain { me in me.text.cursorLine } }
    override func accessibilitySelectedTextRange() -> NSRange {
        onMain { me in
            _ = me.text
            return me.selectedRange
        }
    }
    override func accessibilitySelectedTextRanges() -> [NSValue]? {
        [NSValue(range: accessibilitySelectedTextRange())]
    }
    override func accessibilitySelectedText() -> String? {
        onMain { me in
            let document = me.text
            // A block selection is not one range, so its text comes from the terminal.
            if me.selection != nil, me.isBlockSelection { return me.view.getSelection() }
            return document.string(in: me.selectedRange)
        }
    }
    override func accessibilityLine(for index: Int) -> Int { onMain { me in me.text.line(forIndex: index) } }
    override func accessibilityRange(forLine line: Int) -> NSRange {
        onMain { me in me.text.range(forLine: line) } ?? NSRange(location: NSNotFound, length: 0)
    }
    override func accessibilityString(for range: NSRange) -> String? { onMain { me in me.text.string(in: range) } }
    override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        accessibilityString(for: range).map { NSAttributedString(string: $0) }
    }
    override func accessibilityRange(for index: Int) -> NSRange {
        onMain { me in
            let document = me.text
            guard index >= 0, index < document.length else {
                return NSRange(location: NSNotFound, length: 0)
            }
            let line = document.line(forIndex: index)
            guard let whole = document.range(forLine: line) else { return NSRange(location: index, length: 1) }
            let cells = document.lines[line].row.cells(forUnit: index - whole.location)
            let start = document.index(line: line, column: cells.lowerBound)
            let end = document.index(line: line, column: cells.upperBound)
            return NSRange(location: start, length: max(1, end - start))
        }
    }

    // MARK: Geometry

    /// SwiftTerm's cell size is internal; the frame that fits the grid exactly is not.
    private func cellSize(_ document: TerminalAXDocument) -> NSSize {
        let fit = view.getOptimalFrameSize().size
        return NSSize(width: fit.width / CGFloat(max(1, document.columns)),
                      height: fit.height / CGFloat(max(1, document.viewportRows)))
    }

    override func accessibilityFrame(for range: NSRange) -> NSRect {
        onMain { me in
            let document = me.text
            guard let cells = document.cells(for: range) else { return .zero }
            let size = me.cellSize(document)
            // Unflipped view: row 0 is at the top of the bounds.
            return me.screenRect(NSRect(
                x: CGFloat(cells.columns.lowerBound) * size.width,
                y: me.view.bounds.height - CGFloat(cells.rows.upperBound) * size.height,
                width: CGFloat(cells.columns.count) * size.width,
                height: CGFloat(cells.rows.count) * size.height))
        }
    }

    override func accessibilityRange(for point: NSPoint) -> NSRange {
        onMain { me in
            let document = me.text
            let size = me.cellSize(document)
            guard let window = me.view.window, size.width > 0, size.height > 0 else {
                return NSRange(location: NSNotFound, length: 0)
            }
            let local = me.view.convert(window.convertPoint(fromScreen: point), from: nil)
            guard me.view.bounds.contains(local) else { return NSRange(location: NSNotFound, length: 0) }
            return document.range(atViewportRow: Int((me.view.bounds.height - local.y) / size.height),
                                  column: Int(local.x / size.width))
        }
    }

    private func screenRect(_ rect: NSRect) -> NSRect {
        guard let window = view.window else { return rect }
        return window.convertToScreen(view.convert(rect, to: nil))
    }
}
