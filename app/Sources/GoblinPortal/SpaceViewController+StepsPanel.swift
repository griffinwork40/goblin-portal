//
//  SpaceViewController+StepsPanel.swift
//  Opening and closing the Steps panel, and choosing which pane it shows.
//
//  The choice to show it is one setting for the whole app, kept in UserDefaults like the
//  font zoom (Defaults.swift gives the reason: UI state does not belong in a config file
//  people edit by hand). Only that on/off choice is stored, never a step.
//

import AppKit

@MainActor
enum StepsPanelPreference {
    static let key = "GoblinPortal.showSteps"
    /// Absent reads as false: the panel is off until someone asks for it.
    static var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

extension SpaceViewController {
    var stepsPanel: StepsPanelController? { documentArea.stepsPanel }

    /// View > Show Steps.
    @objc func toggleStepsPanel(_ sender: Any?) {
        setStepsPanelPreference(!StepsPanelPreference.isOn)
        if stepsPanel?.placement == StepsPanelPlacement.none { explainNoRoom() }
    }

    /// View > Go to Steps. Opens the panel if needed; from inside it, goes back to
    /// whatever had the keyboard, a file tab included.
    @objc func focusStepsPanel(_ sender: Any?) {
        if stepsPanel?.hasKeyboardFocus == true { returnFocusFromStepsPanel(); return }
        if !StepsPanelPreference.isOn { setStepsPanelPreference(true) }
        view.layoutSubtreeIfNeeded()
        updateStepsPanelPane()  // and remember where the keyboard is now
        stepsPanel?.view.layoutSubtreeIfNeeded()
        if stepsPanel?.takeKeyboardFocus() == true { return }
        switch stepsPanel?.placement {
        case StepsPanelPlacement.none?, .stateOnly?: explainNoRoom()
        default: NSSound.beep()  // a shell without steps: nothing there to press
        }
    }

    private func explainNoRoom() {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = "There isn't enough room for the steps list here."
        alert.informativeText = "Make the window larger, then choose View > Go to Steps again."
        alert.beginSheetModal(for: window)
    }

    /// The menu says what the window shows, not only what was chosen.
    func validateStepsItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        guard let item = item as? NSMenuItem else { return true }
        let isFocus = item.action == #selector(focusStepsPanel(_:))
        let name = isFocus ? "Go to Steps" : "Show Steps"
        if !isFocus { item.state = StepsPanelPreference.isOn ? .on : .off }
        switch stepsPanel?.placement {
        case StepsPanelPlacement.none?: item.title = name + " (Window Too Small)"
        case .stateOnly? where isFocus: item.title = name + " (Window Too Small)"
        default: item.title = name
        }
        return true
    }

    private func setStepsPanelPreference(_ on: Bool) {
        StepsPanelPreference.isOn = on
        applyStepsPanelPreference()
        for controller in SpaceWindowController.open { controller.space.applyStepsPanelPreference() }
    }

    /// Called when a window is built, before its first shell starts, so that shell begins
    /// at its final size.
    func applyStepsPanelPreference() {
        guard StepsPanelPreference.isOn else { closeStepsPanel(); return }
        guard stepsPanel == nil else { return }
        let panel = StepsPanelController(config: config)
        panel.bringForward = { [weak self] pane in self?.bringForward(pane) }
        panel.returnFocus = { [weak self] in self?.returnFocusFromStepsPanel() }
        documentArea.stepsPanel = panel
        updateStepsPanelPane()
    }

    /// Also called when the window closes.
    func closeStepsPanel() {
        guard let panel = stepsPanel else { return }
        if panel.hasKeyboardFocus { returnFocusFromStepsPanel() }
        panel.stop()
        documentArea.stepsPanel = nil
    }

    /// Point the panel at the right pane. Called when focus moves and whenever the tab
    /// chrome is refreshed (tab selected, closed, renamed, shell exited).
    func updateStepsPanelPane() {
        guard let panel = stepsPanel else { return }
        if let outside = view.window?.firstResponder as? NSView, !outside.isDescendant(of: panel.view) {
            // A text field types through a shared editor; remember the field itself.
            let editor = outside as? NSTextView
            panel.lastOutside = editor?.isFieldEditor == true ? editor?.delegate as? NSView : outside
        }
        panel.follow(stepsPane(current: panel.pane))
    }

    /// The pane with the keyboard. When the keyboard is elsewhere (the panel itself, the
    /// sidebar, a file tab) the panel stays with the pane it had, as long as that pane is
    /// still open and no other terminal tab has been selected.
    private func stepsPane(current: TerminalPane?) -> TerminalPane? {
        let front = activeDocument.map { [$0] + allSplitDocuments(for: $0) } ?? []
        let visible = front.compactMap { $0 as? TerminalPane }
        let responder = view.window?.firstResponder
        if let focused = visible.first(where: { isDescendant(responder, of: $0.documentView) }) { return focused }
        if let current, visible.contains(where: { $0 === current }) { return current }
        if let first = visible.first { return first }
        let open = allClosingDocuments.compactMap { $0 as? TerminalPane }
        if let current, open.contains(where: { $0 === current }) { return current }
        return open.last
    }

    /// Puts the keyboard back without changing tabs.
    private func returnFocusFromStepsPanel() {
        guard let panel = stepsPanel, let window = view.window else { return }
        if let last = panel.lastOutside, last.window === window, !last.isHiddenOrHasHiddenAncestor,
           window.makeFirstResponder(last) { return }
        let front = activeDocument.map { [$0] + allSplitDocuments(for: $0) } ?? []
        (front.first { $0 === panel.pane } ?? activeDocument)?.documentDidBecomeActive()
    }

    private func bringForward(_ pane: TerminalPane) {
        let index = documents.firstIndex { primary in
            primary === pane || allSplitDocuments(for: primary).contains { $0 === pane }
        }
        if let index, index != activeIndex { selectDocument(at: index) }
        pane.documentDidBecomeActive()
        if let primary = activeDocument { updateSplitDimming(for: primary) }
    }
}
