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
//    · `clean`      the text without them, for anything pasted at a shell prompt. It does not
//                   rely on SwiftTerm's own paste filter, which leaves CR, tab and several
//                   C0 bytes alone (`TerminalPaste.swift`, `fixedDisallowedBytes`).
//
//  All three use `kind`, so what is counted, shown and left out is always the same set.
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

    /// Classify the scalar at `index`. Neighbours matter for joiners, variation selectors and
    /// flag tags, which are ordinary parts of emoji and of some scripts. Anywhere else they
    /// are invisible, so they count as hidden.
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
        case 0xFE00...0xFE0F, 0x180B...0x180D, 0x180F: return isVariation(s, index) ? .plain : .hidden
        // Tag characters spell invisible ASCII, except in the three flags that use them.
        case 0xE0000...0xE0FFF: return isFlagTag(s, index) ? .plain : .hidden
        default: return .plain
        }
    }

    private static func isJoining(_ s: [Unicode.Scalar], _ i: Int) -> Bool {
        guard i > 0, i + 1 < s.count else { return false }
        let before = s[i - 1], after = s[i + 1]
        guard before.value != 0x200D, after.value != 0x200D else { return false }
        func emoji(_ c: Unicode.Scalar) -> Bool { c.value > 0x2000 && c.properties.isEmoji }
        func joinedScript(_ c: Unicode.Scalar) -> Bool { (0x0600...0x0DFF).contains(c.value) }
        return ((emoji(before) || (before.value == 0xFE0F && isVariation(s, i - 1))) && emoji(after)) || (joinedScript(before) && joinedScript(after))
    }

    private static func isVariation(_ s: [Unicode.Scalar], _ i: Int) -> Bool {
        guard i > 0 else { return false }
        let base = s[i - 1], v = s[i].value
        if v < 0xFE00 { return (0x1820...0x18AA).contains(base.value) }  // Mongolian
        if v < 0xFE0E { return (0x3400...0x9FFF).contains(base.value) || (0xF900...0xFAFF).contains(base.value) }
        // Digits, # and * are "emoji" only as the start of a keycap.
        if base.value < 0x80 { return base.properties.isEmoji && i + 1 < s.count && s[i + 1].value == 0x20E3 }
        return base.properties.isEmoji
    }

    /// England, Scotland and Wales: a black flag, five tag letters and an end tag.
    private static func isFlagTag(_ s: [Unicode.Scalar], _ i: Int) -> Bool {
        guard let flag = (max(0, i - 6)..<i).last(where: { s[$0].value == 0x1F3F4 }), flag + 6 < s.count
        else { return false }
        let letters = s[(flag + 1)...(flag + 6)].map { $0.value &- 0xE0000 }
        return ["gbeng\u{7F}", "gbsct\u{7F}", "gbwls\u{7F}"].contains { $0.unicodeScalars.map(\.value) == letters }
    }

    /// Characters some apps use to start a new line or page and a shell does not. Deleting
    /// one would join two words.
    private static func isOddBreak(_ v: UInt32) -> Bool {
        v == 0x0B || v == 0x0C || v == 0x85 || v == 0x2028 || v == 0x2029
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
        for i in s.indices {
            if isOddBreak(s[i].value) { out.append(" ") }
            else if kind(s, i) == .plain { out.append(s[i] == "\r" ? "\n" : s[i]) }
        }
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

    struct Cleaned {
        var scalars: [Unicode.Scalar] = []
        var removedHidden = false, replacedTabs = false, replacedBreaks = false
    }

    /// - Parameter keepingTabs: only when the text arrives as one block. Otherwise a tab asks
    ///   the shell to complete a name, and zsh can run `$( )` while it does (measured).
    static func clean(_ text: String, keepingTabs: Bool) -> Cleaned {
        let source = Array(text.unicodeScalars)
        var result = Cleaned()
        result.scalars.reserveCapacity(source.count)
        for i in source.indices {
            let v = source[i].value
            if v == 0x0D {
                if i + 1 < source.count, source[i + 1].value == 0x0A { continue }
                result.scalars.append("\n")
            } else if v == 0x09, !keepingTabs {
                result.scalars.append(" "); result.replacedTabs = true
            } else if isOddBreak(v) {
                result.scalars.append(" "); result.replacedBreaks = true
            } else if kind(source, i) != .plain {
                result.removedHidden = true
            } else {
                result.scalars.append(source[i])
            }
        }
        return result
    }

    static func string(_ scalars: [Unicode.Scalar]) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    struct Prompt {
        /// The one line to insert, or nil when line breaks remain inside the text. They are
        /// never joined by guesswork: joining unrelated lines makes a different command.
        var text: String?
        var removedTrailingBreak = false, joinedContinuations = false
    }

    /// The text without line breaks at either end, as one line if it is one.
    static func promptText(_ cleaned: [Unicode.Scalar]) -> (prompt: Prompt, lines: String) {
        var result = Prompt(), s = cleaned
        while let last = s.last, last == "\n" {
            s.removeLast(); result.removedTrailingBreak = true
        }
        while s.first == "\n" { s.removeFirst(s.prefix { $0 == "\n" }.count) }
        let lines = string(s)
        if s.contains("\n") {
            // A backslash before a line break is the shell's own "continue this line", except
            // inside single quotes, where it is ordinary text.
            guard !s.contains("'"), let joined = joinContinuations(s) else { return (result, lines) }
            s = joined
            result.joinedContinuations = true
        }
        result.text = string(s)
        return (result, lines)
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
