//
//  check-terminal-accessibility-harness.swift
//  Cases for check-terminal-accessibility.sh: a real terminal view, synthetic text, the
//  NSAccessibility methods a client calls, and the AX API aimed at this process only.
//
//  The window is on screen but invisible (alpha 0, clicks pass through), because SwiftTerm
//  draws no frames for a window off screen. It reports itself as key without taking focus.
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

    // IDLE comes first: nothing has read the terminal yet.
    let chunk = (0..<500).map { "flood \($0) some ordinary output text\r\n" }.joined()
    for _ in 0..<40 { view.feed(text: chunk); pump(0.01) }
    check("IDLE", ax.captures == 0 && !ax.isWatching && !view.notifyUpdateChanges, "captures \(ax.captures)")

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

    // RACE: output parsed on another thread while every query runs.
    let finished = DispatchSemaphore(value: 0)
    DispatchQueue.global().async { for _ in 0..<60 { view.feed(text: chunk) }; finished.signal() }
    var queries = 0, torn = Set<String>(), raceCache = TerminalAXCache()
    repeat {
        let document = view.captureAccessibilityDocument(cache: &raceCache).document
        if document.value.utf16.count != document.length { torn.insert("length") }
        for (index, line) in document.lines.enumerated() where index != document.cursorLine {
            let text = line.row.text
            if !text.isEmpty, !text.hasPrefix("row "),
               text.range(of: #"^flood \d+ some ordinary output text$"#, options: .regularExpression) == nil { torn.insert(text) }
        }
        for line in [0, 5, 400, 9999] { _ = ax.accessibilityFrame(for: ax.accessibilityRange(forLine: line)) }
        queries += 1
        pump(0.005)
    } while finished.wait(timeout: .now()) == .timedOut
    check("RACE", torn.isEmpty && queries > 3, "\(queries) rounds, torn \(torn.prefix(3))")
    pump(0.5)

    // COST, for the record and with a loose ceiling (debug build).
    var cold = TerminalAXCache()
    let start = Date(); _ = view.captureAccessibilityDocument(cache: &cold); let coldMs = Date().timeIntervalSince(start) * 1000
    let again = Date(); _ = view.captureAccessibilityDocument(cache: &cold); let warmMs = Date().timeIntervalSince(again) * 1000
    print(String(format: "       cost (debug build): first copy %.1f ms, unchanged %.2f ms, %d rows", coldMs, warmMs, cold.entries.count))
    check("COST", cold.copiedRows == 0 && coldMs < 500, "\(coldMs) ms, recopied \(cold.copiedRows)")

    // AX API on this process only: the tree, and what a client hears under a flood.
    let me = AXUIElementCreateApplication(getpid())
    guard let windows = attribute(me, "AXWindows") as? [AXUIElement], !windows.isEmpty else {
        print("error: this process cannot query its own AX tree (trusted: \(AXIsProcessTrusted()))"); exit(2)
    }
    let area = windows.lazy.compactMap { findTextArea($0) }.first
    check("AX-TREE", area.flatMap { attribute($0, "AXValue") as? String } == value(), "no text area with the terminal's value")
    var observer: AXObserver?
    AXObserverCreate(getpid(), { _, element, name, _ in
        let role = attribute(element, "AXRole") as? String ?? "?"
        notes["\(name) \(role)", default: 0] += 1
    }, &observer)
    guard let observer else { print("error: no AX observer"); exit(2) }
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    for name in ["AXValueChanged", "AXSelectedTextChanged"] {
        guard AXObserverAddNotification(observer, me, name as CFString, nil) == .success else { print("error: cannot observe"); exit(2) }
    }
    _ = value(); spoken = []
    let capturesBefore = ax.captures, began = Date()
    while Date().timeIntervalSince(began) < 3 { view.feed(text: "tick \(Date())\r\n"); pump(0.008) }
    pump(0.8)
    let texts = notes["AXValueChanged AXTextArea"] ?? 0
    check("FLOOD-RATE", texts >= 5 && texts <= 18 && ax.captures - capturesBefore <= 24, "\(notes) captures \(ax.captures - capturesBefore)")
    check("FLOOD-SOURCE", notes.keys.allSatisfy { $0.hasSuffix("AXTextArea") }, "\(notes)")
    check("FLOOD-SPEECH", spoken.count == 1 && spoken[0].contains("new lines. Last line: tick"), "\(spoken)")
    spoken = []; feed("$ demo"); pump(0.6)
    check("SPEAK-TYPING", spoken.isEmpty, "\(spoken)")
    feed("\r\nresult one\r\nresult two\r\n"); pump(1)
    check("SPEAK-OUTPUT", spoken == ["result one\nresult two"], "\(spoken)")

    // ANNOUNCEMENTS through the pane: shell marks, status, shell exit.
    func marks(_ code: Int) { spoken = []; feed("\u{1b}]133;C\u{7}"); feed("\u{1b}]133;D;\(code)\u{7}"); pump(0.2) }
    marks(0); check("SAY-QUICK", spoken.isEmpty, "\(spoken)")
    marks(3); check("SAY-FAIL", spoken == ["Command failed, exit code 3."], "\(spoken)")
    window.makeFirstResponder(nil); pump(1.1); spoken = []
    pane.status = .attention; pane.status = .attention
    check("SAY-ATTENTION", spoken == ["Terminal in \(folder.lastPathComponent): Needs attention."], "\(spoken)")
    window.makeFirstResponder(view); spoken = []
    pane.enterKeptState(waitStatus: 0, directory: nil); pump(0.2)
    check("SAY-SHELL", spoken.filter { $0.hasPrefix("Shell ended.") }.count == 1, "\(spoken)")

    // IDLE-STOP: the client went away; output alone must turn the watching off.
    _ = value(); let limit = Date()
    while view.notifyUpdateChanges, Date().timeIntervalSince(limit) < 20 { view.feed(text: "z \(Date())\r\n"); pump(0.02) }
    check("IDLE-STOP", !view.notifyUpdateChanges && !ax.isWatching, "still watching after 20 s")

    // NO-ECHO: a real pty with echo off, as at a password prompt.
    let secret = GoblinPortalTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
    secret.startProcess(executable: "/bin/sh", args: ["-c", "stty -echo; printf 'Password: '; read x; printf 'got %d' ${#x}; sleep 5"])
    pump(5) { (secret.accessibilityText.accessibilityValue() as? String)?.contains("Password:") == true }
    secret.send(txt: "hunter2-demo\n")
    pump(5) { (secret.accessibilityText.accessibilityValue() as? String)?.contains("got 12") == true }
    let prompt = secret.accessibilityText.accessibilityValue() as? String ?? ""
    check("NO-ECHO", prompt.contains("got 12") && !prompt.contains("hunter2"), prompt.debugDescription)
    secret.terminate()

    // KEYBOARD: the command from the terminal to the sidebar and back.
    let space = SpaceViewController(config: AppConfig.defaults(), root: folder)
    let host = makeWindow(NSSize(width: 900, height: 600))
    host.contentViewController = space
    host.orderFrontRegardless(); pump(0.3)
    let document = space.addTerminalDocument(start: false) as? TerminalPane; pump(0.3)
    space.fileTree.refreshSynchronously()  // the app does this when the window becomes key
    host.makeFirstResponder(document?.view)
    space.splitViewItems.first?.isCollapsed = true
    let sent = { _ = NSApp.sendAction(#selector(SpaceViewController.switchFocusBetweenSidebarAndDocument(_:)), to: host.firstResponder?.tryTarget(), from: nil) }
    sent(); pump(0.2)
    let list = space.fileTree.outlineView
    check("KEY-SIDEBAR", host.firstResponder === list && list.selectedRow >= 0
        && space.splitViewItems.first?.isCollapsed == false, "\(type(of: host.firstResponder)) row \(list.selectedRow) of \(list.numberOfRows) selected of \(list.numberOfRows)")
    sent(); pump(0.2)
    check("KEY-BACK", document != nil && host.firstResponder === document?.view, "\(String(describing: host.firstResponder))")
    document?.documentWillClose(); pane.documentWillClose()
}
extension NSResponder {
    /// What AppKit's menu dispatch does: the first object in the chain that answers.
    func tryTarget() -> NSResponder? {
        let action = #selector(SpaceViewController.switchFocusBetweenSidebarAndDocument(_:))
        var next: NSResponder? = self
        while let current = next, !current.responds(to: action) { next = current.nextResponder }
        return next
    }
}

@main enum Harness {
    @MainActor static func main() {
        if NSWorkspace.shared.isVoiceOverEnabled { print("error: VoiceOver is on; results would differ"); exit(2) }
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        run()
        print(bad == 0 ? "ALL-OK" : "\(bad) FAILED")
        exit(bad == 0 ? 0 : 1)
    }
}
