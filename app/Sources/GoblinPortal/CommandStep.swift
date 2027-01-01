//
//  CommandStep.swift
//  One command in a terminal ("step") and the bounded, in-memory log of them.
//
//  Foundation-only so `check-command-steps.sh` can compile the shipped rules. MEMORY ONLY:
//  commands can contain passwords, so nothing here may write to disk, UserDefaults or a
//  log, and the types are deliberately not Codable and do not print their text. The gate
//  greps for both.
//

import Foundation

struct CommandStep: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable {
        case running
        /// The shell reported this exit code; 0 is a clean finish.
        case ended(code: Int)
        /// It is over, but the shell never said how.
        case endedWithoutCode
        /// The shell went away while this was running.
        case interrupted
    }

    /// Unique within one log, and never reused after a shell restart.
    let id: Int
    /// Exactly what was typed, control characters included: for re-filling a prompt.
    /// Anything shown to a person should use `displayCommand`.
    let rawCommand: String?
    let isTruncated: Bool
    /// No text because of the shell's history settings (`StepStart.isWithheld`).
    let isWithheld: Bool
    /// The shell's directory when the command started.
    let directory: String?
    let startedAt: Date
    fileprivate(set) var endedAt: Date?
    fileprivate(set) var state: State = .running

    var isRunning: Bool { state == .running }

    /// One printable line (`StepText.visible`), or nil when there is no text.
    var displayCommand: String? { rawCommand.map(StepText.visible) }
    var displayDirectory: String? { directory.map(StepText.visible) }

    func duration(now: Date = Date()) -> TimeInterval {
        max(0, (endedAt ?? now).timeIntervalSince(startedAt))
    }

    fileprivate var textBytes: Int { (rawCommand?.utf8.count ?? 0) + (directory?.utf8.count ?? 0) }
}

/// Keeps `print`, string interpolation and `dump`-style logging from carrying the text.
extension CommandStep: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "CommandStep(id: \(id), state: \(state))" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["id": id, "state": state]) }
}

/// The steps of one terminal, oldest first. Not thread-safe: the pane uses it on main.
final class CommandStepLog {
    enum Change: Equatable {
        case started(id: Int)
        case ended(id: Int)
        /// Old steps were dropped to stay inside the limits.
        case trimmed
    }

    static let defaultMaximumSteps = 200
    static let defaultMaximumTextBytes = 256 * 1024

    private(set) var steps: [CommandStep] = []
    /// Called after every change, with the log already updated.
    var onChange: ((Change) -> Void)?

    private let maximumSteps: Int
    private let maximumTextBytes: Int
    /// The live shell's token; nil when no shell is running, so nothing is accepted.
    private var token: String?
    private var lastSequence = 0
    private var nextID = 1
    /// The running step's position is always last: a new start closes the one before.
    private var runningSequence: Int?

    init(maximumSteps: Int = defaultMaximumSteps, maximumTextBytes: Int = defaultMaximumTextBytes) {
        self.maximumSteps = max(1, maximumSteps)
        self.maximumTextBytes = maximumTextBytes
    }

    var runningStep: CommandStep? { steps.last.flatMap { $0.isRunning ? $0 : nil } }

    /// A new shell is about to start. Earlier steps stay; marks from any earlier shell
    /// stop being accepted.
    func beginShell(token: String, at date: Date = Date()) {
        endShell(at: date)
        self.token = token
        lastSequence = 0
    }

    /// The shell is gone: a running step is interrupted and no mark is accepted until
    /// the next `beginShell`.
    func endShell(at date: Date = Date()) {
        token = nil
        close(.interrupted, at: date)
    }

    /// Apply one parsed mark. Returns false, changing nothing, unless it carries the live
    /// shell's token AND is the next thing that shell could say: a start with a new, higher
    /// number, or the end of the command that is running now.
    @discardableResult
    func apply(_ mark: StepMark, at date: Date = Date()) -> Bool {
        guard mark.token == token else { return false }
        switch mark.kind {
        case .start(let start):
            guard mark.sequence > lastSequence else { return false }
            // No end mark for the previous command: the shell has moved on, so it is
            // over, but how it went is unknown.
            close(.endedWithoutCode, at: date)
            lastSequence = mark.sequence
            runningSequence = mark.sequence
            let step = CommandStep(
                id: nextID, rawCommand: start.command, isTruncated: start.isTruncated,
                isWithheld: start.isWithheld, directory: start.directory, startedAt: date)
            nextID += 1
            steps.append(step)
            onChange?(.started(id: step.id))
            trim()
        case .end(let code):
            guard mark.sequence == runningSequence else { return false }
            close(code.map { .ended(code: $0) } ?? .endedWithoutCode, at: date)
        }
        return true
    }

    /// The only way a step leaves `.running`, and it never goes back.
    private func close(_ state: CommandStep.State, at date: Date) {
        runningSequence = nil
        guard let index = steps.indices.last, steps[index].isRunning else { return }
        steps[index].state = state
        steps[index].endedAt = max(date, steps[index].startedAt)
        onChange?(.ended(id: steps[index].id))
    }

    /// Drop the oldest steps until both limits hold, always keeping the newest one.
    private func trim() {
        var bytes = steps.reduce(0) { $0 + $1.textBytes }
        var dropped = 0
        while steps.count - dropped > 1,
              steps.count - dropped > maximumSteps || bytes > maximumTextBytes {
            bytes -= steps[dropped].textBytes
            dropped += 1
        }
        guard dropped > 0 else { return }
        steps.removeFirst(dropped)
        onChange?(.trimmed)
    }
}
