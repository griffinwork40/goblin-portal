//
//  StepsPanelAccessibility.swift
//  What an assistive client such as VoiceOver meets in the Steps list: one row per step,
//  with the whole spoken name, and nothing inside it.
//
//  WHY NOT NSTableView'S OWN ROWS. It hands clients private stand-ins that ignore what a
//  row view says about itself and always hold a cell, an image and both texts, plus a
//  column repeating every cell (seen with AXUIElement, 2027-01-01). So the list answers
//  with its own elements, one per step and kept while the step is listed, so a client's
//  place survives new steps arriving. A client may keep an element without asking the
//  list again, so an element looks up its row and name each time it is asked.
//

import AppKit

final class StepsRowElement: NSAccessibilityElement, NSAccessibilityRow {
    weak var table: StepsTableView?
    var step = 0
    /// nil once the step has been trimmed.
    @MainActor var row: Int? { table?.rowOfStep?(step) }

    /// AppKit declares these methods nonisolated and calls them on main.
    private func onMain<T: Sendable>(_ body: @MainActor @Sendable (StepsRowElement) -> T) -> T {
        nonisolated(unsafe) let element = self
        return MainActor.assumeIsolated { body(element) }
    }

    override func accessibilityIdentifier() -> String { "" }  // the row protocol wants one
    override func accessibilityLabel() -> String? {
        onMain { me in me.row.flatMap { me.table?.spokenName?($0) } }
    }
    override func accessibilityIndex() -> Int { onMain { $0.row ?? NSNotFound } }
    override func accessibilityFrame() -> NSRect {
        onMain { me in
            guard let table = me.table, let window = table.window, let row = me.row else { return .zero }
            return window.convertToScreen(table.convert(table.rect(ofRow: row), to: nil))
        }
    }
    override func isAccessibilitySelected() -> Bool { onMain { $0.row != nil && $0.table?.selectedRow == $0.row } }
    override func setAccessibilitySelected(_ selected: Bool) {
        guard selected else { return }
        onMain { me in
            guard let table = me.table, let row = me.row else { return }
            table.selectRowIndexes([row], byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
    }
}

extension StepsTableView {
    /// One element per step, newest first, reusing those already handed out.
    func rowElements() -> [StepsRowElement] {
        var kept: [Int: StepsRowElement] = [:]
        let elements = (stepIDs?() ?? []).map { step in
            let element = elementsByStep[step] ?? StepsRowElement()
            element.table = self
            element.step = step
            element.setAccessibilityRole(.row)
            element.setAccessibilityParent(self)
            kept[step] = element
            return element
        }
        elementsByStep = kept
        return elements
    }

    func visibleRowElements() -> [StepsRowElement] {
        let shown = rows(in: visibleRect)
        return rowElements().filter { $0.row.map(shown.contains) == true }
    }
}
