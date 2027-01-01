//
//  StepMark.swift
//  The authenticated half of OSC 133: the per-launch token, and the parser for marks
//  that carry it. Foundation-only so `check-command-steps.sh` compiles it alone.
//
//  WHY. Plain OSC 133 is forgeable: any bytes that reach the terminal can spell
//  `ESC ] 133 ; D ; 0`. That is tolerable for a tab dot and not for a record that says
//  "Finished". So each shell launch gets a random token in GOBLIN_PORTAL_STEP_TOKEN; the
//  integration script moves it to an unexported variable, unsets the env variable, and
//  puts it on its marks. Marks without it still drive tab dots (ShellIntegration.swift)
//  and never reach the step log.
//
//  WIRE FORMAT. Fields after the standard ones, `;`-separated `key=value`:
//    133;C;gpt=<token>;gpn=<n>;gpd=<dir>[;gpc=<command>[;gpx=1]|;gph=1]
//    133;D;<exit code>;gpt=<token>;gpn=<n>
//  gpn counts commands within one launch. gpd and gpc are percent-encoded; gpc may leave
//  printable ASCII other than '%' and ';' as it is. gpx: the text was cut. gph: the shell
//  was told not to record this line, or that cannot be ruled out, so the text was not sent.
//  An empty exit code means the shell could not tell (fish, after Control-Z or fg).
//  `GC`/`GD` are the same marks from fish 4, whose own C/D are native and carry no token.
//
//  THREAT MODEL. This defends against forged terminal OUTPUT: a file you `cat`, a log, an
//  ssh host. Such output does not know the token, and replaying an old genuine mark fails
//  because its number has been used. It does NOT defend against a program running as you:
//    - Anything started by the rc file BEFORE the install line inherits the token. With no
//      install line, every program does (and no genuine step is ever recorded).
//    - The kernel keeps a process's launch environment. On macOS `ps -E` showed the token
//      of a Homebrew fish after it was unset; it did not for /bin/zsh or /bin/bash (both
//      observed 2027-01-01 by another process of the same user).
//    - Code the shell itself runs (a sourced file, a plugin, `eval`) can read the variable.
//    - Listing variables PRINTS it: `set` in bash and fish, `typeset -m '_gp*'` in zsh
//      (plain `set` and `typeset -p` there do not). It is then in the scrollback and in
//      anything that copied it, and whoever reads it can forge this pane's steps until the
//      shell is restarted. It opens nothing else. `set -x` and fish_trace do not print it.
//    - A recorder wrapped around the whole session sees every mark.
//

import Foundation

struct StepMark: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case start(StepStart)
        /// nil when the mark carried no usable code.
        case end(code: Int?)
    }

    let token: String
    /// 1, 2, 3… within one shell launch.
    let sequence: Int
    let kind: Kind

    static let environmentVariable = "GOBLIN_PORTAL_STEP_TOKEN"

    /// Largest payload looked at. The scripts cap the text at 2048 bytes (bash: 1024;
    /// fish: 2048 characters, so at most 8192 bytes), three bytes each once encoded, plus a path.
    static let maximumPayloadBytes = 32 * 1024

    /// 128 random bits as hex. `SystemRandomNumberGenerator` is documented as
    /// cryptographically secure on Apple platforms.
    static func makeToken() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<2).map { _ in
            let hex = String(generator.next() as UInt64, radix: 16)
            return String(repeating: "0", count: 16 - hex.count) + hex
        }.joined()
    }

    /// Parse an OSC 133 payload, or nil when it is not a well-formed step mark. This
    /// checks shape only; whether the token is the right one is `CommandStepLog`'s call.
    static func parse(_ payload: ArraySlice<UInt8>) -> StepMark? {
        guard payload.count <= maximumPayloadBytes,
              let text = String(bytes: payload, encoding: .utf8) else { return nil }
        let parts = text.split(separator: ";", omittingEmptySubsequences: false)
        let isStart: Bool
        switch parts.first {
        case "C", "GC": isStart = true
        case "D", "GD": isStart = false
        default: return nil
        }
        var fields: [Substring: Substring] = [:]
        for part in parts.dropFirst() {
            guard let equals = part.firstIndex(of: "=") else { continue }
            // A repeated field is not something our scripts write.
            guard fields.updateValue(part[part.index(after: equals)...], forKey: part[..<equals]) == nil
            else { return nil }
        }
        guard let token = fields["gpt"], !token.isEmpty,
              let sequence = fields["gpn"].flatMap({ Int($0) }), sequence > 0 else { return nil }
        guard isStart else {
            let code = parts.count > 1 ? Int(parts[1]) : nil
            return StepMark(token: String(token), sequence: sequence,
                            kind: .end(code: code.flatMap { (0...255).contains($0) ? $0 : nil }))
        }
        let truncated = fields["gpx"] == "1"
        var command = fields["gpc"].flatMap { decode($0) }
        if truncated, let cut = command {
            // A byte cut can split a character; drop the broken tail, not the text.
            command = String(cut.reversed().drop(while: { $0 == "\u{FFFD}" }).reversed())
        }
        if command?.isEmpty == true { command = nil }
        let directory = fields["gpd"].flatMap { decode($0) }.flatMap { $0.hasPrefix("/") ? $0 : nil }
        return StepMark(token: String(token), sequence: sequence, kind: .start(StepStart(
            command: command, isTruncated: truncated && command != nil,
            isWithheld: fields["gph"] == "1", directory: directory)))
    }

    /// Percent-decode to text, replacing invalid UTF-8. nil for a malformed escape.
    private static func decode(_ field: Substring) -> String? {
        var bytes: [UInt8] = []
        var rest = Substring(field).utf8[...]
        while let byte = rest.popFirst() {
            guard byte == UInt8(ascii: "%") else { bytes.append(byte); continue }
            guard let high = rest.popFirst().flatMap(hexValue),
                  let low = rest.popFirst().flatMap(hexValue) else { return nil }
            bytes.append(high << 4 | low)
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        Character(UnicodeScalar(byte)).hexDigitValue.map(UInt8.init)
    }
}

/// What a start mark says about the command line.
struct StepStart: Equatable, Sendable {
    /// Exactly what was typed, control characters included. nil when not sent.
    var command: String?
    var isTruncated = false
    /// Not sent because of the shell's history settings: they excluded this line, or might
    /// have. With atuin's zsh hook that is EVERY line, so do not say "excluded" to a person.
    /// No text and false here means something else (an unreadable mark).
    var isWithheld = false
    var directory: String?
}
