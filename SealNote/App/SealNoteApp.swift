import SwiftUI
import AaronUI
import GoogleSignIn

#if os(iOS)
import AppIntents
#endif

@main
struct SealNoteApp: App {
    init() {
        #if os(iOS)
        SealNoteShortcuts.updateAppShortcutParameters()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .onOpenURL { _ = GIDSignIn.sharedInstance.handle($0) }
        }

        #if os(iOS)
        WindowGroup("笔记", id: IPadNoteWindowScene.id, for: String.self) { $noteID in
            Group {
                if let noteID {
                    IPadNoteWindow(noteID: noteID)
                } else {
                    AUIEmptyState("未选择笔记", systemImage: "note.text")
                }
            }
            .onOpenURL { _ = GIDSignIn.sharedInstance.handle($0) }
        }
        #endif
    }
}
