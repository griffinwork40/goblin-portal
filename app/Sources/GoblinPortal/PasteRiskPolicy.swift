//
//  PasteRiskPolicy.swift
//  What can be said, as plain facts, about a command someone is about to paste.
//
//  WHY. "ClickFix" scams show a web page that asks the reader to paste one line into a
//  terminal. That line usually downloads something and runs it at once, or hides what it does
//  in encoded text or invisible characters. This file recognises those few shapes.
//
//  FACTS, NOT VERDICTS. It never answers "dangerous" or "fine". Plenty of well-known
//  installers are `curl … | sh`, and an empty list means only that none of these shapes was
//  seen. A determined author can avoid every one of them: building a command from variables,
//  an alias, an archive that is unpacked and then run, or a program Portal doesn't know.
//  Nothing in the app may present an empty list as good news.
//
//  Foundation-only; compiled as shipped by `check-paste-hold.sh`. One pass per level of
//  nested code, a fixed number of levels, a fixed amount of text. No network, no logging.
//

import Foundation

enum PasteFact: Hashable {
    case downloads(from: PasteAddress)
    case downloadsFromUnknown
    case downloadsFromMore
    case nameBeforeAt(realHost: String)
    case runsDownload
    case runsDecoded
    case appleScriptRunsCommands
    case appleScriptAsksPassword
    case hidden(Int), reordering(Int), escapes(Int), controls(Int), returns(Int)
    case farRight(Int)
    case tooNested

    /// About the characters in the text, not about what a command does.
    var isAboutCharacters: Bool {
        switch self {
        case .hidden, .reordering, .escapes, .controls, .returns, .farRight: return true
        default: return false
        }
    }

    var sentence: String {
        func count(_ n: Int, _ one: String, _ many: String) -> String { n == 1 ? "1 \(one)" : "\(n) \(many)" }
        switch self {
        case .downloads(let address): return "Downloads a file from \(address.description)"
        case .downloadsFromUnknown: return "Downloads a file, but Portal can't tell where from"
        case .downloadsFromMore: return "Downloads from more sites that are not listed here"
        case .nameBeforeAt(let host): return "The name before the @ is not the site. The site is \(host)"
        case .runsDownload: return "Runs what it downloads straight away, before you can read it"
        case .runsDecoded: return "Unscrambles hidden text and runs it, so you can't read what it does"
        case .appleScriptRunsCommands: return "Uses AppleScript to run another command"
        case .appleScriptAsksPassword: return "Uses AppleScript to ask for a password"
        case .hidden(let n): return "Contains \(count(n, "invisible character", "invisible characters"))"
        case .reordering(let n):
            return "Contains \(count(n, "character", "characters")) that can show text in a different order"
        case .escapes(let n): return "Contains \(count(n, "terminal control code", "terminal control codes"))"
        case .controls(let n): return "Contains \(count(n, "control character", "control characters"))"
        case .returns(let n):
            return "Contains \(count(n, "hidden Return", "hidden Returns")), which can run a command or cover up text"
        case .farRight(let n): return "Has \(n) spaces in a row, which can push the rest out of view"
        case .tooNested: return "Is too complicated for Portal to read in full"
        }
    }
}

enum PasteRiskPolicy {
    /// Commands past this many characters are not read. The dialog says so.
    static let commandLimit = 65_536
    private static let maximumSites = 3

    static func facts(_ text: String) -> [PasteFact] {
        var reader = PasteFlowReader()
        // Hidden characters are removed first: `cu<zero-width>rl` must not hide the shape.
        let cleaned = PasteText.withoutHidden(String(text.unicodeScalars.prefix(commandLimit)))
        reader.read(cleaned)

        var facts: [PasteFact] = []
        let sites = reader.ran.addresses
        for address in sites.prefix(maximumSites) {
            facts.append(.downloads(from: address))
            if address.hasNameBeforeAt { facts.append(.nameBeforeAt(realHost: address.host)) }
        }
        if sites.count > maximumSites { facts.append(.downloadsFromMore) }
        if reader.ran.unknownAddress { facts.append(.downloadsFromUnknown) }
        if reader.ran.isDownload { facts.append(.runsDownload) }
        if reader.ran.decoded { facts.append(.runsDecoded) }
        if reader.usesAppleScript {
            let script = (cleaned + " " + reader.appleScript).lowercased()
            func says(_ phrase: String) -> Bool { script.contains(phrase) }
            if says("do shell script") || says("doshellscript") { facts.append(.appleScriptRunsCommands) }
            if says("hidden answer") || says("hiddenanswer") || says("administrator privileges")
                || says("administratorprivileges")
                || ((says("display dialog") || says("displaydialog")) && says("password")) {
                facts.append(.appleScriptAsksPassword)
            }
        }
        if reader.gaveUp { facts.append(.tooNested) }

        let seen = PasteText.inspect(text)
        if seen.hidden > 0 { facts.append(.hidden(seen.hidden)) }
        if seen.reordering > 0 { facts.append(.reordering(seen.reordering)) }
        if seen.escapes > 0 { facts.append(.escapes(seen.escapes)) }
        if seen.controls > 0 { facts.append(.controls(seen.controls)) }
        if seen.returns > 0 { facts.append(.returns(seen.returns)) }
        if seen.longestGap >= PasteText.longGap { facts.append(.farRight(seen.longestGap)) }
        return facts
    }
}

/// Where some text came from, as it moves between commands.
struct PasteFlow {
    var addresses: [PasteAddress] = []
    var unknownAddress = false
    var decoded = false
    var isDownload: Bool { unknownAddress || !addresses.isEmpty }
    var isEmpty: Bool { !isDownload && !decoded }

    mutating func add(_ other: PasteFlow) {
        // Capped so a paste full of addresses stays cheap; the dialog lists three.
        for address in other.addresses where addresses.count < 8 && !addresses.contains(address) {
            addresses.append(address)
        }
        unknownAddress = unknownAddress || other.unknownAddress
        decoded = decoded || other.decoded
    }
}

/// Follows downloaded or decoded text through pipes, substitutions, files and variables, and
/// records it when something runs it.
struct PasteFlowReader {
    private(set) var ran = PasteFlow()
    private(set) var usesAppleScript = false
    private(set) var appleScript = ""
    private(set) var gaveUp = false
    private var files: [String: PasteFlow] = [:]
    private var variables: [String: PasteFlow] = [:]
    private var level = 0
    /// A download command may be sent through another computer, so its address proves nothing.
    private var rerouted = false
    /// Nested code is read again at each level. This bounds the total, whatever the nesting.
    private var budget = 8 * PasteRiskPolicy.commandLimit

    @discardableResult
    mutating func read(_ text: String, input: PasteFlow = PasteFlow(), ignoringQuotes: Bool = false) -> PasteFlow {
        budget -= text.unicodeScalars.count
        guard level < 5, budget >= 0 else { gaveUp = true; return PasteFlow() }
        level += 1
        defer { level -= 1 }
        var parser = PasteCommandParser(text, ignoringQuotes: ignoringQuotes)
        let pipelines = parser.parse()
        if parser.gaveUp { gaveUp = true }
        return follow(pipelines, input)
    }

    private mutating func follow(_ pipelines: [PastePipeline], _ input: PasteFlow) -> PasteFlow {
        var output = PasteFlow()
        for pipeline in pipelines {
            var flow = input
            for command in pipeline { flow = follow(command, flow) }
            output.add(flow)
        }
        return output
    }

    /// What ends up inside a word: substitutions and variables.
    private mutating func contents(_ word: PasteWord) -> PasteFlow {
        var flow = PasteFlow()
        for inner in word.substitutions { flow.add(follow(inner, PasteFlow())) }
        if !variables.isEmpty, word.text.contains("$") {
            for (name, value) in variables
            where word.text.contains("$\(name)") || word.text.contains("${\(name)") { flow.add(value) }
        }
        return flow
    }

    /// What is in the file a word names.
    private mutating func fileContents(_ word: PasteWord) -> PasteFlow {
        var flow = PasteFlow()
        for inner in word.inputs { flow.add(follow(inner, PasteFlow())) }
        if let saved = files[Self.path(word.text)] { flow.add(saved) }
        return flow
    }

    private static func path(_ text: String) -> String {
        text.hasPrefix("./") ? String(text.dropFirst(2)) : text
    }

    private mutating func save(_ flow: PasteFlow, to name: String) {
        guard !flow.isEmpty, files.count < 64 else { return }
        files[Self.path(name), default: PasteFlow()].add(flow)
    }

    private mutating func follow(_ command: PasteCommand, _ piped: PasteFlow) -> PasteFlow {
        var input = piped
        for word in command.readsFrom { input.add(fileContents(word)) }
        for word in command.hereText { input.add(contents(word)) }

        let (words, usesXargs) = PasteCommandShapes.unwrap(command.words)
        // Each word is followed exactly once. Twice per level would double with every level.
        var texts: [PasteFlow] = []
        for word in command.words {
            let value = contents(word), name = String(word.text.prefix { $0 != "=" })
            texts.append(value)
            if PasteCommandShapes.reroutes(name, set: name != word.text) { rerouted = true }
            if !value.isEmpty, variables.count < 16, PasteCommandShapes.isAssignment(word.text) {
                variables[name] = value
            }
        }
        for body in command.hereBodies {
            // Read as commands whatever receives it, which can over-report.
            read(body.text)
            if body.expands, body.text.contains("$(") || body.text.contains("`") {
                read(body.text, ignoringQuotes: true)
            }
        }
        var output = PasteFlow()
        for group in command.groups { output.add(follow(group, input)) }

        if let first = words.first {
            let args = words.dropFirst(), name = PasteCommandShapes.name(first.text)
            // `$(curl …)` alone runs what comes back; `./file` runs the file.
            ran.add(texts[words.startIndex])
            ran.add(fileContents(first))
            // Everything inside the arguments is visited once here, which also finds a
            // download that is run inside a substitution.
            let held = args.indices.map { (word: args[$0], text: texts[$0], file: fileContents(args[$0])) }
            func sum(_ pick: (PasteWord) -> Bool, _ part: (PasteFlow, PasteFlow) -> PasteFlow) -> PasteFlow {
                held.reduce(into: PasteFlow()) { if pick($1.word) { $0.add(part($1.text, $1.file)) } }
            }

            if name == "eval" {
                ran.add(sum({ _ in true }, { text, _ in text }))
                read(args.map(\.text).joined(separator: " "), input: input)
            } else if name == "source" || name == "." {
                ran.add(held.first?.file ?? PasteFlow())
                if args.first?.text == "/dev/stdin" { ran.add(input) }
            } else if PasteCommandShapes.isInterpreter(name) {
                let call = PasteCommandShapes.interpreter(name, args)
                if name == "osascript" {
                    usesAppleScript = true
                    appleScript += call.code.map(\.text).joined(separator: " ") + " "
                }
                // `| xargs sh -c` gets its code from the pipe.
                let codeFromXargs = usesXargs && call.script == nil && PasteCommandShapes.shells.contains(name)
                if call.runsInput || codeFromXargs || (usesXargs && !call.code.isEmpty) { ran.add(input) }
                let code = Set(call.code.map(\.text)), script = call.script?.text
                ran.add(sum({ code.contains($0.text) }, { text, _ in text }))
                if script != nil { ran.add(sum({ $0.text == script }, { _, file in file })) }
                if PasteCommandShapes.shells.contains(name) {
                    for word in call.code { output.add(read(word.text, input: input)) }
                }
            } else if PasteCommandShapes.downloaders.contains(name) {
                let download = PasteCommandShapes.download(name, args, rerouted: rerouted || usesXargs)
                var flow = PasteFlow()
                for address in download.addresses {
                    if let address { flow.add(PasteFlow(addresses: [address])) } else { flow.unknownAddress = true }
                }
                for file in download.files { save(flow, to: file) }
                output.add(flow)
            } else {
                // Anything else is assumed to pass along what it was given (`tee`, `jq`, `sed`).
                output.add(input)
                output.add(sum({ _ in true }, { text, file in var all = text; all.add(file); return all }))
                if PasteCommandShapes.decodes(name, args) { output.decoded = true }
                if name == "tee" { for word in args { save(output, to: word.text) } }
            }
            for word in args { for inner in word.outputs { _ = follow(inner, output) } }
        } else if command.groups.isEmpty {
            output.add(input)
        }
        for word in command.savesTo {
            save(output, to: word.text)
            for inner in word.outputs { _ = follow(inner, output) }
        }
        return output
    }
}
