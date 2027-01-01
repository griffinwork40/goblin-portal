//
//  PasteText.swift
//  What is in a pasted string that a person cannot see, and what is left once it is removed.
//
//  Foundation-only so `check-paste-hold.sh` compiles the shipped file. Separate from
//  `PasteRiskPolicy.swift` because this is about CHARACTERS and that is about COMMANDS.
//
//  Three outputs, each one pass over the scalars:
//    · `inspect`    counts of hidden, reordering and control characters, and long gaps;
//    · `visible`    the text with every such character spelled out, for the dialog;
//    · `promptText` the only text a held paste may insert: no line break, no control
//                   character, nothing invisible. It does not rely on SwiftTerm's own paste
//                   filter, which leaves CR and several C0 bytes alone
//                   (`TerminalPaste.swift`, `fixedDisallowedBytes`).
//

import Foundation

enum PasteText {
    /// A gap this long after visible text is long enough to push the rest out of view.
    /// Indentation at the start of a line does not count.
    static let longGap = 60

    struct Findings: Equatable {
        var hidden = 0, reordering = 0, controls = 0, escapes = 0, returns = 0, longestGap = 0
    }

    enum Kind { case plain, hidden, reordering, control, escape }

    /// Classify the scalar at `index`. Neighbours matter only for the two joiners, which are
    /// ordinary parts of emoji and of Arabic and Indic words.
    static func kind(_ s: [Unicode.Scalar], _ index: Int) -> Kind {
        let v = s[index].value
        switch v {
        case 0x09, 0x0A, 0x0D: return .plain  // line breaks and tabs are handled by callers
        case 0x1B, 0x90, 0x9B, 0x9D: return .escape
        case 0..<0x20, 0x7F..<0xA0: return .control
        case 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: return .reordering
        case 0x200C, 0x200D: return isJoining(s, index) ? .plain : .hidden
        case 0xAD, 0x034F, 0x115F, 0x1160, 0x17B4, 0x17B5, 0x180E, 0x200B, 0x2028, 0x2029,
             0x2060...0x2065, 0x206A...0x206F, 0x3164, 0xFEFF, 0xFFA0, 0xFFF9...0xFFFB:
            return .hidden
        // Tag characters spell invisible ASCII. Flag emoji (Scotland, Wales) use them too;
        // those are rare in a command, so they are reported rather than parsed.
        case 0xE0000...0xE0FFF: return .hidden
        default: return .plain
        }
    }

    private static func isJoining(_ s: [Unicode.Scalar], _ i: Int) -> Bool {
        guard i > 0, i + 1 < s.count else { return false }
        let before = s[i - 1], after = s[i + 1]
        guard before.value != 0x200D, after.value != 0x200D else { return false }
        func emoji(_ c: Unicode.Scalar) -> Bool {
            c.value == 0xFE0F || (c.value > 0x2000 && c.properties.isEmoji)
        }
        func joinedScript(_ c: Unicode.Scalar) -> Bool { (0x0600...0x0DFF).contains(c.value) }
        return (emoji(before) && emoji(after)) || (joinedScript(before) && joinedScript(after))
    }

    private static func isBlank(_ v: UInt32) -> Bool {
        v == 0x20 || v == 0x09 || v == 0xA0 || (0x2000...0x200A).contains(v)
            || v == 0x202F || v == 0x205F || v == 0x3000 || v == 0x2800
    }

    static func inspect(_ text: String) -> Findings {
        let s = Array(text.unicodeScalars)
        var found = Findings()
        var gap = 0, lineHasText = false
        for i in s.indices {
            let v = s[i].value
            if isBlank(v) { if lineHasText { gap += 1 }; continue }
            if v == 0x0A || v == 0x0D {
                // CRLF is an ordinary Windows line ending; a lone CR can overwrite a line.
                if v == 0x0D, i + 1 < s.count, s[i + 1].value != 0x0A { found.returns += 1 }
                gap = 0; lineHasText = false
                continue
            }
            switch kind(s, i) {
            case .plain:
                found.longestGap = max(found.longestGap, gap)
                gap = 0; lineHasText = true
            case .hidden: found.hidden += 1
            case .reordering: found.reordering += 1
            case .control: found.controls += 1
            case .escape: found.escapes += 1
            }
        }
        return found
    }

    /// For reading commands only. A lone CR ends a line, as it does at a prompt.
    static func withoutHidden(_ text: String) -> String {
        let s = Array(text.unicodeScalars)
        var out = String.UnicodeScalarView()
        for i in s.indices where kind(s, i) == .plain { out.append(s[i] == "\r" ? "\n" : s[i]) }
        return String(out)
    }

    /// The text with hidden characters spelled out as ⟨U+202E⟩ and long gaps as ⟨80 spaces⟩.
    static func visible(_ text: String) -> String {
        let s = Array(text.unicodeScalars)
        var out = String.UnicodeScalarView()
        var labels: [UInt32: [Unicode.Scalar]] = [:]
        var i = 0
        while i < s.count {
            let v = s[i].value
            if isBlank(v) {
                var end = i
                while end < s.count, isBlank(s[end].value) { end += 1 }
                if end - i >= longGap {
                    out.append(contentsOf: "⟨\(end - i) spaces⟩".unicodeScalars)
                } else {
                    out.append(contentsOf: s[i..<end])
                }
                i = end
                continue
            }
            if v == 0x0D {
                if i + 1 < s.count, s[i + 1].value == 0x0A { i += 1; continue }
                out.append(contentsOf: "⟨U+000D⟩\n".unicodeScalars)
            } else if kind(s, i) == .plain {
                out.append(s[i])
            } else {
                // Cached: building the label is slow, and a hostile paste can need 200,000.
                if labels[v] == nil {
                    let hex = String(v, radix: 16, uppercase: true)
                    labels[v] = Array("⟨U+\(String(repeating: "0", count: max(0, 4 - hex.count)))\(hex)⟩".unicodeScalars)
                }
                for c in labels[v] ?? [] { out.append(c) }
            }
            i += 1
        }
        return String(out)
    }

    struct Prompt: Equatable {
        /// nil when line breaks remain inside the text: refused, never joined by guesswork,
        /// because joining unrelated lines makes a different command.
        var text: String?
        var removedHidden = false, removedTrailingBreak = false
        var joinedContinuations = false, replacedTabs = false
    }

    /// The one-line text that may be put at a prompt. Bracketed paste is deliberately not an
    /// input: the mode can be left on by a program that has exited, so it is no proof that a
    /// line break will wait for Return.
    static func promptText(_ text: String) -> Prompt {
        var result = Prompt()
        let source = Array(text.unicodeScalars)
        var s: [Unicode.Scalar] = []
        s.reserveCapacity(source.count)
        for i in source.indices {
            let v = source[i].value
            if v == 0x0D {
                if i + 1 < source.count, source[i + 1].value == 0x0A { continue }
                s.append("\n")
            } else if v == 0x09 {
                // A tab at a prompt asks the shell to complete a name.
                s.append(" "); result.replacedTabs = true
            } else if kind(source, i) != .plain {
                result.removedHidden = true
            } else {
                s.append(source[i])
            }
        }
        while let last = s.last, last == "\n" {
            s.removeLast(); result.removedTrailingBreak = true
        }
        while s.first == "\n" { s.removeFirst(s.prefix { $0 == "\n" }.count) }
        if s.contains("\n") {
            // A backslash before a line break is the shell's own "continue this line", except
            // inside single quotes, where it is ordinary text.
            guard !s.contains("'"), let joined = joinContinuations(s) else { return result }
            s = joined
            result.joinedContinuations = true
        }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: s)
        result.text = String(view)
        return result
    }

    private static func joinContinuations(_ s: [Unicode.Scalar]) -> [Unicode.Scalar]? {
        var out: [Unicode.Scalar] = []
        var backslashes = 0
        for c in s {
            if c == "\n" {
                guard backslashes % 2 == 1 else { return nil }
                out.removeLast()
                backslashes = 0
            } else {
                backslashes = c == "\\" ? backslashes + 1 : 0
                out.append(c)
            }
        }
        return out
    }
}
