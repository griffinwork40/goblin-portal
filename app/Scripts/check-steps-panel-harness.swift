//
//  check-steps-panel-harness.swift
//  Cases for check-steps-panel.sh: a real Space window, real TerminalPanes and a real zsh
//  whose HOME is a temporary folder. Linked against the app's own objects.
//  Arguments: <home with integration> <home without> [folder for pictures]
//  What the shell is doing (prompts, passwords, startup files) is in
//  check-steps-panel-prompt.swift. The first failed case ends the run (exit 1): later ones build on it.
//

import AppKit
import SwiftTerm
@testable import GoblinPortal

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.finishLaunching()  // without it the process answers no accessibility client
let args = CommandLine.arguments
typealias P = StepsPanelPolicy

@MainActor func pump(_ seconds: Double, until done: @MainActor () -> Bool = { false }) {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline, !done() {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.03))
    }
}
@MainActor func env(_ why: String) -> Never { print("ENV: \(why)"); cleanUp(); exit(2) }
func cleanUp() { UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName) }
@MainActor func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    print(ok ? "  ok   \(name)" : "  FAIL \(name): \(detail())")
    if !ok { cleanUp(); exit(1) }
}

@MainActor func space(_ config: AppConfig, width: CGFloat = 1100, height: CGFloat = 640) -> SpaceWindowController {
    let controller = SpaceWindowController(config: config, root: URL(fileURLWithPath: args[1]))
    controller.window!.setFrame(NSRect(x: -20000, y: -20000, width: width, height: height), display: false)
    controller.window!.orderFront(nil)
    controller.window!.contentView!.layoutSubtreeIfNeeded()
    return controller
}
extension TerminalPane {
    /// Typed as a person would, then waits for the step to finish.
    func run(_ command: String) {
        let before = steps.log.steps.last?.id ?? 0
        send(text: command + "\r")
        pump(8) { (self.steps.log.steps.last?.id ?? 0) > before && self.steps.log.runningStep == nil }
        pump(0.15)
    }
    /// Waits for a prompt: the integration is loaded and the line editor is reading.
    func ready() {
        pump(10) { self.screen.contains("ready%") }
        guard screen.contains("ready%") else { env("no prompt: \(screen.suffix(200))") }
        pump(0.2)
    }
    /// Waits for text that was not typed (the echoed command line may contain it).
    func wait(for text: String, _ seconds: Double = 6) {
        pump(seconds) { self.screen.contains(text) }
        guard screen.contains(text) else { env("no '\(text)': \(screen.suffix(200))") }
    }
    var screen: String { String(decoding: view.getTerminal().getBufferAsData(), as: UTF8.self) }
    var hasListener: Bool { steps.log.onChange != nil || steps.onActivityChange != nil }
}
@MainActor func pane(_ space: SpaceViewController) -> TerminalPane {
    guard let pane = space.addTerminalDocument() as? TerminalPane else { env("no terminal") }
    pane.ready()
    return pane
}
/// What an assistive client is given, asked for the way a client asks (AXUIElement, on this
/// process only). AppKit's own answers in-process are not the same: NSTableView swaps its
/// rows for private ones.
/// `inside`: only what is in the element with this name.
@MainActor func spokenTree(_ element: AXUIElement, inside: String? = nil) -> [(role: String, name: String)] {
    func get(_ name: String) -> AnyObject? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
    let name = get("AXDescription") as? String ?? "", value = get("AXValue") as? String ?? ""
    let children = get("AXChildren") as? [AXUIElement] ?? []
    if let inside, name != inside { return children.flatMap { spokenTree($0, inside: inside) } }
    return [(get("AXRole") as? String ?? "", name.isEmpty ? value : name)] + children.flatMap { spokenTree($0) }
}
@MainActor func press(_ code: UInt16, _ characters: String, shift: Bool = false, in window: NSWindow) {
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters,
        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    window.firstResponder?.keyDown(with: event)
    pump(0.05)
}
@MainActor func picture(_ view: NSView, _ name: String) {
    guard args.count > 3 else { return }
    view.layoutSubtreeIfNeeded()
    pump(0.2)
    guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: image)
    try? image.representation(using: .png, properties: [:])?
        .write(to: URL(fileURLWithPath: args[3] + "/steps-\(name).png"))
}

MainActor.assumeIsolated {
    cleanUp()  // a crashed run could have left the panel switched on
    TerminalActionGuard.production.beepSink = {}
    var config = AppConfig.defaults()
    config.shell = "/bin/zsh"
    config.renderer = .coreText  // pictures: a Metal layer does not draw into a bitmap
    let clipboard = NSPasteboard(name: .init("check-steps-panel-\(getpid())"))
    defer { clipboard.releaseGlobally() }

    // --- no integration -----------------------------------------------------------
    setenv("HOME", args[2], 1)
    let bare = space(config)
    let barePane = pane(bare.space)
    let item = NSMenuItem(title: "", action: #selector(SpaceViewController.toggleStepsPanel(_:)), keyEquivalent: "")
    _ = bare.space.validateUserInterfaceItem(item)
    check("OFF-BY-DEFAULT", bare.space.stepsPanel == nil && !barePane.hasListener && item.state == .off
          && bare.space.documentArea.view.subviews.allSatisfy { !($0 is StepsPanelView) }, "the panel is there")

    let wide = barePane.view.frame.width
    var sizes: [CGFloat] = []
    barePane.view.postsFrameChangedNotifications = true
    let token = NotificationCenter.default.addObserver(
        forName: NSView.frameDidChangeNotification, object: barePane.view, queue: nil) { note in
        sizes.append((note.object as! NSView).frame.width)
    }
    bare.space.toggleStepsPanel(nil)
    pump(0.4)
    _ = bare.space.validateUserInterfaceItem(item)
    check("OPENS", bare.space.stepsPanel != nil && item.state == .on, "no panel, or no tick in the menu")
    check("ONE-RESIZE", sizes.count == 1 && sizes[0] < wide, "widths after opening: \(sizes)")
    NotificationCenter.default.removeObserver(token)
    let barePanel = bare.space.stepsPanel!
    barePanel.pasteboard = clipboard
    barePane.send(text: "true\r")
    pump(0.6)
    check("EMPTY", barePanel.view.showsSetup && barePanel.view.headline.stringValue == "No steps yet"
          && barePanel.view.setup.openFile.stringValue.contains("~/.zshrc"), barePanel.view.setup.explanation.stringValue)
    let wanted = StepsPanelPolicy.setup(shell: "zsh")
    barePanel.view.setup.copyOpenFile.performClick(nil)
    let copiedFirst = clipboard.string(forType: .string)
    barePanel.view.setup.copyLine.performClick(nil)
    check("EMPTY-COPY", copiedFirst == wanted.openFile && clipboard.string(forType: .string) == wanted.line,
          "\(copiedFirst ?? "nothing"), \(clipboard.string(forType: .string) ?? "nothing")")
    let setupStops = barePanel.view.stops.count
    check("EMPTY-KEYBOARD", setupStops == 2, "\(setupStops) stops")
    picture(bare.space.documentArea.view, "empty")
    bare.close()

    // --- integration --------------------------------------------------------------
    setenv("HOME", args[1], 1)
    let window = space(config)
    let svc = window.space
    check("REMEMBERED", svc.stepsPanel != nil, "a new window did not open the panel")
    let first = pane(svc), panel = svc.stepsPanel!
    panel.pasteboard = clipboard
    @MainActor func titles() -> [String] { panel.rows.map { P.title($0) } }
    @MainActor func cell(_ row: Int) -> StepsCellView? {
        panel.view.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? StepsCellView
    }
    first.run("true"); first.run("false"); first.run("nosuchcommand")
    check("ROWS", titles() == ["nosuchcommand", "false", "true"]
          && panel.rows.map(\.state) == [.ended(code: 127), .ended(code: 1), .ended(code: 0)]
          && panel.view.table.numberOfRows == 3, "\(titles()) \(panel.rows)")
    check("STATE", panel.view.headline.stringValue == "Last step: ended with code 127. That usually means the command wasn't found.",
          panel.view.headline.stringValue)
    let long = "true " + String(repeating: "x", count: 400)
    first.run(long)
    panel.view.layoutSubtreeIfNeeded()
    let tree = spokenTree(AXUIElementCreateApplication(getpid()), inside: "Steps"), spokenRows = tree.filter { $0.role == "AXRow" }.map(\.name)
    guard tree.contains(where: { $0.role == "AXTable" }) else { env("no list in the client's tree: \(tree)") }
    check("ACCESSIBLE-ROWS", spokenRows.count == 4 && spokenRows[0].hasPrefix(long + ", finished, ")
          && spokenRows[3].hasPrefix("true, finished, under 1 second, in "), "\(spokenRows)")
    check("ACCESSIBLE-ONCE", tree.filter { $0.name.contains("nosuchcommand") }.count == 1
          && !tree.contains { ["AXImage", "AXCell", "AXColumn"].contains($0.role) || $0.role == "AXStaticText" && $0.name.isEmpty }, "\(tree)")

    first.send(text: "sleep 4\r")
    // The clock's phase is arbitrary, so "1 s" can fall between two ticks: take 1 to 3.
    let counting = ["Running · 1 s", "Running · 2 s", "Running · 3 s"]
    pump(3.5) { counting.contains(panel.view.headline.stringValue) }
    check("RUNNING", counting.contains(panel.view.headline.stringValue) && panel.clock != nil,
          "\(panel.view.headline.stringValue), clock \(panel.clock != nil)")
    pump(8) { first.steps.log.runningStep == nil }
    check("FINISHED", panel.view.headline.stringValue == "Last step: finished", panel.view.headline.stringValue)

    // zsh's own `read -s` is "the shell" to the typing guard, so the panel must refuse.
    first.send(text: "read -s answer\r")
    pump(3) { first.steps.activity == .hiddenTyping }
    check("HIDDEN-TYPING", panel.view.detail.stringValue.contains("What you type is hidden"), panel.view.detail.stringValue)
    panel.putAtPrompt(nil)
    check("BUSY-REFUSED", panel.view.notice.stringValue == StepsPromptEvidence.busy && !panel.view.promptButton.isEnabled, panel.view.notice.stringValue)
    first.send(text: "\r")
    pump(3) { first.steps.log.runningStep == nil }
    pump(0.2)
    first.run("print -r -- \"got=[$answer]\"")
    check("BUSY-NOTHING-SENT", first.screen.contains("got=[]"), String(first.screen.suffix(200)))

    // --- put at prompt -------------------------------------------------------------
    first.run("echo marker-one")
    pump(1.3)
    let count = panel.rows.count
    panel.putAtPrompt(nil)
    pump(1.2)
    check("NOT-RUN", first.steps.log.steps.count == count, "the command ran: \(titles().prefix(2))")
    check("AT-PROMPT", first.screen.components(separatedBy: "ready% echo marker-one").count == 3
          && panel.view.notice.stringValue.hasPrefix(StepsPanelPolicy.inserted), String(first.screen.suffix(300)))
    check("KEYBOARD-BACK-IN-TERMINAL", window.window!.firstResponder === first.view)
    first.run("")
    check("RUNS-ON-RETURN", titles().first == "echo marker-one" && panel.rows.count == count + 1, "\(titles())")
    first.run(" echo secret")
    check("WITHHELD", titles().first == "Command hidden" && !panel.view.promptButton.isEnabled
          && !panel.view.copyButton.isEnabled && panel.view.notice.stringValue.contains("not to record"),
          "\(titles()) \(panel.view.notice.stringValue)")
    first.run("cd /")
    panel.view.table.selectRowIndexes([2], byExtendingSelection: false)
    check("FOLDER", panel.view.notice.stringValue.hasPrefix("This ran in ")
          && panel.view.notice.stringValue.hasSuffix("The terminal is now in /."), panel.view.notice.stringValue)
    panel.copyCommand(nil)
    check("COPY", clipboard.string(forType: .string) == "echo marker-one", clipboard.string(forType: .string) ?? "nothing")
    first.run("true")
    check("SELECTION-STAYS", panel.selectedStep?.rawCommand == "echo marker-one", "\(panel.view.table.selectedRow)")
    panel.view.table.selectRowIndexes([0], byExtendingSelection: false)
    first.run("false")
    check("NEWEST-STAYS-CHOSEN", panel.selectedStep?.rawCommand == "true", "\(panel.view.table.selectedRow)")
    panel.view.table.selectRowIndexes([4], byExtendingSelection: false)

    // --- keyboard -------------------------------------------------------------------
    svc.focusStepsPanel(nil)
    let view = panel.view, win = window.window!
    check("KEYBOARD-IN", win.firstResponder === view.table)
    press(125, "\u{F701}", in: win)
    check("KEYBOARD-ARROW", view.table.selectedRow == 5, "row \(view.table.selectedRow)")
    press(48, "\t", in: win)
    let onPrompt = win.firstResponder === view.promptButton
    press(48, "\t", in: win)
    check("KEYBOARD-TAB", onPrompt && win.firstResponder === view.copyButton)
    press(49, " ", in: win)
    check("KEYBOARD-SPACE", view.notice.stringValue.hasPrefix("Copied"), view.notice.stringValue)
    press(48, "\t", in: win)
    check("KEYBOARD-OUT", win.firstResponder === first.view, "Tab past the end stayed in the panel")
    svc.focusStepsPanel(nil)
    press(53, "\u{1B}", in: win)
    check("KEYBOARD-ESCAPE", win.firstResponder === first.view, "Escape stayed in the panel")

    // --- pictures, and sizes --------------------------------------------------------
    first.run("false"); first.run("nosuchcommand")
    svc.focusStepsPanel(nil)
    let chosen = panel.rows.firstIndex { $0.rawCommand == "echo marker-one" }!
    view.table.selectRowIndexes([chosen], byExtendingSelection: false)
    for (name, theme) in [("default", AppConfig.defaults().theme), ("umber", Theme.umber), ("light", Theme.afkLight)] {
        var themed = config
        themed.theme = theme
        window.window!.appearance = themed.appearance
        svc.apply(config: themed)
        picture(svc.documentArea.view, "\(name)-wide")
        win.setContentSize(NSSize(width: 700, height: 640))
        pump(0.3)
        check("SELECTED-IN-VIEW \(name)", view.table.visibleRect.intersection(view.table.rect(ofRow: chosen)).height > 30,
              "the list shows \(view.table.visibleRect), the row is at \(view.table.rect(ofRow: chosen))")
        picture(svc.documentArea.view, "\(name)-narrow")
        win.setContentSize(NSSize(width: 1100, height: 640))
        pump(0.2)
    }
    svc.apply(config: config)
    panel.zoom = 2
    svc.documentArea.viewDidLayout()
    pump(0.3)
    picture(svc.documentArea.view, "large-text")
    if case .below = panel.placement {} else { check("FOLDS", false, "\(panel.placement) at 200% text") }
    panel.zoom = 1
    svc.documentArea.viewDidLayout()
    svc.focusStepsPanel(nil)
    win.setContentSize(NSSize(width: 480, height: 240))
    pump(0.3)
    check("FOLDS", first.view.frame.height >= 100 && win.firstResponder === first.view,
          "\(panel.placement), terminal \(first.view.frame.size), keyboard in the panel: \(panel.hasKeyboardFocus)")
    picture(svc.documentArea.view, "smallest")
    win.setContentSize(NSSize(width: 1100, height: 640))
    pump(0.3)

    heldRowCase(first, panel)
    layoutCases(window, first)

    // --- panes ----------------------------------------------------------------------
    first.documentDidBecomeActive()
    svc.splitHorizontal(nil)
    guard let peer = svc.splitPeer(for: first) as? TerminalPane else { env("no split") }
    peer.ready()
    win.makeFirstResponder(peer.view)
    pump(0.3)
    check("FOLLOWS-SPLIT", panel.pane === peer && panel.rows.isEmpty, "the panel shows another pane")
    check("ONE-LISTENER", peer.hasListener && !first.hasListener, "the pane left behind still has a listener")
    peer.run("echo in-peer")
    first.run("echo in-first")
    check("RIGHT-PANE", titles() == ["echo in-peer"], "\(titles())")
    svc.focusStepsPanel(nil)
    pump(0.2)
    check("PANEL-FOCUS-KEEPS-PANE", panel.pane === peer && panel.hasKeyboardFocus)
    press(53, "\u{1B}", in: win)
    win.makeFirstResponder(first.view)
    pump(0.3)
    check("FOLLOWS-BACK", panel.pane === first && titles().first == "echo in-first" && !peer.hasListener, "\(titles())")

    weak var closed: TerminalPane?
    autoreleasepool {
        let tab = pane(svc)
        closed = tab
        check("FOLLOWS-TAB", panel.pane === tab && !first.hasListener)
        tab.run("true")
        svc.closeDocument(at: 1)
    }
    pump(1) { closed == nil }
    check("CLOSED-TAB", panel.pane === first || panel.pane === peer, "the panel shows a closed tab")
    check("CLOSED-TAB-FREED", closed == nil, "a closed pane is still alive")

    // --- closing the panel ------------------------------------------------------------
    svc.focusStepsPanel(nil)
    svc.toggleStepsPanel(nil)
    pump(0.3)
    check("CLOSES", svc.stepsPanel == nil && !first.hasListener && !peer.hasListener && view.superview == nil
          && view.table.window == nil && win.firstResponder is GoblinPortalTerminalView, "something is left behind")
    svc.toggleStepsPanel(nil)
    weak var second = svc.stepsPanel
    first.documentDidBecomeActive()
    first.send(text: "sleep 30\r")
    pump(3) { first.steps.log.runningStep != nil }
    pump(1.2)
    let ticking = svc.stepsPanel?.clock
    check("LIVE-BEFORE-CLOSE", ticking?.isValid == true && svc.stepsPanel?.pane === first && first.hasListener
          && svc.stepsPanel?.view.headline.stringValue.hasPrefix("Running") == true, "nothing to close")
    window.close()
    check("CLOCK-STOPS", ticking?.isValid == false, "the clock outlived the window")
    check("WINDOW-CLOSE", svc.stepsPanel == nil && !first.hasListener, "the panel outlived its window")
    pump(1.2) { second == nil }
    check("PANEL-FREED", second == nil, "a closed panel is still alive")
    promptCases(config)
    print("all steps-panel cases passed")
    cleanUp()
    exit(0)
}
