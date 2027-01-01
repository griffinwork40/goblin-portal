//
//  TerminalAccessibilityText.swift
//  The terminal as a text document: index, line and cell arithmetic for assistive clients.
//
//  Foundation-only so `check-terminal-accessibility-policy.sh` compiles the shipped file in
//  CI. Every index is UTF-16, because NSAccessibility ranges are NSString ranges, while the
//  terminal thinks in cells: one wide cell pair is one character, and one cell can hold
//  several UTF-16 units (emoji, combining marks). Keeping the two in step is this file's job.
//
//  A "line" is a screen row, as it is a laid-out line in NSTextView: a soft-wrapped row has
//  no newline after it, so the value reads as the program wrote it.
//

import Foundation

/// One copied terminal cell. `width` is 2 for a wide head, 0 for its continuation cell.
struct TerminalAXCell {
    var text: String
    var width: Int
}

/// One row: its text plus the map between cells and UTF-16 units.
struct TerminalAXRow: Equatable {
    private(set) var text = ""
    private(set) var units = 0
    /// Cells covered by `text`; cells to the right of it are blank.
    private(set) var columns = 0
    /// Start unit of each covered cell; nil when every cell is one unit (plain ASCII).
    private var starts: [Int]?

    /// - Parameter keepTrailingSpaces: true for a row that soft-wraps into the next, where a
    ///   trailing space separates two words. Elsewhere trailing blanks are noise when spoken.
    init(cells: [TerminalAXCell] = [], keepTrailingSpaces: Bool = false) {
        var end = cells.count
        while end > 0 {
            let cell = cells[end - 1]
            if cell.width == 0, end > 1, cells[end - 2].width == 2 { break }
            guard cell.text.isEmpty || (!keepTrailingSpaces && cell.text == " ") else { break }
            end -= 1
        }
        var map: [Int] = []
        map.reserveCapacity(end)
        var simple = true
        for column in 0..<end {
            let cell = cells[column]
            if cell.width == 0, column > 0, cells[column - 1].width == 2 {
                map.append(map[column - 1])  // the continuation cell is the same character
                simple = false
                continue
            }
            map.append(units)
            let piece = cell.text.isEmpty ? " " : cell.text
            let length = piece.utf16.count
            if length != 1 { simple = false }
            text += piece
            units += length
        }
        columns = end
        starts = simple ? nil : map
    }

    /// The same row with blanks up to `column`, so a cursor right of the text has an index.
    func padded(toColumn column: Int) -> TerminalAXRow {
        guard column > columns else { return self }
        var row = self
        let extra = column - columns
        if let starts { row.starts = starts + (0..<extra).map { units + $0 } }
        row.text += String(repeating: " ", count: extra)
        row.units += extra
        row.columns = column
        return row
    }

    func unit(forColumn column: Int) -> Int {
        if column >= columns { return units }
        return starts?[max(0, column)] ?? max(0, column)
    }

    /// The cells of the character that contains `unit`.
    func cells(forUnit unit: Int) -> Range<Int> {
        guard unit < units else { return columns..<(columns + 1) }
        guard let starts else { return max(0, unit)..<(max(0, unit) + 1) }
        var low = 0, high = columns  // first column that starts after `unit`
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] <= unit { low = middle + 1 } else { high = middle }
        }
        var first = low - 1
        while first > 0, starts[first - 1] == starts[first] { first -= 1 }
        return first..<low
    }
}

/// A consistent copy of the exposed rows. Every answer to one client comes from one of these.
struct TerminalAXDocument {
    struct Line: Equatable {
        var row: TerminalAXRow
        /// The next row is a soft-wrapped continuation of this one.
        var wraps: Bool
    }

    let lines: [Line]
    /// Scroll-invariant number of `lines[0]`, so a position survives scrollback trimming.
    let firstRow: Int
    /// Cursor, as a row in `lines` and a cell column.
    let cursorLine: Int
    let cursorColumn: Int
    /// Viewport top as a row in `lines`, and the viewport height.
    let viewportTop: Int
    let viewportRows: Int
    let columns: Int
    let isAlternate: Bool
    private let lineStarts: [Int]
    let length: Int

    init(lines input: [Line], firstRow: Int = 0, cursorLine: Int = 0, cursorColumn: Int = 0,
         viewportTop: Int = 0, viewportRows: Int, columns: Int, isAlternate: Bool = false) {
        var lines = input
        // Empty rows under both the cursor and the last text are unused screen, not content.
        while lines.count > max(1, cursorLine + 1), lines[lines.count - 1].row.units == 0 {
            lines.removeLast()
        }
        if lines.isEmpty { lines = [Line(row: TerminalAXRow(), wraps: false)] }
        let cursorLine = min(max(0, cursorLine), lines.count - 1)
        lines[cursorLine].row = lines[cursorLine].row.padded(toColumn: min(cursorColumn, columns))
        var starts: [Int] = []
        starts.reserveCapacity(lines.count)
        var total = 0
        for (index, line) in lines.enumerated() {
            starts.append(total)
            total += line.row.units
            if index < lines.count - 1, !line.wraps { total += 1 }
        }
        self.lines = lines
        self.firstRow = firstRow
        self.cursorLine = cursorLine
        self.cursorColumn = cursorColumn
        self.viewportTop = viewportTop
        self.viewportRows = viewportRows
        self.columns = columns
        self.isAlternate = isAlternate
        lineStarts = starts
        length = total
    }

    var value: String { string(in: NSRange(location: 0, length: length)) ?? "" }

    var insertionIndex: Int { index(line: cursorLine, column: cursorColumn) }

    func index(line: Int, column: Int) -> Int {
        if line < 0 { return 0 }
        guard line < lines.count else { return length }
        return lineStarts[line] + lines[line].row.unit(forColumn: column)
    }

    /// The line containing `index`. The end of the text belongs to the last line. Of several
    /// lines starting at the same index, the last is the one with the character: the others
    /// are soft-wrapped rows that were erased and contribute no text, index 0 included.
    func line(forIndex index: Int) -> Int {
        var low = 0, high = lineStarts.count
        while low < high {
            let middle = (low + high) / 2
            if lineStarts[middle] <= index { low = middle + 1 } else { high = middle }
        }
        return max(0, low - 1)
    }

    /// The line's range, including its newline when it has one (as NSTextView reports it).
    func range(forLine line: Int) -> NSRange? {
        guard lines.indices.contains(line) else { return nil }
        let end = line + 1 < lines.count ? lineStarts[line + 1] : length
        return NSRange(location: lineStarts[line], length: end - lineStarts[line])
    }

    /// The whole character at `index`, or nil when there is none. Never part of a surrogate
    /// pair or of a combined character; a line's newline is one character.
    func characterRange(at index: Int) -> NSRange? {
        guard index >= 0, index < length else { return nil }
        let line = line(forIndex: index), start = lineStarts[line], row = lines[line].row
        guard index - start < row.units else { return NSRange(location: index, length: 1) }
        let cells = row.cells(forUnit: index - start)
        let first = row.unit(forColumn: cells.lowerBound)
        return NSRange(location: start + first, length: row.unit(forColumn: cells.upperBound) - first)
    }

    /// `range` limited to the text, or nil when it does not start inside it. Clients hold
    /// ranges across output, so a stale one is normal and must not trap.
    func clamped(_ range: NSRange) -> NSRange? {
        guard range.location != NSNotFound, range.location >= 0, range.length >= 0,
              range.location <= length else { return nil }
        return NSRange(location: range.location,
                       length: min(range.length, length - range.location))
    }

    func string(in requested: NSRange) -> String? {
        guard let range = clamped(requested) else { return nil }
        guard range.length > 0 else { return "" }
        let first = line(forIndex: range.location)
        let end = range.location + range.length
        let result = NSMutableString()
        for index in first..<lines.count where lineStarts[index] < end {
            result.append(lines[index].row.text)
            if index < lines.count - 1, !lines[index].wraps { result.append("\n") }
        }
        return result.substring(with: NSRange(location: range.location - lineStarts[first],
                                              length: range.length))
    }

    var visibleRange: NSRange {
        let start = index(line: viewportTop, column: 0)
        let last = min(viewportTop + viewportRows, lines.count) - 1
        guard last >= 0, let tail = range(forLine: last) else {
            return NSRange(location: start, length: 0)
        }
        return NSRange(location: start, length: max(0, tail.location + tail.length - start))
    }

    /// The character under a cell of the viewport.
    func range(atViewportRow row: Int, column: Int) -> NSRange {
        let line = viewportTop + row
        guard lines.indices.contains(line) else {
            return NSRange(location: line < 0 ? 0 : length, length: 0)
        }
        let text = lines[line].row
        guard column < text.columns else {
            return NSRange(location: lineStarts[line] + text.units, length: 0)
        }
        let start = text.unit(forColumn: column)
        let end = text.unit(forColumn: text.cells(forUnit: start).upperBound)
        return NSRange(location: lineStarts[line] + start, length: end - start)
    }

    /// Cells covered by `range`: viewport rows (negative when scrolled off) and columns.
    /// A range over several rows covers the full width, limited to the rows on screen when
    /// any are, so a client never outlines an area far outside the window.
    func cells(for requested: NSRange) -> (rows: Range<Int>, columns: Range<Int>)? {
        guard let range = clamped(requested) else { return nil }
        let first = line(forIndex: range.location)
        let last = range.length == 0 ? first : line(forIndex: range.location + range.length - 1)
        if first == last {
            let row = lines[first].row
            let from = row.cells(forUnit: range.location - lineStarts[first])
            let lastUnit = range.location + max(1, range.length) - 1 - lineStarts[first]
            let to = row.cells(forUnit: lastUnit)
            return ((first - viewportTop)..<(first - viewportTop + 1),
                    from.lowerBound..<max(from.upperBound, to.upperBound))
        }
        let all = (first - viewportTop)..<(last - viewportTop + 1)
        let visible = all.clamped(to: 0..<max(1, viewportRows))
        return (visible.isEmpty ? all : visible, 0..<columns)
    }
}

/// Which rows are exposed.
enum TerminalAXWindow {
    /// Rows of history above the live screen. A full 5,000-row scrollback would cost a large
    /// copy under the parser's lock each time the text changes.
    static let history = 500
    /// The window start moves in steps of this many rows. Moving it on every new line would
    /// shift every index a client holds, once per line of output.
    static let slack = 250

    /// - Parameters are scroll-invariant rows: `oldest` is the oldest retained row, `end` is
    ///   one past the newest, `liveTop` the first row of the live screen.
    static func rows(previousStart: Int?, oldest: Int, liveTop: Int, end: Int,
                     viewportTop: Int) -> Range<Int> {
        if viewportTop < liveTop - history {
            // Scrolled back past the window: expose what is on screen and what follows it.
            return viewportTop..<min(end, viewportTop + history + slack)
        }
        if let previousStart, previousStart >= oldest, previousStart <= liveTop,
           previousStart >= liveTop - history - slack, previousStart <= viewportTop {
            return previousStart..<end
        }
        return max(oldest, liveTop - history)..<end
    }
}
