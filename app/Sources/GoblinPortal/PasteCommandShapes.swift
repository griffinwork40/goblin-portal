//
//  PasteCommandShapes.swift
//  Reading one command's arguments: what it starts, and whether it runs what it is given.
//  Foundation-only; `PasteDownloads.swift` reads the download commands, and
//  `PasteRiskPolicy.swift` joins these answers into facts.
//
//  The distinctions here are what keep everyday commands quiet: `curl … | python3` runs the
//  download, `curl … | python3 -m json.tool` only formats it.
//

import Foundation

enum PasteCommandShapes {
    static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "fish", "tcsh", "csh"]
    static let downloaders: Set<String> = ["curl", "wget", "fetch", "nscurl"]

    static func isInterpreter(_ name: String) -> Bool {
        if shells.contains(name) { return true }
        // python3.12, perl5.34, ruby2.6
        let base = String(name.prefix { $0.isLetter })
        guard name.dropFirst(base.count).allSatisfy({ $0.isNumber || $0 == "." }) else { return false }
        return ["python", "perl", "ruby", "node", "osascript", "php"].contains(base)
    }

    /// Lowercased because the Mac's disk usually ignores case, so `CURL` runs curl.
    static func name(_ text: String) -> String {
        // The one variable that names a shell on every Mac. Others are out of scope.
        if text == "$SHELL" || text == "${SHELL}" { return "sh" }
        return (text.split(separator: "/").last.map(String.init) ?? text).lowercased()
    }

    // MARK: - Commands that only start another command

    private static let wrappers: [String: Set<String>] = [
        "sudo": ["-u", "-g", "-h", "-p", "-C", "-T", "-U", "-D", "-R", "--user", "--group", "--host", "--prompt",
                 "--close-from", "--command-timeout", "--other-user", "--chdir", "--chroot"],
        "doas": ["-u", "-C"], "env": ["-u", "-C", "-P", "--unset", "--chdir"], "nice": ["-n"], "timeout": ["-k", "-s"], "arch": ["-arch"],
        "xargs": ["-I", "-n", "-P", "-L", "-E", "-s", "-J", "-R"], "exec": ["-a"], "caffeinate": ["-t", "-w"],
        "nohup": [], "time": [], "command": [], "builtin": [], "noglob": [], "nocorrect": [],
        "if": [], "then": [], "elif": [], "else": [], "while": [], "until": [], "do": [], "!": [],
        // Copied along with the command from a web page's example prompt.
        "$": [], "%": [],
    ]

    /// The words left once `sudo`, `env A=b`, `then` and the like are removed.
    static func unwrap(_ words: [PasteWord]) -> (words: ArraySlice<PasteWord>, usesXargs: Bool) {
        var rest = words[...], xargs = false
        while let first = rest.first {
            if isAssignment(first.text) { rest = rest.dropFirst(); continue }
            let name = name(first.text)
            guard let takesValue = wrappers[name] else { break }
            if name == "xargs" { xargs = true }
            rest = rest.dropFirst()
            while let option = rest.first?.text, option.hasPrefix("-"), option.count > 1 {
                rest = rest.dropFirst()
                if takesValue.contains(option) { rest = rest.dropFirst() }
            }
            if name == "timeout" { rest = rest.dropFirst() }
        }
        return (rest, xargs)
    }

    static func isAssignment(_ text: String) -> Bool {
        guard let equals = text.firstIndex(of: "="), equals != text.startIndex else { return false }
        let name = text[..<equals]
        return !(name.first!.isNumber) && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    // MARK: - Interpreters

    struct Interpreter {
        /// Words holding code given on the command line (`-c`, `-e`).
        var code: [PasteWord] = []
        /// The file it runs, when it was given one.
        var script: PasteWord?
        /// True when it runs whatever is piped in.
        var runsInput: Bool
    }

    static func interpreter(_ name: String, _ args: ArraySlice<PasteWord>) -> Interpreter {
        let isShell = shells.contains(name)
        var result = Interpreter(runsInput: true)
        var rest = args
        while let word = rest.first {
            // `| bash # I am not a robot`: bash ignores the rest, so it still runs its input.
            if word.startsComment { return result }
            rest = rest.dropFirst()
            let text = word.text
            if text == "-" || text == "/dev/stdin" || text == "/dev/fd/0" { return result }
            guard text.hasPrefix("-") || (isShell && text.hasPrefix("+")) else {
                result.script = word; result.runsInput = false
                return result
            }
            if text == "--" { continue }
            if text.hasPrefix("--") {
                if ["--eval", "--print", "--command"].contains(text) {
                    if let code = rest.popFirst() { result.code.append(code) }
                    result.runsInput = false
                } else if ["--rcfile", "--init-file"].contains(text) { rest = rest.dropFirst() }
                continue
            }
            let flags = text.dropFirst()
            if isShell {
                if flags.contains("c") {
                    // `bash -c -- 'code'` and `bash -c -x 'code'` are both allowed.
                    while let next = rest.first?.text, next.hasPrefix("-") { rest = rest.dropFirst() }
                    if let code = rest.first { result.code.append(code) }
                    result.runsInput = false
                    return result
                }
                if flags.contains("s") { return result }
                if flags.hasSuffix("o") || flags.hasSuffix("O") { rest = rest.dropFirst() }
                continue
            }
            switch name.prefix(while: \.isLetter) {
            case "python":
                if flags.contains("m") { result.runsInput = false; return result }
                if flags.contains("c") {
                    result.code.append(rest.first ?? word); result.runsInput = false
                    return result
                }
                if flags.hasSuffix("W") || flags.hasSuffix("X") { rest = rest.dropFirst() }
            case "osascript" where flags == "l" || flags == "s":
                rest = rest.dropFirst()
            case "perl" where "MmI".contains(flags.first ?? " "), "ruby" where "rI".contains(flags.first ?? " "):
                break
            case "node" where flags == "r":
                rest = rest.dropFirst()
            default:
                let givesCode = flags.contains("e") || flags.contains("E")
                    || (name == "node" && flags.contains("p")) || (name == "php" && flags.contains("r"))
                if givesCode {
                    if let code = rest.popFirst() { result.code.append(code) }
                    result.runsInput = false
                }
            }
        }
        return result
    }

    /// True for commands that turn unreadable text back into something else.
    static func decodes(_ name: String, _ args: ArraySlice<PasteWord>) -> Bool {
        let flags = args.map(\.text).filter { $0.hasPrefix("-") }
        func short(_ letters: String) -> Bool {
            flags.contains { !$0.hasPrefix("--") && $0.contains(where: letters.contains) }
        }
        switch name {
        case "base64", "gbase64", "base32": return short("dD") || flags.contains("--decode")
        case "openssl": return flags.contains("-d") || flags.contains("-decrypt")
        case "xxd": return short("r")
        default: return false
        }
    }
}
