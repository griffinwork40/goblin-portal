//
//  StepsSetupView.swift
//  What the Steps panel shows before the first step: the one-time setup as three numbered
//  steps, with a Copy button for each of the two lines. The app runs none of it. The words
//  are StepsPanelPolicy's. It scrolls, so large text in a short window is not cut off.
//

import AppKit

@MainActor
final class StepsSetupView: NSScrollView {
    let explanation = NSTextField.stepsLabel(), openFile = NSTextField.stepsLabel(), line = NSTextField.stepsLabel()
    private let first = NSTextField.stepsLabel(), second = NSTextField.stepsLabel(), third = NSTextField.stepsLabel()
    let copyOpenFile, copyLine: StepsButton
    private let box = StepsFlippedView()

    init(controller: StepsPanelController) {
        copyOpenFile = StepsButton(title: "Copy command", target: controller,
                                   action: #selector(StepsPanelController.copyOpenFile(_:)))
        copyLine = StepsButton(title: "Copy line", target: controller,
                               action: #selector(StepsPanelController.copySetupLine(_:)))
        super.init(frame: .zero)
        documentView = box
        first.stringValue = StepsPanelPolicy.openFileStep
        second.stringValue = StepsPanelPolicy.lineStep
        third.stringValue = StepsPanelPolicy.pasteStep
        for view in [explanation, first, openFile, copyOpenFile, second, line, copyLine, third] as [NSView] {
            box.addSubview(view)
        }
    }
    required init?(coder: NSCoder) { nil }

    func show(_ setup: StepsPanelPolicy.Setup) {
        explanation.stringValue = setup.explanation
        openFile.stringValue = setup.openFile ?? ""
        line.stringValue = setup.line ?? ""
        for view in [first, openFile, copyOpenFile, second, line, copyLine, third] as [NSView] {
            view.isHidden = setup.line == nil
        }
    }

    func apply(_ style: StepsPanelStyle) {
        for label in [explanation, first, second, third] { label.font = style.body }
        for label in [openFile, line] {
            label.font = .monospacedSystemFont(ofSize: style.small.pointSize, weight: .regular)
        }
        for label in [explanation, first, second, third, openFile, line] { label.textColor = style.main }
        for button in [copyOpenFile, copyLine] { button.style = style }
    }

    /// Returns the height of everything in it.
    func arrange(margin: CGFloat, width: CGFloat) -> CGFloat {
        var y: CGFloat = 2
        func place(_ label: NSTextField, indent: CGFloat = 0, gap: CGFloat) {
            guard !label.isHidden else { return }
            let height = label.height(forWidth: width - indent)
            label.frame = NSRect(x: margin + indent, y: y, width: width - indent, height: height)
            y += height + gap
        }
        func place(_ button: StepsButton) {
            guard !button.isHidden else { return }
            button.frame = NSRect(x: margin + 16, y: y, width: min(width - 16, button.fittingWidth),
                                  height: button.fittingHeight)
            y = button.frame.maxY + 12
        }
        place(explanation, gap: 10)
        place(first, gap: 4); place(openFile, indent: 16, gap: 6); place(copyOpenFile)
        place(second, gap: 4); place(line, indent: 16, gap: 6); place(copyLine)
        place(third, gap: 4)
        box.frame = NSRect(x: 0, y: 0, width: frame.width, height: y)
        return y
    }
}

private final class StepsFlippedView: NSView {
    override var isFlipped: Bool { true }
}
