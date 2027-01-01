//
//  check-terminal-accessibility-policy-harness.swift
//  Cases for check-terminal-accessibility-policy.sh. Foundation only.
//
import Foundation

@main
enum Harness {
    nonisolated(unsafe) static var bad = 0
    static func check(_ id: String, _ condition: Bool, _ detail: @autoclosure () -> String) {
        if condition { print("  ok   \(id)") } else { bad += 1; print("  FAIL \(id) \(detail())") }
    }

    /// "\u{FFFF}" stands for an unwritten cell; wide characters get a continuation cell.
    static func cells(_ text: String, wide: Set<Character> = ["漢", "字", "👩‍💻", "🙂"]) -> [TerminalAXCell] {
        text.flatMap { c -> [TerminalAXCell] in
            if c == "\u{FFFF}" { return [.init(text: "", width: 1)] }
            return wide.contains(c)
                ? [.init(text: String(c), width: 2), .init(text: "", width: 0)]
                : [.init(text: String(c), width: 1)]
        }
    }
    static func line(_ text: String, wraps: Bool = false) -> TerminalAXDocument.Line {
        .init(row: TerminalAXRow(cells: cells(text), keepTrailingSpaces: wraps), wraps: wraps)
    }

    static func main() {
        rows(); document(); window(); announcements(); coalescing(); speech()
        print(bad == 0 ? "ALL-OK" : "\(bad) FAILED")
        exit(bad == 0 ? 0 : 1)
    }

    static func rows() {
        let row = TerminalAXRow(cells: cells("a漢👩‍💻e\u{301}z"))
        check("ROW-WIDE", row.units == "a漢👩‍💻e\u{301}z".utf16.count && row.columns == 7
            && row.unit(forColumn: 1) == 1 && row.unit(forColumn: 2) == 1 && row.unit(forColumn: 3) == 2
            && row.cells(forUnit: 1) == 1..<3 && row.cells(forUnit: 4) == 3..<5
            && row.cells(forUnit: row.units - 1) == 6..<7, "\(row)")
        check("ROW-BLANKS", TerminalAXRow(cells: cells("ab  \u{FFFF}")).text == "ab"
            && TerminalAXRow(cells: cells("a\u{FFFF}b")).text == "a b"
            && TerminalAXRow(cells: cells("ab "), keepTrailingSpaces: true).text == "ab "
            && TerminalAXRow(cells: cells("   ")).units == 0, "blank handling")
    }

    static func document() {
        let lines = [line("plain"), line(""), line("one two ", wraps: true), line("three"),
                     line("漢字 🙂!"), line("$ "), line(""), line("")]
        let doc = TerminalAXDocument(lines: lines, cursorLine: 5, cursorColumn: 2,
                                     viewportTop: 2, viewportRows: 6, columns: 8)
        let expected = "plain\n\none two three\n漢字 🙂!\n$ "
        check("DOC-VALUE", doc.value == expected && doc.length == expected.utf16.count, doc.value.debugDescription)
        let value = doc.value as NSString
        var joined = "", broken: [String] = []
        for index in doc.lines.indices {
            guard let range = doc.range(forLine: index) else { broken.append("no range \(index)"); continue }
            joined += doc.string(in: range) ?? "?"
            for unit in range.location..<(range.location + range.length)
            where doc.line(forIndex: unit) != index { broken.append("unit \(unit)") }
        }
        check("DOC-LINES", broken.isEmpty && joined == expected, "\(broken)")
        var wrong = 0
        for location in 0...doc.length {
            for length in 0...(doc.length - location) {
                let range = NSRange(location: location, length: length)
                if doc.string(in: range).map({ ($0 as NSString).isEqual(to: value.substring(with: range)) }) != true { wrong += 1 }
            }
        }
        check("DOC-SUBSTRING", wrong == 0, "\(wrong) ranges differ")
        check("DOC-CURSOR", doc.insertionIndex == doc.length && doc.line(forIndex: doc.length) == 5, "\(doc.insertionIndex)")
        check("DOC-STALE", doc.string(in: NSRange(location: doc.length + 5, length: 3)) == nil
            && doc.string(in: NSRange(location: doc.length - 1, length: 999)) == " "
            && doc.string(in: NSRange(location: NSNotFound, length: 0)) == nil
            && doc.range(forLine: 99) == nil && doc.range(forLine: -1) == nil, "stale ranges")
        check("DOC-VISIBLE", value.substring(with: doc.visibleRange) == "one two three\n漢字 🙂!\n$ ", "\(doc.visibleRange)")
        // Rows that soft-wrap but were erased contribute nothing, here before an emoji: both
        // start at index 0, and the character belongs to the last of them.
        for blanks in 1...2 {
            let erased = TerminalAXDocument(lines: Array(repeating: line("", wraps: true), count: blanks) + [line("🙂e\u{301}x")],
                                            cursorLine: blanks, viewportRows: 4, columns: 8)
            let ranges = (0..<erased.length).map { erased.characterRange(at: $0) }
            let want = [0, 0, 2, 2, 4].map { NSRange(location: $0, length: $0 == 4 ? 1 : 2) }
            check("DOC-ERASED-\(blanks)", erased.line(forIndex: 0) == blanks && ranges == want && erased.characterRange(at: 5) == nil
                && erased.string(in: NSRange(location: 0, length: 2)) == "🙂"
                && erased.cells(for: NSRange(location: 0, length: 2))?.rows == blanks..<(blanks + 1), "\(erased.line(forIndex: 0)) \(ranges)")
        }
        check("DOC-CHARACTER", doc.characterRange(at: 5) == NSRange(location: 5, length: 1)  // a newline
            && doc.characterRange(at: -1) == nil && doc.characterRange(at: doc.length) == nil, "newline or bounds")
        // Every on-screen character: its cells lead back to it.
        var lost: [Int] = []
        for row in 2..<6 {
            guard let range = doc.range(forLine: row) else { continue }
            for unit in 0..<doc.lines[row].row.units {
                let one = NSRange(location: range.location + unit, length: 1)
                guard let box = doc.cells(for: one), box.rows == (row - 2)..<(row - 1) else { lost.append(one.location); continue }
                let back = doc.range(atViewportRow: row - 2, column: box.columns.lowerBound)
                if !NSLocationInRange(one.location, back) { lost.append(one.location) }
            }
        }
        check("DOC-CELLS", lost.isEmpty, "\(lost)")
    }

    static func window() {
        typealias W = TerminalAXWindow
        let first = W.rows(previousStart: nil, oldest: 0, liveTop: 5000, end: 5040, viewportTop: 5000)
        var start = first.lowerBound, moves = 0, widest = 0
        for top in 5001...7000 {
            let next = W.rows(previousStart: start, oldest: top - 5000, liveTop: top, end: top + 40, viewportTop: top)
            if next.lowerBound != start { moves += 1; start = next.lowerBound }
            widest = max(widest, next.count)
        }
        check("WINDOW-BOUND", first.count == W.history + 40 && widest <= W.history + W.slack + 40, "\(first) \(widest)")
        check("WINDOW-STEADY", moves <= 2000 / W.slack, "\(moves) moves for 2000 lines")
        let back = W.rows(previousStart: start, oldest: 0, liveTop: 5000, end: 5040, viewportTop: 100)
        check("WINDOW-SCROLLED", back.lowerBound == 100 && back.count <= W.history + W.slack, "\(back)")
    }

    static func announcements() {
        func say(_ event: TerminalAnnouncementPolicy.Event, _ current: Bool) -> String? {
            TerminalAnnouncementPolicy.text(for: event, isCurrentPane: current, place: "demo")
        }
        check("SAY-FAIL", say(.commandFinished(exitCode: 2, seconds: 0.1), true) == "Command failed, exit code 2."
            && say(.commandFinished(exitCode: 2, seconds: 0.1), false) == "Terminal in demo: Command failed, exit code 2.", "failure")
        check("SAY-QUICK", say(.commandFinished(exitCode: 0, seconds: 9.9), true) == nil
            && say(.commandFinished(exitCode: 0, seconds: 1), false) == nil
            && say(.commandFinished(exitCode: nil, seconds: 99), true) == nil, "quick success must be silent")
        check("SAY-LONG", say(.commandFinished(exitCode: 0, seconds: 10), true) == "Command finished.", "long success")
        check("SAY-CTRL-C", say(.commandFinished(exitCode: 130, seconds: 1), true) == nil
            && say(.commandFinished(exitCode: 130, seconds: 1), false) != nil, "control-C")
        check("SAY-ATTENTION", say(.needsAttention, true) == nil
            && say(.needsAttention, false) == "Terminal in demo: Needs attention.", "attention")
        check("SAY-SHELL", say(.shellEnded, true)?.hasPrefix("Shell ended.") == true, "shell end")
        var lookups = 0
        func folder() -> String { lookups += 1; return "demo" }
        for current in [true, false] {
            _ = TerminalAnnouncementPolicy.text(for: .commandFinished(exitCode: 0, seconds: 1), isCurrentPane: current, place: folder())
        }
        _ = TerminalAnnouncementPolicy.text(for: .commandFinished(exitCode: 1, seconds: 1), isCurrentPane: true, place: folder())
        check("SAY-LOOKUP", lookups == 0, "\(lookups) folder lookups for messages that do not name it")
        check("SPEAK-ALLOWED", TerminalOutputSpeech.speaksNewOutput
            && TerminalOutputSpeech.isAllowed(screenReaderRunning: true, isFocusedPane: true)
            && !TerminalOutputSpeech.isAllowed(screenReaderRunning: false, isFocusedPane: true)
            && !TerminalOutputSpeech.isAllowed(screenReaderRunning: true, isFocusedPane: false), "who hears new output")
        check("SAY-FLOOR", TerminalAnnouncementPolicy.longCommand == CommandOutcome.longRunningThreshold,
              "differs from CommandOutcome.longRunningThreshold")
    }

    static func coalescing() {
        var coalescer = TerminalAXCoalescer(), posts = 0, due: TimeInterval?, lastPost = 0.0, lastChange = 0.0
        for step in 0..<2000 {  // a change every 5 ms for 10 s
            let now = Double(step) * 0.005
            if let when = due, now >= when { due = nil; coalescer.fired(at: now); posts += 1; lastPost = now }
            lastChange = now
            switch coalescer.changed(at: now) {
            case .now: posts += 1; lastPost = now
            case .after(let delay): due = now + delay
            case .nothing: break
            }
        }
        if let due { posts += 1; lastPost = due }
        check("COALESCE-RATE", posts <= 42 && posts >= 20, "\(posts) posts in 10 s")
        check("COALESCE-LAST", lastPost >= lastChange, "last change at \(lastChange), last post at \(lastPost)")
    }

    static func speech() {
        func doc(_ texts: [String], first: Int = 0, alternate: Bool = false) -> TerminalAXDocument {
            TerminalAXDocument(lines: texts.map { line($0) }, firstRow: first, cursorLine: texts.count - 1,
                               cursorColumn: cells(texts.last ?? "").count, viewportRows: 24, columns: 80, isAlternate: alternate)
        }
        var s = TerminalOutputSpeech()
        let before = s.update(doc(["old", "$ "]), changed: true, isCurrentPane: true, at: 0)
        let typed = s.update(doc(["old", "$ ls"]), changed: true, isCurrentPane: true, at: 1)
        let early = s.update(doc(["old", "$ ls", "a", "b", "$ "]), changed: true, isCurrentPane: true, at: 2)
        let spoken = s.update(doc(["old", "$ ls", "a", "b", "$ "]), changed: false, isCurrentPane: true, at: 2.4)
        let again = s.update(doc(["old", "$ ls", "a", "b", "$ "]), changed: false, isCurrentPane: true, at: 3)
        check("SPEAK-NEW", before == nil && typed == nil && early == nil && spoken == "a\nb\n$" && again == nil,
              "\([before, typed, early, spoken, again])")
        var flood = TerminalOutputSpeech()
        _ = flood.update(doc(["$ x"]), changed: true, isCurrentPane: true, at: 0)
        var texts: [String] = []
        for step in 1...200 {  // 20 lines a step, a step each 50 ms: never quiet
            let all = (0..<100).map { "line \(step * 20 + $0)" } + [""]
            if let t = flood.update(doc(all, first: step * 20), changed: true, isCurrentPane: true, at: Double(step) * 0.05) { texts.append(t) }
        }
        check("SPEAK-FLOOD", (1...2).contains(texts.count) && texts.allSatisfy { $0.utf16.count <= 260 && $0.contains("new lines. Last line: line") }, "\(texts)")
        var burst = TerminalOutputSpeech()
        _ = burst.update(doc(["$ x"]), changed: true, isCurrentPane: true, at: 0)
        let long = doc(["$ x"] + (1...60).map { "row \($0)" } + [""])
        _ = burst.update(long, changed: true, isCurrentPane: true, at: 1)
        let summary = burst.update(long, changed: false, isCurrentPane: true, at: 2)
        check("SPEAK-BURST", summary == "61 new lines. Last line: row 60", "\(summary ?? "nil")")
        var other = TerminalOutputSpeech()
        _ = other.update(doc(["$ "]), changed: true, isCurrentPane: false, at: 0)
        let hidden = other.update(doc(["$ ", "x", "y"]), changed: true, isCurrentPane: false, at: 9)
        _ = other.update(doc(["a"], alternate: true), changed: true, isCurrentPane: true, at: 10)
        let full = other.update(doc(["a", "b", "c"], alternate: true), changed: false, isCurrentPane: true, at: 19)
        check("SPEAK-SILENT", hidden == nil && full == nil && !other.isWaiting, "\([hidden, full])")
    }
}
