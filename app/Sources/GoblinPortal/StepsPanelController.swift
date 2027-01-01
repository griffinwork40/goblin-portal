//
//  StepsPanelController.swift
//  Runs the Steps panel: listens to one pane's steps and feeds the view. The actions and
//  the keyboard are in StepsPanelController+Actions.swift, what it says is
//  StepsPanelPolicy's job, and which pane it listens to is SpaceViewController+StepsPanel's.
//
//  A pane has room for one listener (TerminalPane+Steps.swift). This type is the only one
//  that fills it, and it empties it before moving on, so a pane that is no longer shown
//  cannot update the panel. It exists only while the panel is open, and it listens and
//  ticks only while it can be seen: with no room for it, or in a window that is minimised
//  or behind another tab, there is no listener and no clock, and it catches up on return.
//  Steps are read from the pane and never stored.
//

import AppKit

@MainActor
final class StepsPanelController: NSObject {
    private(set) weak var pane: TerminalPane?
    private(set) lazy var view = StepsPanelView(style: StepsPanelStyle(config: config, zoom: zoom), controller: self)
    private(set) var rows: [CommandStep] = []
    private(set) var placement = StepsPanelPlacement.none

    /// Bring the pane's tab forward and put the keyboard in it. Only after "Put at prompt".
    var bringForward: ((TerminalPane) -> Void)?
    /// Give the keyboard back to what had it. Never switches tabs.
    var returnFocus: (() -> Void)?
    /// What last had the keyboard outside the panel (SpaceViewController+StepsPanel.swift).
    weak var lastOutside: NSView?
    var pasteboard = NSPasteboard.general
    /// Text zoom, 1 in the app. The gate draws the panel at 2.
    var zoom: CGFloat = 1 { didSet { apply(config: config) } }

    private var config: AppConfig
    let home = NSHomeDirectory()
    private let measuring = StepsCellView()
    /// Once a second while the panel can be seen: counts a running step's time, and looks
    /// again at whether the shell is waiting, which no mark or callback announces.
    private(set) var clock: Timer?
    /// Read from the pane on every tick and before every insert.
    private(set) var evidence = StepsPromptEvidence()
    private var isUpdatingRows = false
    /// The step the person chose. nil means the selection follows the newest one.
    private var pinned: Int?
    /// An action's answer ("Copied"), shown until the selection, steps or state change.
    var message: String?
    /// Working out a folder warning can touch a slow disk, so not on every tick.
    private var warning: (step: Int, folder: String?, text: String?)?
    private var isLive = false, showsList = false

    init(config: AppConfig) {
        self.config = config
        super.init()
        view.table.onKey = { [weak self] key in self?.handle(key, from: self?.view.table) ?? false }
        for button in view.buttons {
            button.onKey = { [weak self, weak button] key in self?.handle(key, from: button) ?? false }
        }
        view.table.stepIDs = { [weak self] in self?.showsList == true ? self?.rows.map(\.id) ?? [] : [] }
        view.table.rowOfStep = { [weak self] id in
            self?.showsList == true ? self?.rows.firstIndex { $0.id == id } : nil
        }
        view.table.spokenName = { [weak self] row in
            guard let self, self.rows.indices.contains(row) else { return nil }
            let step = self.rows[row]
            return StepsPanelPolicy.spokenName(step, mayHaveEnded: self.mayHaveEnded && step.isRunning, home: self.home)
        }
        view.table.target = self
        view.table.action = #selector(keepSelection(_:))
        view.onListWidthChange = { [weak self] in self?.remeasure() }
        // Minimised, restored, or its window tab was switched.
        NotificationCenter.default.addObserver(self, selector: #selector(windowChanged(_:)),
            name: NSWindow.didChangeOcclusionStateNotification, object: nil)
    }

    /// Call before letting go of the controller: a scheduled timer would keep ticking.
    func stop() {
        follow(nil)
        view.removeFromSuperview()
    }

    // MARK: - Following a pane

    func follow(_ next: TerminalPane?) {
        guard next !== pane else { syncPresentation(); refreshState(); return }
        listen(false)
        pane = next
        pinned = nil
        message = nil
        warning = nil
        isLive = false
        syncPresentation()
        if !isLive { reload() }
    }

    private func listen(_ on: Bool) {
        guard let pane else { return }
        pane.steps.log.onChange = on ? { [weak self] change in self?.stepsChanged(change) } : nil
        pane.steps.onActivityChange = on ? { [weak self] _ in self?.refreshState() } : nil
    }

    /// Start or stop following to match what can be seen. Not called from inside layout.
    private func syncPresentation() {
        let live = placement != .none && view.window?.isVisible == true
        var list = live
        if case .stateOnly = placement { list = false }
        guard live != isLive || list != showsList else { return }
        isLive = live
        showsList = list
        listen(live)
        reload()
    }

    @objc private func windowChanged(_ note: Notification) {
        if let window = note.object as? NSWindow, window === view.window { syncPresentation() }
    }

    func apply(config: AppConfig) {
        self.config = config
        view.apply(StepsPanelStyle(config: config, zoom: zoom))
        reload()
    }

    // MARK: - Showing

    private func reload() {
        rows = isLive ? StepsPanelPolicy.rows(pane?.steps.log.steps ?? []) : []
        updatingRows { view.table.reloadData() }
        refreshState()
        select()
    }

    /// Row by row rather than a reload, so scrolling and VoiceOver keep their place.
    private func stepsChanged(_ change: CommandStepLog.Change) {
        guard let pane else { return }
        // Someone with the keyboard in the list is on a step, chosen or not.
        if hasKeyboardFocus, pinned == nil { pinned = selectedStep?.id }
        let old = rows.count
        rows = StepsPanelPolicy.rows(pane.steps.log.steps)
        message = nil
        if showsList {
            updatingRows {
                switch change {
                case .started: view.table.insertRows(at: [0], withAnimation: [])
                case .trimmed:
                    if rows.count < old { view.table.removeRows(at: IndexSet(rows.count..<old), withAnimation: []) }
                case .ended(let id):
                    if let row = rows.firstIndex(where: { $0.id == id }) { redraw(row) }
                }
            }
        }
        refreshState()
        select()
    }

    private func redraw(_ row: Int) {
        guard showsList, rows.indices.contains(row) else { return }
        if let cell = view.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? StepsCellView {
            show(row, in: cell)
        }
        updatingRows { view.table.noteHeightOfRows(withIndexesChanged: [row]) }
    }

    private func show(_ row: Int, in cell: StepsCellView) {
        cell.show(rows[row], mayHaveEnded: mayHaveEnded && rows[row].isRunning, style: view.style, home: home)
    }

    private var mayHaveEnded: Bool { evidence.stepRunning && evidence.lineEditorIsReading }

    private func updatingRows(_ body: () -> Void) {
        let nested = isUpdatingRows
        isUpdatingRows = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0  // row heights animate by default
            body()
        }
        isUpdatingRows = nested
    }

    private func remeasure() {
        guard showsList else { return }
        updatingRows { view.table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<rows.count)) }
    }

    private func select() {
        guard showsList else { return }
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
        let ticks = isLive && pane?.isShellExited == false
        if ticks, clock == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
                guard let self else { timer.invalidate(); return }
                MainActor.assumeIsolated { self.syncPresentation(); self.showState() }
            }
            timer.tolerance = 0.1
            RunLoop.main.add(timer, forMode: .common)
            clock = timer
        } else if !ticks {
            clock?.invalidate()
            clock = nil
        }
        guard isLive else { return }
        let hadFocus = hasKeyboardFocus && view.showsSetup != rows.isEmpty
        view.showsSetup = rows.isEmpty
        if rows.isEmpty {
            view.setup.show(pane.map { StepsPanelPolicy.setup(shell: $0.startedShellName) }
                ?? .init(explanation: "Open a terminal tab to see its commands here."))
            view.needsLayout = true
        }
        showState()
        if hadFocus {  // what had the keyboard has just been hidden
            view.layoutSubtreeIfNeeded()
            if !takeKeyboardFocus() { returnFocus?() }
        }
    }

    private func showState() {
        guard isLive else { return }
        let doubted = mayHaveEnded, refusal = evidence.refusal
        evidence = pane?.promptEvidence ?? StepsPromptEvidence()
        if evidence.refusal != refusal { message = nil }
        if mayHaveEnded != doubted { redraw(0) }
        view.show(StepsPanelPolicy.stateLine(
            last: rows.first, activity: pane?.steps.activity, waiting: evidence.isWaiting,
            shellClosed: evidence.shellClosed, mayHaveEnded: mayHaveEnded, now: Date(), home: home))
        refreshActions()
    }

    /// Button states and the line under them, for the selected step.
    func refreshActions() {
        guard let step = selectedStep else { view.set(view.notice, message ?? ""); return }
        var reason = evidence.refusal
        if case .refused(let why) = StepsPanelPolicy.promptText(step) { reason = why }
        setEnabled(view.promptButton, reason == nil)
        setEnabled(view.copyButton, step.rawCommand != nil)
        view.set(view.notice, message ?? reason ?? folderWarning(step) ?? "")
    }

    func folderWarning(_ step: CommandStep) -> String? {
        let folder = pane?.currentDirectory?.path
        if let warning, warning.step == step.id, warning.folder == folder { return warning.text }
        let text = StepsPanelPolicy.folderWarning(step, current: folder, home: home)
        warning = (step.id, folder, text)
        return text
    }

    private func setEnabled(_ button: StepsButton, _ enabled: Bool) {
        guard button.isEnabled != enabled else { return }
        // Disabling the focused button would drop the keyboard on the window.
        if !enabled, button.window?.firstResponder === button { button.window?.makeFirstResponder(view.table) }
        button.isEnabled = enabled
        button.needsDisplay = true
    }

    // MARK: - Placement

    /// Takes the panel's share of `area` (not flipped) and returns what is left for the
    /// terminal. Depends on the size alone, never on what the panel says, so the terminal
    /// is resized when the panel opens and not again as steps arrive.
    ///
    /// Runs inside layout, so what follows from a new size (moving the keyboard out of a
    /// panel that folded, starting and stopping) waits for the next turn of the run loop.
    func place(in area: NSRect) -> NSRect {
        let old = placement, hadFocus = hasKeyboardFocus
        placement = StepsPanelPlacement.choose(
            width: area.width, height: area.height, textScale: view.style.textScale)
        var panel = NSRect.zero, terminal = area
        switch placement {
        case .side(let width): (panel, terminal) = area.divided(atDistance: width, from: .maxXEdge)
        case .below(let height), .stateOnly(let height):
            (panel, terminal) = area.divided(atDistance: height, from: .minYEdge)
        case .none: break
        }
        if placement != old {
            var folded = placement == .none
            if case .stateOnly = placement { folded = true }
            // Hiding makes AppKit pick a new first responder itself (the sidebar's search
            // field), which must not become the place to go back to.
            let last = lastOutside
            RunLoop.main.perform { [weak self] in
                MainActor.assumeIsolated {
                    if folded, hadFocus { self?.lastOutside = last; self?.returnFocus?() }
                    self?.syncPresentation()
                }
            }
        }
        view.isHidden = placement == .none
        if case .stateOnly = placement { view.isCompact = true } else { view.isCompact = false }
        if case .side = placement { view.isBelow = false } else { view.isBelow = true }
        view.frame = panel
        return terminal
    }
}

// MARK: - List

extension StepsPanelController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { showsList ? rows.count : 0 }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("step")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? StepsCellView ?? StepsCellView()
        cell.identifier = id
        show(row, in: cell)
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = StepsRowView()
        view.style = self.view.style
        return view
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row) else { return 1 }
        show(row, in: measuring)
        return max(1, measuring.height(forWidth: tableView.tableColumns[0].width))
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdatingRows else { return }
        keepSelection(nil)
    }

    /// Also a click on the step that was already selected.
    @objc private func keepSelection(_ sender: Any?) {
        if pinned != selectedStep?.id { message = nil }
        pinned = selectedStep?.id
        refreshActions()
    }
}
