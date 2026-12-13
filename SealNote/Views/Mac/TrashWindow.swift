import Foundation
import SwiftUI
import AaronUI

struct TrashView: View {
    @ObservedObject private var vaultStore = VaultStore.shared
    @State private var showingEmptyTrashConfirmation = false
    @State private var searchText = ""
    @State private var isSearching = false
    @State private var actionErrorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            if filteredTrashNotes.isEmpty {
                emptyRow
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        listSummary

                        ForEach(filteredTrashNotes) { trashNote in
                            trashRow(for: trashNote)
                                .padding(.horizontal, DS.s3)
                                .padding(.vertical, DS.s1)
                                .contextMenu {
                                    trashActions(for: trashNote)
                                }
                        }

                        Color.clear
                            .frame(height: DS.s3)
                            .accessibilityHidden(true)
                    }
                }
                .background(DS.bg)
            }
        }
        .background(DS.bg)
        .dsLiquidGlassToolbar()
        .navigationTitle("回收站")
        .toolbar { trashToolbar }
        .searchable(text: $searchText, isPresented: $isSearching, placement: .toolbar, prompt: "搜索回收站…")
        .background {
            Button("搜索") { isSearching = true }
                .keyboardShortcut("f", modifiers: .command)
                .hidden()
                .accessibilityHidden(true)
        }
        .alert("确认清空回收站？", isPresented: $showingEmptyTrashConfirmation) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) {
                emptyTrash()
            }
        } message: {
            Text("回收站中的所有笔记将被永久删除，无法恢复。")
        }
        .alert("操作失败", isPresented: actionErrorBinding) {
            Button("好") {
                actionErrorMessage = nil
            }
        } message: {
            Text(actionErrorMessage ?? "")
        }
    }

    @ToolbarContentBuilder
    private var trashToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button(role: .destructive) {
                showingEmptyTrashConfirmation = true
            } label: {
                Label("清空", systemImage: "trash")
                    .labelStyle(.iconOnly)
            }
            .disabled(vaultStore.trashNotes.isEmpty)
            .help(vaultStore.trashNotes.isEmpty ? "回收站为空" : "永久删除回收站中的所有笔记")
        }
    }

    private var listSummary: some View {
        HStack(spacing: DS.s2) {
            Spacer(minLength: 0)
            Text("回收站 \(filteredTrashNotes.count) 条笔记")
                .font(DS.caption())
                .foregroundColor(DS.textSubtle)
            Text(vaultStore.trashNotes.isEmpty ? "没有已删除笔记" : "删除的笔记会保留 30 天")
                .font(DS.caption())
                .foregroundColor(DS.textSubtle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.s3)
        .padding(.top, DS.s3)
        .padding(.bottom, DS.s2)
    }

    private var filteredTrashNotes: [TrashNote] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return vaultStore.trashNotes }
        return vaultStore.trashNotes.filter { trashNote in
            trashNote.title.localizedCaseInsensitiveContains(query)
                || trashNote.body?.localizedCaseInsensitiveContains(query) == true
        }
    }

    private var emptyRow: some View {
        AUIEmptyState(vaultStore.trashNotes.isEmpty ? "回收站为空" : "没有匹配的笔记", systemImage: "trash", description: vaultStore.trashNotes.isEmpty ? "删除的笔记会在这里保留 30 天" : "换个关键词试试，或清空搜索内容。")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(DS.s6)
    }

    private func trashRow(for trashNote: TrashNote) -> some View {
        let days = trashNote.remainingDays
        let countdown = days > 0 ? "\(days) 天后永久删除" : "即将永久删除"
        return AUIItemSurface(size: .sm) {
            AUIListRow(trashNote.title, description: countdown,
                       leading: .icon(trashNote.isEncrypted ? "lock.fill" : "doc.text"),
                       trailingType: .buttons) {
                Menu {
                    trashActions(for: trashNote)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .buttonStyle(AUIButtonStyle(variant: .ghost, size: .sm, contentType: .icon))
                .menuIndicator(.hidden)
                .accessibilityLabel("更多操作")
                .help("更多操作")
            }
            .accessibilityCustomContent("笔记类型", trashNote.isEncrypted ? "加密笔记" : "普通笔记")
        }
    }

    private var actionErrorBinding: Binding<Bool> {
        Binding(
            get: { actionErrorMessage != nil },
            set: { isPresented in
                if !isPresented {
                    actionErrorMessage = nil
                }
            }
        )
    }

    @ViewBuilder
    private func trashActions(for trashNote: TrashNote) -> some View {
        Button("恢复") { restore(trashNote) }
        Button("永久删除", role: .destructive) { permanentlyDelete(trashNote) }
    }

    private func restore(_ trashNote: TrashNote) {
        Task {
            do {
                try await vaultStore.restoreTrashNote(trashNote)
            } catch {
                presentActionError(error)
            }
        }
    }

    private func permanentlyDelete(_ trashNote: TrashNote) {
        Task {
            do {
                try await vaultStore.permanentlyDeleteTrashNote(trashNote)
            } catch {
                presentActionError(error)
            }
        }
    }

    private func emptyTrash() {
        Task {
            do {
                try await vaultStore.emptyTrash()
            } catch {
                presentActionError(error)
            }
        }
    }

    private func presentActionError(_ error: Error) {
        actionErrorMessage = error.localizedDescription
        SyncStatusStore.shared.setFailed(message: error.localizedDescription)
    }
}
