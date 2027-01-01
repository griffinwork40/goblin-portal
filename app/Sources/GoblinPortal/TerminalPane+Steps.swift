//
//  TerminalPane+Steps.swift
//  Gives a pane its command steps: one log per pane, a fresh token per shell launch, and
//  a once-a-second look at the running step's activity.
//
//  Own file for the usual reason: stored state has to be an associated object in an
//  extension, and this is one whole concern. The rules are in CommandStep.swift,
//  StepMark.swift and StepActivityPolicy.swift, which are gated without AppKit.
//  `GOBLIN_PORTAL_DIAG` prints ids and states only, never a command or a directory.
//

import AppKit
import QuartzCore
import SwiftTerm

/// Read `log` for the steps and `activity` for the running one. Set `log.onChange` and
/// `onActivityChange` to follow along; each has room for one listener.
@MainActor
final class PaneSteps {
    let log = CommandStepLog()
    fileprivate(set) var activity: StepActivity?
    var onActivityChange: ((StepActivity?) -> Void)?
    fileprivate var timer: Timer?
    fileprivate var startedAt: CFTimeInterval = 0
}

@MainActor
extension TerminalPane {
    private static var stepsKey: UInt8 = 0

    var steps: PaneSteps {
        if let existing = objc_getAssociatedObject(self, &Self.stepsKey) as? PaneSteps { return existing }
        let created = PaneSteps()
        objc_setAssociatedObject(self, &Self.stepsKey, created, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return created
    }

    /// Start accepting marks for a shell about to launch, and return the handler that
    /// feeds them in. Called for the first launch and for every restart, so each gets its
    /// own token and the previous shell's stops working.
    func beginSteps(environment: inout [String]) -> @Sendable (ArraySlice<UInt8>) -> Void {
        let token = StepMark.makeToken()
        environment.append("\(StepMark.environmentVariable)=\(token)")
        steps.log.beginShell(token: token)
        stepsDidChange()
        return { [weak self] payload in
            // On SwiftTerm's io-reader thread. Checking the token here as well keeps forged
            // marks from queueing work on main; the log makes the real decision.
            guard let mark = StepMark.parse(payload), mark.token == token else { return }
            let now = Date()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.steps.log.apply(mark, at: now) else { return }
                self.stepsDidChange()
            }
        }
    }

    /// The shell exited or the pane is closing.
    ///
    /// A last end mark is not lost to this: SwiftTerm drains and parses the pty before it
    /// queues the exit on main (`LocalProcess.childDidExit`), and marks are queued on main
    /// from that parse, so they run first. Only a drain over its 0.5 s limit could drop one.
    /// A shell that dies inside a command (`exit`, `kill $$`) never sends an end mark.
    func endSteps() {
        steps.log.endShell()
        stepsDidChange()
    }

    /// Poll only while a step runs. After `exec zsh` that is until the shell exits: the new
    /// shell has no token, and its prompt looks the same as that of a shell started inside
    /// the step, so nothing trustworthy says the step is over.
    private func stepsDidChange() {
        let steps = steps
        steps.timer?.invalidate()
        steps.timer = nil
        if let running = steps.log.runningStep {
            steps.startedAt = CACurrentMediaTime()
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
                guard let self else { timer.invalidate(); return }
                MainActor.assumeIsolated { self.updateStepActivity() }
            }
            timer.tolerance = 0.2
            RunLoop.main.add(timer, forMode: .common)
            steps.timer = timer
            stepsDiag("step \(running.id) running")
        } else if let last = steps.log.steps.last {
            stepsDiag("step \(last.id) \(last.state), \(steps.log.steps.count) kept")
        }
        updateStepActivity()
    }

    private func updateStepActivity() {
        let steps = steps
        let isRunning = steps.log.runningStep != nil
        // `lastDrawTimestamp` is set by every output batch (+Notifications.swift) and also
        // by a Core Text redraw, so scrolling can restart the quiet clock. That errs
        // towards saying nothing.
        let lastOutput = max(view.lastDrawTimestamp, steps.startedAt)
        let activity = StepActivityPolicy.activity(
            isRunning: isRunning,
            mode: isRunning ? TerminalInputMode.read(primary: view.process.childfd) : nil,
            secondsSinceOutput: CACurrentMediaTime() - lastOutput)
        guard activity != steps.activity else { return }
        steps.activity = activity
        steps.onActivityChange?(activity)
    }

    private func stepsDiag(_ message: String) {
        guard ProcessInfo.processInfo.environment["GOBLIN_PORTAL_DIAG"] != nil else { return }
        FileHandle.standardError.write(Data("[diag] steps: \(message)\n".utf8))
    }
}
