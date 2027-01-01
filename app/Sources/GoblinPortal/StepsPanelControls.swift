//
//  StepsPanelControls.swift
//  The Steps panel's small views: its list, row, cell and button. Drawn here rather than
//  by the system so text contrast and the focus outline come from `StepsPanelPalette`,
//  which is measured. Nothing in this file animates.
//

import AppKit

/// Colours and fonts shared by the panel's views.
struct StepsPanelStyle {
    let background, raised, main, secondary, accent: NSColor
    let headline, body, command, small: NSFont
    /// 1 at the system's default text size.
    let textScale: CGFloat

    /// `zoom` is 1 in the app; the gate renders the panel at 2.
    @MainActor
    init(config: AppConfig, zoom: CGFloat = 1) {
        func rgb(_ colour: NSColor, _ fallback: RGB) -> RGB { RGB(hex: colour.hexString) ?? fallback }
        let palette = StepsPanelPalette(background: rgb(config.effectiveBackground, .black),
                                        foreground: rgb(config.effectiveForeground, .white),
                                        accent: rgb(config.effectiveAccent, .white))
        func colour(_ c: RGB) -> NSColor { NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1) }
        background = colour(palette.background)
        raised = colour(palette.raised)
        main = colour(palette.main)
        secondary = colour(palette.secondary)
        accent = colour(palette.accent)
        func font(_ style: NSFont.TextStyle) -> NSFont {
            let base = NSFont.preferredFont(forTextStyle: style)
            return zoom == 1 ? base : NSFont(descriptor: base.fontDescriptor, size: base.pointSize * zoom) ?? base
        }
        headline = font(.headline)
        body = font(.body)
        small = font(.callout)
        command = .monospacedSystemFont(ofSize: body.pointSize, weight: .regular)
        textScale = max(1, body.pointSize / 13)  // 13 pt is .body at the default size
    }
}

extension NSTextField {
    static func stepsLabel() -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: "")
        label.isSelectable = false
        label.cell?.truncatesLastVisibleLine = true
        return label
    }

    /// `lines`: at most this many; the label then ends in "…" (`stepsLabel`).
    func height(forWidth width: CGFloat, lines: Int = .max) -> CGFloat {
        guard !stringValue.isEmpty, let cell else { return 0 }
        let limit = lines == .max ? 10_000 : CGFloat(lines) * lineHeight
        return min(limit, ceil(cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000)).height))
    }

    var lineHeight: CGFloat { font.map { ceil($0.ascender - $0.descender + $0.leading) + 1 } ?? 17 }
}

/// The step list. Escape, Return and Tab are handled here because NSTableView either
/// ignores them or leaves them to a key-view loop that depends on a system setting.
final class StepsTableView: NSTableView {
    var onKey: ((StepsPanelKey) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if let key = StepsPanelKey(event), onKey?(key) == true { return }
        super.keyDown(with: event)
    }

    /// Edit > Copy (⌘C) reaches the list through the responder chain.
    @objc func copy(_ sender: Any?) { _ = onKey?(.copy) }

    override func becomeFirstResponder() -> Bool { redrawRows(); return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { redrawRows(); return super.resignFirstResponder() }

    // What assistive clients are given instead of the system's rows, cells and column:
    // StepsPanelAccessibility.swift.
    var stepIDs: (() -> [Int])?
    var rowOfStep: ((Int) -> Int?)?
    var spokenName: ((Int) -> String?)?
    var elementsByStep: [Int: StepsRowElement] = [:]
    override func accessibilityChildren() -> [Any]? { rowElements() }
    override func accessibilityRows() -> [any NSAccessibilityRow]? { rowElements() }
    override func accessibilityVisibleRows() -> [any NSAccessibilityRow]? { visibleRowElements() }
    override func accessibilitySelectedRows() -> [any NSAccessibilityRow]? {
        rowElements().filter { $0.row == selectedRow }
    }
    override func setAccessibilitySelectedRows(_ rows: [any NSAccessibilityRow]?) {
        (rows?.first as? StepsRowElement)?.setAccessibilitySelected(true)
    }
    override func accessibilityColumns() -> [Any]? { [] }
    override func accessibilityVisibleColumns() -> [Any]? { [] }
    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        // AppKit declares this one nonisolated, and calls it on main like the rest.
        nonisolated(unsafe) var hit: Any? = self
        MainActor.assumeIsolated {
            if let row = rowElements().first(where: { $0.accessibilityFrame().contains(point) }) { hit = row }
        }
        return hit
    }

    private func redrawRows() {
        DispatchQueue.main.async { [weak self] in
            self?.enumerateAvailableRowViews { row, _ in row.needsDisplay = true }
        }
    }
}

enum StepsPanelKey {
    case leave, activate, press, next, previous, copy

    init?(_ event: NSEvent) {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return nil }
        switch event.keyCode {
        case 53: self = .leave
        case 36, 76: self = .activate
        case 49: self = .press
        case 48: self = event.modifierFlags.contains(.shift) ? .previous : .next
        default: return nil
        }
    }
}

/// The icon beside the words. Not an NSImageView: assistive clients meet that view's CELL,
/// which ignores the view's own setting and announced the tick as "selected".
final class StepsIconView: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    var tint = NSColor.labelColor { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        guard let image = image?.withSymbolConfiguration(.init(paletteColors: [tint])) else { return }
        let size = image.size
        image.draw(in: NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                              width: size.width, height: size.height))
    }
    override func isAccessibilityElement() -> Bool { false }
}

final class StepsRowView: NSTableRowView {
    var style: StepsPanelStyle?

    override func drawBackground(in dirtyRect: NSRect) {
        guard let style, isSelected else { return }
        let box = bounds.insetBy(dx: 4, dy: 1)
        style.raised.setFill()
        NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
        style.accent.setFill()
        NSRect(x: box.minX, y: box.minY + 5, width: 3, height: box.height - 10).fill()
        guard let list = superview as? NSTableView, list.window?.firstResponder === list else { return }
        style.accent.setStroke()
        let ring = NSBezierPath(roundedRect: box.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5)
        ring.lineWidth = 2
        ring.stroke()
    }
    override func drawSelection(in dirtyRect: NSRect) {}  // drawn above, in theme colours
}

/// What a row shows.
final class StepsCellView: NSTableCellView {
    private let icon = StepsIconView()
    private let title = NSTextField.stepsLabel()
    private let subtitle = NSTextField.stepsLabel()

    override init(frame: NSRect) {
        super.init(frame: frame)
        for view in [icon, title, subtitle] as [NSView] { addSubview(view) }
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    func show(_ step: CommandStep, mayHaveEnded: Bool, style: StepsPanelStyle, home: String) {
        icon.image = .stepShape(mayHaveEnded ? .unknown : StepShape(step.state), font: style.body)
        icon.tint = style.main
        title.font = style.command
        title.textColor = style.main
        title.stringValue = StepsPanelPolicy.title(step)
        subtitle.font = style.small
        subtitle.textColor = style.secondary
        subtitle.stringValue = StepsPanelPolicy.subtitle(step, mayHaveEnded: mayHaveEnded, home: home)
        toolTip = step.displayDirectory
        needsLayout = true
    }

    func height(forWidth width: CGFloat) -> CGFloat { arrange(width: width) }
    override func layout() { super.layout(); _ = arrange(width: bounds.width) }

    private func arrange(width: CGFloat) -> CGFloat {
        let side = ceil((title.font?.pointSize ?? 13) * 1.35)
        let x = 14 + side + 6
        let textWidth = max(20, width - x - 10)
        icon.frame = NSRect(x: 14, y: 7, width: side, height: side)
        let titleHeight = title.height(forWidth: textWidth)
        title.frame = NSRect(x: x, y: 7, width: textWidth, height: titleHeight)
        let subtitleHeight = subtitle.height(forWidth: textWidth)
        subtitle.frame = NSRect(x: x, y: 7 + titleHeight + 2, width: textWidth, height: subtitleHeight)
        return 7 + titleHeight + 2 + subtitleHeight + 8
    }
}

/// Reachable with Tab whatever the system's keyboard-navigation setting, and outlined
/// when focused. A refused action's button stays readable; the reason is written below.
final class StepsButton: NSButton {
    var style: StepsPanelStyle? { didSet { font = style?.body; needsDisplay = true } }
    var onKey: ((StepsPanelKey) -> Bool)?

    convenience init(title: String, target: AnyObject, action: Selector) {
        self.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        focusRingType = .none
        setAccessibilityLabel(title)
    }

    override var acceptsFirstResponder: Bool {
        // A click must not pull the keyboard away from the terminal.
        isEnabled && !isHidden && NSApp.currentEvent?.type != .leftMouseDown
    }
    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        scrollToVisible(bounds)
        return super.becomeFirstResponder()
    }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }

    override func keyDown(with event: NSEvent) {
        if let key = StepsPanelKey(event) {
            switch key {
            case .activate, .press: performClick(nil); return
            default: if onKey?(key) == true { return }
            }
        }
        super.keyDown(with: event)
    }

    private var label: NSAttributedString {
        NSAttributedString(string: title, attributes: [
            .font: font ?? .systemFont(ofSize: 13),
            .foregroundColor: (isEnabled ? style?.main : style?.secondary) ?? .labelColor])
    }
    var fittingWidth: CGFloat { ceil(label.size().width) + 22 }
    var fittingHeight: CGFloat { ceil(label.size().height) + 10 }

    override func draw(_ dirtyRect: NSRect) {
        guard let style else { return }
        let focused = window?.firstResponder === self
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 5, yRadius: 5)
        if isHighlighted { style.raised.setFill(); box.fill() }
        (focused ? style.accent : style.secondary).setStroke()
        box.lineWidth = focused ? 3 : 1
        if !isEnabled { box.setLineDash([3, 3], count: 2, phase: 0) }
        box.stroke()
        let size = label.size()
        label.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
}

extension NSImage {
    static func stepShape(_ shape: StepShape, font: NSFont) -> NSImage? {
        NSImage(systemSymbolName: shape.rawValue, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: .semibold))
    }
}
