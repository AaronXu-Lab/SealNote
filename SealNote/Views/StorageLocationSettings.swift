import AaronUI
import SwiftUI
import UniformTypeIdentifiers

struct StorageLocationSettings: View {
    @ObservedObject private var drive = GoogleDriveSyncStore.shared
    @ObservedObject private var vault = VaultStore.shared
    @State private var picking = false
    @State private var message: String?
    @State private var folderName = "Seal Note"
    @State private var proposal: StorageLocation?

    private var title: String {
        if vault.googleDriveAccountID != nil { return "Google Drive / " + drive.activeName }
        return vault.storageContainerURL?.lastPathComponent ?? "选择存储位置"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AUIItem(title, description: detail, leading: .icon("folder")) {
                if drive.isWorking { ProgressView().controlSize(.small) }
            }
            if vault.pendingLocation == nil {
                ViewThatFits(in: .horizontal) {
                    HStack { actions }
                    VStack(alignment: .leading) { actions }
                }
                .disabled(drive.isWorking)
                if drive.connectingAccount != nil && !drive.isWorking {
                    Text("选择 Seal Note 创建的目录，或新建目录").font(.caption)
                    if !drive.folders.isEmpty {
                        Menu("打开已有目录") {
                            ForEach(drive.folders) { folder in
                                Button(folder.name) {
                                    Task { await drive.choose(folder, name: folder.name, vault: vault) }
                                }
                            }
                        }
                    }
                    HStack {
                        TextField("新目录名称", text: $folderName)
                        Button("新建并打开") {
                            Task { await drive.choose(nil, name: folderName.trimmingCharacters(in: .whitespacesAndNewlines), vault: vault) }
                        }
                        .disabled(folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button("取消") { drive.cancelSelection() }
                    }
                }
            }
            if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                try StorageLocation.validateFolder(url)
                let location = try StorageLocation.bookmark(url)
                if vault.state == .ready { proposal = location } else { select(location) }
            } catch { message = error.localizedDescription }
        }
        .alert("切换笔记文件夹？", isPresented: Binding(get: { proposal != nil }, set: { if !$0 { proposal = nil } }), presenting: proposal) { location in
            Button("切换") { select(location) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("重新打开应用后使用新目录。原笔记留在当前位置，不会自动合并。")
        }
    }

    private var detail: String {
        if vault.pendingLocation != nil { return "已选择新位置。重新打开应用后生效，当前编辑仍保存到原位置。" }
        if let status = drive.status { return status }
        if vault.googleDriveAccountID != nil { return "远程目录" }
        if let url = vault.storageContainerURL { return url.path(percentEncoded: false) }
        if StorageLocation.load() != nil { return "无法访问原目录，请重新授权或选择其他位置。" }
        return "选择文件夹或连接 Google Drive 来保存和打开笔记。"
    }

    @ViewBuilder private var actions: some View {
        AUIButton("选择文件夹…", variant: .light, size: .sm) {
            message = nil
            drive.cancelSelection()
            picking = true
        }
        AUIButton("Google Drive…", variant: .ghost, size: .sm) {
            message = nil
            Task { await drive.connect(vault: vault) }
        }
        if vault.googleDriveAccountID != nil {
            Button("立即同步") { Task { await vault.syncGoogleDriveNow() } }
        }
        #if os(macOS)
        if vault.isSystemFolder, let url = vault.storageContainerURL {
            Button("打开目录") { NSWorkspace.shared.open(url) }
        }
        #endif
    }

    private func select(_ location: StorageLocation) {
        Task {
            do { try await vault.selectLocation(location) }
            catch { message = error.localizedDescription }
        }
    }
}
