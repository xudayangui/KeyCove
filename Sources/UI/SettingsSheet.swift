import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

enum SettingsTab: String, CaseIterable, Identifiable {
    case security = "通用与安全"
    case backup = "备份与导出"

    var id: String { rawValue }
}

enum PaperBackupAction {
    case exportPDF
    case printDirect

    var title: String {
        switch self {
        case .exportPDF: return "导出纸质备份 PDF"
        case .printDirect: return "一键打印密码清单"
        }
    }

    var buttonTitle: String {
        switch self {
        case .exportPDF: return "验证并导出 PDF"
        case .printDirect: return "验证并打印"
        }
    }
}

@MainActor
private final class SettingsSheetState: ObservableObject {
    @Published var selectedTab: SettingsTab = .security

    // 谷歌验证器绑定向导
    @Published var showSetupTOTPSheet = false
    @Published var pendingSecret = ""
    @Published var pendingQRImage: NSImage?
    @Published var pendingRecoveryCodes: [String] = []
    @Published var setupVerifyCode = ""
    @Published var setupTOTPError: String?

    // 关闭谷歌验证器确认
    @Published var showDisableTOTPSheet = false
    @Published var disableTOTPPassword = ""
    @Published var isDisablingTOTP = false
    @Published var disableTOTPError: String?

    // 修改主密码
    @Published var currentPassword = ""
    @Published var newPassword = ""
    @Published var confirmNewPassword = ""
    @Published var isChangingPassword = false
    @Published var passwordChangeMessage: String?
    @Published var passwordChangeIsError = false

    // 纸质备份（PDF / 打印）主密码验证
    @Published var showPaperVerifyPrompt = false
    @Published var pendingPaperAction: PaperBackupAction = .exportPDF
    @Published var paperVerifyPassword = ""
    @Published var isVerifyingPaper = false
    @Published var paperError: String?

    // 恢复备份
    @Published var showRestorePrompt = false
    @Published var restoreFileURL: URL?
    @Published var restorePassword = ""
    @Published var isRestoring = false
    @Published var restoreError: String?
}

struct SettingsSheet: View {
    @EnvironmentObject private var store: VaultStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var ui = SettingsSheetState()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("安全设置与备份")
                    .font(.headline)
                Spacer()
                Picker("", selection: $ui.selectedTab) {
                    ForEach(SettingsTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)

                Button("完成") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .padding(.leading, 10)
            }
            .padding(16)
            .overlay(Divider(), alignment: .bottom)

            if ui.selectedTab == .security {
                securityForm
            } else {
                backupForm
            }
        }
        .frame(width: 560, height: 530)
        .sheet(isPresented: $ui.showSetupTOTPSheet) {
            setupTOTPSheet
        }
        .sheet(isPresented: $ui.showDisableTOTPSheet) {
            disableTOTPSheet
        }
        .sheet(isPresented: $ui.showPaperVerifyPrompt) {
            paperBackupVerifySheet
        }
        .sheet(isPresented: $ui.showRestorePrompt) {
            restoreBackupVerifySheet
        }
    }

    private var securityForm: some View {
        Form {
            Section("谷歌验证器（登录二次验证）") {
                if store.isUnlockTOTPEnabled {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Label("已开启 Google Authenticator 保护", systemImage: "checkmark.shield.fill")
                                .foregroundStyle(.green)
                                .font(.callout.weight(.medium))
                            Text("每次解锁需输入主密码 + 手机 6 位动态码（剩余 \(store.remainingRecoveryCodesCount) 个应急恢复码）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("关闭", role: .destructive) {
                            ui.disableTOTPPassword = ""
                            ui.disableTOTPError = nil
                            ui.showDisableTOTPSheet = true
                        }
                    }
                } else {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("解锁密码库时要求谷歌动态验证码")
                                .font(.callout.weight(.medium))
                            Text("开启后使用手机 Google Authenticator 扫码绑定，并附带 6 个应急恢复码")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("开启绑定...") {
                            beginTOTPSetup()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }

            Section("自动锁定与剪贴板") {
                Picker("闲置自动锁定", selection: Binding(
                    get: { store.settings.autoLockMinutes },
                    set: {
                        store.settings.autoLockMinutes = $0
                        store.saveSettings()
                    }
                )) {
                    Text("1 分钟").tag(1)
                    Text("5 分钟").tag(5)
                    Text("15 分钟").tag(15)
                    Text("30 分钟").tag(30)
                    Text("永不自动锁定").tag(0)
                }

                Toggle("切换至其他应用时立即锁定", isOn: Binding(
                    get: { store.settings.lockOnBackground },
                    set: {
                        store.settings.lockOnBackground = $0
                        store.saveSettings()
                    }
                ))

                Picker("复制密码后自动清空剪贴板", selection: Binding(
                    get: { store.settings.clipboardClearSeconds },
                    set: {
                        store.settings.clipboardClearSeconds = $0
                        store.saveSettings()
                    }
                )) {
                    Text("10 秒").tag(10)
                    Text("20 秒").tag(20)
                    Text("30 秒").tag(30)
                    Text("60 秒").tag(60)
                    Text("不自动清空").tag(0)
                }
            }

            Section("修改主密码") {
                SecureField("当前主密码", text: $ui.currentPassword)
                SecureField("新主密码（至少 8 位）", text: $ui.newPassword)
                if !ui.newPassword.isEmpty {
                    StrengthBarView(password: ui.newPassword)
                }
                SecureField("确认新主密码", text: $ui.confirmNewPassword)

                HStack {
                    if let msg = ui.passwordChangeMessage {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(ui.passwordChangeIsError ? .red : .green)
                    }
                    Spacer()
                    Button {
                        handleChangeMasterPassword()
                    } label: {
                        HStack(spacing: 6) {
                            if ui.isChangingPassword { ProgressView().controlSize(.small) }
                            Text(ui.isChangingPassword ? "正在重新加密..." : "更新主密码")
                        }
                    }
                    .disabled(
                        ui.isChangingPassword ||
                        ui.currentPassword.isEmpty ||
                        ui.newPassword.isEmpty ||
                        ui.confirmNewPassword.isEmpty
                    )
                }
            }
        }
        .formStyle(.grouped)
    }

    private var setupTOTPSheet: some View {
        VStack(spacing: 0) {
            HStack {
                Text("绑定谷歌验证器（Google Authenticator）")
                    .font(.headline)
                Spacer()
            }
            .padding(16)
            .overlay(Divider(), alignment: .bottom)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 16) {
                        if let qrImage = ui.pendingQRImage {
                            Image(nsImage: qrImage)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 156, height: 156)
                                .padding(8)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.12)))
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Text("1. 打开手机 Google Authenticator 扫描左侧二维码")
                                .font(.callout.weight(.semibold))
                            Text("如不便扫码，可手动输入以下密钥（时间型 / 6位 / 30秒）：")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 6) {
                                Text(ui.pendingSecret)
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .padding(6)
                                    .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                                CopyActionButton(helpText: "复制密钥") {
                                    store.copySensitive(ui.pendingSecret, label: "2FA 密钥")
                                }
                            }
                        }
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("2. 妥善保存以下 6 个一次性应急恢复码（防手机丢失）")
                                .font(.callout.weight(.semibold))
                            Spacer()
                            Button("一键复制恢复码") {
                                let text = ui.pendingRecoveryCodes.joined(separator: "\n")
                                store.copySensitive(text, label: "应急恢复码")
                            }
                            .controlSize(.small)
                        }

                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                            ForEach(ui.pendingRecoveryCodes, id: \.self) { code in
                                Text(code)
                                    .font(.system(.caption, design: .monospaced).weight(.medium))
                                    .padding(.vertical, 6)
                                    .frame(maxWidth: .infinity)
                                    .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                                    .textSelection(.enabled)
                            }
                        }
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 8) {
                        Text("3. 输入手机 Google Authenticator 当前显示的 6 位验证码")
                            .font(.callout.weight(.semibold))
                        TextField("输入 6 位数字验证码", text: $ui.setupVerifyCode)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.title3, design: .monospaced))
                            .onSubmit { confirmEnableTOTP() }

                        if let err = ui.setupTOTPError {
                            Text(err)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                }
                .padding(20)
            }

            HStack {
                Spacer()
                Button("取消") { ui.showSetupTOTPSheet = false }
                    .keyboardShortcut(.cancelAction)
                Button("验证并启用保护") {
                    confirmEnableTOTP()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(ui.setupVerifyCode.filter(\.isNumber).count != 6)
            }
            .padding(16)
            .overlay(Divider(), alignment: .top)
        }
        .frame(width: 540, height: 520)
    }

    private var disableTOTPSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("关闭谷歌验证器保护")
                .font(.headline)
            Text("请输入当前主密码确认关闭登录二次验证：")
                .font(.caption)
                .foregroundStyle(.secondary)
            SecureField("输入当前主密码", text: $ui.disableTOTPPassword)
                .textFieldStyle(.roundedBorder)
                .onSubmit { confirmDisableTOTP() }
            if let err = ui.disableTOTPError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消") { ui.showDisableTOTPSheet = false }
                    .keyboardShortcut(.cancelAction)
                Button(role: .destructive) {
                    confirmDisableTOTP()
                } label: {
                    HStack(spacing: 6) {
                        if ui.isDisablingTOTP { ProgressView().controlSize(.small) }
                        Text(ui.isDisablingTOTP ? "验证中..." : "确认关闭")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .keyboardShortcut(.defaultAction)
                .disabled(ui.disableTOTPPassword.isEmpty || ui.isDisablingTOTP)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private var backupForm: some View {
        Form {
            Section("加密备份与恢复") {
                HStack(spacing: 12) {
                    Button {
                        exportEncryptedBackup()
                    } label: {
                        Label("导出加密备份 (.keycove)", systemImage: "externaldrive.badge.plus")
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        pickBackupToRestore()
                    } label: {
                        Label("从加密备份恢复...", systemImage: "arrow.counterclockwise.circle")
                    }
                    .buttonStyle(.bordered)
                }
                Text("加密备份采用 AES-256-GCM 认证加密，可安全存放在 U 盘或网盘中。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("纸质备份（离线打印保存）") {
                HStack(spacing: 12) {
                    Button {
                        ui.pendingPaperAction = .exportPDF
                        ui.paperVerifyPassword = ""
                        ui.paperError = nil
                        ui.showPaperVerifyPrompt = true
                    } label: {
                        Label("导出 PDF", systemImage: "doc.richtext")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        ui.pendingPaperAction = .printDirect
                        ui.paperVerifyPassword = ""
                        ui.paperError = nil
                        ui.showPaperVerifyPrompt = true
                    } label: {
                        Label("一键打印", systemImage: "printer")
                    }
                    .buttonStyle(.borderedProminent)
                }
                Text("自动生成清晰的 A4 表格清单（等宽密码字体，自动分页），方便打印后离线纸质保存。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var paperBackupVerifySheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(ui.pendingPaperAction.title)
                .font(.headline)
            Text("纸质清单包含明文密码与钱包助记词，请先输入主密码验证身份：")
                .font(.caption)
                .foregroundStyle(.secondary)
            SecureField("输入主密码", text: $ui.paperVerifyPassword)
                .textFieldStyle(.roundedBorder)
                .onSubmit { performPaperBackupAction() }
            if let err = ui.paperError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消") { ui.showPaperVerifyPrompt = false }
                    .keyboardShortcut(.cancelAction)
                Button {
                    performPaperBackupAction()
                } label: {
                    HStack(spacing: 6) {
                        if ui.isVerifyingPaper { ProgressView().controlSize(.small) }
                        Text(ui.isVerifyingPaper ? "验证中..." : ui.pendingPaperAction.buttonTitle)
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(ui.paperVerifyPassword.isEmpty || ui.isVerifyingPaper)
            }
        }
        .padding(20)
        .frame(width: 390)
    }

    private var restoreBackupVerifySheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("从加密备份恢复（覆盖当前库）")
                .font(.headline)
            if let url = ui.restoreFileURL {
                Label(url.lastPathComponent, systemImage: "doc.zipper")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("此操作将使用备份内容**完全覆盖**当前本地密码库，不可撤销。建议先导出当前加密备份。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))

            SecureField("输入该备份文件对应的主密码", text: $ui.restorePassword)
                .textFieldStyle(.roundedBorder)
                .onSubmit { performRestoreBackup() }

            if let err = ui.restoreError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消") {
                    ui.showRestorePrompt = false
                    ui.restorePassword = ""
                }
                .keyboardShortcut(.cancelAction)

                Button {
                    performRestoreBackup()
                } label: {
                    HStack(spacing: 6) {
                        if ui.isRestoring { ProgressView().controlSize(.small) }
                        Text(ui.isRestoring ? "正在解密..." : "确认覆盖恢复")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .keyboardShortcut(.defaultAction)
                .disabled(ui.restorePassword.isEmpty || ui.isRestoring)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private func beginTOTPSetup() {
        do {
            let secret = try TOTPGenerator.generateRandomBase32Secret()
            let codes = try TOTPGenerator.generateRecoveryCodes(count: 6)
            let cfg = TOTPConfig(secret: secret, issuer: "KeyCove", account: "本地密码库")
            let otpURI = TOTPGenerator.buildOTPAuthURI(for: cfg, fallbackTitle: "KeyCove")
            ui.pendingSecret = secret
            ui.pendingQRImage = TOTPGenerator.generateQRCodeImage(from: otpURI, size: 180)
            ui.pendingRecoveryCodes = codes
            ui.setupVerifyCode = ""
            ui.setupTOTPError = nil
            ui.showSetupTOTPSheet = true
        } catch {
            store.showToast("生成密钥失败：\(error.localizedDescription)", style: .error)
        }
    }

    private func confirmEnableTOTP() {
        ui.setupTOTPError = nil
        do {
            try store.enableUnlockTOTP(
                secret: ui.pendingSecret,
                verificationCode: ui.setupVerifyCode,
                recoveryCodes: ui.pendingRecoveryCodes
            )
            ui.showSetupTOTPSheet = false
            ui.setupVerifyCode = ""
        } catch {
            ui.setupTOTPError = error.localizedDescription
        }
    }

    private func confirmDisableTOTP() {
        guard !ui.disableTOTPPassword.isEmpty, !ui.isDisablingTOTP else { return }
        ui.disableTOTPError = nil
        ui.isDisablingTOTP = true
        let pwd = ui.disableTOTPPassword
        Task {
            defer { ui.isDisablingTOTP = false }
            do {
                try await store.disableUnlockTOTP(currentPassword: pwd)
                ui.showDisableTOTPSheet = false
                ui.disableTOTPPassword = ""
            } catch {
                ui.disableTOTPError = error.localizedDescription
            }
        }
    }

    private func handleChangeMasterPassword() {
        ui.passwordChangeMessage = nil
        ui.passwordChangeIsError = false
        guard ui.newPassword.count >= VaultTheme.minimumMasterPasswordLength else {
            ui.passwordChangeMessage = "新主密码长度至少 \(VaultTheme.minimumMasterPasswordLength) 位"
            ui.passwordChangeIsError = true
            return
        }
        guard ui.newPassword == ui.confirmNewPassword else {
            ui.passwordChangeMessage = "两次输入的新主密码不一致"
            ui.passwordChangeIsError = true
            return
        }
        let current = ui.currentPassword
        let updated = ui.newPassword
        ui.isChangingPassword = true
        Task {
            defer { ui.isChangingPassword = false }
            do {
                try await store.changeMasterPassword(currentPassword: current, newPassword: updated)
                ui.currentPassword = ""
                ui.newPassword = ""
                ui.confirmNewPassword = ""
                ui.passwordChangeMessage = "主密码已更新并重新加密"
            } catch {
                ui.passwordChangeMessage = error.localizedDescription
                ui.passwordChangeIsError = true
            }
        }
    }

    private func exportEncryptedBackup() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "KeyCove-Backup-\(Self.dateStamp()).keycove"
        panel.allowedContentTypes = [UTType(filenameExtension: "keycove") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try store.exportEncryptedBackup(to: url)
        } catch {
            store.showToast("导出失败：\(error.localizedDescription)", style: .error)
        }
    }

    private func pickBackupToRestore() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "keycove") ?? .data, .json]
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        ui.restoreFileURL = url
        ui.restorePassword = ""
        ui.restoreError = nil
        ui.showRestorePrompt = true
    }

    private func performRestoreBackup() {
        guard let url = ui.restoreFileURL, !ui.restorePassword.isEmpty, !ui.isRestoring else { return }
        ui.restoreError = nil
        ui.isRestoring = true
        let pwd = ui.restorePassword
        Task {
            defer { ui.isRestoring = false }
            do {
                try await store.importEncryptedBackup(from: url, masterPassword: pwd)
                ui.showRestorePrompt = false
                ui.restorePassword = ""
                dismiss()
            } catch {
                ui.restoreError = error.localizedDescription
            }
        }
    }

    private func performPaperBackupAction() {
        guard !ui.paperVerifyPassword.isEmpty, !ui.isVerifyingPaper else { return }
        ui.paperError = nil
        ui.isVerifyingPaper = true
        let pwd = ui.paperVerifyPassword
        let action = ui.pendingPaperAction
        Task {
            let ok = await store.verifyMasterPassword(pwd)
            ui.isVerifyingPaper = false
            guard ok else {
                ui.paperError = "主密码错误"
                return
            }
            ui.showPaperVerifyPrompt = false
            ui.paperVerifyPassword = ""

            switch action {
            case .exportPDF:
                let panel = NSSavePanel()
                panel.nameFieldStringValue = "KeyCove-PaperBackup-\(Self.dateStamp()).pdf"
                panel.allowedContentTypes = [.pdf]
                guard panel.runModal() == .OK, let url = panel.url else { return }
                do {
                    let data = try PDFExporter.generatePDFData(items: store.document.items)
                    try data.write(to: url, options: .atomic)
                    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                    store.showToast("纸质备份 PDF 已导出，请妥善保管")
                } catch {
                    store.showToast("导出 PDF 失败：\(error.localizedDescription)", style: .error)
                }
            case .printDirect:
                do {
                    try PDFExporter.printItems(store.document.items)
                } catch {
                    store.showToast("打印失败：\(error.localizedDescription)", style: .error)
                }
            }
        }
    }

    private static func dateStamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmm"
        return f.string(from: Date())
    }
}
