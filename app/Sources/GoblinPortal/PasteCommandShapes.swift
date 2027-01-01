//
//  PasteCommandShapes.swift
//  Reading one command's arguments: what it downloads and saves, and whether it runs what it
//  is given. Foundation-only; `PasteRiskPolicy.swift` joins these answers into facts.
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
        (text.split(separator: "/").last.map(String.init) ?? text).lowercased()
    }

    // MARK: - Commands that only start another command

    private static let wrappers: [String: Set<String>] = [
        "sudo": ["-u", "-g", "-h", "-p", "-C", "-T", "-U", "-D", "-R"], "doas": ["-u", "-C"],
        "env": ["-u", "-C", "-P"], "nice": ["-n"], "timeout": ["-k", "-s"], "arch": ["-arch"],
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

    // MARK: - Downloads

    struct Download {
        /// nil = the address could not be worked out.
        var addresses: [PasteAddress?] = []
        var files: [String] = []
    }

    private static let curlValueFlags = "oHdAexubcmTFKErwXyYzCPQtUD"
    private static let wgetValueFlags = "OoaeitTwQPUlARDIXB"
    private static let longValueOptions: Set<String> = [
        "output", "output-dir", "output-document", "header", "data", "data-raw", "data-binary",
        "data-urlencode", "json", "form", "user-agent", "referer", "user", "password", "cookie",
        "cookie-jar", "max-time", "connect-timeout", "retry", "retry-delay", "retry-max-time",
        "request", "method", "cacert", "capath", "cert", "key", "proto", "proto-redir",
        "proto-default", "tls-max", "ciphers", "tls13-ciphers", "max-redirs", "write-out", "range",
        "limit-rate", "interface", "timeout", "tries", "directory-prefix", "body-data", "post-data",
    ]
    /// Any of these can send the request somewhere other than the address shown.
    private static let redirecting: Set<String> = [
        "config", "proxy", "preproxy", "resolve", "connect-to", "socks5", "socks5-hostname", "socks4",
        "socks4a", "input-file", "base", "execute", "unix-socket", "doh-url",
    ]

    static func download(_ name: String, _ args: ArraySlice<PasteWord>) -> Download {
        let isWget = name == "wget", valueFlags = isWget ? wgetValueFlags : curlValueFlags
        var result = Download(), places: [String] = [], keepsName = false, toOutput = false, uncertain = false
        func save(_ file: String) { if file == "-" { toOutput = true } else { result.files.append(file) } }
        var rest = args
        while let word = rest.popFirst() {
            let text = word.text
            if text.hasPrefix("--") {
                let parts = text.dropFirst(2).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let option = parts.first.map(String.init) ?? ""
                var value = parts.count > 1 ? String(parts[1]) : nil
                if value == nil, option == "url" || longValueOptions.contains(option) || redirecting.contains(option) {
                    value = rest.popFirst()?.text
                }
                if option == "url", let value { places.append(value) }
                if redirecting.contains(option) { uncertain = true }
                if option == "remote-name" || option == "remote-name-all" { keepsName = true }
                if option == "output" || option == "output-document", let value { save(value) }
            } else if text.hasPrefix("-"), text.count > 1 {
                var flags = text.dropFirst()
                while let flag = flags.popFirst() {
                    if !isWget, flag == "O" { keepsName = true }
                    guard valueFlags.contains(flag) else { continue }
                    let value = flags.isEmpty ? rest.popFirst()?.text : String(flags)
                    if flag == (isWget ? "O" : "o"), let value { save(value) }
                    if (isWget ? "ieB" : "xK").contains(flag) { uncertain = true }
                    break
                }
            } else {
                places.append(text)
            }
        }
        result.addresses = places.map { PasteAddress($0) }
        if uncertain || places.isEmpty { result.addresses.append(nil) }
        if keepsName || (isWget && !toOutput && result.files.isEmpty) {
            for place in places {
                let path = place.prefix { $0 != "?" && $0 != "#" }
                if let last = path.split(separator: "/").last { result.files.append(String(last)) }
            }
        }
        return result
    }
}
