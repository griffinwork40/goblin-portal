//
//  TerminalAnnouncementPolicy.swift
//  What a screen reader is told about a terminal, and how often.
//
//  Foundation-only so `check-terminal-accessibility-policy.sh` compiles the shipped file.
//  Three decisions: which state changes are spoken, how change notifications are
//  coalesced, and which part of new output is spoken. Posting is done elsewhere.
//

import Foundation

/// State changes, in plain words. None of these carries command text or a program-set title:
/// both can hold anything, including secrets passed as arguments.
enum TerminalAnnouncementPolicy {
    enum Event: Equatable {
        case commandFinished(exitCode: Int?, seconds: TimeInterval)
        case needsAttention
        case shellEnded
    }

    /// Same floor as the tab mark and the desktop notification (`CommandOutcome`); the gate
    /// compares the two numbers.
    static let longCommand: TimeInterval = 10
    /// A program can print the markers itself, so repeats are limited.
    static let minimumGap: TimeInterval = 1

    /// - Parameter place: the folder, used to name a pane the user is not in. Evaluated only
    ///   for a message that says it, because finding the folder asks the kernel.
    static func text(for event: Event, isCurrentPane: Bool, place: @autoclosure () -> String) -> String? {
        let text: String
        switch event {
        case .commandFinished(let code?, _) where code != 0:
            // 130 is Control-C: in the pane where the user pressed it, it is not news.
            if code == 130 && isCurrentPane { return nil }
            text = "Command failed, exit code \(code)"
        case .commandFinished(0?, let seconds) where seconds >= longCommand:
            text = "Command finished"
        case .commandFinished:
            return nil  // quick success, or no exit code: no evidence of anything worth saying
        case .needsAttention:
            if isCurrentPane { return nil }
            text = "Needs attention"
        case .shellEnded:
            text = "Shell ended. Press Return to restart it, or Command W to close"
        }
        return isCurrentPane ? "\(text)." : "Terminal in \(place()): \(text)."
    }
}

/// Limits change notifications to one per interval, never losing the last change.
struct TerminalAXCoalescer {
    enum Action: Equatable { case now, after(TimeInterval), nothing }
    static let interval: TimeInterval = 0.25
    private var last: TimeInterval?
    private var scheduled = false

    mutating func changed(at now: TimeInterval) -> Action {
        if scheduled { return .nothing }
        if let last, now - last < Self.interval {
            scheduled = true
            return .after(Self.interval - (now - last))
        }
        last = now
        return .now
    }

    mutating func fired(at now: TimeInterval) {
        scheduled = false
        last = now
    }
}

/// Chooses the new output to speak: whatever follows the last spoken position, once output
/// pauses. Changes on the cursor's own row are not spoken, because that is where typed
/// characters echo (the screen reader has its own typing echo) and where progress bars spin.
struct TerminalOutputSpeech {
    /// THE SWITCH for reading new output aloud. Terminals normally do it, but no VoiceOver
    /// user has tried this one. If output is heard twice (once from here, once from
    /// VoiceOver's own reading of the changed text), set this to false; nothing else changes.
    static let speaksNewOutput = true

    static func isAllowed(screenReaderRunning: Bool, isFocusedPane: Bool) -> Bool {
        speaksNewOutput && screenReaderRunning && isFocusedPane
    }

    static let quiet: TimeInterval = 0.3
    static let longestWait: TimeInterval = 5
    static let maximumLines = 12
    static let maximumUnits = 800

    private struct Position { var row: Int, unit: Int, columns: Int, alternate: Bool }
    private var spoken: Position?
    private var waitingSince: TimeInterval?
    private var lastChange: TimeInterval = 0

    var isWaiting: Bool { waitingSince != nil }

    /// - Returns: text to speak now, if any. Call again after `quiet` while `isWaiting`.
    mutating func update(_ document: TerminalAXDocument, changed: Bool, isCurrentPane: Bool,
                         at now: TimeInterval) -> String? {
        let row = document.firstRow + document.cursorLine
        let here = Position(
            row: row,
            unit: document.lines[document.cursorLine].row.unit(forColumn: document.cursorColumn),
            columns: document.columns, alternate: document.isAlternate)
        // A full-screen program repaints rather than appends, a resize renumbers rows, and a
        // cursor that moved up is a redraw: start again from here instead of guessing.
        guard isCurrentPane, !document.isAlternate, let from = spoken, !from.alternate,
              from.columns == here.columns, row > from.row else {
            spoken = here
            waitingSince = nil
            return nil
        }
        if changed { lastChange = now }
        let since = waitingSince ?? now
        waitingSince = since
        guard now - lastChange >= Self.quiet || now - since >= Self.longestWait else { return nil }
        spoken = here
        waitingSince = nil
        return Self.text(in: document, fromRow: from.row, unit: from.unit, toRow: row)
    }

    private static func text(in document: TerminalAXDocument, fromRow: Int, unit: Int,
                             toRow: Int) -> String? {
        let count = toRow - fromRow
        let firstLine = fromRow - document.firstRow
        if firstLine >= 0, count <= maximumLines, let first = document.range(forLine: firstLine) {
            let start = min(first.location + unit, first.location + first.length)
            let range = NSRange(location: start, length: max(0, document.insertionIndex - start))
            if range.length <= maximumUnits {
                let text = (document.string(in: range) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            }
        }
        // Too much to read out. Say how much, and the last complete line, which is where
        // programs put their result.
        let last = document.lines[..<document.cursorLine].last { $0.row.units > 0 }
        let tail = last.map { " Last line: \($0.row.text.prefix(200))" } ?? ""
        return "\(count) new lines.\(tail)"
    }
}
