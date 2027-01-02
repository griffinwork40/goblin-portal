//
//  StepsPromptPolicy.swift
//  Is the shell itself reading a command line right now? "Put at prompt" and the panel's
//  "waiting for you to type" both need a yes, and "probably" is a no: text sent to a hidden
//  password question, or a wrong claim that the terminal is idle, is the worst this panel
//  can do. Foundation-only, gated by `check-steps-panel-policy.sh`.
//
//  NO RUNNING STEP IS NOT ENOUGH. bash reports nothing for a line that is only a subshell
//  (`(./ask.sh)`), no shell reports its startup files, and a program started from a key
//  binding belongs to no command. So every fact below is read from the pty and the kernel.
//
//  WHAT IT CANNOT SEE. At a continuation prompt (`quote>`, `dquote>`, bash's `>`) the line
//  editor really is reading, but it is in the middle of an unfinished command: the words
//  used here stay true there, and the note after inserting says to check the whole line.
//  The same goes for `vared` and `read -e`. bash has no bracketed-paste test (3.2 never
//  turns it on), so `read -s -n 1` in a bash startup file looks like a prompt. A helper
//  that a plugin keeps in the shell's own process group makes the answer "no" for good.
//

import Foundation

struct StepsPromptEvidence: Equatable {
    /// `TerminalActionGuard`, the one allow-list for typing into a terminal.
    var guardAllows = false
    /// The pane's own shell is in front, not a program or a shell started inside it.
    var shellInFront = false
    /// Nothing else is in the shell's process group. Programs run by a key binding are:
    /// job control is off there, so the shell still looks like the one in front.
    var shellIsAlone = false
    var mode: TerminalInputMode?
    /// Bracketed paste is on. zsh and fish turn it on when their line editor starts and
    /// off when it stops, which tells them from their own `read -s -k`.
    var bracketedPaste = false
    var shell = ""
    var stepRunning = false
    var shellClosed = false

    /// Line editors turn off both echo and whole-line input. A password question leaves
    /// whole-line input on; a one-key question (`read -k`) leaves echo on.
    var lineEditorIsReading: Bool {
        guard !shellClosed, guardAllows, shellInFront, shellIsAlone,
              let mode, !mode.canonical, !mode.echo else { return false }
        return bracketedPaste || !["zsh", "fish"].contains(shell)
    }

    var isWaiting: Bool { lineEditorIsReading && !stepRunning }

    /// Why "Put at prompt" is off, or nil when it may be used.
    var refusal: String? {
        if isWaiting { return nil }
        if shellClosed { return "The shell has closed. You can still copy the command." }
        if stepRunning, lineEditorIsReading { return Self.unsure }  // "May have ended"
        if stepRunning || !shellInFront { return Self.busy }
        return shellIsAlone ? Self.unsure : Self.alongside
    }

    static let busy = "Something is running in the terminal. You can still copy the command."
    /// Can last as long as the tab, so it names the cause instead of sounding temporary.
    static let alongside = "Another program is running alongside the shell. You can still copy the command."
    static let unsure = "The terminal may not be ready for a command. You can still copy it."
}
