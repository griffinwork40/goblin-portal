//
//  check-command-steps-rules.swift
//  More live cases for check-command-steps.sh: what the scripts must leave alone in the
//  user's shell, every way a line can be kept out of history, jobs that stop, the last
//  mark before exit, and the time added at Return.
//
import Foundation

extension LiveWorld {
    /// Shell state that belongs to the user.
    func userState(_ kind: ShellKind) {
        if kind == .zsh {
            check("zsh-USER-STATE") {
                // NO_UNSET from the rc file: the first prompt must still appear.
                let sh = shell(kind, rc: "setopt NO_UNSET")
                expect(sh.payloads.contains("A"), "no prompt under NO_UNSET")
                // A directory and a line that both need encoding, or nothing is matched.
                sh.run("[[ foobar =~ 'o+' ]] && mkdir -p ~/'d é' && cd ~/'d é'")
                sh.run("print -r -- \"<$MATCH,$MBEGIN,$MEND>\" é")
                expect(sh.text.contains("<oo,2,3>"), "MATCH, MBEGIN or MEND was overwritten")
                expectEqual(sh.log.steps.map(\.state), [.ended(code: 0), .ended(code: 0)])
            }
        } else if kind == .bash {
            check("bash-USER-STATE") {
                // `set -a` and `set -x` are switched off around our code and must come back.
                let sh = shell(kind, rc: "set -a; set -x")
                sh.run("case $- in *a*x*) echo flags=kept ;; esac")
                sh.run("user_var=1")
                sh.run("/usr/bin/env | grep ^user_var")
                let lines = sh.text.split(whereSeparator: \.isNewline)
                expect(lines.contains("flags=kept"), "set -a or set -x was lost")
                expect(lines.contains("user_var=1"), "set -a no longer exports")
                // `set -T` traces functions and subshells, our prompt functions included.
                let traced = shell(kind, rc: "set -T")
                for line in ["true", "", "(true)", "false"] { traced.run(line) }
                expectEqual(traced.log.steps.map(\.state), [.ended(code: 0), .ended(code: 1)])
                expectEqual(traced.payloads.filter { $0.hasPrefix("C") }.count, 2)
            }
        }
    }

    /// `secret` must never be sent; the lines around it must be.
    private func withholds(_ sh: LiveShell, setup: String? = nil, _ line: String = "secret hunter2") {
        if let setup { sh.run(setup) }
        sh.run("true before")
        sh.run(line)
        let step = sh.log.steps.last
        expect(step?.isWithheld == true && step?.rawCommand == nil, "\(setup ?? "rc"): got \(step?.rawCommand ?? "nil")")
        expectEqual(step?.state, .ended(code: 127))
        expect(!sh.payloads.contains { $0.contains("gpt=") && $0.contains("hunter2") }, "the text was sent")
    }

    func historyRules(_ kind: ShellKind) {
        switch kind {
        case .zsh:
            check("zsh-HISTORY-IGNORE") {
                let sh = shell(kind)
                withholds(sh, setup: "HISTORY_IGNORE='(ls|secret*)'")
                expectEqual(sh.log.steps.dropLast().last?.rawCommand, "true before")
                // zsh reads the pattern with the user's options, and so must we.
                withholds(shell(kind, rc: "setopt KSH_GLOB; HISTORY_IGNORE='@(ls|secret) *'"))
                withholds(shell(kind, rc: "HISTORY_IGNORE='*~*'"), "secret hunter2~")
                withholds(shell(kind, rc: "setopt ERR_RETURN; HISTORY_IGNORE='secret*'"))
            }
            check("zsh-BAD-PATTERN") {
                for pattern in ["(ls|pass", "[a"] {
                    let sh = shell(kind)
                    withholds(sh, setup: "HISTORY_IGNORE='\(pattern)'")
                    expectEqual(sh.log.steps.count, 3)
                    expect(!sh.text.contains("bad pattern"), "an error was printed")
                }
            }
            check("zsh-ADDHISTORY-HOOK") {
                withholds(shell(kind, rc: "zshaddhistory() { return 1 }"))
                withholds(shell(kind, rc: "autoload -Uz add-zsh-hook; no() { return 1 }; add-zsh-hook zshaddhistory no"))
            }
        case .bash:
            check("bash-HISTIGNORE") {
                let sh = shell(kind)
                withholds(sh, setup: "HISTIGNORE='secret*'")
                expectEqual(sh.log.steps.dropLast().last?.rawCommand, "true before")
            }
            check("bash-HISTORY-OFF") { withholds(shell(kind), setup: "set +o history") }
            check("bash-PREEXEC-HISTORY") {
                // What bash-preexec does: pass on its own reading of the newest history entry,
                // which for an excluded line is the command before it.
                let stub = """
                bash_preexec_imported=defined
                precmd_functions=(); preexec_functions=()
                pre() { local s=$?; for f in "${precmd_functions[@]}"; do (exit $s); $f; done; armed=1; }
                trap_() {
                  [[ -n "$armed" && "$BASH_COMMAND" != pre ]] || return 0
                  armed=; local line; line="$(HISTTIMEFORMAT= builtin history 1)"
                  line="${line#*[0-9]  }"
                  for f in "${preexec_functions[@]}"; do $f "$line"; done
                }
                PROMPT_COMMAND=pre; trap trap_ DEBUG
                """
                let plain = shell(kind, rc: stub)
                plain.run("true before")
                expectEqual(plain.log.steps.last?.rawCommand, "true before")
                for setup in ["HISTIGNORE='secret*'", "set +o history", "HISTCONTROL=ignorespace"] {
                    withholds(shell(kind, rc: stub), setup: setup, setup.hasPrefix("HISTC") ? " secret hunter2" : "secret hunter2")
                }
            }
        case .fishNative, .fishOwn:
            check("\(kind.rawValue)-SHOULD-ADD") {
                let sh = shell(kind, rc: "function fish_should_add_to_history; not string match -q 'secret*' -- $argv[1]; end")
                withholds(sh)
                expectEqual(sh.log.steps.dropLast().last?.rawCommand, "true before")
            }
        }
    }

    /// Control-Z, then fg, then Control-C. None of them finished.
    func stopped(_ kind: ShellKind) {
        check("\(kind.rawValue)-STOPPED") {
            let sh = shell(kind)
            sh.run("true")
            for (line, key) in [("sleep 20", "\u{1A}"), ("fg", "\u{1A}"), ("fg", "\u{3}")] {
                sh.send(line + "\r")
                expect(sh.pump(4) { sh.log.runningStep != nil }, "\(line) never started")
                sh.settle(0.5)
                sh.send(key)
                expect(sh.pump(4) { sh.log.runningStep == nil }, "\(line) did not end")
                sh.settle(0.3)
            }
            sh.run("false")
            let want: [CommandStep.State] = kind.isFish
                ? [.ended(code: 0), .endedWithoutCode, .endedWithoutCode, .endedWithoutCode, .ended(code: 1)]
                : [.ended(code: 0), .ended(code: 146), .ended(code: 146), .ended(code: 130), .ended(code: 1)]
            expectEqual(sh.log.steps.map(\.state), want)
        }
    }

    /// A command's result is written before the shell can exit. `exit` itself reports one
    /// only in fish.
    func lastMark(_ kind: ShellKind) {
        check("\(kind.rawValue)-LAST-MARK") {
            let sh = shell(kind)
            sh.send("false\r")
            sh.send("exit\r")
            _ = sh.pump(3) { false }
            sh.log.endShell()
            expectEqual(sh.log.steps.map(\.state), [.ended(code: 1), kind.isFish ? .ended(code: 1) : .interrupted])
        }
    }

    /// What Return costs on the worst line (2 KB, every byte escaped), counted in shell
    /// commands rather than milliseconds so a busy machine cannot change the answer: about
    /// 1000 in bash and 20 in zsh, against 18000 for a walk byte by byte. It does not see
    /// one command becoming slower.
    func cost(_ kind: ShellKind) {
        guard kind == .bash || kind == .zsh else { return }
        check("\(kind.rawValue)-COST") {
            let line = ": '" + String(repeating: "é", count: 1020) + "'"
            let sh = shell(kind, rc: "gate_line=\"\(line)\"; gate_n=0")
            sh.run(line, timeout: 20)
            let sent = sh.log.steps.last?.rawCommand ?? ""
            expect(sent.utf8.count > 1000 && line.hasPrefix(sent), "the text is wrong")
            if kind == .bash { sh.run("set -T") }  // or the trap does not see into functions
            let call = kind == .bash ? "_gp_step_cut \"$gate_line\"" : "_gp_step_text \"$gate_line\" 0"
            sh.run("trap 'gate_n=$((gate_n+1))' DEBUG; \(call); trap - DEBUG; echo work=$gate_n", timeout: 30)
            // The echoed line has `work=$`, so only the printed number matches.
            let printed = sh.text.range(of: "work=[0-9]+", options: .regularExpression).map { sh.text[$0].dropFirst(5) }
            let count = printed.flatMap { Int($0) } ?? 0
            expect((5..<3000).contains(count), "commands run: \(count)")
        }
    }
}
