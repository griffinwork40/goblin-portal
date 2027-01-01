//
//  TerminalPane+Accessibility.swift
//  The pane's spoken name, and its state changes spoken once.
//
//  Words and conditions are in TerminalAnnouncementPolicy.swift; this file supplies facts.
//
//  WHERE EACH EVENT COMES FROM, one source each so nothing is said twice:
//  * needs attention: the pane's `status` turning `.attention`.
//  * shell ended: `enterKeptState` (+ShellExit). `status` cannot carry it, because a tab
//    already marked `.failed` does not change when its shell then dies.
//  * command finished: the OSC 133 marks, observed beside the existing handler. `status`
//    cannot carry it either: in the pane the user is in, a failure goes `.running` → `.idle`,
//    exactly like a success (`CommandOutcome.of`), and that failure is the one a person who
//    cannot see the red text needs to hear about.
//
//  TRUST. OSC 133 is ordinary output: any program, or a file shown with `cat`, can print
//  "finished" or "failed" marks. It is the trust the tab dots already have, and a false mark
//  only causes a false sentence. When authenticated steps land (PR #335), `TerminalPane.steps`
//  should replace `observeShellMarks`, the one function that knows the source.
//
//  COST. With no screen reader running nothing is observed and no folder is looked up.
//

import AppKit
import SwiftTerm

/// Posts one spoken message. Replaceable so the gate can listen without a screen reader.
@MainActor
enum TerminalAnnouncer {
    static var post: (String, NSWindow?) -> Void = { text, window in
        NSAccessibility.post(
            element: window ?? NSApplication.shared, notification: .announcementRequested,
            userInfo: [.announcement: text,
                       .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}

/// Whether VoiceOver is running, and the panes to tell when that changes.
@MainActor
final class ScreenReader {
    static let shared = ScreenReader()
    private var observation: NSKeyValueObservation?
    private let panes = NSHashTable<TerminalPane>.weakObjects()

    /// Settable so the gate can act as a screen reader without starting one.
    var isRunning = NSWorkspace.shared.isVoiceOverEnabled {
        didSet {
            guard isRunning != oldValue else { return }
            panes.allObjects.forEach { $0.screenReaderDidChange() }
        }
    }

    private init() {
        observation = NSWorkspace.shared.observe(\.isVoiceOverEnabled) { _, _ in
            DispatchQueue.main.async { Self.shared.isRunning = NSWorkspace.shared.isVoiceOverEnabled }
        }
    }

    func add(_ pane: TerminalPane) {
        panes.add(pane)
        if isRunning { pane.screenReaderDidChange() }
    }
}

@MainActor
private final class PaneAnnouncementState {
    var observation: TerminalOscObservation?
    var commandStarted: TimeInterval?
    var lastSpoken: TimeInterval = -.infinity
}

@MainActor
extension TerminalPane {
    private static var announcementKey: UInt8 = 0

    private var announcements: PaneAnnouncementState {
        if let state = objc_getAssociatedObject(self, &Self.announcementKey) as? PaneAnnouncementState {
            return state
        }
        let state = PaneAnnouncementState()
        objc_setAssociatedObject(self, &Self.announcementKey, state, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return state
    }

    /// The folder's name. Never the tab title, which can be set by a program.
    private var placeName: String {
        let context = shellContext
        if case .remote = context.followStatus { return "remote session" }
        let folder = context.directory ?? workingDirectory
        if folder.standardizedFileURL == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL {
            return "Home"
        }
        return folder.lastPathComponent
    }

    var accessibilityName: String { "Terminal, \(placeName)" }

    /// The pane that has the keyboard, which in a split is not every visible pane.
    private var isCurrentPane: Bool { isActiveDocument && view.window?.firstResponder === view }

    func announce(_ event: TerminalAnnouncementPolicy.Event) {
        guard ScreenReader.shared.isRunning else { return }
        let state = announcements
        let now = ProcessInfo.processInfo.systemUptime
        // The end of the shell is always said: it changes what the keyboard does.
        guard event == .shellEnded || now - state.lastSpoken >= TerminalAnnouncementPolicy.minimumGap,
              let text = TerminalAnnouncementPolicy.text(
                for: event, isCurrentPane: isCurrentPane, place: placeName) else { return }
        state.lastSpoken = now
        TerminalAnnouncer.post(text, view.window)
    }

    var isObservingCommands: Bool { announcements.observation != nil }

    func screenReaderDidChange() {
        announcements.commandStarted = nil
        announcements.observation = ScreenReader.shared.isRunning ? observeShellMarks() : nil
        if ScreenReader.shared.isRunning { view.accessibilityText.screenReaderStarted() }
    }

    /// The source of "a command started / ended"; see TRUST above. Events arrive on
    /// SwiftTerm's private queue, hence the hop.
    private func observeShellMarks() -> TerminalOscObservation {
        view.observeOscEvents(codes: [133]) { [weak self] event in
            let time = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async { self?.shellMark(event.payload, at: time) }
        }
    }

    private func shellMark(_ payload: [UInt8], at time: TimeInterval) {
        let state = announcements
        switch payload.first {
        case UInt8(ascii: "C"):
            state.commandStarted = time
        case UInt8(ascii: "D"):
            guard let started = state.commandStarted else { return }
            state.commandStarted = nil
            announce(.commandFinished(exitCode: ShellIntegration.parseExitCode(from: payload[...]),
                                      seconds: time - started))
        default: break
        }
    }
}
