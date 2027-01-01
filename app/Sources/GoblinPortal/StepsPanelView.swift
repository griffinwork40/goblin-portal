//
//  StepsPanelView.swift
//  The Steps panel's view: state line, then the list (or the set-up note), then the two
//  actions and one line of explanation. It arranges and shows; StepsPanelController.swift
//  decides. Laid out by frame like the document area that hosts it, so opening the panel
//  cannot start a constraint pass through a terminal.
//

import AppKit

@MainActor
final class StepsPanelView: NSView {
    private let heading = NSTextField.stepsLabel()
    private let icon = StepsIconView()
    let headline = NSTextField.stepsLabel()
    let detail = NSTextField.stepsLabel()

    let table = StepsTableView()
    private let scroll = NSScrollView()
    let setup: StepsSetupView

    let promptButton: StepsButton
    let copyButton: StepsButton
    let notice = NSTextField.stepsLabel()

    private(set) var style: StepsPanelStyle
    private var shape = StepShape.nothingYet
    /// State line only (`StepsPanelPlacement.stateOnly`).
    var isCompact = false { didSet { if isCompact != oldValue { needsLayout = true } } }
    /// Which edge faces the terminal.
    var isBelow = false { didSet { if isBelow != oldValue { needsDisplay = true } } }
    var showsSetup = true { didSet { if showsSetup != oldValue { needsLayout = true } } }
    /// Called when the list's width changes, so row heights are measured again.
    var onListWidthChange: (() -> Void)?

    init(style: StepsPanelStyle, controller: StepsPanelController) {
        self.style = style
        promptButton = StepsButton(title: "Put at prompt", target: controller,
                                   action: #selector(StepsPanelController.putAtPrompt(_:)))
        copyButton = StepsButton(title: "Copy", target: controller,
                                 action: #selector(StepsPanelController.copyCommand(_:)))
        setup = StepsSetupView(controller: controller)
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Steps")
        promptButton.setAccessibilityHelp("Puts the selected step's command at the prompt without running it")
        copyButton.setAccessibilityLabel("Copy command")
        heading.stringValue = "Steps"

        table.addTableColumn(NSTableColumn(identifier: .init("step")))
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.focusRingType = .none
        table.allowsTypeSelect = false
        table.allowsEmptySelection = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.setAccessibilityLabel("Steps, newest first")
        table.dataSource = controller
        table.delegate = controller
        scroll.documentView = table
        for view in [scroll, setup] {
            view.hasVerticalScroller = true
            view.autohidesScrollers = true
            view.scrollerStyle = .overlay
            view.drawsBackground = false
        }
        for view in [heading, icon, headline, detail, scroll, setup,
                     promptButton, copyButton, notice] as [NSView] { addSubview(view) }
        apply(style)
    }
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    func apply(_ style: StepsPanelStyle) {
        self.style = style
        heading.font = style.small
        headline.font = style.headline
        for label in [detail, notice] { label.font = style.small }
        headline.textColor = style.main
        for label in [heading, detail, notice] { label.textColor = style.secondary }
        for button in [promptButton, copyButton] { button.style = style }
        setup.apply(style)
        icon.tint = style.main
        icon.image = .stepShape(shape, font: style.headline)
        needsLayout = true
        needsDisplay = true
    }

    /// Runs once a second while a command does, so it touches only what changed.
    func show(_ line: StepsPanelPolicy.StateLine) {
        if line.shape != shape {
            shape = line.shape
            icon.image = .stepShape(shape, font: style.headline)
        }
        set(headline, line.headline)
        set(detail, line.details.joined(separator: "\n"))
    }

    func set(_ label: NSTextField, _ text: String) {
        guard label.stringValue != text else { return }
        label.stringValue = text
        label.toolTip = text.isEmpty ? nil : text  // the whole of it, if the label is cut
        needsLayout = true
    }

    override func draw(_ dirtyRect: NSRect) {
        style.background.setFill()
        dirtyRect.fill()
        style.secondary.withAlphaComponent(0.5).setFill()
        (isBelow ? NSRect(x: 0, y: 0, width: bounds.width, height: 1)
                 : NSRect(x: 0, y: 0, width: 1, height: bounds.height)).fill()
        // Rows scroll under these two lines, so a half-hidden row reads as scrolled.
        guard !scroll.isHidden else { return }
        for y in [scroll.frame.minY - 1, scroll.frame.maxY] {
            NSRect(x: 0, y: y, width: bounds.width, height: 1).fill()
        }
    }

    // MARK: - Layout

    /// At least one whole step stays visible. Everything else gives way first: the heading,
    /// then the explanation down to one line, then the state's details.
    private var reservedListHeight: CGFloat { 64 * style.textScale }

    override func layout() {
        super.layout()
        let margin: CGFloat = 14, width = max(40, bounds.width - 2 * margin)
        let listed = !isCompact && !showsSetup
        scroll.isHidden = !listed
        for view in [promptButton, copyButton] { view.isHidden = !listed }
        setup.isHidden = isCompact || !showsSetup
        notice.isHidden = isCompact || notice.stringValue.isEmpty
        detail.isHidden = detail.stringValue.isEmpty
        heading.isHidden = isCompact || bounds.height < 300 * style.textScale

        func place(_ label: NSTextField, x: CGFloat = margin, _ y: CGFloat, _ width: CGFloat, lines: Int = 4) -> CGFloat {
            let height = label.height(forWidth: width, lines: lines)
            label.frame = NSRect(x: x, y: y, width: width, height: height)
            return y + height
        }

        var y: CGFloat = isCompact ? 6 : 10
        if !heading.isHidden { y = place(heading, y, width) + 4 }
        let side = ceil(style.headline.pointSize * 1.4)
        icon.frame = NSRect(x: margin, y: y, width: side, height: side)
        let textX = margin + side + 6, textWidth = width - side - 6
        y = place(headline, x: textX, y, textWidth) + 2
        if isCompact {
            _ = place(detail, x: textX, y, textWidth, lines: max(0, Int((bounds.height - y) / detail.lineHeight)))
            return
        }
        let isStacked = promptButton.fittingWidth + 8 + copyButton.fittingWidth > width
        let buttons = listed ? (promptButton.fittingHeight + 6) * (isStacked ? 2 : 1) + 2 : 0
        let spare = bounds.height - 10 - buttons - reservedListHeight - y - 8
        let oneLine = notice.height(forWidth: width, lines: 1) + 6
        y = place(detail, x: textX, y, textWidth,
                  lines: min(4, max(0, Int((spare - oneLine) / detail.lineHeight)))) + 8

        // From the bottom up: explanation, then the buttons above it.
        var bottom = bounds.height - 10
        let room = bottom - buttons - reservedListHeight - y - 6
        let noticeHeight = notice.height(forWidth: width, lines: min(5, max(1, Int(room / notice.lineHeight))))
        notice.frame = NSRect(x: margin, y: bottom - noticeHeight, width: width, height: noticeHeight)
        if noticeHeight > 0 { bottom -= noticeHeight + 6 }

        if showsSetup {
            setup.frame = NSRect(x: 1, y: y, width: bounds.width - 1, height: max(0, bottom - y))
            let height = setup.arrange(margin: margin - 1, width: width)
            notice.frame.origin.y = min(notice.frame.minY, y + height + 6)
            return
        }
        // Side by side when they fit; stacked when large text leaves no room.
        let height = promptButton.fittingHeight
        let first = promptButton.fittingWidth, second = copyButton.fittingWidth
        if !isStacked {
            promptButton.frame = NSRect(x: margin, y: bottom - height, width: first, height: height)
            copyButton.frame = NSRect(x: margin + first + 8, y: bottom - height, width: second, height: height)
        } else {
            copyButton.frame = NSRect(x: margin, y: bottom - height, width: min(width, second), height: height)
            bottom -= height + 6
            promptButton.frame = NSRect(x: margin, y: bottom - height, width: min(width, first), height: height)
        }
        bottom -= height + 8
        let listWidth = bounds.width - 1
        needsDisplay = true  // the lines above and below the list
        let changed = scroll.frame.width != listWidth, oldHeight = scroll.frame.height
        scroll.frame = NSRect(x: 1, y: y, width: listWidth, height: max(0, bottom - y))
        if changed {
            table.tableColumns[0].width = listWidth
            onListWidthChange?()
        }
        // The buttons act on the selected step, so a smaller list must still show it.
        if changed || scroll.frame.height < oldHeight, table.selectedRow >= 0 {
            table.scrollRowToVisible(table.selectedRow)
        }
    }

    // MARK: - Keyboard

    var buttons: [StepsButton] { [promptButton, copyButton, setup.copyOpenFile, setup.copyLine] }

    /// What Tab visits, in order. Nothing that cannot be seen.
    var stops: [NSView] {
        let all: [NSView] = showsSetup ? [setup.copyOpenFile, setup.copyLine] : [scroll, promptButton, copyButton]
        return all.filter {
            !$0.isHiddenOrHasHiddenAncestor && $0.frame.width > 0 && $0.frame.height > 0
                && ($0 as? NSButton)?.isEnabled != false
        }.map { $0 === scroll ? table : $0 }
    }
}
