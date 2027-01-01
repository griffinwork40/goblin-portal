//
//  check-command-steps-live.swift
//  Live cases for check-command-steps.sh, run once per shell by `LiveShell`.
//
import Foundation

struct LiveWorld {
    let scripts: String, fish: String, home: String

    func shell(_ kind: ShellKind, rc: String = "", withToken: Bool = true) -> LiveShell {
        LiveShell(kind, scripts: scripts, fish: fish, home: home, rc: rc, withToken: withToken)
    }

    func runAll(_ kind: ShellKind) {
        print("live: \(kind.rawValue)")
        basics(kind); text(kind); withheld(kind); forged(kind); privacy(kind)
        nested(kind); hiddenTyping(kind); noToken(kind)
        userState(kind); historyRules(kind); stopped(kind); lastMark(kind); cost(kind)
    }

    private func basics(_ kind: ShellKind) {
        let sh = shell(kind)
        check("\(kind.rawValue)-BASIC") {
            expect(sh.log.steps.isEmpty, "a step before any command")
            for line in ["true", "false", "", "no-such-cmd-xyz", "cd /usr", "true"] { sh.run(line) }
            expectEqual(sh.log.steps.map(\.state), [.ended(code: 0), .ended(code: 1), .ended(code: 127),
                                                    .ended(code: 0), .ended(code: 0)])
            expectEqual(sh.log.steps.map(\.rawCommand), ["true", "false", "no-such-cmd-xyz", "cd /usr", "true"])
            // `cd /usr` started in the old directory; the command after it in the new one.
            expectEqual(sh.log.steps.suffix(2).map(\.directory), [home, "/usr"])
        }
        check("\(kind.rawValue)-CTRL-C") {
            sh.send("sleep 20\r")
            expect(sh.pump(4) { sh.log.runningStep != nil }, "sleep never started")
            sh.settle(0.4)
            sh.send("\u{3}")
            expect(sh.pump(4) { sh.log.runningStep == nil }, "Control-C did not end the step")
            expectEqual(sh.log.steps.last?.state, .ended(code: 130))
            sh.settle(0.3)
        }
        check("\(kind.rawValue)-SOURCE-TWICE") {
            let count = sh.log.steps.count
            let ext = kind.isFish ? "fish" : kind.rawValue
            sh.run("source \(scripts)/shell-integration.\(ext)")
            sh.run("false")
            expectEqual(sh.log.steps.count, count + 2)
            expectEqual(sh.log.steps.last?.state, .ended(code: 1))
        }
    }

    private func text(_ kind: ShellKind) {
        let sh = shell(kind)
        check("\(kind.rawValue)-TEXT") {
            sh.run("echo 'é日; a%b=\"c\"' ; true")
            expectEqual(sh.log.steps.last?.rawCommand, "echo 'é日; a%b=\"c\"' ; true")
            sh.send("echo 'one\r")
            sh.settle(0.3)
            sh.run("two'")
            expectEqual(sh.log.steps.last?.rawCommand, "echo 'one\ntwo'")
            expectEqual(sh.log.steps.count, 2)
        }
        check("\(kind.rawValue)-TRUNCATED") {
            sh.run("true " + String(repeating: "é", count: 2400), timeout: 20)
            let step = sh.log.steps.last
            expectEqual(step?.isTruncated, true)
            let command = step?.rawCommand ?? ""
            expect(command.hasPrefix("true éé") && command.count > 400 && command.count <= 2048
                   && !command.contains("\u{FFFD}"), "cut text has \(command.count) characters")
            expectEqual(step?.state, .ended(code: 0))
        }
    }

    private func withheld(_ kind: ShellKind) {
        let rc = kind == .zsh ? "setopt HIST_IGNORE_SPACE; alias quiet=' true'"
            : kind == .bash ? "HISTCONTROL=ignorespace" : ""
        let sh = shell(kind, rc: rc)
        check("\(kind.rawValue)-WITHHELD") {
            sh.run("true")
            sh.run(" true hunter2")
            sh.run("false")
            expectEqual(sh.log.steps.map(\.rawCommand), ["true", nil, "false"])
            expectEqual(sh.log.steps.map(\.isWithheld), [false, true, false])
            expect(!sh.payloads.contains { $0.contains("gpt=") && $0.contains("hunter2") }, "the text was sent anyway")
            if kind == .zsh {
                sh.run("quiet")
                expectEqual(sh.log.steps.last?.isWithheld, true)
            }
        }
        guard !kind.isFish else { return }
        // Without the option a leading space means nothing to the shell.
        let plain = shell(kind)
        check("\(kind.rawValue)-SPACE-KEPT") {
            plain.run(" true x")
            expectEqual(plain.log.steps.last?.rawCommand, " true x")
        }
    }

    private func forged(_ kind: ShellKind) {
        let sh = shell(kind)
        check("\(kind.rawValue)-FORGED") {
            sh.run("true")
            let genuine = sh.payloads.filter { $0.contains("gpt=") }
            expectEqual(genuine.count, 2)
            let wrong = "gpt=\(StepMark.makeToken());gpn=99"
            let forged = ["D;0", "C", "D;0", "D;0;\(wrong)", "C;\(wrong);gpc=evil", "GD;0;\(wrong)",
                          "D;0;gpn=2", "D;0;gpt=;gpn=2"] + genuine  // the last two: a replay
            let file = home + "/forged.txt"
            try? forged.map { "\u{1B}]133;\($0)\u{7}" }.joined()
                .write(toFile: file, atomically: true, encoding: .utf8)
            sh.send("cat \(file); sleep 1; false\r")
            expect(sh.pump(4) { sh.payloads.filter { $0.contains("gpc=evil") }.count == 1 }, "forged marks not seen")
            sh.settle(0.3)
            expectEqual(sh.log.steps.count, 2)
            expectEqual(sh.log.steps.last?.state, .running)
            _ = sh.pump(5) { sh.log.runningStep == nil }
            expectEqual(sh.log.steps.map(\.state), [.ended(code: 0), .ended(code: 1)])
            expect(sh.log.steps.last?.rawCommand?.hasPrefix("cat ") == true, "the step was renamed")
        }
    }

    /// The token must not reach children or the screen.
    private func privacy(_ kind: ShellKind) {
        // All of it on before the install line, where the token is first read.
        // Our names already exported, as from a parent that leaked them, must not stay so.
        let rc = kind == .zsh ? "export _gp_step_token=x; setopt ALL_EXPORT XTRACE"
            : kind == .bash ? "export _gp_step_token=x; set -a; set -x"
            : "set -g fish_trace all; set -gx _gp_step_token x; set -gx _gp_step_seq 1"
        let sh = shell(kind, rc: rc)
        check("\(kind.rawValue)-TOKEN-HIDDEN") {
            sh.run("true")  // so that every variable has been set once
            let before = sh.raw.count
            sh.run("/usr/bin/env")
            let printed = String(decoding: sh.raw[before...], as: UTF8.self)
            expect(printed.contains("TERM_PROGRAM=GoblinPortal"), "env printed nothing")
            let exported = printed.split(whereSeparator: \.isNewline).filter {  // "\r\n" is one Character
                // An assignment; `set -x` prints other lines that start with our names.
                $0.range(of: "^(_gp_[a-z_]+=|BASH_FUNC__gp_|PROMPT_COMMAND=.*_gp_)", options: .regularExpression) != nil
            }
            expect(exported.isEmpty, "exported: \(exported)")
            // zsh can keep the value out of a plain listing; bash and fish cannot (StepMark.swift).
            if kind == .zsh { sh.run("set"); sh.run("typeset -p") }
            if !kind.isFish { sh.run("set -x"); sh.run("true"); sh.run("false") }
            expectEqual(sh.log.steps.last?.state, .ended(code: kind.isFish ? 0 : 1))
            let marks = sh.payloads.filter { $0.contains(sh.token) }.count
            let everywhere = sh.text.components(separatedBy: sh.token).count - 1
            expect(marks > 0, "no authenticated mark")
            expectEqual(everywhere, marks)
        }
    }

    private func nested(_ kind: ShellKind) {
        let sh = shell(kind)
        check("\(kind.rawValue)-NESTED") {
            // The inner shell loads the integration too, and has no token to use.
            sh.send("/bin/bash --norc --noprofile -i\r")
            sh.settle(0.5)
            sh.run("source \(scripts)/shell-integration.bash")
            sh.run("false")
            expectEqual(sh.log.steps.count, 1)
            expectEqual(sh.log.steps.last?.state, .running)
            sh.run("exit 3")
            expectEqual(sh.log.steps.map(\.state), [.ended(code: 3)])
        }
    }

    private func activity(_ sh: LiveShell) -> StepActivity? {
        // isRunning is forced so the prompt case proves the terminal mode, not the guard.
        StepActivityPolicy.activity(isRunning: true, mode: .read(primary: sh.fd), secondsSinceOutput: 0)
    }

    private func hiddenTyping(_ kind: ShellKind) {
        let sh = shell(kind)
        check("\(kind.rawValue)-HIDDEN-TYPING") {
            expectEqual(activity(sh), .working)  // the shell's own line editor
            for (name, line, hidden, answer) in [
                ("stty", "sh -c 'stty -echo; read x; stty echo'", true, "x"),
                ("read -s", "bash -c 'read -s x'", true, "x"),
                ("cat", "cat", false, "x\r\u{4}")] {
                sh.send(line + "\r")
                sh.settle(0.6)
                expect((activity(sh) == .hiddenTyping) == hidden, "\(name): \(String(describing: activity(sh)))")
                sh.send(answer + (name == "cat" ? "" : "\r"))
                _ = sh.pump(4) { sh.log.runningStep == nil }
                sh.settle(0.3)
            }
            for (name, line, quit) in [("vim", "vim -u NONE -i NONE", ":q!"), ("less", "less /etc/services", "q")] {
                sh.send(line + "\r")
                sh.settle(0.8)
                expect(sh.log.runningStep != nil, "\(name) is not running")
                expectEqual(activity(sh), .working)
                sh.run(quit)
            }
            expect(sh.log.runningStep == nil, "still running")
        }
    }

    /// A shell with no token behaves exactly as before this feature.
    private func noToken(_ kind: ShellKind) {
        let sh = shell(kind, withToken: false)
        check("\(kind.rawValue)-NO-TOKEN") {
            expect(sh.payloads.contains { $0.hasPrefix("A") }, "no prompt")
            expect(sh.run("false"), "no prompt after the command")
            expect(sh.payloads.contains { $0.hasPrefix("D;1") }, "no end mark: \(sh.payloads)")
            expect(sh.log.steps.isEmpty, "a step without a token")
            expect(!sh.payloads.contains { $0.contains("gpt=") || $0.hasPrefix("G") }, "step fields: \(sh.payloads)")
            if kind != .fishNative { expectEqual(sh.payloads.suffix(3), ["C", "D;1", "A"]) }
        }
    }
}
