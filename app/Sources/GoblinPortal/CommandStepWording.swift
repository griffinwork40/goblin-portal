//
//  CommandStepWording.swift
//  What a step says about itself in plain words, and how its text is made printable.
//  Foundation-only; every string is asserted by `check-command-steps.sh`.
//
//  THE RULE: say what the exit code proves and no more. Only 126 and 127 are called an
//  error, because shells use them for "could not run it" and "not found". Any other
//  nonzero code is "Ended with code N": `grep` exits 1 when nothing matched and `diff`
//  exits 1 when files differ, and neither went wrong. "Finished" means exit code 0, not
//  that the goal was met.
//
//  Codes above 128 are the shell convention for "ended by signal N" (128 + N). A program
//  can also return such a number itself, so the code is always shown, except for 130:
//  zsh, bash 3.2 and fish all report it after Control-C (driven by the gate).
//

import Foundation

extension CommandStep {
    var statusText: String { Self.statusText(for: state) }

    static func statusText(for state: State) -> String {
        switch state {
        case .running: return "Running"
        case .endedWithoutCode: return "Ended. The shell didn't say how."
        case .interrupted: return "Interrupted. The shell closed while this was running."
        case .ended(let code): return statusText(exitCode: code)
        }
    }

    private static func statusText(exitCode code: Int) -> String {
        switch code {
        case 0: return "Finished"
        case 126: return "Stopped with an error. Code 126: the command was found but couldn't be run."
        case 127: return "Stopped with an error. Code 127: the command wasn't found."
        case 128 + Int(SIGINT): return "Stopped with Control-C"
        case 128 + Int(SIGTSTP): return "Paused with Control-Z (code 146). It hasn't finished."
        case 128 + Int(SIGKILL): return "Ended by the system or another program. Code 137: it was force-quit."
        case 128 + Int(SIGTERM): return "Ended by the system or another program. Code 143: it was asked to quit."
        case 128 + Int(SIGSEGV), 128 + Int(SIGBUS), 128 + Int(SIGILL),
             128 + Int(SIGTRAP), 128 + Int(SIGABRT):
            return "Ended unexpectedly. Code \(code) usually means the program crashed."
        case 129...159: return "Ended by signal \(code - 128) (code \(code))"
        default: return "Ended with code \(code)"
        }
    }
}

enum StepText {
    /// `text` as one line in which nothing is invisible or reorders what is around it.
    ///
    /// A command line can hold characters that make it READ differently from what runs:
    /// bidirectional overrides (the "Trojan Source" trick), zero-width characters, raw
    /// control bytes. They are shown, not removed, so the line never looks cleaner than it
    /// was. The two zero-width joiners stay when they follow a non-ASCII character, where
    /// emoji and several scripts need them; after an ASCII letter they are only a disguise.
    static func visible(_ text: String) -> String {
        var out = ""
        var previous: UnicodeScalar = " "
        for scalar in text.unicodeScalars {
            defer { previous = scalar }
            switch scalar.value {
            case 0x0A: out += "⏎ "
            case 0x09: out += " "
            case 0x00...0x1F: out.unicodeScalars.append(UnicodeScalar(0x2400 + scalar.value)!)
            case 0x7F: out += "␡"
            case 0x20, 0xFE00...0xFE0F: out.unicodeScalars.append(scalar)  // FE0x: emoji style
            case 0x200C, 0x200D where !previous.isASCII: out.unicodeScalars.append(scalar)
            default:
                if isDeceptive(scalar) {
                    out += "⟨U+" + String(format: "%04X", scalar.value) + "⟩"
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out
    }

    /// Invisible, reordering, or a space that is not the space a shell splits on.
    private static func isDeceptive(_ scalar: UnicodeScalar) -> Bool {
        if scalar.properties.isDefaultIgnorableCodePoint { return true }
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .spaceSeparator,
             .privateUse, .unassigned: return true
        default: return false
        }
    }
}
