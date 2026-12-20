import AppKit
import Combine
import SwiftUI

@MainActor
private final class LockScreenState: ObservableObject {
    @Published var masterPassword = ""
    @Published var confirmPassword = ""
    @Published var showPassword = false
    @Published var totpCode = ""
    @Published var isProcessing = false
    @Published var localError: String?
}

private enum LockFocusField: Hashable {
    case masterPassword
    case totpCode
}

struct LockScreenView: View {
    @EnvironmentObject private var store: VaultStore
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var ui = LockScreenState()
    @FocusState private var focusedField: LockFocusField?

    private var isSetupMode: Bool {
        store.lockState == .needsSetup
    }

    private var showTOTPField: Bool {
        !isSetupMode && (store.requiresUnlockTOTPOnLockScreen || store.lockState == .awaitingTOTP)
    }

    private var canSubmit: Bool {
        if ui.isProcessing { return false }
        if isSetupMode {
            return !ui.masterPassword.isEmpty && !ui.confirmPassword.isEmpty
        }
        if store.lockState == .awaitingTOTP {
            return !ui.totpCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if showTOTPField {
            return !ui.masterPassword.isEmpty && !ui.totpCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return !ui.masterPassword.isEmpty
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(nsColor: .windowBackgroundColor),
                    Color.accentColor.opacity(colorScheme == .dark ? 0.12 : 0.06),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 22) {
                VStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 80, height: 80)
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.14), radius: 12, y: 5)

                    Text("KeyCove")
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                }

                VStack(spacing: 12) {
                    ZStack(alignment: .trailing) {
                        Group {
                            if ui.showPassword {
                                TextField(isSetupMode ? "设置主密码（至少 8 位）" : "主密码", text: $ui.masterPassword)
                            } else {
                                SecureField(isSetupMode ? "设置主密码（至少 8 位）" : "主密码", text: $ui.masterPassword)
                            }
                        }
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.large)
                        .focused($focusedField, equals: .masterPassword)
                        .disabled(store.lockState == .awaitingTOTP)
                        .onSubmit { handleSubmit() }

                        Button {
                            ui.showPassword.toggle()
                        } label: {
                            Image(systemName: ui.showPassword ? "eye.slash" : "eye")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    if isSetupMode {
                        Group {
                            if ui.showPassword {
                                TextField("确认主密码", text: $ui.confirmPassword)
                            } else {
                                SecureField("确认主密码", text: $ui.confirmPassword)
                            }
                        }
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.large)
                        .onSubmit { handleSubmit() }

                        if !ui.masterPassword.isEmpty {
                            StrengthBarView(password: ui.masterPassword)
                        }
                    }

                    if showTOTPField {
                        TextField("6 位谷歌验证码或应急恢复码", text: $ui.totpCode)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.large)
                            .font(.system(.body, design: .monospaced))
                            .focused($focusedField, equals: .totpCode)
                            .onSubmit { handleSubmit() }
                    }

                    if let error = ui.localError ?? store.errorMessage {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                            Text(error)
                        }
                        .font(.caption)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Button(action: handleSubmit) {
                        HStack(spacing: 8) {
                            if ui.isProcessing {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text(ui.isProcessing ? "验证中..." : (isSetupMode ? "创建密码库" : "解锁"))
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSubmit)

                    if store.lockState == .awaitingTOTP {
                        Button("返回重新输入主密码") {
                            ui.totpCode = ""
                            ui.localError = nil
                            store.cancelPendingTOTP()
                            focusedField = .masterPassword
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    }
                }
                .padding(24)
                .frame(width: 360)
                .background(VaultTheme.cardBackground(colorScheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(VaultTheme.cardBorder(colorScheme), lineWidth: 1)
                )
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.25 : 0.06), radius: 16, y: 6)
            }
            .padding(32)
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .onAppear {
            focusedField = store.lockState == .awaitingTOTP ? .totpCode : .masterPassword
        }
        .onChange(of: store.lockState) { _, newState in
            if newState == .awaitingTOTP {
                focusedField = .totpCode
            } else if newState == .locked || newState == .needsSetup {
                focusedField = .masterPassword
            }
        }
    }

    private func handleSubmit() {
        guard canSubmit else { return }
        ui.localError = nil

        if isSetupMode {
            guard ui.masterPassword.count >= VaultTheme.minimumMasterPasswordLength else {
                ui.localError = "主密码长度至少 \(VaultTheme.minimumMasterPasswordLength) 位"
                return
            }
            guard ui.masterPassword == ui.confirmPassword else {
                ui.localError = "两次输入的主密码不一致"
                return
            }
            ui.isProcessing = true
            let pwd = ui.masterPassword
            Task {
                defer { ui.isProcessing = false }
                do {
                    try await store.createVault(masterPassword: pwd)
                    ui.masterPassword = ""
                    ui.confirmPassword = ""
                } catch {
                    ui.localError = error.localizedDescription
                }
            }
            return
        }

        if store.lockState == .awaitingTOTP {
            do {
                try store.verifyUnlockTOTP(code: ui.totpCode)
                ui.masterPassword = ""
                ui.totpCode = ""
            } catch {
                ui.localError = error.localizedDescription
            }
            return
        }

        ui.isProcessing = true
        let pwd = ui.masterPassword
        let code = ui.totpCode
        Task {
            defer { ui.isProcessing = false }
            do {
                try await store.unlock(masterPassword: pwd, totpCode: code)
                if store.lockState == .unlocked {
                    ui.masterPassword = ""
                    ui.totpCode = ""
                }
            } catch {
                ui.localError = error.localizedDescription
            }
        }
    }
}
