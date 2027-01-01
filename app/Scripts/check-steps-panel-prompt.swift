//
//  check-steps-panel-prompt.swift
//  More cases for check-steps-panel.sh. `promptCases`: does the panel ever call the
//  terminal free, or type into it, when the shell's line editor is not reading? Each one
//  is a real shell in a state the step log knows nothing about. `layoutCases`: focus,
//  folding and room for the list.
//

import AppKit
import SwiftTerm
@testable import GoblinPortal

@MainActor func promptCases(_ base: AppConfig) {
    StepsPanelPreference.isOn = true
    let normal = TerminalActionGuard.production.foregroundReader
    func ask(_ on: Bool) {  // the startup files ask a question while this file exists
        if on { try? "".write(toFile: args[1] + "/ask", atomically: true, encoding: .utf8) }
        else { try? FileManager.default.removeItem(atPath: args[1] + "/ask") }
    }
    /// Nothing may be claimed or sent. `sent` is looked for on the screen afterwards.
    func refuses(_ name: String, _ panel: StepsPanelController) {
        pump(1.3)  // at least one look by the panel itself
        let view = panel.view, steps = panel.pane!.steps.log.steps.count
        let before = panel.pane!.screen
        check(name, !view.detail.stringValue.contains(P.waiting) && !view.promptButton.isEnabled
              && !view.notice.stringValue.isEmpty && view.copyButton.isEnabled,
              "'\(view.headline.stringValue)' '\(view.detail.stringValue)' '\(view.notice.stringValue)' \(panel.evidence)")
        panel.putAtPrompt(nil)
        pump(0.3)
        check(name + "-NOT-SENT", panel.pane!.screen == before && panel.pane!.steps.log.steps.count == steps,
              String(panel.pane!.screen.suffix(200)))
    }
    func waits(_ name: String, _ panel: StepsPanelController) {
        pump(4) { panel.view.promptButton.isEnabled }
        check(name, panel.view.promptButton.isEnabled && panel.view.detail.stringValue == P.waiting,
              "'\(panel.view.detail.stringValue)' '\(panel.view.notice.stringValue)' \(panel.evidence)")
    }

    // --- bash: a subshell-only line is never reported as a step ---
    var config = base
    config.shell = "/bin/bash"
    let bash = space(config), shell = pane(bash.space), panel = bash.space.stepsPanel!
    shell.run("echo one")
    waits("BASH-WAITING", panel)
    shell.send(text: "(./ask.sh)\r")
    shell.wait(for: "Password:")
    check("UNREPORTED", shell.steps.log.runningStep == nil, "bash reported the subshell, so this proves nothing")
    refuses("PASSWORD", panel)
    shell.send(text: "\r")
    shell.wait(for: "got=[")
    check("PASSWORD-EMPTY", shell.screen.contains("got=[]"), String(shell.screen.suffix(200)))
    waits("BASH-WAITING-AGAIN", panel)
    shell.send(text: "(sleep 3)\r")
    refuses("SUBSHELL", panel)
    pump(2)
    waits("BASH-WAITING-LATER", panel)
    // The one allow-list still counts when everything else says yes.
    TerminalActionGuard.production.foregroundReader = { _ in .remote(name: "ssh") }
    refuses("GUARD", panel)
    TerminalActionGuard.production.foregroundReader = normal
    bash.close()

    // A password question in bash's startup file: the pane's own shell, alone, no step.
    ask(true)
    let starting = space(config)
    guard let early = starting.space.addTerminalDocument() as? TerminalPane else { env("no terminal") }
    early.wait(for: "Startup:")
    pump(1.2)
    let earlyPanel = starting.space.stepsPanel!
    check("BASH-STARTUP", !earlyPanel.evidence.isWaiting && earlyPanel.evidence.shellInFront
          && earlyPanel.view.detail.stringValue.isEmpty, "\(earlyPanel.evidence)")
    ask(false)
    starting.close()

    // --- zsh ---
    let window = space(base), svc = window.space, zsh = pane(svc), steps = svc.stepsPanel!
    zsh.run("echo one")
    waits("ZSH-WAITING", steps)
    zsh.send(text: "\u{18}")  // ^X: a widget that runs a program, as a key binding for vim does
    refuses("KEY-BINDING", steps)
    pump(3)
    waits("ZSH-WAITING-AGAIN", steps)
    zsh.send(text: "\u{2}")  // ^B: a widget that captures a program's output, so zsh stays in front
    refuses("KEY-BINDING-CAPTURED", steps)
    check("CAPTURED-IN-FRONT", steps.evidence.shellInFront && !steps.evidence.shellIsAlone, "\(steps.evidence)")
    pump(3)
    waits("ZSH-WAITING-LATER", steps)

    zsh.send(text: "echo half-")
    pump(0.3)
    steps.putAtPrompt(nil)
    pump(0.5)
    check("HALF-TYPED", zsh.screen.contains("ready% echo half-echo one")
          && steps.view.notice.stringValue.hasPrefix("Added at the cursor, not run. Check the whole line"),
          "\(steps.view.notice.stringValue) \(zsh.screen.suffix(100))")
    zsh.send(text: "\u{15}")
    // Documented: the editor is reading, so "waiting for you to type" is true here too.
    zsh.send(text: "echo 'open\r")
    zsh.wait(for: "quote>")
    pump(1.2)
    check("CONTINUATION", steps.view.headline.stringValue == "Last step: finished"
          && steps.view.detail.stringValue == P.waiting, steps.view.detail.stringValue)
    zsh.send(text: "\u{3}")
    pump(0.5)

    // A one-key question in a startup file, after the shell is restarted in the same tab.
    ask(true)
    zsh.send(text: "exit 3\r")
    pump(5) { zsh.isShellExited }
    pump(0.5)
    steps.refreshState()
    check("SHELL-CLOSED", steps.view.detail.stringValue == P.closed && !steps.view.promptButton.isEnabled,
          steps.view.detail.stringValue)
    // What Return does in an exited pane (`restartShell`), without a real key press.
    zsh.isShellExited = false
    zsh.startProcessInDirectory(args[1])
    svc.updateStepsPanelPane()
    zsh.wait(for: "Startup:")
    let list = steps.view.table
    list.selectRowIndexes([list.numberOfRows - 1], byExtendingSelection: false)
    refuses("STARTUP-FILE", steps)
    zsh.send(text: "q")
    zsh.wait(for: "startup=[")
    check("STARTUP-EMPTY", zsh.screen.contains("startup=[q]"), String(zsh.screen.suffix(200)))
    ask(false)
    waits("RESTARTED-WAITING", steps)

    zsh.send(text: "exec zsh\r")
    pump(3) { zsh.steps.log.runningStep != nil }
    pump(6) { steps.view.headline.stringValue == P.doubtful }
    check("EXEC", steps.view.headline.stringValue == P.doubtful && !steps.view.promptButton.isEnabled,
          "\(steps.view.headline.stringValue) \(steps.evidence)")
    window.close()
}

/// A client may hold on to a row: it must keep meaning the same step as others arrive.
@MainActor func heldRowCase(_ first: TerminalPane, _ panel: StepsPanelController) {
    func get(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
    func table(_ element: AXUIElement) -> AXUIElement? {
        if get(element, "AXDescription") as? String == "Steps, newest first" { return element }
        for child in get(element, "AXChildren") as? [AXUIElement] ?? [] { if let found = table(child) { return found } }
        return nil
    }
    panel.view.table.selectRowIndexes([1], byExtendingSelection: false)
    guard let list = table(AXUIElementCreateApplication(getpid())),
          let held = (get(list, "AXSelectedRows") as? [AXUIElement])?.first else { env("no selected row") }
    func seen() -> String {
        "\(get(held, "AXIndex") as? Int ?? -1) \(get(held, "AXSelected") as? Bool ?? false) \(get(held, "AXDescription") as? String ?? "")"
    }
    let before = seen()
    first.run("echo newer")
    let after = seen()
    check("ACCESSIBLE-HELD", before.hasPrefix("1 true ") && after == "2 true " + before.dropFirst(7), "'\(before)' became '\(after)'")
}

@MainActor func layoutCases(_ window: SpaceWindowController, _ first: TerminalPane) {
    let svc = window.space, win = window.window!, panel = svc.stepsPanel!, view = panel.view
    func size(_ width: CGFloat, _ height: CGFloat) { win.setContentSize(NSSize(width: width, height: height)); pump(0.4) }

    // --- a file tab in front ---
    let file = args[1] + "/note.txt"
    try? "hello\n".write(toFile: file, atomically: true, encoding: .utf8)
    svc.openFile(url: URL(fileURLWithPath: file))
    pump(0.3)
    let index = svc.activeIndex, editor = win.firstResponder
    svc.focusStepsPanel(nil)
    guard panel.hasKeyboardFocus, index > 0, editor !== first.view else { env("no file tab in front") }
    svc.focusStepsPanel(nil)
    check("BACK-TO-FILE", win.firstResponder === editor && svc.activeIndex == index, "\(String(describing: win.firstResponder))")
    svc.focusStepsPanel(nil)
    press(53, "\u{1B}", in: win)
    check("ESCAPE-TO-FILE", win.firstResponder === editor && svc.activeIndex == index, "tab \(svc.activeIndex)")
    svc.focusStepsPanel(nil)
    size(480, 240)
    check("FOLD-KEEPS-TAB", win.firstResponder === editor && svc.activeIndex == index && !panel.hasKeyboardFocus,
          "tab \(svc.activeIndex), \(String(describing: win.firstResponder))")
    size(1100, 640)
    svc.closeDocument(at: index)
    svc.selectDocument(at: 0)
    pump(0.3)

    // --- no room: nothing runs, and the menu says why ---
    let chosen = panel.selectedStep?.id
    size(480, 170)
    let item = NSMenuItem(title: "", action: #selector(SpaceViewController.focusStepsPanel(_:)), keyEquivalent: "")
    _ = svc.validateUserInterfaceItem(item)
    check("HIDDEN-SLEEPS", panel.placement == .none && panel.clock == nil && !first.hasListener
          && view.table.numberOfRows == 0, "\(panel.placement), clock \(panel.clock != nil)")
    check("HIDDEN-MENU", item.title == "Go to Steps (Window Too Small)", item.title)
    first.run("echo while-hidden")
    size(1100, 640)
    _ = svc.validateUserInterfaceItem(item)
    check("REVEALED", P.title(panel.rows[0]) == "echo while-hidden" && first.hasListener && panel.clock != nil
          && view.table.numberOfRows == panel.rows.count && panel.selectedStep?.id == chosen && item.title == "Go to Steps",
          "\(panel.rows.count) rows, \(view.table.numberOfRows) shown, step \(panel.selectedStep?.id ?? 0)")

    // --- long notes leave the list usable ---
    let deep = args[1] + "/" + String(repeating: "a long folder name ", count: 8)
    try? FileManager.default.createDirectory(atPath: deep, withIntermediateDirectories: true)
    first.run("cd '\(deep)'")
    first.run("false"); first.run("nosuchcommand")
    first.run("cd \(args[1])")
    first.run("(exit 146)")  // the longest state line there is, so something has to give way
    view.table.selectRowIndexes([2], byExtendingSelection: false)
    pump(1.2)
    check("LONG-NOTE", view.notice.stringValue.hasPrefix("This ran in ") && view.notice.stringValue.count < 220,
          view.notice.stringValue)
    for (width, height) in [(600.0, 345.0), (1100.0, 215.0), (700.0, 640.0)] {
        size(width, height)
        let shown = view.table.visibleRect.height
        check("LIST-HEIGHT \(Int(width))x\(Int(height))", shown >= 60 && view.stops.count == 3
              && view.detail.frame.maxY < view.promptButton.frame.minY, "\(panel.placement): list \(shown) pt")
        picture(svc.documentArea.view, "long-note-\(Int(width))x\(Int(height))")
    }
    size(1100, 640)
}
