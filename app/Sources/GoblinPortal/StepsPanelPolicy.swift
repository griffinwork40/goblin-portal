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
    /// Any code but 0. One neutral shape: 127 or 146 alone does not prove what happened
    /// (CommandStepWording.swift), so the picture must not say more than the words.
    case ended = "number.circle"
    case interrupted = "minus.circle"
    case unknown = "questionmark.circle"

    init(_ state: CommandStep.State) {
        switch state {
        case .running: self = .running
        case .ended(0): self = .finished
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

    /// "Last step:", not "Last command:": bash reports nothing for a line that is only a
    /// subshell, so a newer command than the newest step may have run, or be running.
    /// `waiting` is `StepsPromptEvidence.isWaiting`; without it nothing is claimed.
    /// `shellClosed`: the pane is being kept after its shell exited.
    static func stateLine(last: CommandStep?, activity: StepActivity?, waiting: Bool, shellClosed: Bool,
                          mayHaveEnded: Bool = false, now: Date, home: String) -> StateLine {
        let next = shellClosed ? closed : waiting ? Self.waiting : nil
        guard let last else {
            return StateLine(shape: .nothingYet, headline: "No steps yet", details: [next].compactMap { $0 })
        }
        guard last.isRunning else {
            return StateLine(shape: StepShape(last.state),
                             headline: "Last step: " + lowercasingFirst(last.statusText),
                             details: [next].compactMap { $0 })
        }
        if mayHaveEnded {
            return StateLine(shape: .unknown, headline: doubtful, details: [
                "The shell is waiting for you to type, but it never said this command was over."])
        }
        let shape: StepShape
        switch activity {
        case .hiddenTyping: shape = .hiddenTyping
        case .quiet: shape = .quiet
        case .working, nil: shape = .running
        }
        let folder = last.directory.map { "in " + folderName($0, home: home) }
        return StateLine(shape: shape,
                         headline: "\(last.statusText) · \(duration(last.duration(now: now)))",
                         details: [activity?.text, folder].compactMap { $0 })
    }

    /// True at a continuation prompt too, which "Ready for a command" would not be.
    static let waiting = "The shell is waiting for you to type."
    static let closed = "The shell has closed."
    /// A step that claims to run while the shell's line editor reads: after `exec zsh` no
    /// end is ever reported (TerminalPane+Steps.swift), and a count would grow for good.
    static let doubtful = "May have ended"

    // MARK: - Rows

    /// Long enough for a real one-liner, short enough that one step cannot fill the list.
    static let maximumTitleCharacters = 240

    /// `whole` keeps everything that was recorded: for speech, where "…" says nothing.
    static func title(_ step: CommandStep, whole: Bool = false) -> String {
        guard let command = step.displayCommand else {
            return step.isWithheld ? "Command hidden" : "Command not recorded"
        }
        let shown = command.count > maximumTitleCharacters && !whole
            ? command.prefix(maximumTitleCharacters) + "…" : command[...]
        return step.isTruncated ? shown + " (cut short)" : String(shown)
    }

    /// "Finished · 41 s · in Downloads". A running step has no time here: the state line
    /// carries it, so rows never need redrawing just because a second passed.
    static func subtitle(_ step: CommandStep, mayHaveEnded: Bool = false, home: String) -> String {
        var parts = [mayHaveEnded ? doubtful : withoutFullStop(step.statusText)]
        if !step.isRunning { parts.append(duration(step.duration())) }
        if let directory = step.directory { parts.append("in " + folderName(directory, home: home)) }
        return parts.joined(separator: " · ")
    }

    /// "npm install, finished, 41 seconds, in Downloads"
    static func spokenName(_ step: CommandStep, mayHaveEnded: Bool = false, home: String) -> String {
        let status = mayHaveEnded ? doubtful : withoutFullStop(step.statusText)
        var parts = [title(step, whole: true), lowercasingFirst(status)]
        if !step.isRunning { parts.append(spokenDuration(step.duration())) }
        if let directory = step.directory { parts.append("in " + folderName(directory, home: home)) }
        return parts.joined(separator: ", ")
    }

    private static func lowercasingFirst(_ text: String) -> String {
        text.prefix(1).lowercased() + text.dropFirst()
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

    /// Both ends of a longer path are kept, so a warning cannot push the list away.
    static let maximumPathCharacters = 60

    /// The path with the home folder as `~`: two folders can share a last name.
    static func shortPath(_ path: String, home: String) -> String {
        if path == home { return "~" }
        let full = StepText.visible(path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path)
        guard full.count > maximumPathCharacters else { return full }
        let half = maximumPathCharacters / 2
        return full.prefix(half) + "…" + full.suffix(half)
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

    /// The prompt may hold half-typed text, which the panel cannot read back reliably.
    static let inserted = "Added at the cursor, not run. Check the whole line before pressing Return."

    static func copied(_ step: CommandStep) -> String {
        step.isTruncated ? "Copied the part that was kept. The end is missing." : "Copied"
    }

    // MARK: - Nothing recorded yet

    struct Setup: Equatable {
        var explanation: String
        /// Opens the shell's startup file, and the line to paste into it. Both nil for a
        /// shell without an integration script. The app runs neither.
        var openFile: String?
        var line: String?
    }

    static let openFileStep = "1. Copy this command and run it in the terminal. It opens your shell's settings file."
    static let lineStep = "2. Copy this line."
    static let pasteStep = "3. Paste it at the end of the file, save, and open a new tab."

    /// Until an authenticated mark arrives, "not set up" and "nothing run yet" look the
    /// same, so the text covers both. The command comes before the line because both are
    /// copied: the clipboard must hold the line when the file is open.
    ///
    /// The app starts LOGIN shells. A login bash reads only the first of ~/.bash_profile,
    /// ~/.bash_login and ~/.profile, so creating the first would switch off another one
    /// that is in use; the command opens whichever bash reads. The lines match the headers
    /// of the bundled scripts (asserted by the gate).
    static func setup(shell: String) -> Setup {
        let open: String, line: String
        switch shell {
        case "zsh":
            open = "touch ~/.zshrc; open -e ~/.zshrc"
            line = #"[[ -n "$GOBLIN_PORTAL_INTEGRATION" ]] && source "$GOBLIN_PORTAL_INTEGRATION""#
        case "bash":
            open = #"for f in ~/.bash_profile ~/.bash_login ~/.profile; do [ -r "$f" ] && break; done; touch "$f"; open -e "$f""#
            line = #"[[ -n "$GOBLIN_PORTAL_INTEGRATION_BASH" ]] && source "$GOBLIN_PORTAL_INTEGRATION_BASH""#
        case "fish":
            open = "mkdir -p ~/.config/fish; touch ~/.config/fish/config.fish; open -e ~/.config/fish/config.fish"
            line = "set -q GOBLIN_PORTAL_INTEGRATION_FISH; and source $GOBLIN_PORTAL_INTEGRATION_FISH"
        default:
            return Setup(explanation: "Steps work with zsh, bash and fish. This terminal is running "
                         + (shell.isEmpty ? "another shell." : StepText.visible(shell) + "."))
        }
        return Setup(explanation: "Run a command and it appears here. If it doesn't, Steps needs a one-time setup:",
                     openFile: open, line: line)
    }
}
