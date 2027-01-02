//
//  SpaceViewController+Closing.swift
//  Closing a whole Space: whether it may, and releasing what its documents hold when it does.
//
//  Its own file because `SpaceViewController.swift` reached 348 lines against a hard 350-line
//  ceiling (`Scripts/check-file-size.sh`) when `tearDownAllDocuments()` landed, and the rule for
//  that is to pull one whole concern out rather than shave comments. This is that concern:
//  Space-level lifecycle, as distinct from the per-document list operations that stay behind.
//
//  WHY `closeDocument(at:)` IS NOT HERE, since it is obviously the same subject. It mutates
//  `documents`, whose setter is deliberately `private` — file-scoped in Swift — so that every
//  write to the document list stays in one file (see the note on `documents` in
//  `SpaceViewController.swift`, which argues the one-writer discipline is the part worth
//  keeping). Moving it would mean widening that setter to `internal(set)` and trading a real
//  invariant for a formatting preference. Everything in THIS file only reads the list, or
//  delegates to a verb that owns the write — which is exactly why this is the half that could
//  move.
//

import AppKit

extension SpaceViewController {
    /// ⌘W routing: if the active tab has a split peer, collapse the split first rather
    /// than closing the tab. Closing the tab when split would discard both panes in one
    /// keystroke, which is one action too many — the user pressed the "close one pane"
    /// chord, not "close the tab and all its panes". The second ⌘W (or ⌘W when unsplit)
    /// reaches the original `closeDocument(at:)` path.
    func closeActiveDocument() {
        if let active = activeDocument, hasSplit(for: active) {
            closeSplitPane()
        } else {
            closeDocument(at: activeIndex)
        }
    }

    /// One process warning for the whole Space, including nested peers. Dirty
    /// editors retain their individual Save/Cancel decisions after that warning;
    /// cancelling the process warning never starts a save (CloseConfirmation:23).
    func spaceShouldClose() -> Bool {
        CloseConfirmation.confirm(allClosingDocuments)
    }

    /// The Space is closing for real (⌘⇧W, or the window's own close button). Release every
    /// document's unmanaged resources.
    ///
    /// This exists because `spaceShouldClose()` above is **veto-only** and nothing else ever
    /// iterated the documents on this path: `windowShouldClose` asked permission,
    /// `windowWillClose` persisted the root list, and the documents themselves were left to
    /// ARC. That was invisible while every document held only AppKit views and a pty the OS
    /// reclaims — and became a real leak once documents held resources that need explicit
    /// teardown (the shell process, for one: SwiftTerm's `terminate()` must send SIGHUP).
    ///
    /// Deliberately NOT routed through `closeDocument(at:)` in a loop. That function re-asks
    /// `documentShouldClose()`, which `spaceShouldClose()` has already asked and had answered
    /// — a second prompt per dirty file on the way out is precisely the bug the single choke
    /// point was built to avoid. It also mutates `documents` while selecting a neighbour and
    /// would fire `spaceViewControllerDidCloseLastDocument` mid-teardown, asking the delegate
    /// to close a window that is already closing.
    func tearDownAllDocuments() {
        // Remove the system-colour observer before tearing down documents so that
        // the notification handler can never fire on a partially-torn-down Space.
        // Implementation in SpaceViewController+FocusCue.swift (#249).
        unsubscribeFromSystemColorChanges()
        // Stop the firstResponder KVO before documents are torn down so the observer
        // cannot fire against a partially-released Space hierarchy.
        // Implementation in SpaceViewController+FirstResponderObserver.swift.
        unsubscribeFromFirstResponderChanges()
        closeStepsPanel()  // its timer and its listener on a pane

        // Close split peers first (including any sub-split peers), before their
        // primary documents, so the splitPeers dictionary is cleared while the
        // primary identity is still valid as a key. teardownSplit(for:) is
        // idempotent — tabs without a peer produce the guard-nil early return
        // in +Splits.swift. Sub-split peers are closed inside teardownSplit.
        for document in documents { teardownSplit(for: document) }
        for document in documents { document.documentWillClose() }
    }

    /// Peers are not tabs (SplitEntry.swift:59); every bulk close must include them.
    var allClosingDocuments: [SpaceDocument] {
        documents.flatMap { [$0] + allSplitDocuments(for: $0) }
    }

    var hasEditedDocuments: Bool { allClosingDocuments.contains { $0.documentIsEdited } }

    /// F1: when a close is vetoed by a busy split peer, but the primary shell is
    /// already dead (its exit triggered the close), put it into the kept/exited state
    /// so keystrokes are swallowed and Return can restart it.
    ///
    /// Without this, the pane has a dead pty but `isShellExited` is false, so
    /// `LocalProcess.send`'s `guard running` (LocalProcess.swift:217) drops every
    /// keystroke silently and the status line never appears. The user cannot tell the
    /// pane is dead or restart it. `waitStatus: nil` is safe — the kept-state status dot
    /// shows "failed" (non-nil clean exit was the only path to this branch) and the
    /// restart path does not re-use the status word.
    func recoverVetoedDeadShell(_ document: SpaceDocument) {
        guard let pane = document as? TerminalPane,
              !pane.isShellExited,
              let process = pane.view.process,
              !process.running else { return }
        // Not `currentDirectory`: waitpid has already reaped the PID
        // (LocalProcess.swift:368), so the live cwd rule sees an unreadable foreground
        // and answers nil. `lastKnownDirectoryPath` is the record kept while the shell
        // was live (TerminalPane+DirectoryState.swift).
        pane.enterKeptState(waitStatus: nil, directory: pane.lastKnownDirectoryPath)
    }
}
