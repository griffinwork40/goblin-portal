//
//  StepsPanelController+Actions.swift
//  What a person can do in the Steps panel: put a command at the prompt, copy, and move
//  around with the keyboard. Whether the prompt may be typed into is StepsPromptPolicy's
//  decision; the facts it needs are collected here.
//

import AppKit

extension TerminalPane {
    /// A few system calls: cheap enough for once a second, and read again before an insert.
    var promptEvidence: StepsPromptEvidence {
        var found = StepsPromptEvidence()
        found.shell = startedShellName
        found.shellClosed = isShellExited
        found.stepRunning = steps.log.runningStep != nil
        guard !isShellExited, let process = view.process else { return found }
        found.guardAllows = TerminalActionGuard.production.validates(host: self)
        found.shellInFront = shellContext.foreground == .shell
        found.shellIsAlone = ForegroundProcess.groupMemberNames(pgid: process.shellPid)?.count == 1
        found.mode = TerminalInputMode.read(primary: process.childfd)
        found.bracketedPaste = view.getTerminal().bracketedPasteMode
        return found
    }
}

extension StepsPanelController {
    /// Types the command at the prompt and stops there.
    @objc func putAtPrompt(_ sender: Any?) {
        guard let pane, let step = selectedStep else { return }
        refreshState()  // the button can be up to a second behind the terminal
        guard case .allowed(let text) = StepsPanelPolicy.promptText(step), evidence.isWaiting else {
            message = nil
            refreshActions()  // says why
            TerminalActionGuard.production.beepSink()
            return
        }
        let warning = folderWarning(step)
        pane.send(text: StepsPanelPolicy.promptBytes(text, bracketedPaste: evidence.bracketedPaste))
        message = [StepsPanelPolicy.inserted, warning].compactMap { $0 }.joined(separator: " ")
        refreshActions()
        bringForward?(pane)
    }

    @objc func copyCommand(_ sender: Any?) {
        guard let step = selectedStep, let command = step.rawCommand else { return }
        copy(command, saying: StepsPanelPolicy.copied(step))
    }

    @objc func copyOpenFile(_ sender: Any?) { copy(view.setup.openFile.stringValue, saying: "Command copied") }
    @objc func copySetupLine(_ sender: Any?) { copy(view.setup.line.stringValue, saying: "Line copied") }

    private func copy(_ text: String, saying done: String) {
        guard !text.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        message = done
        refreshActions()
    }

    // MARK: - Keyboard

    var hasKeyboardFocus: Bool {
        (view.window?.firstResponder as? NSView)?.isDescendant(of: view) ?? false
    }

    /// False when there is nothing to focus (state line only, or no list yet).
    @discardableResult
    func takeKeyboardFocus() -> Bool {
        guard let first = view.stops.first else { return false }
        return view.window?.makeFirstResponder(first) ?? false
    }

    /// Tab walks the panel and leaves it at either end; Escape leaves from anywhere.
    func handle(_ key: StepsPanelKey, from source: NSView?) -> Bool {
        switch key {
        case .activate: putAtPrompt(nil)
        case .press: return false  // Space means nothing on the list
        case .copy: copyCommand(nil)
        case .leave: returnFocus?()
        case .next, .previous:
            let stops = view.stops
            let index = (stops.firstIndex { $0 === source } ?? 0) + (key == .next ? 1 : -1)
            guard stops.indices.contains(index) else { returnFocus?(); break }
            view.window?.makeFirstResponder(stops[index])
        }
        return true
    }
}
