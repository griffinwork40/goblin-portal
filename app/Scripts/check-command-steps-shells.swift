//
//  check-command-steps-shells.swift
//  The live half of check-command-steps.sh: a real shell on a real pty, with the shipped
//  integration script loaded from an rc file, whose output goes through the shipped
//  StepMark parser into the shipped CommandStepLog. `LiveShell` is the pty driver; the
//  cases are in check-command-steps-live.swift.
//
import Foundation

enum ShellKind: String, CaseIterable {
    case zsh, bash
    case fishNative = "fish"            // fish 4 marks prompts itself; ours are GC/GD
    case fishOwn = "fish-no-mark-prompt"  // the fish 3.x path; ours are C/D
    var isFish: Bool { self == .fishNative || self == .fishOwn }
}

final class LiveShell {
    let kind: ShellKind
    let token: String
    let log = CommandStepLog()
    let fd: Int32
    private let pid: pid_t
    private(set) var raw: [UInt8] = []
    private(set) var payloads: [String] = []
    private var scanned = 0
    private var prompts = 0

    /// `rc` runs before the install line. `withToken: false` is a shell the app gave none.
    init(_ kind: ShellKind, scripts: String, fish: String, home: String,
         rc: String = "", withToken: Bool = true) {
        self.kind = kind
        token = StepMark.makeToken()
        var env = ["PATH=/usr/bin:/bin:/usr/sbin:/sbin", "HOME=\(home)", "ZDOTDIR=\(home)",
                   "TERM=xterm-256color", "LANG=en_US.UTF-8", "LC_ALL=en_US.UTF-8",
                   "TERM_PROGRAM=GoblinPortal", "LESSHISTFILE=-", "HISTFILE=/dev/null"]
        if withToken { env.append("\(StepMark.environmentVariable)=\(token)") }
        if kind == .fishOwn { env.append("fish_features=no-mark-prompt") }
        let path: String, args: [String]
        switch kind {
        case .zsh:
            let text = "PROMPT='> '\n\(rc)\nsource \(scripts)/shell-integration.zsh\n"
            try? text.write(toFile: home + "/.zshrc", atomically: true, encoding: .utf8)
            (path, args) = ("/bin/zsh", ["zsh", "-i"])
        case .bash:
            let text = "PS1='> '\n\(rc)\nsource \(scripts)/shell-integration.bash\n"
            try? text.write(toFile: home + "/bashrc", atomically: true, encoding: .utf8)
            (path, args) = ("/bin/bash", ["bash", "--noprofile", "--rcfile", home + "/bashrc", "-i"])
        case .fishNative, .fishOwn:
            (path, args) = (fish, ["fish", "-i", "-C",
                                   "\(rc)\nsource \(scripts)/shell-integration.fish"])
        }
        // Built before the fork: the child may only make async-signal-safe calls.
        let argv = args.map { strdup($0) } + [nil], envp = env.map { strdup($0) } + [nil]
        let cpath = strdup(path)!, chome = strdup(home)!
        var primary: Int32 = -1
        var size = winsize(ws_row: 40, ws_col: 200, ws_xpixel: 0, ws_ypixel: 0)
        let child = forkpty(&primary, nil, nil, &size)
        if child == 0 {
            _ = chdir(chome)
            execve(cpath, argv, envp)
            _exit(127)
        }
        // kill(-1, ...) in deinit would signal every process this user owns.
        guard child > 0 else { print("error: forkpty failed: \(String(cString: strerror(errno)))"); _exit(2) }
        pid = child
        fd = primary
        log.beginShell(token: token)
        _ = pump(8) { self.prompts > 0 }
        settle()
    }

    // Close first: a killed child cannot finish exiting while its output is undrained.
    deinit { kill(pid, SIGKILL); close(fd); var status: Int32 = 0; waitpid(pid, &status, 0) }

    var text: String { String(decoding: raw, as: UTF8.self) }

    /// Read until `done`, or give up after `seconds`.
    @discardableResult
    func pump(_ seconds: Double, until done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            guard Date() < end else { return false }
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&poller, 1, 20) > 0 else { continue }
            var buffer = [UInt8](repeating: 0, count: 65536)
            let count = read(fd, &buffer, buffer.count)
            guard count > 0 else { return done() }
            raw += buffer[0..<count]
            scan()
        }
        return true
    }

    func settle(_ seconds: Double = 0.15) { pump(seconds) { false } }

    /// In small pieces, reading in between: a long line written in one go deadlocks once
    /// the shell's unread echo fills the pty.
    func send(_ text: String) {
        var rest = Array(text.utf8)[...]
        while !rest.isEmpty {
            let piece = Array(rest.prefix(128))
            _ = write(fd, piece, piece.count)
            rest = rest.dropFirst(piece.count)
            if !rest.isEmpty { settle(0.01) }
        }
    }

    /// Type a line, press Return, and wait for the next prompt.
    @discardableResult
    func run(_ line: String, timeout: Double = 6) -> Bool {
        let before = prompts
        send(line + "\r")
        let ok = pump(timeout) { self.prompts > before }
        settle()
        return ok
    }

    private func scan() {
        while let start = find([0x1B, 0x5D], from: scanned) {
            scanned = start
            guard let end = raw[(start + 2)...].firstIndex(where: { $0 == 7 || $0 == 0x1B }) else { return }
            scanned = end
            let payload = raw[(start + 2)..<end]
            guard payload.starts(with: Array("133;".utf8)) else { continue }
            let body = payload.dropFirst(4)
            payloads.append(String(decoding: body, as: UTF8.self))
            if body.first == UInt8(ascii: "A") { prompts += 1 }
            if let mark = StepMark.parse(body) { log.apply(mark) }
        }
        // fish asks at startup and before every prompt, and waits for each answer.
        while kind.isFish, let query = find(Array("\u{1B}[0c".utf8), from: answered) {
            answered = query + 4
            _ = "\u{1B}[?62;22c".withCString { write(fd, $0, strlen($0)) }
        }
    }
    private var answered = 0

    private func find(_ needle: [UInt8], from: Int) -> Int? {
        guard raw.count >= needle.count, from <= raw.count - needle.count else { return nil }
        return raw.withUnsafeBytes { bytes in
            let base = bytes.baseAddress!
            return memmem(base + from, raw.count - from, needle, needle.count).map { UnsafeRawPointer($0) - base }
        }
    }
}
