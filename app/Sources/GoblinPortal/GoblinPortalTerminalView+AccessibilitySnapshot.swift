//
//  GoblinPortalTerminalView+AccessibilitySnapshot.swift
//  Copies terminal rows for assistive clients, under the terminal's own lock.
//
//  THREADING. Output is parsed on the io-reader thread, and SwiftTerm requires
//  `terminalLock` for any read of `Terminal` or `SelectionService` (TerminalLock.swift:13-16).
//  `bufferLine(atRow:)`, `generation` and cell access take no lock themselves, so the whole
//  copy runs in one `withLock`. The lock is not recursive: nothing in the closure may call a
//  view API that locks (`getSelection`, `scrollPosition`, `getOptimalFrameSize`).
//
//  COST. Runs only once a client asks or VoiceOver starts. A row is copied again only when its `BufferLine` or
//  that line's `generation` changed, and `TerminalAXWindow` bounds the number of rows.
//

import AppKit
import SwiftTerm

/// Row copies kept between snapshots.
struct TerminalAXCache {
    struct Entry {
        // Held strongly so the identity test cannot match a new line at a reused address.
        let line: BufferLine
        let generation: UInt64
        let wraps: Bool
        let row: TerminalAXRow
    }
    var entries: [Int: Entry] = [:]
    var start: Int?
    var isAlternate = false
    /// Rows copied by the last snapshot; the gate reads it to prove the cache works.
    var copiedRows = 0
}

extension GoblinPortalTerminalView {
    func captureAccessibilityDocument(
        cache: inout TerminalAXCache
    ) -> (document: TerminalAXDocument, selection: NSRange?, blockText: String?) {
        let terminal = getTerminal()
        // Only the reference is taken here; whether anything is selected, and where, is read
        // with the text, inside the lock.
        let service = accessibilitySelectionService
        return terminal.terminalLock.withLock {
            let buffer = terminal.buffer
            let trimmed = buffer.totalLinesTrimmed
            let count = Self.lineCount(of: terminal)
            let liveTop = max(0, count - terminal.rows)
            let alternate = terminal.isCurrentBufferAlternate
            if alternate != cache.isAlternate { cache = TerminalAXCache() }
            cache.isAlternate = alternate
            let window = TerminalAXWindow.rows(
                previousStart: cache.start, oldest: trimmed, liveTop: trimmed + liveTop,
                end: trimmed + count, viewportTop: trimmed + buffer.yDisp)
            cache.start = window.lowerBound
            cache.copiedRows = 0

            var entries: [Int: TerminalAXCache.Entry] = [:]
            entries.reserveCapacity(window.count)
            var lines: [TerminalAXDocument.Line] = []
            lines.reserveCapacity(window.count)
            for absolute in window {
                let index = absolute - trimmed
                guard let line = terminal.bufferLine(atRow: index) else { break }
                let wraps = terminal.bufferLine(atRow: index + 1)?.isWrapped ?? false
                let entry: TerminalAXCache.Entry
                if let old = cache.entries[absolute], old.line === line,
                   old.generation == line.generation, old.wraps == wraps {
                    entry = old
                } else {
                    cache.copiedRows += 1
                    entry = .init(line: line, generation: line.generation, wraps: wraps,
                                  row: Self.copyRow(line, columns: terminal.cols, wraps: wraps))
                }
                entries[absolute] = entry
                lines.append(.init(row: entry.row, wraps: wraps))
            }
            cache.entries = entries

            let cursor = terminal.getCursorLocation()
            let document = TerminalAXDocument(
                lines: lines, firstRow: window.lowerBound,
                cursorLine: trimmed + liveTop + cursor.y - window.lowerBound,
                cursorColumn: cursor.x, viewportTop: trimmed + buffer.yDisp - window.lowerBound,
                viewportRows: terminal.rows, columns: terminal.cols, isAlternate: alternate)
            guard let service, service.active else { return (document, nil, nil) }
            let offset = trimmed - window.lowerBound
            return (document, Self.selectedRange(service, in: document, rowOffset: offset),
                    service.isBlock ? service.getSelectedText() : nil)
        }
    }

    /// `Buffer.lines` is internal; `bufferLine(atRow:)` answers nil past the end, so the
    /// count is found by doubling and then halving.
    private static func lineCount(of terminal: Terminal) -> Int {
        var high = max(1, terminal.rows)
        while terminal.bufferLine(atRow: high) != nil { high *= 2 }
        var low = 0
        while low < high {
            let middle = (low + high) / 2
            if terminal.bufferLine(atRow: middle) != nil { low = middle + 1 } else { high = middle }
        }
        return low
    }

    private static func copyRow(_ line: BufferLine, columns: Int, wraps: Bool) -> TerminalAXRow {
        let used = min(line.getTrimmedLength(), columns)
        var cells: [TerminalAXCell] = []
        cells.reserveCapacity(used)
        for column in 0..<used {
            let cell = line[column]
            let text = cell.getText()
            // Concealed text (SGR 8) is invisible on screen, so it must not be spoken.
            let hidden = text == "\u{0}" || cell.attribute.style.contains(.invisible)
            cells.append(TerminalAXCell(text: hidden ? "" : text, width: Int(cell.width)))
        }
        return TerminalAXRow(cells: cells, keepTrailingSpaces: wraps)
    }

    /// Mirrors `SelectionService.selectedColumns` (SelectionService.swift:271): the end
    /// column is exclusive, except that an end in the last column includes it.
    private static func selectedRange(_ service: SelectionService, in document: TerminalAXDocument,
                                      rowOffset: Int) -> NSRange? {
        var (from, to) = (service.start, service.end)
        if (to.row, to.col) < (from.row, from.col) { swap(&from, &to) }
        let toColumn = to.col >= document.columns - 1 ? document.columns : to.col
        let start = document.index(line: from.row + rowOffset, column: from.col)
        let end = document.index(line: to.row + rowOffset, column: toColumn)
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    /// The view's `SelectionService`. The class and its `start`/`end` are public, but the
    /// view's property is internal (MacTerminalView.swift:530) and the public
    /// `selectedRange()` packs row and column into one ambiguous number. Reflection reads
    /// it without a vendor patch; if it is ever renamed this returns nil, the selection
    /// reads as empty, and the gate's selection case fails.
    var accessibilitySelectionService: SelectionService? {
        var mirror: Mirror? = Mirror(reflecting: self)
        while let current = mirror {
            for child in current.children where child.label == "selection" {
                if let service = child.value as? SelectionService { return service }
                return Mirror(reflecting: child.value).children.first?.value as? SelectionService
            }
            mirror = current.superclassMirror
        }
        return nil
    }
}
