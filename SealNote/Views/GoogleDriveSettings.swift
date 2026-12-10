import AaronUI
import SwiftUI

struct GoogleDriveSettings: View {
    @ObservedObject private var drive = GoogleDriveSyncStore.shared
    @ObservedObject private var vault = VaultStore.shared

    private var switchPending: Bool { drive.selectedAccountID != vault.googleDriveAccountID }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AUIItem("Google Drive", description: description, leading: .icon("externaldrive.badge.icloud")) {
                if drive.isWorking {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("正在与 Google Drive 通信")
                }
            }

            if drive.isConfigured || drive.selectedAccountID != nil {
                ViewThatFits(in: .horizontal) {
                    HStack { actions }
                    VStack(alignment: .leading, spacing: 8) { actions }
                }
                .disabled(drive.isWorking)
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        if let account = drive.selectedAccountID {
            if !switchPending {
                if vault.state == .ready && drive.isConfigured {
                    AUIButton("立即同步", variant: .light, size: .sm) {
                        Task { await vault.syncGoogleDriveNow() }
                    }
                }
                if drive.isConfigured {
                    AUIButton("重新连接", variant: .ghost, size: .sm) {
                        Task { await drive.connect(vault: vault) }
                    }
                }
            }
            AUIButton(account == vault.googleDriveAccountID ? "切回原笔记库" : "取消切换", variant: .ghost, size: .sm) {
                drive.usePreviousVault()
            }
        } else if drive.isConfigured {
            AUIButton(vault.googleDriveAccountID == nil ? "连接 Google Drive" : "继续使用 Google Drive", variant: .light, size: .sm) {
                Task { await drive.connect(vault: vault) }
            }
        }
    }

    private var description: String {
        if switchPending {
            if let status = drive.status { return status }
            return drive.selectedAccountID == nil
                ? "退出并重新打开 Seal Note，即可切回原笔记库。"
                : "退出并重新打开 Seal Note，即可打开 Google Drive 笔记库。原有笔记保留在原位置。"
        }
        if let status = drive.status { return status }
        if !drive.isConfigured { return "此版本尚未配置 Google OAuth。" }
        if vault.googleDriveAccountID != nil { return "当前使用 Google Drive 笔记库。" }
        return "连接后可创建或打开独立的 Google Drive 笔记库。"
    }
}
