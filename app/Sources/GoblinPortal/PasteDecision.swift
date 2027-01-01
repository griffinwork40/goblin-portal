//
//  PasteDecision.swift
//  Paste it, ask first, or hold it: one pure function, plus the words the dialog shows.
//
//  Foundation-only; compiled as shipped by `check-paste-hold.sh`.
//
//  THE RULE, for text from outside Portal going to a shell prompt
//    · A recognised command shape, or one line with hidden characters → HOLD. One line goes to
//      the prompt with no Return. Several lines are shown with the same facts and sent only if
//      the person chooses it.
//    · Several lines with hidden characters → CONFIRM, with those characters named.
//    · Whatever is sent has no hidden or control characters. Tabs become spaces unless the
//      text arrives as one block. They are replaced without asking, because a pasted tab never
//      means "complete this name" and a space does the same job between words.
//  Everything else: several lines or a very long paste → CONFIRM, for every program.
//  Otherwise → PASS, with nothing shown. No notice does NOT mean a command is fine.
//
//  tmux and ssh. tmux can be asked what its active pane is running, so an editor or agent
//  there is treated as one; with no recent answer Portal assumes a shell, because a needless
//  notice costs a click and a missed one could cost more. ssh cannot be asked, and most text
//  pasted there goes to a person's own server, so it gets no one-line notice. That is a gap.
//  In both, the one-block setting Portal sees belongs to the program in between, not to the
//  shell inside (bash 3.2 in tmux ran a "one block" paste at once), so it proves nothing.
//

import Foundation

enum PasteSource: Equatable { case portal, outside }

struct PasteTarget: Equatable {
    var isShell: Bool
    /// Whether the one-block setting Portal sees was made by the program that gets the text.
    var ownsMode = true

    static let shellPrompt = PasteTarget(isShell: true)
    static let otherProgram = PasteTarget(isShell: false)

    private init(isShell: Bool, ownsMode: Bool = true) { self.isShell = isShell; self.ownsMode = ownsMode }

    /// - Parameter tmuxCommand: what tmux's active pane is running, or nil if not known.
    init(foreground: ForegroundKind?, tmuxCommand: String?) {
        switch foreground {
        case .shell, .knownShell: self = .shellPrompt
        case .tmuxClient:
            guard let tmuxCommand, !tmuxCommand.isEmpty else { self.init(isShell: true, ownsMode: false); return }
            let name = tmuxCommand.hasPrefix("-") ? String(tmuxCommand.dropFirst()) : tmuxCommand
            // The same list of shells the foreground reader uses.
            if case .knownShell = ForegroundProcess.kind(
                executableName: name, pid: 0, integratedShellPid: -1, clientTTY: nil) {
                self.init(isShell: true, ownsMode: false)
            } else {
                self.init(isShell: false, ownsMode: false)
            }
        case .remote, .otherMultiplexer: self.init(isShell: false, ownsMode: false)
        case .command: self = .otherProgram
        // Unreadable: assume a prompt, and nothing about its settings.
        case nil: self.init(isShell: true, ownsMode: false)
        }
    }
}

/// What the program will do with line breaks inside a paste.
enum PasteDelivery {
    case oneBlock, lineByLine, unknown

    init(_ target: PasteTarget, bracketed: Bool) {
        self = !target.ownsMode ? .unknown : bracketed ? .oneBlock : .lineByLine
    }

    var sentence: String {
        switch self {
        case .oneBlock:
            return "Portal will send this as one block. Most shells hold a block until you press Return."
        case .lineByLine:
            return "Each line break will act like pressing Return. At a prompt, commands will start running as "
                + "soon as you paste."
        case .unknown:
            return "Portal can't tell how the program in front treats line breaks. Commands may start running as "
                + "soon as you paste."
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
    static let cannotTell = "Portal can't tell you whether this is safe."
    static let onlyFirstPart = "This text is long. Portal only looked for commands in the first part of it."
    /// Enough to scroll through; past it the dialog says how much is not shown.
    static let shownLimit = 200_000

    /// Shown instead of pasting when the terminal is no longer the one the person was asked about.
    static let changed = PasteNotice(
        title: "Nothing was pasted.", shownText: "",
        explanation: "The terminal changed while the question was open. If you still want to, paste again.")

    static func decide(
        _ text: String, from source: PasteSource, to target: PasteTarget, bracketed: Bool
    ) -> PasteDecision {
        let delivery = PasteDelivery(target, bracketed: bracketed)
        let size = PasteGuardPolicy.evaluate(text)
        guard source == .outside, target.isShell else {
            guard size.shouldConfirm else { return PasteDecision(action: .pass, insert: text) }
            return PasteDecision(action: .confirm, insert: text, notice: confirmation(text, size, delivery))
        }
        let facts = PasteRiskPolicy.facts(text)
        if !facts.isEmpty {
            let cleaned = PasteText.clean(text, keepingTabs: false)
            let prompt = PasteText.promptText(cleaned.scalars).prompt
            if let line = prompt.text { return holdLine(text, facts, cleaned, prompt, line) }
            if !facts.allSatisfy(\.isAboutCharacters) { return holdLines(text, facts, delivery) }
        }
        let cleaned = PasteText.clean(text, keepingTabs: delivery == .oneBlock)
        let insert = PasteText.string(cleaned.scalars)
        guard size.shouldConfirm || !facts.isEmpty else { return PasteDecision(action: .pass, insert: insert) }
        return PasteDecision(
            action: .confirm, facts: facts, insert: insert,
            notice: confirmation(text, size, delivery, facts, changes(cleaned) + tooLong(text)))
    }

    private static func changes(_ cleaned: PasteText.Cleaned) -> [String] {
        var all: [String] = []
        // "Listed above" is exact: the count and the removal use the same test.
        if cleaned.removedHidden { all.append("The hidden and control characters listed above will be left out.") }
        if cleaned.replacedBreaks { all.append("Unusual line breaks will become spaces.") }
        if cleaned.replacedTabs { all.append("Tabs will become spaces.") }
        return all
    }

    private static func tooLong(_ text: String) -> [String] {
        text.unicodeScalars.count > PasteRiskPolicy.commandLimit ? [onlyFirstPart] : []
    }

    private static func holdLine(
        _ text: String, _ facts: [PasteFact], _ cleaned: PasteText.Cleaned, _ prompt: PasteText.Prompt, _ line: String
    ) -> PasteDecision {
        let insert = line.allSatisfy(\.isWhitespace) ? nil : line
        var says = changes(cleaned)
        if prompt.joinedContinuations { says.append("The lines will be joined into one.") }
        if prompt.removedTrailingBreak { says.append("The line break at the end will be left out.") }
        if insert == nil { says = ["Portal won't paste this, because nothing is left once hidden characters are removed."] }
        says += tooLong(text)
        if insert != nil { says.append("Portal won't press Return.\n\n" + keys("put it at the prompt")) }
        return held(text, facts, insert, says, button: "Put at Prompt")
    }

    /// Several lines with a risky shape. Refusing them, or advising one line at a time, would
    /// only teach people to dodge the notice, so they see the facts and choose.
    private static func holdLines(
        _ text: String, _ facts: [PasteFact], _ delivery: PasteDelivery
    ) -> PasteDecision {
        let cleaned = PasteText.clean(text, keepingTabs: delivery == .oneBlock)
        let (prompt, insert) = PasteText.promptText(cleaned.scalars)
        var says = changes(cleaned)
        if prompt.removedTrailingBreak { says.append("The line break at the end will be left out.") }
        says += tooLong(text) + [delivery.sentence + "\n\n" + keys("paste")]
        return held(text, facts, insert, says, button: "Paste")
    }

    private static func held(
        _ text: String, _ facts: [PasteFact], _ insert: String?, _ says: [String], button: String
    ) -> PasteDecision {
        PasteDecision(
            action: .hold, facts: facts, insert: insert,
            notice: PasteNotice(
                title: "Not run yet. Read this before you paste it.",
                facts: facts.map(\.sentence), shownText: shown(text),
                explanation: cannotTell + "\n\n" + says.joined(separator: " "),
                insertTitle: insert == nil ? nil : button))
    }

    private static func confirmation(
        _ text: String, _ size: PasteGuardPolicy.PasteResult, _ delivery: PasteDelivery,
        _ facts: [PasteFact] = [], _ says: [String] = []
    ) -> PasteNotice {
        let hasBreaks = size.newlineCount > 0
        let lines = size.newlineCount + ((text.last?.isNewline ?? false) ? 0 : 1)
        var title = "Paste \(lines) lines?"
        if !hasBreaks { title = "Paste \(size.characterCount) characters?" }
        else if lines == 1 { title = "Paste 1 line that ends with a line break?" }

        let first = hasBreaks ? delivery.sentence : "This is a long paste. Check that it's what you meant to copy."
        var explanation = (says + [first]).joined(separator: " ")
        if !facts.isEmpty { explanation = cannotTell + "\n\n" + explanation }
        let returnInserts = facts.isEmpty && (!hasBreaks || delivery == .oneBlock)
        if !returnInserts { explanation += "\n\n" + keys("paste") }
        return PasteNotice(title: title, facts: facts.map(\.sentence), shownText: shown(text),
                           explanation: explanation, insertTitle: "Paste", returnInserts: returnInserts)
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
