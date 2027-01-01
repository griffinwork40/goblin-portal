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
    private let icon = NSImageView()
    let headline = NSTextField.stepsLabel()
    let detail = NSTextField.stepsLabel()

    let table = StepsTableView()
    private let scroll = NSScrollView()
    /// The set-up note scrolls too: large text in a short window must not be cut off.
    private let setupScroll = NSScrollView()
    private let setupBox = StepsFlippedView()

    let setupText = NSTextField.stepsLabel()
    let setupLine = NSTextField.stepsLabel()
    let copyLineButton: StepsButton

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
        copyLineButton = StepsButton(title: "Copy line", target: controller,
                                     action: #selector(StepsPanelController.copySetupLine(_:)))
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Steps")
        promptButton.setAccessibilityHelp("Puts the selected step's command at the prompt without running it")
        copyButton.setAccessibilityLabel("Copy command")
        copyLineButton.setAccessibilityLabel("Copy set-up line")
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
        setupScroll.documentView = setupBox
        for view in [scroll, setupScroll] {
            view.hasVerticalScroller = true
            view.autohidesScrollers = true
            view.scrollerStyle = .overlay
            view.drawsBackground = false
        }
        for view in [setupText, setupLine, copyLineButton] as [NSView] { setupBox.addSubview(view) }
        icon.setAccessibilityElement(false)
        for view in [heading, icon, headline, detail, scroll, setupScroll,
                     promptButton, copyButton, notice] as [NSView] { addSubview(view) }
        apply(style)
    }
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    func apply(_ style: StepsPanelStyle) {
        self.style = style
        heading.font = style.small
        headline.font = style.headline
        setupLine.font = .monospacedSystemFont(ofSize: style.small.pointSize, weight: .regular)
        for label in [detail, notice] { label.font = style.small }
        setupText.font = style.body
        for label in [headline, setupText, setupLine] { label.textColor = style.main }
        for label in [heading, detail, notice] { label.textColor = style.secondary }
        for button in [promptButton, copyButton, copyLineButton] { button.style = style }
        icon.contentTintColor = style.main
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

    override func layout() {
        super.layout()
        let margin: CGFloat = 14, width = max(40, bounds.width - 2 * margin)
        let listed = !isCompact && !showsSetup, setup = !isCompact && showsSetup
        heading.isHidden = isCompact
        scroll.isHidden = !listed
        for view in [promptButton, copyButton] { view.isHidden = !listed }
        setupScroll.isHidden = !setup
        for view in [setupLine, copyLineButton] as [NSView] { view.isHidden = setupLine.stringValue.isEmpty }
        notice.isHidden = isCompact

        func place(_ label: NSTextField, x: CGFloat = margin, _ y: CGFloat, _ width: CGFloat) -> CGFloat {
            let height = label.height(forWidth: width)
            label.frame = NSRect(x: x, y: y, width: width, height: height)
            return y + height
        }

        var y: CGFloat = isCompact ? 6 : 10
        if !isCompact { y = place(heading, y, width) + 4 }
        let side = ceil(style.headline.pointSize * 1.4)
        icon.frame = NSRect(x: margin, y: y, width: side, height: side)
        let textX = margin + side + 6, textWidth = width - side - 6
        y = place(headline, x: textX, y, textWidth) + 2
        y = place(detail, x: textX, y, textWidth) + 8
        guard !isCompact else { return }

        // From the bottom up: explanation, then the buttons above it.
        var bottom = bounds.height - 10
        let noticeHeight = notice.height(forWidth: width)
        notice.frame = NSRect(x: margin, y: bottom - noticeHeight, width: width, height: noticeHeight)
        if noticeHeight > 0 { bottom -= noticeHeight + 6 }

        if showsSetup {
            setupScroll.frame = NSRect(x: 1, y: y, width: bounds.width - 1, height: max(0, bottom - y))
            var inner = place(setupText, x: margin - 1, 2, width) + 8
            if !setupLine.isHidden {
                inner = place(setupLine, x: margin - 1, inner, width) + 8
                copyLineButton.frame = NSRect(x: margin - 1, y: inner, width: min(width, copyLineButton.fittingWidth),
                                              height: copyLineButton.fittingHeight)
                inner = copyLineButton.frame.maxY + 2
            }
            setupBox.frame = NSRect(x: 0, y: 0, width: bounds.width - 1, height: inner)
            notice.frame.origin.y = min(notice.frame.minY, y + inner + 6)  // just under the button
            return
        }
        // Side by side when they fit; stacked when large text leaves no room.
        let height = promptButton.fittingHeight
        let first = promptButton.fittingWidth, second = copyButton.fittingWidth
        if first + 8 + second <= width {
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

    /// What Tab visits, in order.
    var stops: [NSView] {
        let all: [NSView] = showsSetup ? [copyLineButton] : [table, promptButton, copyButton]
        return all.filter { !$0.isHiddenOrHasHiddenAncestor && ($0 as? NSButton)?.isEnabled != false }
    }
}

private final class StepsFlippedView: NSView {
    override var isFlipped: Bool { true }
}
