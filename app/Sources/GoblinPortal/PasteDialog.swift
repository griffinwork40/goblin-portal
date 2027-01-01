//
//  PasteDialog.swift
//  The sheet that shows a paste before it happens. The words come from `PasteNotice`.
//
//  KEYS. Escape always cancels. When pasting could start something, Return cancels too and
//  Command-Return pastes. One button cannot hold two keys, and NSAlert blanks the key of its
//  default button, so `PasteReviewView` handles plain Return and Escape itself.
//  The text scrolls and is never cut to a preview: a scam's important part is often the end.
//

import AppKit

@MainActor
enum PasteDialog {
    static func show(_ notice: PasteNotice, in window: NSWindow?, then done: @escaping @MainActor (Bool) -> Void) {
        let (alert, insertResponse) = make(notice)
        if let window {
            alert.beginSheetModal(for: window) { response in done(response == insertResponse) }
        } else {
            done(alert.runModal() == insertResponse)
        }
    }

    /// Built apart from showing it so the gate can inspect it. The second value is the answer
    /// that means "paste", or nil when cancelling is the only choice.
    static func make(_ notice: PasteNotice) -> (NSAlert, NSApplication.ModalResponse?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = notice.title
        let facts = notice.facts.map { "• \($0)" }.joined(separator: "\n")
        alert.informativeText = facts.isEmpty ? notice.explanation : facts + "\n\n" + notice.explanation

        // The same width in a narrow window: a sheet may be wider than its window, and a
        // narrower box made NSAlert pick its 520pt layout anyway (measured, macOS 27.2).
        let review = PasteReviewView(text: notice.shownText, width: 460)
        alert.accessoryView = review

        var insertResponse: NSApplication.ModalResponse?
        func addInsert() {
            guard let title = notice.insertTitle else { return }
            // From the order below, not from `alert.buttons`, which is not empty at first.
            insertResponse = notice.returnInserts ? .alertFirstButtonReturn : .alertSecondButtonReturn
            let button = alert.addButton(withTitle: title)
            button.keyEquivalent = "\r"
            button.keyEquivalentModifierMask = notice.returnInserts ? [] : .command
        }
        // The first button is the prominent one.
        if notice.returnInserts { addInsert() }
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = notice.returnInserts ? "\u{1b}" : "\r"
        if !notice.returnInserts { addInsert() }
        review.cancelButton = cancel
        review.returnButton = notice.returnInserts ? alert.buttons.first : cancel
        alert.layout()
        return (alert, insertResponse)
    }
}

/// The pasted text in a scrolling, selectable, read-only box.
final class PasteReviewView: NSView, NSTextViewDelegate {
    let textView: NSTextView
    weak var cancelButton: NSButton?
    weak var returnButton: NSButton?

    init(text: String, width: CGFloat) {
        let scroll = NSTextView.scrollableTextView()
        // `scrollableTextView()` is documented to hold an NSTextView.
        textView = scroll.documentView as? NSTextView ?? NSTextView()
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 130))
        scroll.frame = bounds
        scroll.autoresizingMask = [.width, .height]
        scroll.borderType = .bezelBorder
        scroll.autohidesScrollers = false
        addSubview(scroll)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.textColor = .textColor
        textView.string = text
        textView.delegate = self
        textView.setAccessibilityLabel("Text you are about to paste")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("PasteReviewView: use init(text:width:)") }

    /// Focus on a button or on nothing.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handle(event) || super.performKeyEquivalent(with: event)
    }

    /// Focus in the text, for a key the text view passes up.
    override func keyDown(with event: NSEvent) {
        if !handle(event) { super.keyDown(with: event) }
    }

    /// Focus in the text, for a key it turns into a command.
    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(insertNewline(_:)): returnButton?.performClick(nil)
        case #selector(cancelOperation(_:)): cancelButton?.performClick(nil)
        default: return false
        }
        return true
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]) else { return false }
        switch event.keyCode {
        case 53: cancelButton?.performClick(nil)
        case 36, 76: returnButton?.performClick(nil)
        default: return false
        }
        return true
    }
}
