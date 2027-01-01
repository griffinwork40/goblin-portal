//
//  PasteDecision.swift
//  Paste it, ask first, or hold it: one pure function, plus the words the dialog shows.
//
//  Foundation-only; compiled as shipped by `check-paste-hold.sh`.
//
//  THE RULE
//    · Text from outside Portal, going to a shell prompt, with a recognised shape → HOLD.
//      Portal offers to put it at the prompt as one line with no Return, or to cancel.
//    · Otherwise several lines or a very long paste → CONFIRM, for every program, as before.
//    · Otherwise → PASS, with nothing shown. No notice does NOT mean a command is fine.
//
//  tmux and ssh. tmux can be asked what its active pane is running, so an editor or agent
//  there is treated as one; with no recent answer Portal assumes a shell, because a needless
//  notice costs a click and a missed one could cost more. ssh cannot be asked, and most text
//  pasted there goes to a person's own server, so it gets no one-line notice. That is a gap.
//

import Foundation

enum PasteSource: Equatable { case portal, outside }

enum PasteTarget: Equatable {
    case shellPrompt, otherProgram

    /// - Parameter tmuxCommand: what tmux's active pane is running, or nil if not known.
    init(foreground: ForegroundKind?, tmuxCommand: String?) {
        switch foreground {
        case .shell, .knownShell: self = .shellPrompt
        case .tmuxClient:
            guard let tmuxCommand, !tmuxCommand.isEmpty else { self = .shellPrompt; return }
            let name = tmuxCommand.hasPrefix("-") ? String(tmuxCommand.dropFirst()) : tmuxCommand
            // The same list of shells the foreground reader uses.
            if case .knownShell = ForegroundProcess.kind(
                executableName: name, pid: 0, integratedShellPid: -1, clientTTY: nil) {
                self = .shellPrompt
            } else {
                self = .otherProgram
            }
        case .remote, .otherMultiplexer, .command: self = .otherProgram
        // Unreadable: assume a prompt. Held text is one line with no Return, so the cautious
        // answer does no harm if the guess is wrong.
        case nil: self = .shellPrompt
        }
    }
}

struct PasteDecision: Equatable {
    enum Action: Equatable { case pass, confirm, hold }
    var action: Action
    var facts: [PasteFact] = []
    /// Exactly what would be given to the terminal, or nil if Portal will not paste it.
    var insert: String?
    var notice: PasteNotice?
}

/// Everything the dialog says. Kept here so the gate can read the words.
struct PasteNotice: Equatable {
    var title: String
    var facts: [String] = []
    /// The pasted text with hidden characters spelled out.
    var shownText: String
    var explanation: String
    /// nil when the only choice is to cancel.
    var insertTitle: String?
    /// Whether Return may paste. Otherwise Return cancels, as Escape always does.
    var returnInserts = false
}

enum PastePolicy {
    static let cannotTell = "Portal can't tell you whether this is safe. Do you trust who sent it?"
    /// Enough to scroll through; past it the dialog says how much is not shown.
    static let shownLimit = 200_000

    static func decide(
        _ text: String, from source: PasteSource, to target: PasteTarget, bracketed: Bool
    ) -> PasteDecision {
        if source == .outside, target == .shellPrompt {
            let facts = PasteRiskPolicy.facts(text)
            if !facts.isEmpty { return hold(text, facts) }
        }
        let size = PasteGuardPolicy.evaluate(text)
        guard size.shouldConfirm else { return PasteDecision(action: .pass, insert: text) }
        return PasteDecision(action: .confirm, insert: text,
                             notice: confirmation(text, size, target, source, bracketed))
    }

    private static func hold(_ text: String, _ facts: [PasteFact]) -> PasteDecision {
        let prompt = PasteText.promptText(text)
        let insert = prompt.text.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
        var changes: [String] = []
        if insert != nil {
            if prompt.removedHidden { changes.append("Hidden and control characters will be left out.") }
            if prompt.joinedContinuations { changes.append("The lines will be joined into one.") }
            if prompt.replacedTabs { changes.append("Tabs will become spaces.") }
            if prompt.removedTrailingBreak { changes.append("The line break at the end will be left out.") }
            changes.append("It won't run unless you press Return at the prompt.\n\n" + keys("put it at the prompt"))
        } else if prompt.text == nil {
            changes.append("Portal won't paste this, because it has more than one line and a line could run "
                + "by itself. If you trust it, copy and paste one line at a time.")
        } else {
            changes.append("Portal won't paste this, because nothing is left once hidden characters are removed.")
        }
        return PasteDecision(
            action: .hold, facts: facts, insert: insert,
            notice: PasteNotice(
                title: "Not run yet. Read this before you paste it.",
                facts: facts.map(\.sentence), shownText: shown(text),
                explanation: cannotTell + "\n\n" + changes.joined(separator: " "),
                insertTitle: insert == nil ? nil : "Put at Prompt"))
    }

    private static func confirmation(
        _ text: String, _ size: PasteGuardPolicy.PasteResult, _ target: PasteTarget,
        _ source: PasteSource, _ bracketed: Bool
    ) -> PasteNotice {
        let hasBreaks = size.newlineCount > 0
        let endsInBreak = text.last?.isNewline ?? false
        let lines = size.newlineCount + (endsInBreak ? 0 : 1)
        var title = "Paste \(lines) lines?"
        if !hasBreaks { title = "Paste \(size.characterCount) characters?" }
        else if lines == 1 { title = "Paste 1 line that ends with a line break?" }

        var explanation: String
        if !hasBreaks {
            explanation = "This is a long paste. Check that it's what you meant to copy."
        } else if bracketed {
            explanation = "This terminal is set to receive pasted text as one block, so the lines should wait "
                + "for you to press Return."
        } else {
            explanation = "Each line break will act like pressing Return. At a prompt, commands will start "
                + "running as soon as you paste."
        }
        if source == .outside, target == .shellPrompt, text.unicodeScalars.count > PasteRiskPolicy.commandLimit {
            explanation += " Portal only looked at the first part of this text."
        }
        let returnInserts = bracketed || !hasBreaks
        if !returnInserts { explanation += "\n\n" + keys("paste") }
        return PasteNotice(title: title, shownText: shown(text), explanation: explanation,
                           insertTitle: "Paste", returnInserts: returnInserts)
    }

    /// Return cancels here, so a habitual Return cannot wave the text through. The other
    /// button needs its own key: Tab skips buttons unless a system setting is on.
    private static func keys(_ action: String) -> String {
        "Press Command-Return to \(action), or Return or Escape to cancel."
    }

    private static func shown(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard let end = scalars.index(scalars.startIndex, offsetBy: shownLimit, limitedBy: scalars.endIndex),
              end != scalars.endIndex else { return PasteText.visible(text) }
        let rest = scalars.distance(from: end, to: scalars.endIndex)
        return PasteText.visible(String(scalars[..<end])) + "\n\n[\(rest) more characters are not shown]"
    }
}
