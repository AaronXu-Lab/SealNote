import Foundation
import AppKit
import SwiftUI

@MainActor
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    private let menuBarController = MacMenuBarController.shared
    private let shortcutStore = ShortcutStore.shared
    private let privacyLockCoordinator = MacPrivacyLockCoordinator()

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        // Hosted unit tests provide their own vaults and credentials.
        if NSClassFromString("XCTestCase") != nil { return }
        #endif
        NSApp.setActivationPolicy(.accessory)

        privacyLockCoordinator.start()
        menuBarController.setup()
        MacMainMenuController.shared.installMainMenu()
        MacAppIconController.shared.apply(theme: SettingsStore.shared.appTheme)
        _ = shortcutStore
        menuBarController.openIntroWindowIfNeeded()

        Task {
            await GitHubReleaseUpdateChecker.shared.checkForUpdates()
        }

        Task {
            await VaultStore.shared.initialize()
            CLIServiceCoordinator.shared.vaultDidBecomeReady()
            VaultExternalChangeMonitor.shared.start()
            #if DEBUG
            if CommandLine.arguments.contains("--open-recent-note"),
               let note = VaultStore.shared.readableNotes.first(where: {
                   !$0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
               }) {
                StickyNoteWindowManager.shared.showNote(note)
            }
            if CommandLine.arguments.contains("--open-review-windows") {
                await MainActor.run {
                    menuBarController.openAllNotesWindow()
                    menuBarController.openTrashWindow()
                    menuBarController.openSettingsWindow()
                }
            }
            if CommandLine.arguments.contains("--open-fake-edit-view") {
                await MainActor.run {
                    menuBarController.openFakeEditWindow()
                }
            }
            #endif
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            MacDriveAuthorization.shared.resume(url)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        StickyNoteWindowManager.shared.closeAllWindows()
        VaultExternalChangeMonitor.shared.stop()
        CLIServiceCoordinator.shared.stop()
        shortcutStore.unregisterHotKeys()
        privacyLockCoordinator.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            menuBarController.statusItem?.button?.performClick(nil)
        }
        return true
    }
}

@MainActor
private final class MacPrivacyLockCoordinator {
    private var observers: [NSObjectProtocol] = []

    func start() {
        guard observers.isEmpty else { return }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification
        ]
        observers = names.map { name in
            workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in
                    guard SettingsStore.shared.lockEncryptedNotesOnSleep else { return }
                    StickyNoteWindowManager.shared.temporarilyLockAllEncryptedNoteWindows()
                }
            }
        }
    }

    func stop() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for observer in observers {
            workspaceCenter.removeObserver(observer)
        }
        observers.removeAll()
    }
}
