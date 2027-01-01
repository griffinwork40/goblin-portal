//
//  PasteCommandParser.swift
//  Enough shell grammar to see which command feeds which. Foundation-only.
//
//  Not a shell. It knows quotes, pipes, separators, redirections, groups and the
//  substitutions `$( )`, backticks, `<( )` and `>( )`, and nothing about variables, aliases
//  or functions. A substring search cannot tell `echo "curl x | sh"` from the real thing;
//  this can. One forward pass, each scalar consumed once, nesting capped.
//
//  Comments are read as ordinary words: interactive zsh does not treat `#` as a comment by
//  default, so text after one can still run. Quotes inside them are ignored, or "# don't"
//  would swallow the lines that follow. The word that opens one is marked, for readers that
//  must allow for both meanings.
//
//  A here-document's body is lifted out whole and read on its own, so an apostrophe in its
//  prose cannot hide the commands after it.
//

import Foundation

struct PasteWord {
    var text = ""
    /// Starts with an unquoted `#`: bash ignores it and the rest of the line, zsh may not.
    var startsComment = false
    /// Output of these becomes part of the word: `$( )` and backticks.
    var substitutions: [[PastePipeline]] = []
    /// `<( )`: the word is a file holding their output.
    var inputs: [[PastePipeline]] = []
    /// `>( )`: whatever is written to the word is fed to them.
    var outputs: [[PastePipeline]] = []
}

struct PasteCommand {
    var words: [PasteWord] = []
    var groups: [[PastePipeline]] = []
    var savesTo: [PasteWord] = []
    /// `< file` and `<<< text`.
    var readsFrom: [PasteWord] = []
    var hereText: [PasteWord] = []
    /// `<<END` bodies. `expands` is false when the end word was quoted.
    var hereBodies: [(text: String, expands: Bool)] = []
    var isEmpty: Bool {
        words.isEmpty && groups.isEmpty && savesTo.isEmpty && readsFrom.isEmpty && hereText.isEmpty
            && hereBodies.isEmpty
    }
}

typealias PastePipeline = [PasteCommand]

struct PasteCommandParser {
    static let maximumDepth = 24

    private let s: [Unicode.Scalar]
    private var i = 0
    private var depth = 0
    /// A quote with no partner is an apostrophe, not the start of a string.
    private let lastSingle: Int, lastDouble: Int, lastBacktick: Int
    /// Nesting went past the cap, so part of the text was not understood.
    private(set) var gaveUp = false
    private lazy var lines = PasteLines(s)
    /// At this line break, jump past the here-documents that start there.
    private var hereSkip: (at: Int, line: Int)?
    private var hereCopied = 0

    /// - Parameter ignoringQuotes: inside an unquoted here-document, quotes are plain text and
    ///   `$( )` runs even between them.
    init(_ text: String, ignoringQuotes: Bool = false) {
        s = Array(text.unicodeScalars)
        lastSingle = ignoringQuotes ? -1 : s.lastIndex(of: "'") ?? -1
        lastDouble = ignoringQuotes ? -1 : s.lastIndex(of: "\"") ?? -1
        lastBacktick = s.lastIndex(of: "`") ?? -1
    }

    mutating func parse() -> [PastePipeline] {
        var all: [PastePipeline] = []
        while i < s.count {
            all += list(until: nil)
            if i < s.count { i += 1 }  // an unmatched closer
        }
        return all
    }

    private func peek(_ offset: Int = 0) -> Unicode.Scalar? {
        i + offset < s.count ? s[i + offset] : nil
    }

    private static func isSpace(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\t" || c == "\r" }

    /// Parse up to (not past) `closer`.
    private mutating func list(until closer: Unicode.Scalar?) -> [PastePipeline] {
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.maximumDepth else { gaveUp = true; i = s.count; return [] }

        var pipelines: [PastePipeline] = [], pipeline: PastePipeline = [], command = PasteCommand()
        func finishCommand() { if !command.isEmpty { pipeline.append(command) }; command = PasteCommand() }
        func finishPipeline() { finishCommand(); if !pipeline.isEmpty { pipelines.append(pipeline) }; pipeline = [] }
        var comment = false

        while let c = peek() {
            if c == closer, !(comment && closer == "`") { break }
            if c == "\n" {
                if let skip = hereSkip, skip.at == i { i = lines.end(skip.line) } else { i += 1 }
                comment = false
                // `curl x |` at a line's end carries on below.
                // So does `curl x | # a comment`.
                if command.words.first?.startsComment == true { command = PasteCommand() }
                if command.isEmpty, !pipeline.isEmpty { continue }
                finishPipeline()
            } else if Self.isSpace(c) {
                i += 1
            } else if c == "|" {
                i += 1
                if peek() == "|" { i += 1; finishPipeline() } else { if peek() == "&" { i += 1 }; finishCommand() }
            } else if c == ";" {
                i += 1; finishPipeline()
            } else if c == "&", peek(1) != ">" {
                i += 1; if peek() == "&" { i += 1 }
                finishPipeline()
            } else if c == ")" {
                break
            } else if c == "(" {
                i += 1
                command.groups.append(list(until: ")"))
                if peek() == ")" { i += 1 }
            } else if c == "{", command.words.isEmpty || !command.groups.isEmpty,
                      peek(1).map({ Self.isSpace($0) || $0 == "\n" }) ?? false {
                i += 1
                command.groups.append(list(until: "}"))
                if peek() == "}" { i += 1 }
            } else if (c == "<" || c == ">" || c == "&"), !(c != "&" && peek(1) == "(") {
                redirection(into: &command, comment: comment)
            } else {
                if c == "#" { comment = true }
                let before = i
                var next = word(comment: comment, closer: closer)
                next.startsComment = c == "#"
                if i == before { i += 1; continue }
                // The 2 of `2>file` is not an argument.
                if let after = peek(), after == ">" || after == "<", peek(1) != "(",
                   !next.text.isEmpty, next.text.allSatisfy(\.isNumber) { continue }
                command.words.append(next)
            }
        }
        finishPipeline()
        return pipelines
    }

    private mutating func redirection(into command: inout PasteCommand, comment: Bool) {
        if peek() == "&" { i += 1 }
        let reads = peek() == "<"
        var arrows = 0
        while peek() == (reads ? "<" : ">"), arrows < 3 { i += 1; arrows += 1 }
        let dropsTabs = reads && arrows == 2 && peek() == "-"
        if let c = peek(), c == "&" || c == "|" || (c == "-" && arrows == 2) { i += 1 }
        while let c = peek(), Self.isSpace(c) { i += 1 }
        guard let c = peek(), !"\n;|&)".unicodeScalars.contains(c) else { return }
        let start = i
        let target = word(comment: comment, closer: nil)
        if !reads { command.savesTo.append(target) }
        else if arrows == 1 { command.readsFrom.append(target) }
        else if arrows == 3 { command.hereText.append(target) }
        else if arrows == 2 {
            let quoted = s[start..<i].contains { "'\"\\".unicodeScalars.contains($0) }
            if let body = hereBody(until: target.text, dropsTabs: dropsTabs) {
                command.hereBodies.append((body, !quoted))
            }
        }
    }

    /// The lines up to the end word, or nil when it never appears; then it was probably not a
    /// here-document (`1 << 3`), and what follows is read as commands.
    private mutating func hereBody(until end: String, dropsTabs: Bool) -> String? {
        let line = lines.containing(min(i, max(s.count - 1, 0))), lineEnd = lines.end(line)
        let first = (hereSkip?.at == lineEnd ? hereSkip?.line ?? line : line) + 1
        guard !end.isEmpty, let last = lines.find(end, from: first, droppingTabs: dropsTabs) else { return nil }
        hereSkip = (lineEnd, last)
        let body = s[lines.starts[first]..<lines.starts[last]]
        hereCopied += body.count
        guard hereCopied <= 2 * s.count else { gaveUp = true; return nil }
        var text = String.UnicodeScalarView()
        text.append(contentsOf: body)
        return String(text)
    }

    private mutating func word(comment: Bool, closer: Unicode.Scalar?) -> PasteWord {
        var result = PasteWord()
        var text = String.UnicodeScalarView()
        while let c = peek() {
            if c == "\n" || Self.isSpace(c) || ";|&()".unicodeScalars.contains(c) { break }
            if c == closer, c == "`" { break }
            if c == "<" || c == ">" {
                guard peek(1) == "(" else { break }
                i += 2
                let inner = list(until: ")")
                if peek() == ")" { i += 1 }
                if c == "<" { result.inputs.append(inner) } else { result.outputs.append(inner) }
            } else if c == "\\" {
                i += 1
                if let next = peek() { if next != "\n" { text.append(next) }; i += 1 }
            } else if c == "'", !comment, i < lastSingle {
                i += 1
                while let q = peek(), q != "'" { text.append(q); i += 1 }
                i += 1
            } else if c == "\"", !comment, i < lastDouble {
                i += 1
                doubleQuoted(&text, &result, closer: closer)
            } else if !substitution(&text, &result, closer: closer) {
                text.append(c); i += 1
            }
        }
        i = min(i, s.count)
        result.text = String(text)
        return result
    }

    private mutating func doubleQuoted(
        _ text: inout String.UnicodeScalarView, _ result: inout PasteWord, closer: Unicode.Scalar?
    ) {
        while let c = peek() {
            if c == "\"" { i += 1; return }
            if c == "\\", let next = peek(1) {
                if next == "\n" { i += 2; continue }
                if !"\"\\$`".unicodeScalars.contains(next) { text.append(c) }
                text.append(next); i += 2
            } else if !substitution(&text, &result, closer: closer) {
                text.append(c); i += 1
            }
        }
    }

    /// `$( )` or backticks at the cursor. The text keeps a `$()` mark so an address or file
    /// name built from one is never mistaken for a plain one.
    private mutating func substitution(
        _ text: inout String.UnicodeScalarView, _ result: inout PasteWord, closer: Unicode.Scalar?
    ) -> Bool {
        let end: Unicode.Scalar
        if peek() == "$", peek(1) == "(" { i += 2; end = ")" }
        else if peek() == "`", closer != "`", i < lastBacktick { i += 1; end = "`" }
        else { return false }
        result.substitutions.append(list(until: end))
        if peek() == end { i += 1 }
        text.append(contentsOf: "$()".unicodeScalars)
        return true
    }
}

/// Finds a here-document's last line without rescanning the text for each one.
private struct PasteLines {
    private(set) var starts = [0]
    private let count: Int
    private var exact: [String: [Int]] = [:], withoutTabs: [String: [Int]] = [:]

    init(_ s: [Unicode.Scalar]) {
        count = s.count
        for i in s.indices where s[i] == "\n" { starts.append(i + 1) }
        for line in starts.indices {
            let content = s[starts[line]..<end(line)]
            guard content.count <= 200 else { continue }  // no real end word is longer
            func text(_ part: ArraySlice<Unicode.Scalar>) -> String {
                var view = String.UnicodeScalarView()
                view.append(contentsOf: part)
                return String(view)
            }
            exact[text(content), default: []].append(line)
            withoutTabs[text(content.drop { $0 == "\t" }), default: []].append(line)
        }
    }

    /// Where the line's break is, or the end of the text.
    func end(_ line: Int) -> Int { line + 1 < starts.count ? starts[line + 1] - 1 : count }
    func containing(_ index: Int) -> Int { Self.firstIndex(starts) { $0 > index } - 1 }
    func find(_ text: String, from line: Int, droppingTabs: Bool) -> Int? {
        guard let found = (droppingTabs ? withoutTabs : exact)[text] else { return nil }
        let at = Self.firstIndex(found) { $0 >= line }
        return at < found.count ? found[at] : nil
    }

    private static func firstIndex(_ sorted: [Int], where test: (Int) -> Bool) -> Int {
        var low = 0, high = sorted.count
        while low < high {
            let middle = (low + high) / 2
            if test(sorted[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}
