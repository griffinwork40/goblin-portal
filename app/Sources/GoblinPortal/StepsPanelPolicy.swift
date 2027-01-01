//
//  StepsPanelPolicy.swift
//  Every decision the Steps panel makes that is not drawing: what the state line and each
//  row say, whether a step may go back to the prompt, and what to paste into an rc file.
//
//  Foundation-only so `check-steps-panel-policy.sh` compiles the shipped rules. The state
//  words come from CommandStepWording.swift and StepActivityPolicy.swift; this file only
//  arranges them, so the panel and anything else that reads a step say the same thing.
//

import Foundation

/// The shape beside the words. Raw values are SF Symbol names. Every state has its own, so
/// nothing depends on colour; the panel draws them all in the text colour.
enum StepShape: String, CaseIterable {
    case nothingYet = "circle.dashed"
    case running = "play.circle"
    case hiddenTyping = "eye.slash"
    case quiet = "hourglass"
    case finished = "checkmark.circle"
    case ended = "exclamationmark.circle"
    case couldNotRun = "xmark.octagon"
    case paused = "pause.circle"
    case interrupted = "minus.circle"
    case unknown = "questionmark.circle"

    init(_ state: CommandStep.State) {
        switch state {
        case .running: self = .running
        case .ended(0): self = .finished
        case .ended(126), .ended(127): self = .couldNotRun
        case .ended(146): self = .paused
        case .ended: self = .ended
        case .endedWithoutCode: self = .unknown
        case .interrupted: self = .interrupted
        }
    }
}

enum StepsPanelPolicy {
    // MARK: - Order

    /// Newest first. The newest step is the one people look for, and at the top it sits
    /// under the state line that describes it and needs no scrolling to stay in view.
    static func rows(_ steps: [CommandStep]) -> [CommandStep] { steps.reversed() }

    // MARK: - State line

    struct StateLine: Equatable {
        var shape: StepShape
        var headline: String
        var details: [String]
    }

    /// `shellClosed`: the pane is being kept after its shell exited.
    static func stateLine(last: CommandStep?, activity: StepActivity?, shellClosed: Bool,
                          now: Date, home: String) -> StateLine {
        let next = shellClosed ? "The shell has closed." : "Ready. Type or paste in the terminal."
        guard let last else {
            // Without a step we cannot tell a prompt from a busy program, so no "Ready".
            return StateLine(shape: .nothingYet, headline: "No steps yet",
                             details: shellClosed ? [next] : [])
        }
        let folder = last.directory.map { "in " + folderName($0, home: home) }
        guard last.isRunning else {
            return StateLine(shape: StepShape(last.state), headline: last.statusText,
                             details: [next, folder.map { "Ran " + $0 }].compactMap { $0 })
        }
        let shape: StepShape
        switch activity {
        case .hiddenTyping: shape = .hiddenTyping
        case .quiet: shape = .quiet
        case .working, nil: shape = .running
        }
        return StateLine(shape: shape,
                         headline: "\(last.statusText) · \(duration(last.duration(now: now)))",
                         details: [activity?.text, folder].compactMap { $0 })
    }

    // MARK: - Rows

    /// Long enough for a real one-liner, short enough that one step cannot fill the list.
    static let maximumTitleCharacters = 240

    static func title(_ step: CommandStep) -> String {
        guard let command = step.displayCommand else {
            return step.isWithheld ? "Command hidden" : "Command not recorded"
        }
        let shown = command.count > maximumTitleCharacters
            ? command.prefix(maximumTitleCharacters) + "…" : command[...]
        return step.isTruncated ? shown + " (cut short)" : String(shown)
    }

    /// "Finished · 41 s · in Downloads". A running step has no time here: the state line
    /// carries it, so rows never need redrawing just because a second passed.
    static func subtitle(_ step: CommandStep, home: String) -> String {
        var parts = [withoutFullStop(step.statusText)]
        if !step.isRunning { parts.append(duration(step.duration())) }
        if let directory = step.directory { parts.append("in " + folderName(directory, home: home)) }
        return parts.joined(separator: " · ")
    }

    /// "npm install, finished, 41 seconds, in Downloads"
    static func spokenName(_ step: CommandStep, home: String) -> String {
        let status = withoutFullStop(step.statusText)
        var parts = [title(step), status.prefix(1).lowercased() + status.dropFirst()]
        if !step.isRunning { parts.append(spokenDuration(step.duration())) }
        if let directory = step.directory { parts.append("in " + folderName(directory, home: home)) }
        return parts.joined(separator: ", ")
    }

    private static func withoutFullStop(_ text: String) -> String {
        text.hasSuffix(".") ? String(text.dropLast()) : text
    }

    // MARK: - Time and place

    static func duration(_ interval: TimeInterval) -> String {
        let seconds = Int(interval)
        if seconds < 1 { return "under 1 s" }
        if seconds < 60 { return "\(seconds) s" }
        if seconds < 3600 { return "\(seconds / 60) min \(seconds % 60) s" }
        return "\(seconds / 3600) h \(seconds % 3600 / 60) min"
    }

    static func spokenDuration(_ interval: TimeInterval) -> String {
        func count(_ n: Int, _ unit: String) -> String { "\(n) \(unit)\(n == 1 ? "" : "s")" }
        let seconds = Int(interval)
        if seconds < 1 { return "under 1 second" }
        if seconds < 60 { return count(seconds, "second") }
        if seconds < 3600 { return count(seconds / 60, "minute") + " " + count(seconds % 60, "second") }
        return count(seconds / 3600, "hour") + " " + count(seconds % 3600 / 60, "minute")
    }

    static func folderName(_ path: String, home: String) -> String {
        if samePlace(path, home) { return "your home folder" }
        let name = (path as NSString).lastPathComponent
        return StepText.visible(name.isEmpty ? path : name)
    }

    /// The whole path with the home folder as `~`: two folders can share a last name.
    static func shortPath(_ path: String, home: String) -> String {
        if path == home { return "~" }
        return StepText.visible(path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path)
    }

    /// The shell reports `$PWD` and the kernel a resolved path (`/tmp`, `/private/tmp`).
    static func samePlace(_ a: String, _ b: String) -> Bool {
        func resolved(_ path: String) -> String {
            URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath().path
        }
        return a == b || resolved(a) == resolved(b)
    }

    /// Said instead of changing folder: the same command can mean something else there.
    static func folderWarning(_ step: CommandStep, current: String?, home: String) -> String? {
        guard let ran = step.directory, let current, !samePlace(ran, current) else { return nil }
        return "This ran in \(shortPath(ran, home: home)). "
            + "The terminal is now in \(shortPath(current, home: home))."
    }

    // MARK: - Back to the prompt

    enum PromptText: Equatable {
        case allowed(String)
        case refused(String)
    }

    /// The step's text if it can sit at a prompt unrun and unchanged, or why it cannot.
    /// A newline would run the first line; Tab and other control characters are editing
    /// keys; characters nobody can see would put something at the prompt that reads
    /// differently from what it does.
    static func promptText(_ step: CommandStep) -> PromptText {
        guard let text = step.rawCommand else {
            return .refused(step.isWithheld
                ? "The shell was told not to record this command, so its text isn't here."
                : "This command's text wasn't recorded.")
        }
        if step.isTruncated {
            return .refused("This command was too long to keep whole, so it can't go back to the prompt.")
        }
        let scalars = text.unicodeScalars
        if scalars.contains(where: { CharacterSet.newlines.contains($0) }) {
            return .refused("This command has more than one line, and a line could run on its own.")
        }
        if scalars.contains(where: { $0.properties.generalCategory == .control })
            || StepText.visible(text) != text {
            return .refused("This command has characters you can't see, so it can't go back to the prompt.")
        }
        return .allowed(text)
    }

    /// The bytes for a prompt. Never ends with Return. In bracketed paste mode the shell
    /// takes the text literally; typed, a fish abbreviation or a zsh key binding could
    /// change it. `promptText` refuses ESC, so the text cannot close the bracket itself.
    static func promptBytes(_ text: String, bracketedPaste: Bool) -> String {
        bracketedPaste ? "\u{1B}[200~" + text + "\u{1B}[201~" : text
    }

    static let inserted = "At the prompt, not run yet. Press Return there to run it."
    static let busy = "Something is running in the terminal. Wait until it's ready for a new command."

    static func copied(_ step: CommandStep) -> String {
        step.isTruncated ? "Copied the part that was kept. The end is missing." : "Copied"
    }

    // MARK: - Nothing recorded yet

    struct Setup: Equatable {
        var explanation: String
        /// The exact line to add, or nil for a shell without an integration script.
        var line: String?
    }

    /// Until an authenticated mark arrives, "not set up" and "nothing run yet" look the
    /// same, so the text covers both. The app starts LOGIN shells, and a login bash reads
    /// ~/.bash_profile, not ~/.bashrc. The lines match the headers of the bundled scripts
    /// (asserted by the gate).
    static func setup(shell: String) -> Setup {
        let file: String, line: String
        switch shell {
        case "zsh":
            file = "~/.zshrc"
            line = #"[[ -n "$GOBLIN_PORTAL_INTEGRATION" ]] && source "$GOBLIN_PORTAL_INTEGRATION""#
        case "bash":
            file = "~/.bash_profile (or ~/.profile, if that's the one you have)"
            line = #"[[ -n "$GOBLIN_PORTAL_INTEGRATION_BASH" ]] && source "$GOBLIN_PORTAL_INTEGRATION_BASH""#
        case "fish":
            file = "~/.config/fish/config.fish"
            line = "set -q GOBLIN_PORTAL_INTEGRATION_FISH; and source $GOBLIN_PORTAL_INTEGRATION_FISH"
        default:
            return Setup(explanation: "Steps work with zsh, bash and fish. This terminal is running "
                         + (shell.isEmpty ? "another shell." : StepText.visible(shell) + "."), line: nil)
        }
        return Setup(explanation: "Each command you run will show up here. If one just ran and didn't, "
                     + "Steps isn't set up yet: add this as the last line of \(file), then open a new tab.",
                     line: line)
    }
}
