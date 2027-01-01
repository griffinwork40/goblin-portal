//
//  StepsPanelController.swift
//  Runs the Steps panel: listens to one pane's steps, feeds the view, and carries out
//  "Put at prompt" and "Copy". What it says is StepsPanelPolicy's job, and which pane it
//  listens to is SpaceViewController+StepsPanel's.
//
//  A pane has room for one listener (TerminalPane+Steps.swift). This type is the only one
//  that fills it, and it empties it before moving on, so a pane that is no longer shown
//  cannot update the panel. It exists only while the panel is open: closed means no
//  listener, no timer and no view. Steps are read from the pane and never stored.
//

import AppKit

@MainActor
final class StepsPanelController: NSObject {
    private(set) weak var pane: TerminalPane?
    private(set) lazy var view = StepsPanelView(style: StepsPanelStyle(config: config, zoom: zoom), controller: self)
    private(set) var rows: [CommandStep] = []
    private(set) var placement = StepsPanelPlacement.none

    /// Bring the pane's tab forward and put the keyboard in it.
    var focusTerminal: ((TerminalPane) -> Void)?
    var pasteboard = NSPasteboard.general
    /// Text zoom, 1 in the app. The gate draws the panel at 2.
    var zoom: CGFloat = 1 { didSet { apply(config: config) } }

    private var config: AppConfig
    private let home = NSHomeDirectory()
    private let measuring = StepsCellView()
    /// Ticks the running time. Exists only while a step runs.
    private(set) var clock: Timer?
    private var isUpdatingRows = false
    /// The step the user chose. nil means the selection follows the newest one.
    private var pinned: Int?

    init(config: AppConfig) {
        self.config = config
        super.init()
        view.table.onKey = { [weak self] key in self?.handle(key, from: self?.view.table) ?? false }
        for button in [view.promptButton, view.copyButton, view.copyLineButton] {
            button.onKey = { [weak self, weak button] key in self?.handle(key, from: button) ?? false }
        }
        view.onListWidthChange = { [weak self] in self?.remeasure() }
        reload()
    }

    /// Call before letting go of the controller: a scheduled timer would keep ticking.
    func stop() {
        follow(nil)
        view.removeFromSuperview()
    }

    // MARK: - Following a pane

    func follow(_ next: TerminalPane?) {
        guard next !== pane else { refreshState(); return }
        if let pane {
            pane.steps.log.onChange = nil
            pane.steps.onActivityChange = nil
        }
        pane = next
        pinned = nil
        if let next {
            next.steps.log.onChange = { [weak self] change in self?.stepsChanged(change) }
            next.steps.onActivityChange = { [weak self] _ in self?.refreshState() }
        }
        reload()
    }

    func apply(config: AppConfig) {
        self.config = config
        view.apply(StepsPanelStyle(config: config, zoom: zoom))
        reload()
    }

    // MARK: - Showing

    private func reload() {
        rows = StepsPanelPolicy.rows(pane?.steps.log.steps ?? [])
        updatingRows { view.table.reloadData() }
        select()
        refreshState()
    }

    /// Row by row rather than a reload, so scrolling and VoiceOver keep their place.
    private func stepsChanged(_ change: CommandStepLog.Change) {
        guard let pane else { return }
        let old = rows.count
        rows = StepsPanelPolicy.rows(pane.steps.log.steps)
        updatingRows {
            switch change {
            case .started:
                view.table.insertRows(at: [0], withAnimation: [])
            case .trimmed:
                if rows.count < old { view.table.removeRows(at: IndexSet(rows.count..<old), withAnimation: []) }
            case .ended(let id):
                guard let row = rows.firstIndex(where: { $0.id == id }) else { return }
                (view.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? StepsCellView)?
                    .show(rows[row], style: view.style, home: home)
                view.table.noteHeightOfRows(withIndexesChanged: [row])
            }
        }
        select()
        refreshState()
    }

    private func updatingRows(_ body: () -> Void) {
        isUpdatingRows = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0  // row heights animate by default
            body()
        }
        isUpdatingRows = false
    }

    private func remeasure() {
        updatingRows { view.table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<rows.count)) }
    }

    private func select() {
        if let id = pinned, !rows.contains(where: { $0.id == id }) { pinned = nil }
        let row = pinned.flatMap { id in rows.firstIndex { $0.id == id } } ?? 0
        updatingRows {
            view.table.selectRowIndexes(rows.isEmpty ? [] : [row], byExtendingSelection: false)
        }
        refreshActions()
    }

    var selectedStep: CommandStep? {
        rows.indices.contains(view.table.selectedRow) ? rows[view.table.selectedRow] : nil
    }

    func refreshState() {
        let running = pane?.steps.log.runningStep != nil
        if running, clock == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
                guard let self else { timer.invalidate(); return }
                MainActor.assumeIsolated { self.showState() }
            }
            timer.tolerance = 0.1
            RunLoop.main.add(timer, forMode: .common)
            clock = timer
        } else if !running {
            clock?.invalidate()
            clock = nil
        }
        showState()
        let hadFocus = hasKeyboardFocus && view.showsSetup != rows.isEmpty
        view.showsSetup = rows.isEmpty
        if rows.isEmpty {
            let setup = pane.map { StepsPanelPolicy.setup(shell: $0.startedShellName) }
            view.set(view.setupText, setup?.explanation ?? "Open a terminal tab to see its commands here.")
            view.set(view.setupLine, setup?.line ?? "")
            view.set(view.notice, "")
        }
        if hadFocus {  // what had the keyboard has just been hidden
            view.layoutSubtreeIfNeeded()
            if !takeKeyboardFocus() { leave() }
        }
    }

    private func showState() {
        view.show(StepsPanelPolicy.stateLine(
            last: rows.first, activity: pane?.steps.activity,
            shellClosed: pane?.isShellExited ?? false, now: Date(), home: home))
    }

    /// Button states and the line under them, for the selected step.
    private func refreshActions() {
        guard let step = selectedStep else { return }
        var note = StepsPanelPolicy.folderWarning(step, current: pane?.currentDirectory?.path, home: home) ?? ""
        var canInsert = true
        if case .refused(let why) = StepsPanelPolicy.promptText(step) { canInsert = false; note = why }
        setEnabled(view.promptButton, canInsert)
        setEnabled(view.copyButton, step.rawCommand != nil)
        view.set(view.notice, note)
    }

    private func setEnabled(_ button: StepsButton, _ enabled: Bool) {
        guard button.isEnabled != enabled else { return }
        // Disabling the focused button would drop the keyboard on the window.
        if !enabled, button.window?.firstResponder === button { button.window?.makeFirstResponder(view.table) }
        button.isEnabled = enabled
        button.needsDisplay = true
    }

    // MARK: - Actions

    /// Types the command at the prompt and stops there. Same guard as every other action
    /// that types into a terminal, plus one check it cannot make: a shell builtin such as
    /// `read -s` is "the shell" to the guard while it waits for a password.
    @objc func putAtPrompt(_ sender: Any?) {
        guard let pane, let step = selectedStep else { return }
        switch StepsPanelPolicy.promptText(step) {
        case .refused(let why):
            view.set(view.notice, why)
        case .allowed(let text):
            guard pane.steps.log.runningStep == nil, !pane.isShellExited,
                  TerminalActionGuard.production.check(host: pane, action: "Put at Prompt") else {
                view.set(view.notice, StepsPanelPolicy.busy)
                return
            }
            let warning = StepsPanelPolicy.folderWarning(step, current: pane.currentDirectory?.path, home: home)
            pane.send(text: StepsPanelPolicy.promptBytes(
                text, bracketedPaste: pane.view.getTerminal().bracketedPasteMode))
            view.set(view.notice, [StepsPanelPolicy.inserted, warning].compactMap { $0 }.joined(separator: " "))
            focusTerminal?(pane)
        }
    }

    @objc func copyCommand(_ sender: Any?) {
        guard let step = selectedStep, let command = step.rawCommand else { return }
        copy(command)
        view.set(view.notice, StepsPanelPolicy.copied(step))
    }

    @objc func copySetupLine(_ sender: Any?) {
        guard !view.setupLine.stringValue.isEmpty else { return }
        copy(view.setupLine.stringValue)
        view.set(view.notice, "Copied")
    }

    private func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: - Keyboard

    var hasKeyboardFocus: Bool {
        (view.window?.firstResponder as? NSView)?.isDescendant(of: view) ?? false
    }

    /// False when there is nothing to focus (state line only, or no list yet).
    @discardableResult
    func takeKeyboardFocus() -> Bool {
        guard let first = view.stops.first else { return false }
        return view.window?.makeFirstResponder(first) ?? false
    }

    /// Tab walks the panel and leaves it at either end; Escape leaves from anywhere.
    private func handle(_ key: StepsPanelKey, from source: NSView?) -> Bool {
        switch key {
        case .activate: putAtPrompt(nil)
        case .press: return false  // Space means nothing on the list
        case .copy: copyCommand(nil)
        case .leave: leave()
        case .next, .previous:
            let stops = view.stops
            let index = (stops.firstIndex { $0 === source } ?? 0) + (key == .next ? 1 : -1)
            guard stops.indices.contains(index) else { leave(); break }
            view.window?.makeFirstResponder(stops[index])
        }
        return true
    }

    private func leave() { if let pane { focusTerminal?(pane) } }

    // MARK: - Placement

    /// Takes the panel's share of `area` (not flipped) and returns what is left for the
    /// terminal. Depends on the size alone, never on what the panel says, so the terminal
    /// is resized when the panel opens and not again as steps arrive.
    func place(in area: NSRect) -> NSRect {
        placement = StepsPanelPlacement.choose(
            width: area.width, height: area.height, textScale: view.style.textScale)
        var panel = NSRect.zero, terminal = area
        switch placement {
        case .side(let width): (panel, terminal) = area.divided(atDistance: width, from: .maxXEdge)
        case .below(let height), .stateOnly(let height):
            (panel, terminal) = area.divided(atDistance: height, from: .minYEdge)
        case .none: break
        }
        view.isHidden = placement == .none
        if case .stateOnly = placement { view.isCompact = true } else { view.isCompact = false }
        if case .side = placement { view.isBelow = false } else { view.isBelow = true }
        view.frame = panel
        if view.isHidden || view.isCompact, hasKeyboardFocus { leave() }
        return terminal
    }
}

// MARK: - List

extension StepsPanelController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("step")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? StepsCellView ?? StepsCellView()
        cell.identifier = id
        cell.show(rows[row], style: view.style, home: home)
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = StepsRowView()
        view.style = self.view.style
        return view
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row) else { return 1 }
        measuring.show(rows[row], style: view.style, home: home)
        return max(1, measuring.height(forWidth: tableView.tableColumns[0].width))
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdatingRows else { return }
        // Choosing the newest step goes back to following the newest.
        pinned = view.table.selectedRow > 0 ? selectedStep?.id : nil
        refreshActions()
    }
}
