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
    static var readText: @MainActor (NSPasteboard) -> String? = { $0.string(forType: .string) }
    static var target: @MainActor (GoblinPortalTerminalView) -> PasteTarget = liveTarget
    /// Show the notice, then report whether the person chose to paste.
    static var present: @MainActor (PasteNotice, NSWindow?, @escaping @MainActor (Bool) -> Void) -> Void = PasteDialog.show

    // MARK: - Paste

    static func paste(into view: GoblinPortalTerminalView) {
        // With a sheet up, the Paste menu item can still reach the terminal behind it. An
        // exited shell takes no text, so asking about it would be a question with no answer.
        guard view.window?.attachedSheet == nil, let session = Session(view) else { NSSound.beep(); return }
        guard let (text, source) = clipboard(), !text.isEmpty else { return }
        let front = Front(view)
        let decision = PastePolicy.decide(text, from: source, to: front.target, bracketed: front.bracketed)
        guard let notice = decision.notice else {
            if let insert = decision.insert { send(insert, to: view) }
            return
        }
        // Consumed by the first answer, and good only for this view, window and shell.
        var pending = decision.insert
        present(notice, view.window) { [weak view] accepted in
            guard let insert = pending else { return }
            pending = nil
            guard accepted else { return }
            settle(view) { deliver(insert, to: view, session, front, retries: 3) }
        }
    }

    /// Only the approved text is ever sent. If a program started or ended, or the shell is not
    /// the same one, what the notice said may be untrue: send nothing.
    ///
    /// A prompt that refreshes itself on a timer can put `git` in front for 20 to 80 ms
    /// (measured, zsh TRAPALRM and sched), so look again before saying the terminal changed.
    private static func deliver(
        _ text: String, to view: GoblinPortalTerminalView?, _ session: Session, _ front: Front, retries: Int
    ) {
        guard let view, Session(view) == session else { return explainChange(in: session.window) }
        if Front(view) == front { return send(text, to: view) }
        guard retries > 0 else { return explainChange(in: session.window) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak view] in
            MainActor.assumeIsolated { deliver(text, to: view, session, front, retries: retries - 1) }
        }
    }

    /// The clipboard's text, and whether Portal wrote it. Another app can write between the two
    /// reads, so the text counts as Portal's only if nothing changed on either side of it.
    private static func clipboard() -> (String, PasteSource)? {
        let board = pasteboard()
        let wasOwn = isOwnCopy(board)
        guard let text = readText(board) else { return nil }
        return (text, wasOwn && isOwnCopy(board) ? .portal : .outside)
    }

    /// The live terminal a question is about.
    private struct Session: Equatable {
        weak var window: NSWindow?
        let shell: pid_t

        /// nil when there is no running program to paste into.
        @MainActor init?(_ view: GoblinPortalTerminalView) {
            guard let process = view.process, process.running, process.shellPid > 0,
                  (view.processDelegate as? TerminalPane)?.isShellExited != true else { return nil }
            window = view.window
            shell = process.shellPid
        }
        static func == (a: Session, b: Session) -> Bool { a.shell == b.shell && a.window === b.window }
    }

    /// Everything about the program in front that the words in the notice depend on.
    private struct Front: Equatable {
        let target: PasteTarget, bracketed: Bool
        /// The process group in front, so one program replacing another counts as a change.
        let group: pid_t
        @MainActor init(_ view: GoblinPortalTerminalView) {
            target = PasteGuard.target(view)
            bracketed = view.getTerminal().bracketedPasteMode
            group = view.process.map { tcgetpgrp($0.childfd) } ?? -1
        }
    }

    /// tmux's answer goes stale while a question is open. Get a new one first, or a slow reader
    /// would be told the terminal changed when it had not.
    private static func settle(_ view: GoblinPortalTerminalView?, then done: @escaping @MainActor () -> Void) {
        guard let pane = view?.processDelegate as? TerminalPane,
              case .tmuxClient? = pane.shellContext.foreground else { return done() }
        pane.refreshDirectoryState()
        // The query has a 250 ms deadline (`TmuxDirectory.swift`).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { MainActor.assumeIsolated { done() } }
    }

    private static func explainChange(in window: NSWindow?) {
        // One turn later, so the sheet that asked can finish its own callback.
        DispatchQueue.main.async { [weak window] in
            MainActor.assumeIsolated {
                // If the old sheet is still leaving, AppKit queues this one behind it.
                guard let window, window.isVisible else { NSSound.beep(); return }
                present(PastePolicy.changed, window) { _ in }
            }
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
