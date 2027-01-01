//
//  SpaceViewController+RegionFocus.swift
//  ⌥⌘B: move the keyboard between the sidebar and the document area.
//
//  Tab belongs to the shell, so it cannot leave the terminal, and ⌘B / ⌘⇧E / ⌃⇧G only show
//  the sidebar. Without this, the file tree and the Source Control list could be reached only
//  with the mouse. One command does both directions, so the way out is the way in.
//

import AppKit

private final class WeakResponder {
    weak var view: NSView?
    init(_ view: NSView?) { self.view = view }
}

nonisolated(unsafe) private var lastDocumentResponderKey: UInt8 = 0

extension SpaceViewController {
    @objc func switchFocusBetweenSidebarAndDocument(_ sender: Any?) {
        guard let window = view.window else { return }
        // `fileTree.view` is the whole sidebar: filter field, tree, Source Control and, while a
        // text field is being edited, the field editor inside it. Hiding the sidebar while it
        // has the keyboard leaves the keyboard nowhere; the way on is then the document too,
        // not the sidebar that was just hidden.
        let isHidden = splitViewItems.first?.isCollapsed == true
        if isDescendant(window.firstResponder, of: fileTree.view)
            || (isHidden && !isDescendant(window.firstResponder, of: documentArea.view)) {
            focusDocument(in: window)
        } else {
            focusSidebar(in: window)
        }
    }

    private func focusSidebar(in window: NSWindow) {
        // Remember which pane had the keyboard, so a split returns to the same half. A field
        // editor is shared by every text field in the window and means nothing later.
        let current = window.firstResponder as? NSView
        let isFieldEditor = (current as? NSText)?.isFieldEditor == true
        objc_setAssociatedObject(self, &lastDocumentResponderKey,
                                 WeakResponder(isFieldEditor ? nil : current),
                                 .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        // Set directly rather than through toggleSidebar(_:), which animates: focus must land
        // in a view that is on screen, and there is then no motion to reduce.
        if let item = splitViewItems.first, item.isCollapsed { item.isCollapsed = false }

        let showsSourceControl = currentSidebarActivity == .scm
        let list: NSOutlineView = showsSourceControl ? sourceControlPanel.outlineView : fileTree.outlineView
        // Section headers in Source Control are strings, not files.
        func firstFile() -> Int? { (0..<list.numberOfRows).first { !(list.item(atRow: $0) is String) } }
        if showsSourceControl, firstFile() == nil {
            // Headers cannot be selected, so closed sections would be out of the keyboard's
            // reach. They start closed when the first status had no changes.
            list.expandItem(nil, expandChildren: true)
        }
        let firstRow = firstFile()
        guard let firstRow else {
            window.makeFirstResponder(showsSourceControl ? sourceControlPanel.commitField
                                                         : fileTree.filterField)
            return
        }
        // A source list shows focus only on a selected row, so make sure there is one.
        if list.selectedRow < 0 {
            list.selectRowIndexes(IndexSet(integer: firstRow), byExtendingSelection: false)
        }
        list.scrollRowToVisible(list.selectedRow)
        window.makeFirstResponder(list)
    }

    private func focusDocument(in window: NSWindow) {
        let last = (objc_getAssociatedObject(self, &lastDocumentResponderKey) as? WeakResponder)?.view
        if let last, last.window === window, isDescendant(last, of: documentArea.view),
           window.makeFirstResponder(last) { return }
        activeDocument?.documentDidBecomeActive()
    }
}
