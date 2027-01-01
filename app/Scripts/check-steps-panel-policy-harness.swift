//
//  check-steps-panel-policy-harness.swift
//  Cases for check-steps-panel-policy.sh, compiled with the shipped policy, layout, step
//  and theme files. Argument 1: the folder holding the shell-integration scripts.
//

import Foundation

var bad = 0
func check(_ name: String, _ failures: [String?]) {
    let wrong = failures.compactMap { $0 }
    print(wrong.isEmpty ? "  ok   \(name)" : "  FAIL \(name): \(wrong.joined(separator: " | "))")
    if !wrong.isEmpty { bad += 1 }
}
func same<T: Equatable>(_ got: T, _ want: T) -> String? { got == want ? nil : "got \(got), want \(want)" }
func holds(_ ok: Bool, _ what: String) -> String? { ok ? nil : what }

typealias P = StepsPanelPolicy
let home = "/Users/someone", start = Date(timeIntervalSince1970: 1_000_000)

/// A real step, made the only way there is: through the log.
func step(_ command: String?, code: Int? = nil, after seconds: Double = 41, truncated: Bool = false,
          withheld: Bool = false, directory: String? = home + "/Downloads") -> CommandStep {
    let log = CommandStepLog()
    log.beginShell(token: "t", at: start)
    log.apply(StepMark(token: "t", sequence: 1, kind: .start(StepStart(
        command: command, isTruncated: truncated, isWithheld: withheld, directory: directory))), at: start)
    if let code {
        log.apply(StepMark(token: "t", sequence: 1, kind: .end(code: code)), at: start.addingTimeInterval(seconds))
    }
    return log.steps[0]
}
func refused(_ step: CommandStep, saying word: String) -> String? {
    guard case .refused(let why) = P.promptText(step) else { return "allowed: \(P.promptText(step))" }
    return holds(why.contains(word), "reason '\(why)' lacks '\(word)'")
}
func line(_ last: CommandStep?, _ activity: StepActivity? = nil, closed: Bool = false, at s: Double = 12) -> P.StateLine {
    P.stateLine(last: last, activity: activity, shellClosed: closed, now: start.addingTimeInterval(s), home: home)
}

let log = CommandStepLog()
log.beginShell(token: "t", at: start)
for n in 1...3 { log.apply(StepMark(token: "t", sequence: n, kind: .start(StepStart(command: "c\(n)"))), at: start) }
check("ORDER", [same(P.rows(log.steps).map { $0.rawCommand ?? "" }, ["c3", "c2", "c1"])])

let npm = step("npm install", code: 0)
check("ROW", [
    same(P.title(npm), "npm install"),
    same(P.subtitle(npm, home: home), "Finished · 41 s · in Downloads"),
    same(P.title(step(nil, withheld: true)), "Command hidden"),
    same(P.title(step(nil)), "Command not recorded"),
    same(P.title(step("ab", truncated: true)), "ab (cut short)"),
    same(P.title(step("a\u{202E}b")), "a⟨U+202E⟩b"),
    same(P.title(step(String(repeating: "x", count: 900))).count, P.maximumTitleCharacters + 1),
    same(P.subtitle(step("x"), home: home), "Running · in Downloads"),
    same(P.subtitle(step("x", code: 0, directory: home), home: home), "Finished · 41 s · in your home folder")])
check("SPOKEN", [
    same(P.spokenName(npm, home: home), "npm install, finished, 41 seconds, in Downloads"),
    same(P.spokenName(step("nope", code: 127, after: 1), home: home),
         "nope, stopped with an error. Code 127: the command wasn't found, 1 second, in Downloads"),
    same(P.spokenDuration(3661), "1 hour 1 minute"), same(P.spokenDuration(62), "1 minute 2 seconds"),
    same(P.duration(0.2), "under 1 s"), same(P.duration(72), "1 min 12 s"), same(P.duration(3700), "1 h 1 min")])

check("STATE", [
    same(line(nil), .init(shape: .nothingYet, headline: "No steps yet", details: [])),
    same(line(step("x"), .working), .init(shape: .running, headline: "Running · 12 s", details: ["in Downloads"])),
    same(line(step("x"), .hiddenTyping).details,
         ["What you type is hidden right now. That's normal when it's asking for a password.", "in Downloads"]),
    same(line(step("x"), .quiet(minutes: 2)).details.first,
         "No new output for 2 min. It may be working or waiting for you."),
    same(line(npm), .init(shape: .finished, headline: "Finished",
                          details: ["Ready. Type or paste in the terminal.", "Ran in Downloads"])),
    same(line(step("x", code: 3)).headline, "Ended with code 3"),
    same(line(npm, closed: true).details.first, "The shell has closed.")])
let states: [CommandStep.State] = [.running, .ended(code: 0), .ended(code: 1), .ended(code: 127),
                                   .ended(code: 146), .endedWithoutCode, .interrupted]
check("SHAPE", [
    same(Set(states.map { StepShape($0).rawValue }).count, states.count),
    same(Set([line(step("x"), .working), line(step("x"), .hiddenTyping), line(step("x"), .quiet(minutes: 2))]
        .map(\.shape.rawValue)).count, 3)])

check("PROMPT", [
    same(P.promptText(npm), .allowed("npm install")),
    same(P.promptText(step("echo 'é 日本' | wc")), .allowed("echo 'é 日本' | wc")),
    refused(step("rm -rf x", truncated: true), saying: "too long"),
    refused(step(nil, withheld: true), saying: "not to record"),
    refused(step("a\nb"), saying: "more than one line"), refused(step("a\rb"), saying: "more than one line"),
    refused(step("a\u{2028}b"), saying: "more than one line"),
    refused(step("a\tb"), saying: "can't see"), refused(step("a\u{1B}[201~b"), saying: "can't see"),
    refused(step("a\u{9B}b"), saying: "can't see"), refused(step("a\u{202E}b"), saying: "can't see")])
check("BYTES", [
    same(P.promptBytes("ls", bracketedPaste: false), "ls"),
    same(P.promptBytes("ls", bracketedPaste: true), "\u{1B}[200~ls\u{1B}[201~")])

check("FOLDER", [
    same(P.folderWarning(npm, current: home + "/Downloads", home: home), nil),
    same(P.folderWarning(npm, current: home, home: home),
         "This ran in ~/Downloads. The terminal is now in ~."),
    same(P.folderWarning(npm, current: nil, home: home), nil),
    same(P.folderWarning(step("x", directory: "/tmp"), current: "/private/tmp", home: home), nil)])

func script(_ shell: String) -> String {
    (try? String(contentsOfFile: CommandLine.arguments[1] + "/shell-integration." + shell, encoding: .utf8)) ?? ""
}
check("SETUP", ["zsh", "bash", "fish"].flatMap { shell -> [String?] in
    guard let line = P.setup(shell: shell).line else { return ["\(shell) has no line"] }
    return [holds(script(shell).contains("#     " + line + "\n"), "\(shell) line is not the one in its script")]
} + [same(P.setup(shell: "ksh").line, nil),
     holds(P.setup(shell: "bash").explanation.contains("~/.bash_profile"), "login bash reads ~/.bash_profile")])

typealias L = StepsPanelPlacement
var crush: [String?] = []
for width in stride(from: 200.0, through: 2000, by: 20) {
    for height in stride(from: 100.0, through: 1400, by: 20) {
        for scale in [1.0, 1.5, 2.0] {
            switch L.choose(width: width, height: height, textScale: scale) {
            case .side(let w): if width - w < L.minimumTerminalWidth { crush.append("\(width) wide, side \(w)") }
            case .below(let h), .stateOnly(let h):
                if height - h < L.minimumTerminalHeight { crush.append("\(height) tall, under \(h)") }
            case .none: break
            }
        }
    }
}
check("PLACEMENT", crush.prefix(2) + [
    same(L.choose(width: 880, height: 640, textScale: 1), .side(width: 270)),
    same(L.choose(width: 700, height: 640, textScale: 1), .below(height: 243)),
    same(L.choose(width: 880, height: 640, textScale: 2), .below(height: 420)),
    same(L.choose(width: 700, height: 240, textScale: 1), .stateOnly(height: 84)),
    same(L.choose(width: 700, height: 150, textScale: 1), .none)])

var contrast: [String?] = []
for theme in ThemePalette.all {
    guard let background = RGB(hex: theme.background), let foreground = RGB(hex: theme.chromeForeground ?? theme.foreground),
          let cursor = RGB(hex: theme.cursor) else { contrast.append("\(theme.name) hex"); continue }
    let p = StepsPanelPalette(background: background, foreground: foreground, accent: cursor)
    var lowest = [21.0, 21.0, 21.0]
    for behind in [p.background, p.raised] {
        for (i, colour) in [p.main, p.secondary, p.accent].enumerated() {
            lowest[i] = min(lowest[i], WCAG.ratio(RGB(hex: colour.hex)!, RGB(hex: behind.hex)!))
        }
    }
    // 0.05: the colours are rounded to 8 bits per channel on the way to the screen.
    if lowest[0] < 6.95 || lowest[1] < 4.5 || lowest[2] < 2.95 { contrast.append("\(theme.name) \(lowest)") }
    print(String(format: "       %@ main %.2f, other text %.2f, focus %.2f", theme.name, lowest[0], lowest[1], lowest[2]))
}
check("CONTRAST", contrast)
exit(bad == 0 ? 0 : 1)
