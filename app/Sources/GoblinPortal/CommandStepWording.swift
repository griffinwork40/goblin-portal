//
//  CommandStepWording.swift
//  What a step says about itself in plain words, and how its text is made printable.
//  Foundation-only; every string is asserted by `check-command-steps.sh`.
//
//  THE RULE: say what the exit code proves and no more. A nonzero code is "Ended with code
//  N", never "failed": `grep` exits 1 when nothing matched and `diff` exits 1 when files
//  differ, and neither went wrong. "Finished" means exit code 0, not that the goal was met.
//
//  126 ("could not run it"), 127 ("not found") and 128 + N ("signal N") are shell
//  CONVENTIONS. Any program can return those numbers itself (`sh -c 'exit 127'`), so they
//  are explained with "usually means" and the code is always shown.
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
        if code == 0 { return "Finished" }
        guard let meaning = usualMeaning(of: code) else { return "Ended with code \(code)" }
        return "Ended with code \(code). That usually means \(meaning)."
    }

    private static func usualMeaning(of code: Int) -> String? {
        switch code {
        case 126: return "the command was found but couldn't be run"
        case 127: return "the command wasn't found"
        case 128 + Int(SIGINT): return "it was stopped with Control-C"
        case 128 + Int(SIGTSTP): return "it was paused with Control-Z and hasn't finished"
        case 128 + Int(SIGKILL): return "the system or another program force-quit it"
        case 128 + Int(SIGTERM): return "the system or another program asked it to quit"
        case 128 + Int(SIGSEGV), 128 + Int(SIGBUS), 128 + Int(SIGILL),
             128 + Int(SIGTRAP), 128 + Int(SIGABRT): return "the program crashed"
        case 129...159: return "signal \(code - 128) ended it"
        default: return nil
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
            // `where` binds to the last pattern only, hence the range.
            case 0x200C...0x200D where !previous.isASCII: out.unicodeScalars.append(scalar)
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
