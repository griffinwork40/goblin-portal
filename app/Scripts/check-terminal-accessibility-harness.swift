//
//  check-terminal-accessibility-harness.swift
//  Cases for check-terminal-accessibility.sh: a real terminal view, synthetic text, the
//  NSAccessibility methods a client calls, and the AX API aimed at this process only.
//
//  The window is on screen but invisible (alpha 0, clicks pass through), because SwiftTerm
//  draws no frames for a window off screen. It reports itself as key without taking focus.
//
//  Arguments name the groups to run (text, client, say, focus); none means all. A mutant runs
//  only its own group, so a step it has nothing to do with cannot decide its result. Cases
//  that need no long-lived pane are in check-terminal-accessibility-cases.swift.
//
import AppKit
import ApplicationServices
import SwiftTerm
@testable import GoblinPortal

nonisolated(unsafe) var bad = 0
func check(_ id: String, _ condition: Bool, _ detail: @autoclosure () -> String) {
    if condition { print("  ok   \(id)") } else { bad += 1; print("  FAIL \(id) \(detail())") }
}
@MainActor func pump(_ seconds: Double, until done: () -> Bool = { false }) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end, !done() { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
}
final class QuietWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var canBecomeKey: Bool { true }
}
@MainActor func makeWindow(_ size: NSSize) -> NSWindow {
    let window = QuietWindow(contentRect: NSRect(origin: NSPoint(x: 80, y: 80), size: size),
                             styleMask: [.borderless], backing: .buffered, defer: false)
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.isReleasedWhenClosed = false
    return window
}
/// The environment, not the app, stopped the run. The reason is always printed.
func cannotJudge(_ why: String) -> Never { print("error: \(why)"); exit(2) }
let groups = Set(CommandLine.arguments.dropFirst())
func wants(_ group: String) -> Bool { groups.isEmpty || groups.contains(group) }
nonisolated(unsafe) var notes: [String: Int] = [:]
nonisolated(unsafe) var spoken: [String] = []
func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}
func findTextArea(_ element: AXUIElement, depth: Int = 0) -> AXUIElement? {
    if attribute(element, "AXRole") as? String == "AXTextArea" { return element }
    guard depth < 8, let children = attribute(element, "AXChildren") as? [AXUIElement] else { return nil }
    for child in children { if let found = findTextArea(child, depth: depth + 1) { return found } }
    return nil
}

@MainActor func run() {
    TerminalAnnouncer.post = { text, _ in spoken.append(text) }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ax-demo-\(getpid())")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    FileManager.default.createFile(atPath: folder.appendingPathComponent("a.txt").path, contents: nil)

    if wants("text") || wants("client") || wants("say") { terminalCases(folder) }
    if wants("focus") { focusCases(folder) }
}
@MainActor func terminalCases(_ folder: URL) {
    let pane = TerminalPane(config: AppConfig.defaults(), frame: NSRect(x: 0, y: 0, width: 640, height: 400),
                            workingDirectory: folder)
    let view = pane.view, ax = view.accessibilityText
    let window = makeWindow(NSSize(width: 640, height: 400))
    window.contentView = pane.documentView
    window.orderFrontRegardless()
    window.makeFirstResponder(view)
    view.suspendsRenderingWhenNotVisible = false  // another app's window may cover this one
    pump(0.5)
    func feed(_ text: String) { view.feed(text: text); pump(TerminalAccessibilityElement.reuse + 0.02) }
    func value() -> String { ax.accessibilityValue() as? String ?? "nil" }
    let cols = view.getTerminal().cols, rows = view.getTerminal().rows

    let chunk = (0..<500).map { "flood \($0) some ordinary output text\r\n" }.joined()
    // IDLE comes first: nothing has read the terminal, and no screen reader runs.
    func marks(_ code: Int) { spoken = []; feed("\u{1b}]133;C\u{7}"); feed("\u{1b}]133;D;\(code)\u{7}"); pump(0.2) }
    for _ in 0..<40 { view.feed(text: chunk); pump(0.01) }
    marks(3)
    check("IDLE", ax.captures == 0 && !ax.isWatching && !view.notifyUpdateChanges
        && !pane.isObservingCommands && spoken.isEmpty, "captures \(ax.captures) observing \(pane.isObservingCommands) \(spoken)")

    if wants("text") {
    // IDENTITY
    check("IDENTITY", ax.accessibilityRole() == .textArea && ax.isAccessibilityElement()
        && ax.accessibilityLabel() == "Terminal, \(folder.lastPathComponent)" && ax.isAccessibilityFocused()
        && window.accessibilityFocusedUIElement as AnyObject === ax
        && view.accessibilityHitTest(window.convertPoint(toScreen: NSPoint(x: 50, y: 50))) as AnyObject === ax,
          "\(ax.accessibilityLabel() ?? "nil") focus \(String(describing: window.accessibilityFocusedUIElement))")

    // BOUND and CACHE: 20,000 lines went by; a bounded tail is exposed, and one more line is cheap.
    let lineCount = value().split(separator: "\n").count
    check("BOUND", lineCount <= TerminalAXWindow.history + TerminalAXWindow.slack + rows && lineCount >= rows, "\(lineCount) lines")
    feed("one more\r\n"); _ = value()
    check("CACHE", ax.cache.copiedRows <= 4, "copied \(ax.cache.copiedRows) rows for one new line")

    // TEXT: the awkward content, on a cleared terminal.
    let long = String(repeating: "abcdefgh ", count: cols / 9 + 3)
    feed("\u{1b}c" + "漢字 ok\r\n\r\n🙂e\u{301} x   \r\n\(long)\r\n$ ")
    let text = value() as NSString
    check("TEXT", value() == "漢字 ok\n\n🙂e\u{301} x\n\(long.trimmingCharacters(in: .whitespaces))\n$ ", value().debugDescription)
    var wrong: [String] = []
    check("COUNT", ax.accessibilityNumberOfCharacters() == text.length, "\(ax.accessibilityNumberOfCharacters()) vs \(text.length)")
    let last = ax.accessibilityInsertionPointLineNumber()
    for line in 0...last {
        let range = ax.accessibilityRange(forLine: line)
        if ax.accessibilityString(for: range) != text.substring(with: range) { wrong.append("string \(line)") }
        for index in range.location..<NSMaxRange(range) where ax.accessibilityLine(for: index) != line { wrong.append("line for \(index)") }
    }
    check("ROUND-TRIP", wrong.isEmpty && last == 5, "\(wrong) last \(last)")

    // FRAMES against the caret, which SwiftTerm places itself: put it on each character.
    wrong = []
    for (row, column, character) in [(0, 0, "漢"), (0, 2, "字"), (0, 5, "o"), (2, 0, "🙂"), (2, 2, "e\u{301}"), (4, 0, "")] {
        feed("\u{1b}[\(row + 1);\(column + 1)H")
        let index = ax.accessibilitySelectedTextRange().location
        let range = ax.accessibilityRange(for: index), frame = ax.accessibilityFrame(for: range)
        var caret = NSRect.zero
        pump(1.5) {  // the caret moves with the next drawn frame
            caret = window.convertToScreen(view.convert(view.caretFrame, to: nil))
            return abs(frame.minX - caret.minX) <= 1 && abs(frame.minY - caret.minY) <= 1
        }
        if !character.isEmpty, ax.accessibilityString(for: range) != character { wrong.append("\(character) is \(ax.accessibilityString(for: range) ?? "nil")") }
        if abs(frame.minX - caret.minX) > 1 || abs(frame.minY - caret.minY) > 1 { wrong.append("\(row),\(column) \(frame) caret \(caret)") }
        let hit = ax.accessibilityRange(for: NSPoint(x: frame.minX + 2, y: frame.midY))
        if hit != range { wrong.append("hit \(hit) for \(range)") }
    }
    check("FRAMES", wrong.isEmpty, "\(wrong)")

    // UPDATE: a change inside an existing row, after it was cached.
    _ = value(); feed("\u{1b}[1;6HNO")
    check("UPDATE", value().hasPrefix("漢字 NO"), value().debugDescription)
    feed("\u{1b}[20;1Hpass\u{1b}[8mhidden\u{1b}[0m")
    check("CONCEALED", value().contains("pass") && !value().contains("hidden"), value().debugDescription)

    // SELECTION through the real service, by way of find.
    _ = view.findNext("NO"); pump(0.1)
    let selected = ax.accessibilitySelectedTextRange()
    check("SELECTION", ax.accessibilitySelectedText() == "NO" && (value() as NSString).substring(with: selected) == "NO", "\(selected) \(ax.accessibilitySelectedText() ?? "nil")")
    view.selectNone()

    // ALTERNATE screen: only that screen, then the old text again.
    let before = value()
    feed("\u{1b}[?1049h\u{1b}[2J\u{1b}[Hfull screen")
    let during = value()
    feed("\u{1b}[?1049l")
    check("ALTERNATE", during == "full screen" && value() == before, "\(during.debugDescription) then \(value().debugDescription)")

    // SCROLLED: the visible range follows the viewport.
    feed("\u{1b}c" + (0..<200).map { "row \($0)\r\n" }.joined())
    view.scrollUp(lines: 50); pump(0.2)
    let visible = ax.accessibilityString(for: ax.accessibilityVisibleCharacterRange()) ?? ""
    let top = 201 - rows - 50
    check("SCROLLED", visible.hasPrefix("row \(top)\n") && visible.split(separator: "\n").count == rows, "\(visible.prefix(30).debugDescription) want row \(top)")
    view.scrollDown(lines: 50); pump(0.1)

    race(view, chunk)

    // COST, for the record and with a loose ceiling (debug build).
    var cold = TerminalAXCache()
    let start = Date(); _ = view.captureAccessibilityDocument(cache: &cold); let coldMs = Date().timeIntervalSince(start) * 1000
    let again = Date(); _ = view.captureAccessibilityDocument(cache: &cold); let warmMs = Date().timeIntervalSince(again) * 1000
    print(String(format: "       cost (debug build): first copy %.1f ms, unchanged %.2f ms, %d rows", coldMs, warmMs, cold.entries.count))
    check("COST", cold.copiedRows == 0 && coldMs < 500, "\(coldMs) ms, recopied \(cold.copiedRows)")

    }

    if wants("client") {
    clientCases(window, ax)
    _ = value(); spoken = []
    let capturesBefore = ax.captures, began = Date()
    while Date().timeIntervalSince(began) < 3 { view.feed(text: "tick \(Date())\r\n"); pump(0.008) }
    pump(0.8)
    let texts = notes["AXValueChanged AXTextArea"] ?? 0
    check("FLOOD-RATE", texts >= 5 && texts <= 18 && ax.captures - capturesBefore <= 24, "\(notes) captures \(ax.captures - capturesBefore)")
    // The scroll bar says so once when scrollback first exists; nothing else may speak per frame.
    check("FLOOD-SOURCE", notes.allSatisfy { $0.key.hasSuffix("AXTextArea") || ($0.key.hasSuffix("AXScrollBar") && $0.value <= 2) }, "\(notes)")
    check("SPEAK-NO-READER", spoken.isEmpty, "\(spoken)")  // a client, but not a screen reader

    ScreenReader.shared.isRunning = true
    _ = value(); pump(0.5); spoken = []
    let flood = Date()
    while Date().timeIntervalSince(flood) < 1.5 { view.feed(text: "tick \(Date())\r\n"); pump(0.008) }
    pump(1)
    check("FLOOD-SPEECH", spoken.count == 1 && spoken[0].contains("new lines. Last line: tick"), "\(spoken)")
    spoken = []; feed("$ demo"); pump(0.6)
    check("SPEAK-TYPING", spoken.isEmpty, "\(spoken)")
    feed("\r\nresult one\r\nresult two\r\n"); pump(1)
    check("SPEAK-OUTPUT", spoken == ["result one\nresult two"], "\(spoken)")

    window.makeFirstResponder(nil); spoken = []
    feed("$ other\r\nnot for now\r\n"); pump(1)
    window.makeFirstResponder(view); feed("$ "); pump(1)
    check("SPEAK-UNFOCUSED", spoken.isEmpty, "\(spoken)")
    ScreenReader.shared.isRunning = false
    }

    if wants("say") {
    ScreenReader.shared.isRunning = true
    // ANNOUNCEMENTS through the pane: shell marks, status, shell exit.
    marks(0); check("SAY-QUICK", spoken.isEmpty, "\(spoken)")
    marks(3); check("SAY-FAIL", spoken == ["Command failed, exit code 3."], "\(spoken)")
    window.makeFirstResponder(nil); pump(1.1); spoken = []
    pane.status = .attention; pane.status = .attention
    check("SAY-ATTENTION", spoken == ["Terminal in \(folder.lastPathComponent): Needs attention."], "\(spoken)")
    window.makeFirstResponder(view); spoken = []
    pane.enterKeptState(waitStatus: 0, directory: nil); pump(0.2)
    check("SAY-SHELL", spoken.filter { $0.hasPrefix("Shell ended.") }.count == 1, "\(spoken)")

    ScreenReader.shared.isRunning = false
    check("SAY-STOP", !pane.isObservingCommands, "still observing with no screen reader")

    // IDLE-STOP: the client went away; output alone must turn the watching off.
    _ = value(); let limit = Date()
    while view.notifyUpdateChanges, Date().timeIntervalSince(limit) < 20 { view.feed(text: "z \(Date())\r\n"); pump(0.02) }
    check("IDLE-STOP", !view.notifyUpdateChanges && !ax.isWatching, "still watching after 20 s")

    lateReaderCase(folder)
    hiddenTypingCases(folder)
    }
    pane.documentWillClose()
}

@main enum Harness {
    @MainActor static func main() {
        if NSWorkspace.shared.isVoiceOverEnabled { cannotJudge("VoiceOver is on; results would differ") }
        setvbuf(stdout, nil, _IOLBF, 0)  // a mutant that traps must not take its marker with it
        HarnessApp.shared.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        run()
        print(bad == 0 ? "ALL-OK" : "\(bad) FAILED")
        exit(bad == 0 ? 0 : 1)
    }
}
