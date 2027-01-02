//
//  AppMenu+Panels.swift
//  The end of the View menu: the sidebar's two views and the Steps panel. Moved out of
//  AppMenu.swift, which is at the 350-line ceiling, when the Steps items were added.
//

import AppKit

extension AppDelegate {
    /// Targets are nil: SpaceViewController answers all four through the responder chain,
    /// and its `validateUserInterfaceItem` puts the tick beside Show Steps.
    ///
    /// ⌥⌘S and ⌃⌘S were free on 2027-01-01 across every menu here. Neither can reach the
    /// shell as a line-editing chord, which needs Command alone (KeyBindings.swift).
    func addPanelItems(to viewMenu: NSMenu) {
        let items: [(String, Selector, String, NSEvent.ModifierFlags)] = [
            ("Show Explorer", #selector(SpaceViewController.showExplorerSidebar(_:)), "e", [.command, .shift]),
            ("Show Source Control", #selector(SpaceViewController.showSourceControlSidebar(_:)), "g", [.control, .shift]),
            ("Show Steps", #selector(SpaceViewController.toggleStepsPanel(_:)), "s", [.command, .option]),
            ("Go to Steps", #selector(SpaceViewController.focusStepsPanel(_:)), "s", [.command, .control]),
        ]
        for (title, action, key, modifiers) in items {
            if action == #selector(SpaceViewController.toggleStepsPanel(_:)) { viewMenu.addItem(.separator()) }
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            viewMenu.addItem(item)
        }
    }
}
