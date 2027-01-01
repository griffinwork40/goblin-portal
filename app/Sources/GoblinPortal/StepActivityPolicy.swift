//
//  StepActivityPolicy.swift
//  What a RUNNING step seems to be doing: working, silent for a while, or reading with
//  typing hidden. Foundation/Darwin only; `check-command-steps.sh` drives it on real ptys.
//
//  HIDDEN TYPING. `sudo`, `ssh`, `read -s` and getpass all turn terminal ECHO off and leave
//  canonical (whole-line) mode on. Programs that draw their own input (the zsh, bash and
//  fish line editors, vim, less, REPLs) turn canonical mode OFF as well, which is what
//  tells them apart. The pty's primary fd reports the same settings the program set.
//
//  LIMITS. It shows that typing is hidden, not that a password is wanted: a script may turn
//  echo off for another reason, and the wording says so. A prompt on the far side of ssh,
//  or inside tmux, is invisible here because the local terminal is in raw mode.
//

import Foundation

struct TerminalInputMode: Equatable {
    var echo: Bool
    var canonical: Bool

    /// The pty's current settings, or nil when `primary` cannot be read. One ioctl.
    static func read(primary: Int32) -> TerminalInputMode? {
        var settings = termios()
        guard primary >= 0, tcgetattr(primary, &settings) == 0 else { return nil }
        return TerminalInputMode(echo: settings.c_lflag & tcflag_t(ECHO) != 0,
                                 canonical: settings.c_lflag & tcflag_t(ICANON) != 0)
    }
}

enum StepActivity: Equatable {
    case working
    /// No output for `minutes` whole minutes (at least `StepActivityPolicy.quietAfter`).
    case quiet(minutes: Int)
    case hiddenTyping

    var text: String? {
        switch self {
        case .working: return nil
        case .quiet(let minutes):
            return "No new output for \(minutes) min. It may be working or waiting for you."
        case .hiddenTyping:
            return "What you type is hidden right now. That's normal when it's asking for a password."
        }
    }
}

enum StepActivityPolicy {
    /// Two minutes: compilers and downloads often go a minute without printing.
    static let quietAfter: TimeInterval = 120

    /// nil when no step is running: at the prompt there is nothing to report.
    static func activity(isRunning: Bool, mode: TerminalInputMode?,
                         secondsSinceOutput: TimeInterval) -> StepActivity? {
        guard isRunning else { return nil }
        if let mode, !mode.echo, mode.canonical { return .hiddenTyping }
        // Whole minutes, so a caller comparing values updates once a minute.
        return secondsSinceOutput >= quietAfter ? .quiet(minutes: Int(secondsSinceOutput / 60)) : .working
    }
}
