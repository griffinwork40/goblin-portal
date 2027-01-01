//
//  PasteGuard.swift
//  Carries out a paste: read the clipboard once, decide, ask if needed, send.
//
//  The decision is `PastePolicy.decide` (Foundation-only, `PasteDecision.swift`) and the
//  dialog is `PasteDialog.swift`. The clipboard, the program in front and the dialog are
//  replaceable, so `check-paste-hold-e2e.sh` can drive the real `paste(_:)` and read the bytes
//  that reach a real pty without touching the user's clipboard.
//
//  Pasted text is never logged, not even under GOBLIN_PORTAL_DIAG: it can hold passwords.
//
//  WAYS TEXT GETS IN
//    ⌘V, Edit ▸ Paste, clipboard managers that press ⌘V   covered, all call `paste(_:)`
//    Command palette                                       no paste command
//    Services menu, drag and drop, middle click            the terminal accepts none of these
//    Kitty clipboard events (mode 5522)                    off: Portal grants no such service
//    Dictation, emoji picker, tools that type text         GAP: arrives as typing
//    tmux's or a remote program's own paste                GAP: never passes through Portal
//    ssh, for the one-line notice                          GAP: see `PasteDecision.swift`
//

import AppKit
import SwiftTerm

@MainActor
enum PasteGuard {
    // MARK: - Replaceable parts

    static var pasteboard: () -> NSPasteboard = { .general }
    static var target: @MainActor (GoblinPortalTerminalView) -> PasteTarget = liveTarget
    /// Show the notice, then report whether the person chose to paste.
    static var present: @MainActor (PasteNotice, NSWindow?, @escaping @MainActor (Bool) -> Void) -> Void = PasteDialog.show

    // MARK: - Paste

    static func paste(into view: GoblinPortalTerminalView) {
        // With a sheet up, the Paste menu item can still reach the terminal behind it.
        guard view.window?.attachedSheet == nil else { NSSound.beep(); return }
        let board = pasteboard()
        let source: PasteSource = isOwnCopy(board) ? .portal : .outside
        guard let text = board.string(forType: .string), !text.isEmpty else { return }
        consider(text, from: source, in: view, approved: nil)
    }

    private static func consider(
        _ text: String, from source: PasteSource, in view: GoblinPortalTerminalView, approved: PasteDecision?
    ) {
        let decision = PastePolicy.decide(
            text, from: source, to: target(view), bracketed: view.getTerminal().bracketedPasteMode)
        guard let notice = decision.notice, decision != approved else {
            if let insert = decision.insert { send(insert, to: view) }
            return
        }
        present(notice, view.window) { [weak view] accepted in
            guard accepted, decision.insert != nil, let view else { return }
            // Look again: a program may have started or ended while the question was on
            // screen, and lines that would have waited for Return might now run.
            consider(text, from: source, in: view, approved: decision)
        }
    }

    private static func send(_ text: String, to view: GoblinPortalTerminalView) {
        view.smoothScroll.snapToGrid(reason: "paste")
        if view.hasMarkedText() { view.unmarkText() }
        // `pasteText` adds the bracketed-paste markers when the program asked for them and
        // blanks any ESC inside, so pasted text cannot end the block early
        // (`TerminalPaste.swift`, `encode`).
        view.pasteText(text)
    }

    // MARK: - What is in front

    /// Old tmux answers are ignored; `PasteTarget` then assumes a shell.
    private static let tmuxAnswerMaxAge: TimeInterval = 3

    static func liveTarget(_ view: GoblinPortalTerminalView) -> PasteTarget {
        guard let pane = view.processDelegate as? TerminalPane else {
            return PasteTarget(foreground: nil, tmuxCommand: nil)
        }
        // Reading the context first drops a tmux answer that belongs to another client.
        let foreground = pane.shellContext.foreground
        let answer = pane.directoryState.tmuxCache.flatMap {
            ProcessInfo.processInfo.systemUptime - $0.sampledAt < tmuxAnswerMaxAge ? $0.state?.command : nil
        }
        return PasteTarget(foreground: foreground, tmuxCommand: answer)
    }

    // MARK: - Portal's own copies

    /// The clipboard generation Portal last wrote from a terminal selection. Any later write,
    /// by any app, changes the count. Text a program puts on the clipboard itself (OSC 52) and
    /// text copied in Portal's editor or file list is not recorded, so it counts as outside.
    private static var ownCopy: (name: NSPasteboard.Name, count: Int)?

    static func isOwnCopy(_ board: NSPasteboard) -> Bool {
        ownCopy.map { $0.name == board.name && $0.count == board.changeCount } ?? false
    }

    static func copySelection(of view: GoblinPortalTerminalView) {
        guard let text = view.getSelection() else { return }
        let board = pasteboard()
        // The count this call returns is ours. Reading `changeCount` afterwards could pick up
        // another app's write.
        let count = board.clearContents()
        ownCopy = board.setString(text, forType: .string) ? (board.name, count) : nil
    }
}
