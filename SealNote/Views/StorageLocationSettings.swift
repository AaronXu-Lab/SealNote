import AaronUI
import SwiftUI
import UniformTypeIdentifiers

struct StorageLocationSettings: View {
    @ObservedObject private var drive = GoogleDriveSyncStore.shared
    @ObservedObject private var vault = VaultStore.shared
    @State private var picking = false
    @State private var message: String?
    #if os(iOS)
    @State private var folderName = "Seal Note"
    #endif
    @State private var proposal: StorageLocation?

    @State private var pickingSource = StorageDestination.folder
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if vault.pendingLocation == nil {
                VStack(spacing: 0) {
                    ForEach(StorageDestination.allCases) { source in
                        destinationRow(source)
                            #if os(macOS)
                            .overlay(alignment: .top) {
                                if source != StorageDestination.allCases.first {
                                    rowDivider
                                }
                            }
                            #endif
                    }
                    #if os(iOS)
                    if vault.enabledDestinations.count > 1 {
                        DefaultStorageLocationRow().padding(.top, 12)
                    }
                    #endif
                }
                .disabled(drive.isWorking || busy)
                #if os(macOS)
                if busy || (drive.isWorking && !vault.enabledDestinations.contains(.googleDrive)) {
                    ProgressView().controlSize(.small)
                }
                #else
                if drive.isWorking || busy { ProgressView().controlSize(.small) }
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
                        Button("取消") {
                            drive.cancelSelection()
                        }
                    }
                }
                #endif
            }
            if vault.pendingLocation != nil {
                Text("已更改目录，重新打开应用后生效。当前笔记仍保存到原目录。")
            }
            if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
        }
        #if os(iOS)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            do { try propose(result.get()) }
            catch { message = error.localizedDescription }
        }
        #endif
        .alert("切换笔记文件夹？", isPresented: Binding(get: { proposal != nil }, set: { if !$0 { proposal = nil } }), presenting: proposal) { location in
            Button("切换") { select(location) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("重新打开应用后使用新目录。原笔记留在当前位置，不会自动合并。")
        }
    }

    #if os(macOS)
    // The enclosing List sees this stack as one cell. Draw only its internal boundaries.
    private var rowDivider: some View {
        Rectangle().fill(AUIColor.lineSubtle).frame(height: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
    #endif

    private func selection(for source: StorageDestination) -> Binding<Bool> {
        Binding(
            get: {
                #if os(macOS)
                if vault.enabledDestinations.contains(source) { return true }
                if source == .folder || source == .iCloud { return false }
                #endif
                return vault.selection.checked.contains(source)
            },
            set: { enabled in
                message = nil
                #if os(macOS)
                if enabled && source != .googleDrive && vault.locationErrors[source] != nil {
                    configure(source)
                    return
                }
                #endif
                if enabled && vault.selection.locations[source] == nil {
                    configure(source)
                    return
                }
                busy = true
                Task {
                    defer { busy = false }
                    do { try await vault.setEnabled(enabled, for: source) }
                    catch {
                        #if os(macOS)
                        if enabled && source != .googleDrive { configure(source); return }
                        #endif
                        message = error.localizedDescription
                    }
                }
            }
        )
    }

    @ViewBuilder
    private func destinationRow(_ source: StorageDestination) -> some View {
        let selected = selection(for: source)
        let available = vault.enabledDestinations.contains(source)
        let isDrive = source == .googleDrive
        #if os(macOS)
        if source == .iCloud {
            AUIListRow(source.title, leading: .checkbox(selected))
        } else if isDrive {
            let description = drive.syncStatus.description ?? vault.locationErrors[source]
            if !drive.isConfigured {
                AUIListRow(source.title, description: "当前版本暂不可用", leading: .checkbox(selected))
                    .disabled(!selected.wrappedValue)
            } else if drive.syncStatus.needsReconnect {
                AUIListRow(source.title, description: description, leading: .checkbox(selected), trailingType: .buttons) {
                    actionButton("重新连接") { configure(source) }
                }
            } else {
                AUIListRow(source.title, description: description, leading: .checkbox(selected))
            }
        } else if available {
            AUIListRow(source.title, description: vault.locationLabel(source), leading: .checkbox(selected), trailingType: .buttons) {
                actionButton("更改…") { configure(source) }
            }
        } else {
            AUIListRow(source.title, leading: .checkbox(selected))
        }
        #else
        let status = isDrive ? drive.status : nil
        if isDrive && !drive.isConfigured {
            AUIListRow(source.title, description: "当前版本暂不可用", leading: .checkbox(selected))
                .disabled(!selected.wrappedValue)
        } else if selected.wrappedValue {
            let detail = vault.locationErrors[source] ?? vault.locationLabel(source) ?? "请选择保存目录"
            let description = status.map { detail + "\n" + $0 } ?? detail
            AUIListRow(source.title, description: description, leading: .checkbox(selected), trailingType: .buttons) {
                if available && isDrive {
                    actionButton("同步") { Task { await vault.syncGoogleDriveNow() } }
                }
                actionButton(available ? "更改…" : (isDrive ? "连接…" : "选择…")) {
                    configure(source)
                }
            }
        } else {
            AUIListRow(source.title, description: status, leading: .checkbox(selected))
        }
        #endif
    }

    private func actionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).foregroundStyle(AUIColor.onSurface)
        }
        .buttonStyle(AUIButtonStyle(variant: .light, size: .sm))
    }

    private func configure(_ source: StorageDestination) {
        message = nil
        #if os(iOS)
        drive.cancelSelection()
        #endif
        if source == .googleDrive {
            Task { await drive.connect(vault: vault) }
        } else {
            pickingSource = source
            #if os(macOS)
            let isCloud = source == .iCloud
            let documents = StorageSelection.systemCloudDocuments
            if isCloud, let location = try? StorageLocation.bookmark(documents),
               (try? location.openFolder()) != nil {
                select(location)
                return
            }
            let panel = NSOpenPanel()
            if isCloud { panel.directoryURL = documents }
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = !isCloud
            panel.message = isCloud ? "请授权访问 Seal Note 的 iCloud 云盘目录。" : "请选择文件夹。"
            panel.allowsMultipleSelection = false
            panel.prompt = isCloud ? "授权访问" : "选择文件夹"
            guard panel.runModal() == .OK, let url = panel.url else {
                MacMenuBarController.shared.cancelPendingAction()
                return
            }
            if isCloud && !StorageSelection.isSystemCloudDirectory(url) {
                message = "请在系统设置中打开 iCloud 云盘，并授权访问 Seal Note 的 iCloud 目录。"
                return
            }
            do { try propose(url) }
            catch { message = error.localizedDescription }
            #else
            picking = true
            #endif
        }
    }

    private func propose(_ url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if pickingSource == .iCloud && !StorageSelection.isCloudDirectory(url) {
            throw NSError(domain: "SealNote", code: 1, userInfo: [NSLocalizedDescriptionKey: "请选择 iCloud 云盘中的文件夹。"])
        }
        try StorageLocation.validateFolder(url)
        let location = try StorageLocation.bookmark(url)
        if vault.enabledDestinations.contains(pickingSource) { proposal = location } else { select(location) }
    }

    private func select(_ location: StorageLocation) {
        Task {
            do { try await vault.selectLocation(location, as: pickingSource) }
            catch { message = error.localizedDescription }
        }
    }
}

struct DefaultStorageLocationRow: View {
    @ObservedObject private var vault = VaultStore.shared
    @State private var message: String?

    var body: some View {
        AUIListRow("默认保存位置", trailingType: .dropdown) {
            Picker("默认保存位置", selection: Binding(
                get: { vault.defaultDestination ?? .folder },
                set: { value in
                    do { try vault.setDefault(value); message = nil }
                    catch { message = error.localizedDescription }
                }
            )) {
                ForEach(vault.enabledDestinations) { source in
                    Text(source.title).tag(source)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }
        if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
    }
}
