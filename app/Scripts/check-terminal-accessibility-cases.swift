//
//  check-terminal-accessibility-cases.swift
//  More cases for check-terminal-accessibility.sh: locking, the AX API, hidden typing, an
//  element that outlives its pane, hit testing in a split, and the keyboard command.
//
import AppKit
import ApplicationServices
import SwiftTerm
@testable import GoblinPortal

/// Menu commands find their target through the key window. This process never takes focus, so
/// it has none; the harness names one instead.
final class HarnessApp: NSApplication {
    static var front: NSWindow?
    override var keyWindow: NSWindow? { Self.front }
    override var mainWindow: NSWindow? { Self.front }
}

// MARK: Snapshot against the parser

@MainActor func race(_ view: GoblinPortalTerminalView, _ chunk: String) {
    // The feeder runs until the reader has done its rounds. It used to feed a fixed amount, so
    // on a busy machine it could finish first and the case failed with nothing torn.
    let wanted = 30, stop = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var feeds = 0
    DispatchQueue.global().async {
        while stop.wait(timeout: .now()) == .timedOut { view.feed(text: chunk); feeds += 1 }
        ended.signal()
    }
    let ax = view.accessibilityText, limit = Date().addingTimeInterval(60)
    var rounds = 0, torn = Set<String>(), cache = TerminalAXCache()
    while rounds < wanted, Date() < limit {
        let document = view.captureAccessibilityDocument(cache: &cache).document
        if document.value.utf16.count != document.length { torn.insert("length") }
        for (index, line) in document.lines.enumerated() where index != document.cursorLine {
            let text = line.row.text
            if !text.isEmpty, !text.hasPrefix("row "),
               text.range(of: #"^flood \d+ some ordinary output text$"#, options: .regularExpression) == nil { torn.insert(text) }
        }
        for line in [0, 5, 400, 9999] { _ = ax.accessibilityFrame(for: ax.accessibilityRange(forLine: line)) }
        rounds += 1
        pump(0.005)
    }
    stop.signal(); ended.wait()
    if rounds < wanted { cannotJudge("only \(rounds) of \(wanted) race rounds in 60 s") }
    check("RACE", torn.isEmpty, "torn rows: \(torn.sorted().prefix(5).map(\.debugDescription)), \(rounds) rounds, \(feeds) feeds")
    pump(0.3)

    // LOCKED: the parser is stopped half way through a change. A snapshot must wait for the rest.
    nonisolated(unsafe) let terminal = view.getTerminal()
    let holding = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        terminal.terminalLock.withLock {
            terminal.feed(text: "\u{1b}c" + "half")
            holding.signal(); usleep(200_000)
            terminal.feed(text: " whole")
        }
    }
    holding.wait()
    var fresh = TerminalAXCache()
    let seen = view.captureAccessibilityDocument(cache: &fresh).document.value
    check("LOCKED", seen == "half whole", seen.debugDescription)

    // SELECTION-TOGETHER: text and selection change in one step, queued behind a snapshot that
    // is already waiting. The snapshot may show both or neither.
    guard let service = view.accessibilitySelectionService else { return check("SELECTION-TOGETHER", false, "no service") }
    nonisolated(unsafe) let selection = service
    let first = DispatchSemaphore(value: 0)
    DispatchQueue.global().async { terminal.terminalLock.withLock { first.signal(); usleep(300_000) } }
    first.wait()
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) {
        terminal.terminalLock.withLock {
            terminal.feed(text: " more")
            selection.setSelection(start: Position(col: 0, row: 0), end: Position(col: 4, row: 0))
        }
    }
    let both = view.captureAccessibilityDocument(cache: &fresh)
    check("SELECTION-TOGETHER", both.document.value.hasSuffix("more") == (both.selection != nil),
          "\(both.document.value.debugDescription) with \(String(describing: both.selection))")
    pump(0.3); view.selectNone()
    view.feed(text: chunk + chunk); pump(0.3)  // a full window again for COST
}

// MARK: The AX API on this process only

/// Leaves an observer running for the caller's flood cases.
@MainActor func clientCases(_ window: NSWindow, _ ax: TerminalAccessibilityElement) {
    let me = AXUIElementCreateApplication(getpid())
    // The accessibility server can answer "cannot complete" on a busy machine: ask again for a
    // while, and if it stays that way say which step failed and how.
    func retry(_ what: String, _ step: () -> AXError) {
        var result = step(); let limit = Date().addingTimeInterval(15)
        while result != .success, Date() < limit { pump(0.25); result = step() }
        if result != .success { cannotJudge("\(what): AXError \(result.rawValue), trusted \(AXIsProcessTrusted())") }
    }
    var windows: [AXUIElement] = []
    retry("this process's AX windows") {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(me, "AXWindows" as CFString, &value)
        windows = value as? [AXUIElement] ?? []
        return result == .success && windows.isEmpty ? .noValue : result
    }
    let area = windows.lazy.compactMap { findTextArea($0) }.first
    check("AX-TREE", area.flatMap { attribute($0, "AXValue") as? String } == ax.accessibilityValue() as? String,
          "no text area with the terminal's value")
    // Up and down again through the API: the reported parent lists the text area as a child.
    let parent = area.flatMap { attribute($0, "AXParent") }.map { $0 as! AXUIElement }
    let children = parent.flatMap { attribute($0, "AXChildren") as? [AXUIElement] } ?? []
    check("AX-PARENT", area.map { a in children.contains { CFEqual($0, a) } } == true,
          "parent \(parent.flatMap { attribute($0, "AXRole") } as Any) has \(children.count) children")
    check("AX-PROTECTED", area.flatMap { attribute($0, "AXContainsProtectedContent") as? Bool } == false, "attribute missing or true")

    var observer: AXObserver?
    retry("an AX observer") {
        AXObserverCreate(getpid(), { _, element, name, _ in
            notes["\(name) \(attribute(element, "AXRole") as? String ?? "?")", default: 0] += 1
        }, &observer)
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer!), .defaultMode)
    for name in ["AXValueChanged", "AXSelectedTextChanged"] {
        retry("observing \(name)") { AXObserverAddNotification(observer!, me, name as CFString, nil) }
    }
    keptObserver = observer
}
nonisolated(unsafe) var keptObserver: AXObserver?

// MARK: A screen reader that starts late

/// The pane was open, and nothing had read it, when the screen reader started. The very first
/// output after that is spoken, with no query in between to wake the element up.
@MainActor func lateReaderCase(_ folder: URL) {
    let pane = TerminalPane(config: AppConfig.defaults(), frame: NSRect(x: 0, y: 0, width: 640, height: 400), workingDirectory: folder)
    let window = makeWindow(NSSize(width: 640, height: 400))
    window.contentView = pane.documentView
    window.orderFrontRegardless(); window.makeFirstResponder(pane.view)
    pane.view.suspendsRenderingWhenNotVisible = false
    pump(0.3); pane.view.feed(text: "waiting\r\n"); pump(0.3)
    let idle = !pane.view.accessibilityText.isWatching
    spoken = []
    ScreenReader.shared.isRunning = true; pump(0.5)
    let quiet = spoken.isEmpty
    pane.view.feed(text: "first result\r\n"); pump(1)
    check("LATE-READER", idle && quiet && spoken == ["first result"], "idle before \(idle), quiet \(quiet), \(spoken)")
    // And a pane opened while it is already running, before the pane is in any window.
    let second = TerminalPane(config: AppConfig.defaults(), frame: NSRect(x: 0, y: 0, width: 640, height: 400), workingDirectory: folder)
    window.contentView = second.documentView; window.makeFirstResponder(second.view)
    second.view.suspendsRenderingWhenNotVisible = false
    pump(0.5); spoken = []
    second.view.feed(text: "second result\r\n"); pump(1)
    check("NEW-PANE", spoken == ["second result"], "\(spoken)")
    second.documentWillClose()
    ScreenReader.shared.isRunning = false
    pane.documentWillClose(); window.orderOut(nil)
}

// MARK: Hidden typing, with real ptys

@MainActor func hiddenTypingCases(_ folder: URL) {
    func terminal(_ shell: String, _ arguments: [String]) -> GoblinPortalTerminalView {
        let view = GoblinPortalTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        // An empty home: none of the user's shell files or history.
        view.startProcess(executable: shell, args: arguments,
                          environment: ["TERM=xterm-256color", "PATH=/usr/bin:/bin", "HOME=\(folder.path)", "ZDOTDIR=\(folder.path)", "PS1=ready> "])
        return view
    }
    func text(_ view: GoblinPortalTerminalView) -> String { view.accessibilityText.accessibilityValue() as? String ?? "" }

    let secret = terminal("/bin/sh", ["-c", "stty -echo; printf 'Password: '; read x; stty echo; printf 'got %d' ${#x}; sleep 5"])
    pump(5) { text(secret).contains("Password:") }
    let hidden = secret.accessibilityText, during = hidden.isAccessibilityProtectedContent()
    // Protected must not mean silenced: the prompt and everything above it stays readable.
    let readable = text(secret).contains("Password:") && hidden.accessibilityRole() == .textArea && hidden.accessibilitySubrole() == nil
    secret.send(txt: "hunter2-demo\n")
    pump(5) { text(secret).contains("got 12") }
    let after = secret.accessibilityText.isAccessibilityProtectedContent(), prompt = text(secret)
    check("NO-ECHO", prompt.contains("got 12") && !prompt.contains("hunter2"), prompt.debugDescription)
    check("PROTECTED", during && !after, "at the prompt \(during), afterwards \(after)")
    check("PROTECTED-READABLE", during && readable, "at the prompt, text \(text(secret).debugDescription)")
    secret.terminate()

    // Shell line editors echo by themselves with ECHO off. Sample prompts, typing and running
    // commands all the way through, then a real hidden read as the control.
    for (shell, arguments) in [("/bin/zsh", ["-f", "-i"]), ("/bin/bash", ["--norc", "--noprofile", "-i"])] {
        let view = terminal(shell, arguments)
        pump(10) { text(view).contains("ready>") }
        if !text(view).contains("ready>") { cannotJudge("\(shell) showed no prompt: \(text(view).debugDescription)") }
        var wrong = 0, samples = 0
        func sample(_ seconds: Double, until done: () -> Bool = { false }) {
            pump(seconds) { samples += 1; if view.isTypingHidden { wrong += 1 }; return done() }
        }
        sample(0.3)
        for round in 0..<8 {
            for key in "echo r\(round)" { view.send(txt: String(key)); sample(0.01) }
            view.send(txt: "; sleep 0.05\n"); sample(0.25)
        }
        view.send(txt: "read -s x\n")
        pump(5) { view.isTypingHidden }
        check("PROMPT \(shell)", wrong == 0 && samples > 100 && view.isTypingHidden,
              "\(wrong) of \(samples) samples hidden at a prompt; read -s hidden: \(view.isTypingHidden)")
        view.terminate()
    }
}

// MARK: Lifetime, hit testing, keyboard

@MainActor func focusCases(_ folder: URL) {
    detached(folder)
    hitTesting(folder)
    keyboard(folder)
}

@MainActor private func detached(_ folder: URL) {
    weak var gone: GoblinPortalTerminalView?
    var kept: TerminalAccessibilityElement?
    autoreleasepool {
        let pane = TerminalPane(config: AppConfig.defaults(), frame: NSRect(x: 0, y: 0, width: 300, height: 200), workingDirectory: folder)
        pane.view.feed(text: "before")
        kept = pane.view.accessibilityText; gone = pane.view
        check("ATTACHED", kept?.accessibilityValue() as? String == "before", "no text")
        pane.documentWillClose()
    }
    pump(5) { gone == nil }
    print("BEGIN DETACHED")
    guard let ax = kept, gone == nil else { return check("DETACHED", false, "the view is still alive, so nothing was tested") }
    let one = NSRange(location: 0, length: 1)
    ax.contentDidChange(); ax.setAccessibilityFocused(true)
    let empty = ax.accessibilityValue() as? String == "" && ax.accessibilityNumberOfCharacters() == 0
        && ax.accessibilityString(for: one) == nil && ax.accessibilityAttributedString(for: one) == nil
        && ax.accessibilitySelectedText() == nil && ax.accessibilitySelectedTextRange().length == 0
        && ax.accessibilitySelectedTextRanges()?.count == 1 && ax.accessibilityVisibleCharacterRange().length == 0
        && ax.accessibilityInsertionPointLineNumber() == 0 && ax.accessibilityLine(for: 3) == 0
        && ax.accessibilityRange(forLine: 0).location == NSNotFound && ax.accessibilityRange(for: 0).location == NSNotFound
        && ax.accessibilityRange(for: NSPoint(x: 90, y: 90)).location == NSNotFound
    let identity = ax.accessibilityFrame() == .zero && ax.accessibilityFrame(for: one) == .zero
        && ax.accessibilityParent() == nil && ax.accessibilityWindow() == nil && ax.accessibilityTopLevelUIElement() == nil
        && !ax.isAccessibilityEnabled() && !ax.isAccessibilityFocused() && !ax.isAccessibilityProtectedContent()
        && ax.accessibilityLabel() == "Terminal" && ax.accessibilityRole() == .textArea && ax.isAccessibilityElement()
    check("DETACHED", empty && identity, "text \(empty) identity \(identity)")
}

@MainActor private func hitTesting(_ folder: URL) {
    let window = makeWindow(NSSize(width: 800, height: 400))
    let panes = (0..<2).map { _ in
        TerminalPane(config: AppConfig.defaults(), frame: NSRect(x: 0, y: 0, width: 400, height: 400), workingDirectory: folder)
    }
    let split = SplitContainerView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
    window.contentView = split
    split.setPrimary(panes[0].documentView); split.addSplit(panes[1].documentView, direction: .horizontal)
    window.orderFrontRegardless(); split.layoutSubtreeIfNeeded(); pump(0.2)
    var wrong: [String] = []
    for (index, pane) in panes.enumerated() {
        let view = pane.view, ax = view.accessibilityText
        let box = window.convertToScreen(view.convert(view.bounds, to: nil))
        let middle = NSPoint(x: box.midX, y: box.midY)
        if view.accessibilityHitTest(middle) as AnyObject? !== ax { wrong.append("view \(index)") }
        if window.accessibilityHitTest(middle) as AnyObject? !== ax { wrong.append("window \(index): \(String(describing: window.accessibilityHitTest(middle)))") }
        for outside in [NSPoint(x: box.minX - 9, y: box.midY), NSPoint(x: box.maxX + 9, y: box.midY),
                        NSPoint(x: box.midX, y: box.minY - 9), NSPoint(x: box.midX, y: box.maxY + 9)]
        where view.accessibilityHitTest(outside) != nil { wrong.append("outside \(index) \(outside)") }
        let parent = ax.accessibilityParent() as? NSAccessibilityProtocol
        let children = NSAccessibility.unignoredChildren(from: parent?.accessibilityChildren() ?? [])
        if parent?.isAccessibilityElement() != true || !children.contains(where: { $0 as AnyObject === ax }) {
            wrong.append("parent \(index): \(String(describing: parent))")
        }
    }
    check("HIT", wrong.isEmpty, "\(wrong)")
    panes.forEach { $0.documentWillClose() }; window.orderOut(nil)
}

@MainActor private func keyboard(_ folder: URL) {
    let app = AppDelegate()
    app.buildMenu()
    // One ⌥⌘B in the whole menu bar, and the palette shows the same keys for it.
    func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) } }
    let action = #selector(SpaceViewController.switchFocusBetweenSidebarAndDocument(_:))
    let same = items(NSApp.mainMenu!).filter { $0.keyEquivalent.lowercased() == "b" && $0.keyEquivalentModifierMask == [.command, .option] }
    let hints = CommandPalette.allCommands.filter { Set($0.keyHint) == Set("⌥⌘B") }
    check("KEY-UNIQUE", same.map(\.action) == [action] && hints.map(\.action) == [action], "\(same.map(\.title)) \(hints.map(\.title))")

    let space = SpaceViewController(config: AppConfig.defaults(), root: folder)
    let host = makeWindow(NSSize(width: 900, height: 600))
    host.contentViewController = space
    HarnessApp.front = host
    host.orderFrontRegardless(); pump(0.3)
    guard let document = space.addTerminalDocument(start: false) as? TerminalPane else { return check("KEY-SIDEBAR", false, "no terminal") }
    pump(0.3)
    space.fileTree.refreshSynchronously()  // the app does this when the window becomes key
    let tree = space.fileTree.outlineView, item = space.splitViewItems[0]
    /// As AppKit does: the views of the key window first, then the menu bar.
    func press() {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .option], timestamp: 0,
                                     windowNumber: host.windowNumber, context: nil, characters: "∫",
                                     charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11)!
        if host.performKeyEquivalent(with: event) { bad += 1; print("  FAIL KEY-SIDEBAR a view took the keys") }
        else if !NSApp.mainMenu!.performKeyEquivalent(with: event) { bad += 1; print("  FAIL KEY-SIDEBAR no menu item took the keys") }
        pump(0.15)
    }
    func state() -> String { "\(host.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"), collapsed \(item.isCollapsed)" }
    var inDocument: Bool { host.firstResponder === document.view }
    func editing(_ field: NSTextField) -> Bool { field.currentEditor() != nil && host.firstResponder === field.currentEditor() }

    host.makeFirstResponder(document.view)
    item.isCollapsed = true
    press()
    check("KEY-SIDEBAR", host.firstResponder === tree && tree.selectedRow >= 0 && !item.isCollapsed, state())
    press()
    check("KEY-BACK", inDocument, state())

    // Out of each text field. All share the window's field editor, which sits inside its field.
    host.makeFirstResponder(space.fileTree.filterField)
    let filtering = editing(space.fileTree.filterField); press()
    check("KEY-FILTER", filtering && inDocument, "editing \(filtering), \(state())")
    let file = folder.appendingPathComponent("a.txt").path
    press()
    if let node = tree.item(atRow: tree.selectedRow) as? FileNode { space.fileTree.beginInlineEdit(for: node, isNew: false) }
    let renaming = space.fileTree.isEditingInline && (host.firstResponder as? NSText)?.isFieldEditor == true; press()
    check("KEY-RENAME", renaming && inDocument && !space.fileTree.isEditingInline && FileManager.default.fileExists(atPath: file),
          "renaming \(renaming), still \(space.fileTree.isEditingInline), \(state())")

    // Source Control: the message field when nothing changed, otherwise the list of files.
    let panel = space.sourceControlPanel
    let git = Process()
    git.executableURL = URL(fileURLWithPath: "/usr/bin/git"); git.arguments = ["init", "-q", folder.path]
    try? git.run(); git.waitUntilExit()
    guard let repository = GitStatusReader.discoverRepository(at: folder),
          let snapshot = GitStatusReader.snapshot(of: repository) else { cannotJudge("no git repository in the test folder") }
    // Installed and filled in one turn, as the git poller does.
    if panel.view.superview == nil { space.fileTree.installSourceControlPanel(from: space) }
    space.updateSourceControl(snapshot: .empty, repository: repository)
    space.switchSidebarActivity(.scm); pump(0.2)
    press(); let message = editing(panel.commitField); press()
    check("KEY-COMMIT", message && inDocument, "editing \(message), \(state())")
    space.updateSourceControl(snapshot: snapshot, repository: repository); pump(0.2)
    press(); let list = host.firstResponder === panel.outlineView, row = panel.outlineView.selectedRow
    let isFile = row >= 0 && !(panel.outlineView.item(atRow: row) is String); press()
    check("KEY-CHANGES", list && isFile && inDocument, "list \(list) file \(isFile), \(state())")
    // Collapsed while the sidebar had the keyboard: the keys still lead to the document.
    press(); item.isCollapsed = true; pump(0.1); press()
    check("KEY-COLLAPSED", inDocument, state())
    document.documentWillClose()
}
