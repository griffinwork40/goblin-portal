//
//  check-command-steps-harness.swift
//  Assertions and the pure cases for check-command-steps.sh; compiled as main.swift.
//  Arguments: <scripts dir> <fish path or ""> <temp home>. GATE_ONLY=<case> runs one case.
//
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
// A hung shell is an environment problem, not a verdict.
signal(SIGALRM) { _ in _exit(2) }
alarm(300)
var failed: [String] = []
var ran = 0
private var problems: [String] = []
private let only = ProcessInfo.processInfo.environment["GATE_ONLY"]

func expect(_ ok: Bool, _ message: @autoclosure () -> String, line: Int = #line) {
    if !ok { problems.append("line \(line): \(message())") }
}
func expectEqual<T: Equatable>(_ got: T, _ want: T, line: Int = #line) {
    expect(got == want, "got \(got), want \(want)", line: line)
}
func check(_ name: String, _ body: () -> Void) {
    if let only, only != name { return }
    ran += 1
    problems = []
    body()
    print("  \(problems.isEmpty ? "ok  " : "FAIL") \(name)")
    problems.forEach { print("         - \($0)") }
    if !problems.isEmpty { failed.append(name) }
}

func mark(_ payload: String) -> StepMark? { StepMark.parse(ArraySlice(payload.utf8)) }
func start(_ token: String, _ n: Int, _ command: String = "x") -> StepMark {
    StepMark(token: token, sequence: n, kind: .start(StepStart(command: command)))
}
func end(_ token: String, _ n: Int, _ code: Int? = 0) -> StepMark {
    StepMark(token: token, sequence: n, kind: .end(code: code))
}

print("model:")
check("PARSE") {
    expectEqual(mark("C;gpt=t;gpn=1;gpd=/a%20b;gpc=echo%3B%0Ax%C3%A9"), StepMark(token: "t", sequence: 1,
        kind: .start(StepStart(command: "echo;\nxé", directory: "/a b"))))
    expectEqual(mark("GD;7;gpt=t;gpn=2"), end("t", 2, 7))
    expectEqual(mark("D;;gpt=t;gpn=2"), end("t", 2, nil))
    expectEqual(mark("D;999;gpt=t;gpn=2"), end("t", 2, nil))
    for bad in ["", "A", "C", "D;0", "D;0;gpt=;gpn=1", "D;0;gpt=t", "D;0;gpt=t;gpn=0", "D;0;gpt=t;gpn=x",
                "D;0;gpt=a;gpt=t;gpn=1", "B;gpt=t;gpn=1"] {
        expect(mark(bad) == nil, "accepted \(bad)")
    }
    guard case .start(let bad)? = mark("C;gpt=t;gpn=1;gpd=relative;gpc=a%4")?.kind else { return expect(false, "nil") }
    expectEqual(bad, StepStart())
    guard case .start(let cut)? = mark("C;gpt=t;gpn=1;gpc=ab%C3;gpx=1")?.kind else { return expect(false, "nil") }
    expectEqual(cut, StepStart(command: "ab", isTruncated: true))
    expect(mark("C;gpt=t;gpn=1;gpc=" + String(repeating: "a", count: StepMark.maximumPayloadBytes)) == nil, "no size limit")
    let tokens = Set((0..<100).map { _ in StepMark.makeToken() })
    expect(tokens.count == 100 && tokens.allSatisfy { $0.count == 32 }, "weak tokens")
}
check("TOKEN") {
    let log = CommandStepLog()
    expect(!log.apply(start("a", 1)), "accepted before any shell")
    log.beginShell(token: "a")
    expect(!log.apply(start("b", 1)), "wrong token started a step")
    log.apply(start("a", 1))
    expect(!log.apply(end("b", 1)), "wrong token ended a step")
    expect(log.runningStep != nil && log.steps.count == 1, "changed by a wrong token")
}
check("RESTART") {
    let log = CommandStepLog()
    log.beginShell(token: "a")
    log.apply(start("a", 1)); log.apply(end("a", 1)); log.apply(start("a", 2))
    log.endShell()
    expectEqual(log.steps.map(\.state), [.ended(code: 0), .interrupted])
    expect(!log.apply(start("a", 3)), "a dead shell started a step")
    log.beginShell(token: "b")
    expect(!log.apply(start("a", 3)), "the old token still works")
    expect(log.apply(start("b", 1)), "the new shell cannot start at 1")
    expect(!log.apply(end("a", 1)), "the old token ended the new shell's step")
    expectEqual(log.steps.map(\.id), [1, 2, 3])
}
check("ORDER") {
    let log = CommandStepLog()
    var changes: [CommandStepLog.Change] = []
    log.onChange = { changes.append($0) }
    log.beginShell(token: "a")
    expect(!log.apply(end("a", 1)), "an end with no start")
    log.apply(start("a", 1))
    expect(!log.apply(end("a", 2)), "an end for a command not started")
    log.apply(end("a", 1, 4))
    expect(!log.apply(end("a", 1)), "ended twice")
    expect(!log.apply(start("a", 1)), "a replayed start")
    log.apply(start("a", 2))
    expect(!log.apply(end("a", 1)), "a replayed end finished a later command")
    expectEqual(log.steps.last?.state, .running)
    log.apply(start("a", 3))  // no end for 2
    expectEqual(log.steps.map(\.state), [.ended(code: 4), .endedWithoutCode, .running])
    expectEqual(changes, [.started(id: 1), .ended(id: 1), .started(id: 2), .ended(id: 2), .started(id: 3)])
}
check("DURATION") {
    let log = CommandStepLog(), t = Date(timeIntervalSince1970: 1000)
    log.beginShell(token: "a", at: t)
    log.apply(start("a", 1), at: t)
    expectEqual(log.steps[0].duration(now: t.addingTimeInterval(3)), 3)
    log.apply(end("a", 1), at: t.addingTimeInterval(-5))  // the clock was set back
    expectEqual(log.steps[0].duration(now: t.addingTimeInterval(9)), 0)
}
check("BOUNDS") {
    let log = CommandStepLog(maximumSteps: 3, maximumTextBytes: 100)
    log.beginShell(token: "a")
    for n in 1...5 { log.apply(start("a", n)) }
    expectEqual(log.steps.map(\.id), [3, 4, 5])
    log.apply(start("a", 6, String(repeating: "x", count: 99)))
    expectEqual(log.steps.map(\.id), [5, 6])
    log.apply(start("a", 7, String(repeating: "x", count: 500)))
    expectEqual(log.steps.map(\.id), [7])
    log.apply(end("a", 7))
    expectEqual(log.steps.last?.state, .ended(code: 0))
}
check("WORDING") {
    for (state, want) in [
        (.running, "Running"), (.ended(code: 0), "Finished"), (.ended(code: 1), "Ended with code 1"),
        (.ended(code: 126), "Ended with code 126. That usually means the command was found but couldn't be run."),
        (.ended(code: 127), "Ended with code 127. That usually means the command wasn't found."),
        (.ended(code: 130), "Ended with code 130. That usually means it was stopped with Control-C."),
        (.ended(code: 129), "Ended with code 129. That usually means signal 1 ended it."),
        (.ended(code: 128), "Ended with code 128"),
        (.ended(code: 137), "Ended with code 137. That usually means the system or another program force-quit it."),
        (.ended(code: 143), "Ended with code 143. That usually means the system or another program asked it to quit."),
        (.ended(code: 139), "Ended with code 139. That usually means the program crashed."),
        (.ended(code: 146), "Ended with code 146. That usually means it was paused with Control-Z and hasn't finished."),
        (.ended(code: 255), "Ended with code 255"), (.endedWithoutCode, "Ended. The shell didn't say how."),
        (.interrupted, "Interrupted. The shell closed while this was running."),
    ] as [(CommandStep.State, String)] { expectEqual(CommandStep.statusText(for: state), want) }
}
check("VISIBLE") {
    expectEqual(StepText.visible("a\nb\tc\u{1B}[0m\u{7F}"), "a⏎ b c␛[0m␡")
    expectEqual(StepText.visible("x\u{202E}y\u{2066}z\u{200B}"), "x⟨U+202E⟩y⟨U+2066⟩z⟨U+200B⟩")
    expectEqual(StepText.visible("r\u{200D}m\u{A0}\u{3164}\u{85}"), "r⟨U+200D⟩m⟨U+00A0⟩⟨U+3164⟩⟨U+0085⟩")
    expectEqual(StepText.visible("r\u{200C}m é\u{200C}m"), "r⟨U+200C⟩m é\u{200C}m")
    expectEqual(StepText.visible("é 日本 👩\u{200D}💻 ❤\u{FE0F}"), "é 日本 👩\u{200D}💻 ❤\u{FE0F}")
}
check("NO-TEXT-IN-LOGS") {
    let log = CommandStepLog()
    log.beginShell(token: "a")
    log.apply(start("a", 1, "hunter2"))
    var dumped = ""
    dump(log.steps, to: &dumped)
    let printed = "\(log.steps) \(String(reflecting: log.steps[0])) \(dumped)"
    expect(!printed.contains("hunter2"), "printing a step shows its text")
}
check("ACTIVITY") {
    let hidden = TerminalInputMode(echo: false, canonical: true)
    let raw = TerminalInputMode(echo: false, canonical: false)
    func activity(_ running: Bool, _ mode: TerminalInputMode?, _ quiet: Double) -> StepActivity? {
        StepActivityPolicy.activity(isRunning: running, mode: mode, secondsSinceOutput: quiet)
    }
    expectEqual(activity(false, hidden, 999), nil)
    expectEqual(activity(true, hidden, 999), .hiddenTyping)
    expectEqual(activity(true, raw, 5), .working)
    expectEqual(activity(true, nil, 119), .working)
    expectEqual(activity(true, raw, 185), .quiet(minutes: 3))
    expectEqual(TerminalInputMode.read(primary: -1), nil)
}

let args = CommandLine.arguments
let world = LiveWorld(scripts: args[1], fish: args[2], home: args[3])
for kind in ShellKind.allCases where !(kind.isFish && args[2].isEmpty) {
    if let only, !only.hasPrefix(kind.rawValue + "-") { continue }
    world.runAll(kind)
}
if ran == 0 { print("no case ran"); exit(2) }
print(failed.isEmpty ? "all \(ran) cases passed" : "FAILED: \(failed.joined(separator: " "))")
exit(failed.isEmpty ? 0 : 1)
