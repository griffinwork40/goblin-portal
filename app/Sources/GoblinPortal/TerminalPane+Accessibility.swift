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
        let state = announcements
        let now = ProcessInfo.processInfo.systemUptime
        // The end of the shell is always said: it changes what the keyboard does.
        guard event == .shellEnded || now - state.lastSpoken >= TerminalAnnouncementPolicy.minimumGap,
              let text = TerminalAnnouncementPolicy.text(
                for: event, isCurrentPane: isCurrentPane, place: placeName) else { return }
        state.lastSpoken = now
        TerminalAnnouncer.post(text, view.window)
    }

    /// Installed from `init`. Costs one small copy per shell mark (a few per command); events
    /// arrive on SwiftTerm's private queue, hence the hop.
    func observeCommandsForAnnouncements() {
        announcements.observation = view.observeOscEvents(codes: [133]) { [weak self] event in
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
