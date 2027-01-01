//
//  StepsPanelAccessibility.swift
//  What an assistive client such as VoiceOver meets in the Steps list: one row per step,
//  with the whole spoken name, and nothing inside it.
//
//  WHY NOT NSTableView'S OWN ROWS. It hands clients private stand-ins that ignore what a
//  row view says about itself and always hold a cell, an image and both texts, plus a
//  column repeating every cell (seen with AXUIElement, 2027-01-01). So the list answers
//  with its own elements, one per step and kept while the step is listed, so a client's
//  place survives new steps arriving.
//

import AppKit

final class StepsRowElement: NSAccessibilityElement, NSAccessibilityRow {
    weak var table: StepsTableView?
    var row = 0

    /// AppKit declares these methods nonisolated and calls them on main.
    private func onMain<T: Sendable>(_ body: @MainActor @Sendable (StepsRowElement) -> T) -> T {
        nonisolated(unsafe) let element = self
        return MainActor.assumeIsolated { body(element) }
    }

    override func accessibilityIdentifier() -> String { "" }  // the row protocol wants one
    override func accessibilityIndex() -> Int { row }
    override func accessibilityFrame() -> NSRect {
        onMain { me in
            guard let table = me.table, let window = table.window, me.row < table.numberOfRows else { return .zero }
            return window.convertToScreen(table.convert(table.rect(ofRow: me.row), to: nil))
        }
    }
    override func isAccessibilitySelected() -> Bool { onMain { $0.table?.selectedRow == $0.row } }
    override func setAccessibilitySelected(_ selected: Bool) {
        guard selected else { return }
        onMain { me in
            guard let table = me.table, me.row < table.numberOfRows else { return }
            table.selectRowIndexes([me.row], byExtendingSelection: false)
            table.scrollRowToVisible(me.row)
        }
    }
}

extension StepsTableView {
    /// One element per step, newest first, reusing those already handed out.
    func rowElements() -> [StepsRowElement] {
        let steps = spokenSteps?() ?? []
        var kept: [Int: StepsRowElement] = [:]
        let elements = steps.enumerated().map { row, step in
            let element = elementsByStep[step.id] ?? StepsRowElement()
            element.table = self
            element.row = row
            element.setAccessibilityRole(.row)
            element.setAccessibilityParent(self)
            element.setAccessibilityLabel(step.name)
            kept[step.id] = element
            return element
        }
        elementsByStep = kept
        return elements
    }

    func visibleRowElements() -> [StepsRowElement] {
        let shown = rows(in: visibleRect)
        return rowElements().filter { shown.contains($0.row) }
    }
}
