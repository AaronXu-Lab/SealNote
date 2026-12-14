import SwiftUI
import AppKit

@main
struct SealNoteMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) var appDelegate

    init() {
        MacAaronUITheme.apply(SettingsStore.shared.appTheme)
        _ = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil, queue: .main
        ) { _ in
            Task { @MainActor in MacAaronUITheme.apply(SettingsStore.shared.appTheme) }
        }
    }

    var body: some Scene {
        Settings {
            MacSettingsView()
        }
    }
}
