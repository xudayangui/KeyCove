import AppKit
import Combine
import CryptoKit
import Foundation
import Security

enum VaultLockState: Equatable {
    case needsSetup
    case locked
    case awaitingTOTP
    case unlocked
}

enum UnlockTOTPError: LocalizedError {
    case invalidCode
    case notPending
    case tooManyAttempts

    var errorDescription: String? {
        switch self {
        case .invalidCode:
            return "谷歌验证码或应急恢复码不正确，请检查手机时间是否同步"
        case .notPending:
            return "验证会话已过期，请重新输入主密码"
        case .tooManyAttempts:
            return "连续验证失败次数过多，请重新输入主密码"
        }
    }
}

private struct PendingUnlockSession {
    var document: VaultDocument
    let key: SymmetricKey
    let salt: Data
    let iterations: Int
    let createdAt: Date = Date()
    var failedAttempts: Int = 0
}

enum ToastStyle: Equatable {
    case success
    case error
}

@MainActor
final class VaultStore: ObservableObject {
    @Published private(set) var lockState: VaultLockState = .needsSetup
    @Published private(set) var document: VaultDocument = VaultDocument()
    @Published var settings: VaultSettings = .default
    @Published var toastMessage: String?
    @Published var toastStyle: ToastStyle = .success
    @Published var errorMessage: String?
    @Published private(set) var hasPendingSensitiveClipboard = false
    @Published private(set) var requiresUnlockTOTPOnLockScreen = false

    private var activeKey: SymmetricKey?
    private var activeSalt: Data?
    private var activeIterations: Int = CryptoEngine.defaultIterations
    private var pendingUnlock: PendingUnlockSession?
    private var lastActivityDate: Date = Date()

    private var autoLockTimer: Timer?
    private var clipboardClearWorkItem: DispatchWorkItem?
    private var toastClearWorkItem: DispatchWorkItem?
    private var lastCopiedChangeCount: Int?
    private var resignActiveObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?

    let vaultDirectoryURL: URL
    let vaultFileURL: URL
    private let settingsKey = "KeyCove.VaultSettings.v1"
    private let unlockTOTPFlagKey = "KeyCove.HasUnlockTOTP.v1"

    init(customDirectory: URL? = nil) {
        if let customDirectory {
            self.vaultDirectoryURL = customDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.vaultDirectoryURL = appSupport.appendingPathComponent("KeyCove", isDirectory: true)
        }
        self.vaultFileURL = vaultDirectoryURL.appendingPathComponent("vault.keycove")

        loadSettings()
        requiresUnlockTOTPOnLockScreen = UserDefaults.standard.bool(forKey: unlockTOTPFlagKey)
        cleanupLegacyTouchIDKeychain()
        refreshVaultExistence()
        setupLifecycleMonitors()
    }

    deinit {
        autoLockTimer?.invalidate()
        if let observer = resignActiveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = terminateObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Unlock 2FA Info

    var isUnlockTOTPEnabled: Bool {
        document.unlockTOTP != nil
    }

    var remainingRecoveryCodesCount: Int {
        document.unlockTOTP?.recoveryCodeHashes.count ?? 0
    }

    // MARK: - Setup & Unlock

    func refreshVaultExistence() {
        if FileManager.default.fileExists(atPath: vaultFileURL.path) {
            if lockState != .unlocked && lockState != .awaitingTOTP {
                lockState = .locked
            }
        } else {
            lockState = .needsSetup
        }
    }

    func createVault(masterPassword: String) async throws {
        errorMessage = nil
        let initialDoc = VaultDocument(version: 1, items: [], updatedAt: Date())
        let sealed = try await Task.detached(priority: .userInitiated) {
            try CryptoEngine.seal(document: initialDoc, masterPassword: masterPassword)
        }.value

        try persistEnvelope(sealed.envelope)
        self.pendingUnlock = nil
        self.document = initialDoc
        self.activeKey = sealed.key
        self.activeSalt = sealed.salt
        self.activeIterations = sealed.envelope.iterations
        self.lockState = .unlocked
        self.lastActivityDate = Date()
        setUnlockTOTPFlag(false)

        showToast("密码库已创建并完成本地加密")
    }

    func unlock(masterPassword: String, totpCode: String = "") async throws {
        errorMessage = nil
        let fileURL = vaultFileURL
        let (opened, iterations) = try await Task.detached(priority: .userInitiated) {
            let data = try Data(contentsOf: fileURL)
            let envelope = try CryptoEngine.decodeEnvelope(data)
            let opened = try CryptoEngine.open(envelope: envelope, masterPassword: masterPassword)
            return (opened, envelope.iterations)
        }.value

        if let totp = opened.document.unlockTOTP {
            setUnlockTOTPFlag(true)
            let trimmedCode = totpCode.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedCode.isEmpty {
                var doc = opened.document
                var updatedTotp = totp
                var usedRecovery = false
                if TOTPGenerator.verifyCode(trimmedCode, secret: totp.secret) {
                    // 动态码通过
                } else {
                    let hash = TOTPGenerator.hashRecoveryCode(trimmedCode)
                    if let idx = updatedTotp.recoveryCodeHashes.firstIndex(of: hash) {
                        updatedTotp.recoveryCodeHashes.remove(at: idx)
                        doc.unlockTOTP = updatedTotp
                        usedRecovery = true
                    } else {
                        throw UnlockTOTPError.invalidCode
                    }
                }
                self.pendingUnlock = nil
                self.document = doc
                self.activeKey = opened.key
                self.activeSalt = opened.salt
                self.activeIterations = iterations
                if usedRecovery {
                    guard saveVault() else {
                        self.document = VaultDocument()
                        self.activeKey = nil
                        self.activeSalt = nil
                        throw CryptoEngineError.encodingFailed
                    }
                    self.lockState = .unlocked
                    self.lastActivityDate = Date()
                    showToast("已通过应急恢复码解锁（剩余 \(updatedTotp.recoveryCodeHashes.count) 个）")
                } else {
                    self.lockState = .unlocked
                    self.lastActivityDate = Date()
                }
            } else {
                self.pendingUnlock = PendingUnlockSession(
                    document: opened.document,
                    key: opened.key,
                    salt: opened.salt,
                    iterations: iterations
                )
                self.document = VaultDocument()
                self.activeKey = nil
                self.activeSalt = nil
                self.lockState = .awaitingTOTP
            }
        } else {
            setUnlockTOTPFlag(false)
            self.pendingUnlock = nil
            self.document = opened.document
            self.activeKey = opened.key
            self.activeSalt = opened.salt
            self.activeIterations = iterations
            self.lockState = .unlocked
            self.lastActivityDate = Date()
        }
    }

    func verifyUnlockTOTP(code: String) throws {
        guard var pending = pendingUnlock, var totp = pending.document.unlockTOTP else {
            throw UnlockTOTPError.notPending
        }

        if Date().timeIntervalSince(pending.createdAt) > 120 {
            cancelPendingTOTP()
            throw UnlockTOTPError.notPending
        }

        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        var usedRecoveryCode = false

        if TOTPGenerator.verifyCode(trimmed, secret: totp.secret) {
            // 6 位动态验证码通过
        } else {
            let hash = TOTPGenerator.hashRecoveryCode(trimmed)
            if let idx = totp.recoveryCodeHashes.firstIndex(of: hash) {
                totp.recoveryCodeHashes.remove(at: idx)
                pending.document.unlockTOTP = totp
                usedRecoveryCode = true
            } else {
                pending.failedAttempts += 1
                if pending.failedAttempts >= 5 {
                    cancelPendingTOTP()
                    throw UnlockTOTPError.tooManyAttempts
                }
                pendingUnlock = pending
                throw UnlockTOTPError.invalidCode
            }
        }

        self.pendingUnlock = nil
        self.document = pending.document
        self.activeKey = pending.key
        self.activeSalt = pending.salt
        self.activeIterations = pending.iterations

        if usedRecoveryCode {
            guard saveVault() else {
                self.document = VaultDocument()
                self.activeKey = nil
                self.activeSalt = nil
                self.lockState = .locked
                throw CryptoEngineError.encodingFailed
            }
            self.lockState = .unlocked
            self.lastActivityDate = Date()
            showToast("已通过应急恢复码解锁（剩余 \(totp.recoveryCodeHashes.count) 个恢复码）")
        } else {
            self.lockState = .unlocked
            self.lastActivityDate = Date()
        }
    }

    func cancelPendingTOTP() {
        pendingUnlock = nil
        lockState = FileManager.default.fileExists(atPath: vaultFileURL.path) ? .locked : .needsSetup
    }

    func enableUnlockTOTP(secret: String, verificationCode: String, recoveryCodes: [String]) throws {
        recordActivity()
        guard TOTPGenerator.verifyCode(verificationCode, secret: secret) else {
            throw UnlockTOTPError.invalidCode
        }
        let hashes = recoveryCodes.map { TOTPGenerator.hashRecoveryCode($0) }
        document.unlockTOTP = UnlockTOTPSettings(
            secret: TOTPGenerator.normalizeSecret(secret),
            issuer: "KeyCove",
            account: "本地密码库",
            recoveryCodeHashes: hashes,
            enabledAt: Date()
        )
        document.updatedAt = Date()
        if saveVault() {
            setUnlockTOTPFlag(true)
            showToast("已启用谷歌验证器登录保护")
        }
    }

    func disableUnlockTOTP(currentPassword: String) async throws {
        recordActivity()
        let ok = await verifyMasterPassword(currentPassword)
        guard ok else {
            throw CryptoEngineError.decryptionFailed
        }
        document.unlockTOTP = nil
        document.updatedAt = Date()
        if saveVault() {
            setUnlockTOTPFlag(false)
            showToast("已关闭谷歌验证器登录保护")
        }
    }

    private func setUnlockTOTPFlag(_ enabled: Bool) {
        requiresUnlockTOTPOnLockScreen = enabled
        UserDefaults.standard.set(enabled, forKey: unlockTOTPFlagKey)
    }

    func lock() {
        clearClipboardIfOwned()
        pendingUnlock = nil
        activeKey = nil
        activeSalt = nil
        document = VaultDocument()
        lockState = FileManager.default.fileExists(atPath: vaultFileURL.path) ? .locked : .needsSetup
    }

    private func cleanupLegacyTouchIDKeychain() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.keycove.vault.masterkey",
            kSecAttrAccount as String: "default-vault",
        ]
        SecItemDelete(query as CFDictionary)
    }

    func recordActivity() {
        lastActivityDate = Date()
    }

    // MARK: - Item CRUD

    func addItem(_ item: VaultItem) {
        recordActivity()
        var newItem = item
        newItem.createdAt = Date()
        newItem.updatedAt = Date()
        document.items.insert(newItem, at: 0)
        document.updatedAt = Date()
        saveVault()
    }

    func updateItem(_ updated: VaultItem) {
        recordActivity()
        guard let idx = document.items.firstIndex(where: { $0.id == updated.id }) else { return }
        var item = updated
        let previous = document.items[idx]
        if !previous.password.isEmpty && previous.password != updated.password {
            item.passwordHistory.insert(PasswordHistoryEntry(password: previous.password), at: 0)
            if item.passwordHistory.count > 20 {
                item.passwordHistory = Array(item.passwordHistory.prefix(20))
            }
        }
        item.updatedAt = Date()
        document.items[idx] = item
        document.updatedAt = Date()
        saveVault()
    }

    func toggleFavorite(id: UUID) {
        recordActivity()
        guard let idx = document.items.firstIndex(where: { $0.id == id }) else { return }
        document.items[idx].isFavorite.toggle()
        document.items[idx].updatedAt = Date()
        saveVault()
    }

    func moveToTrash(id: UUID) {
        recordActivity()
        guard let idx = document.items.firstIndex(where: { $0.id == id }) else { return }
        document.items[idx].deletedAt = Date()
        document.items[idx].updatedAt = Date()
        if saveVault() {
            showToast("已移入回收站")
        }
    }

    func restoreFromTrash(id: UUID) {
        recordActivity()
        guard let idx = document.items.firstIndex(where: { $0.id == id }) else { return }
        document.items[idx].deletedAt = nil
        document.items[idx].updatedAt = Date()
        if saveVault() {
            showToast("已恢复条目")
        }
    }

    func permanentlyDelete(id: UUID) {
        recordActivity()
        document.items.removeAll { $0.id == id }
        document.updatedAt = Date()
        if saveVault() {
            showToast("已永久删除")
        }
    }

    func emptyTrash() {
        recordActivity()
        document.items.removeAll { $0.isDeleted }
        document.updatedAt = Date()
        if saveVault() {
            showToast("已清空回收站")
        }
    }

    func applyBatchPatch(_ patch: BatchItemPatch, to ids: Set<UUID>) {
        recordActivity()
        guard !ids.isEmpty, patch.hasChanges else { return }
        let now = Date()
        var updatedCount = 0
        for idx in document.items.indices where ids.contains(document.items[idx].id) {
            patch.apply(to: &document.items[idx], now: now)
            updatedCount += 1
        }
        guard updatedCount > 0 else { return }
        document.updatedAt = now
        if saveVault() {
            showToast("已批量更新 \(updatedCount) 条记录并加密保存")
        }
    }

    func batchMoveToTrash(ids: Set<UUID>) {
        recordActivity()
        guard !ids.isEmpty else { return }
        let now = Date()
        var count = 0
        for idx in document.items.indices where ids.contains(document.items[idx].id) && !document.items[idx].isDeleted {
            document.items[idx].deletedAt = now
            document.items[idx].updatedAt = now
            count += 1
        }
        guard count > 0 else { return }
        document.updatedAt = now
        if saveVault() {
            showToast("已将 \(count) 条记录移入回收站")
        }
    }

    func batchRestoreFromTrash(ids: Set<UUID>) {
        recordActivity()
        guard !ids.isEmpty else { return }
        let now = Date()
        var count = 0
        for idx in document.items.indices where ids.contains(document.items[idx].id) && document.items[idx].isDeleted {
            document.items[idx].deletedAt = nil
            document.items[idx].updatedAt = now
            count += 1
        }
        guard count > 0 else { return }
        document.updatedAt = now
        if saveVault() {
            showToast("已恢复 \(count) 条记录")
        }
    }

    func batchPermanentlyDelete(ids: Set<UUID>) {
        recordActivity()
        guard !ids.isEmpty else { return }
        let before = document.items.count
        document.items.removeAll { ids.contains($0.id) }
        let removed = before - document.items.count
        guard removed > 0 else { return }
        document.updatedAt = Date()
        if saveVault() {
            showToast("已永久删除 \(removed) 条记录")
        }
    }

    func importItems(
        _ items: [VaultItem],
        conflictStrategy: ImportConflictStrategy = .keepBoth,
        extraTags: [String] = []
    ) {
        recordActivity()
        guard !items.isEmpty else { return }
        let now = Date()
        let cleanedExtraTags = extraTags
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var insertedCount = 0
        var updatedCount = 0
        var skippedCount = 0

        for raw in items {
            var copy = raw
            for tag in cleanedExtraTags where !copy.tags.contains(tag) {
                copy.tags.append(tag)
            }
            copy.createdAt = now
            copy.updatedAt = now

            if let existingIdx = document.items.firstIndex(where: { !$0.isDeleted && $0.dedupFingerprint == copy.dedupFingerprint }) {
                switch conflictStrategy {
                case .skip:
                    skippedCount += 1
                case .overwrite:
                    var existing = document.items[existingIdx]
                    if !existing.password.isEmpty && existing.password != copy.password {
                        existing.passwordHistory.insert(PasswordHistoryEntry(password: existing.password, changedAt: now), at: 0)
                        if existing.passwordHistory.count > 20 {
                            existing.passwordHistory = Array(existing.passwordHistory.prefix(20))
                        }
                    }
                    existing.title = copy.title.isEmpty ? existing.title : copy.title
                    existing.url = copy.url.isEmpty ? existing.url : copy.url
                    existing.username = copy.username.isEmpty ? existing.username : copy.username
                    if !copy.password.isEmpty { existing.password = copy.password }
                    if !copy.notes.isEmpty { existing.notes = copy.notes }
                    if let newTotp = copy.totp { existing.totp = newTotp }
                    for tag in copy.tags where !existing.tags.contains(tag) {
                        existing.tags.append(tag)
                    }
                    existing.updatedAt = now
                    document.items[existingIdx] = existing
                    updatedCount += 1
                case .keepBoth:
                    document.items.insert(copy, at: 0)
                    insertedCount += 1
                }
            } else {
                document.items.insert(copy, at: 0)
                insertedCount += 1
            }
        }

        guard insertedCount > 0 || updatedCount > 0 else {
            showToast("全部 \(skippedCount) 条均为重复项，已跳过")
            return
        }
        document.updatedAt = now
        if saveVault() {
            var parts: [String] = []
            if insertedCount > 0 { parts.append("新增 \(insertedCount) 条") }
            if updatedCount > 0 { parts.append("覆盖更新 \(updatedCount) 条") }
            if skippedCount > 0 { parts.append("跳过 \(skippedCount) 条") }
            showToast("导入完成：" + parts.joined(separator: "，"))
        }
    }

    var activeFingerprints: Set<String> {
        Set(document.items.filter { !$0.isDeleted }.map(\.dedupFingerprint))
    }

    // MARK: - Settings & Master Password

    func verifyMasterPassword(_ password: String) async -> Bool {
        let fileURL = vaultFileURL
        return await Task.detached(priority: .userInitiated) {
            guard
                let data = try? Data(contentsOf: fileURL),
                let envelope = try? CryptoEngine.decodeEnvelope(data),
                (try? CryptoEngine.open(envelope: envelope, masterPassword: password)) != nil
            else {
                return false
            }
            return true
        }.value
    }

    func changeMasterPassword(currentPassword: String, newPassword: String) async throws {
        recordActivity()
        let verified = await verifyMasterPassword(currentPassword)
        guard verified else {
            throw CryptoEngineError.decryptionFailed
        }
        let docSnapshot = document
        let sealed = try await Task.detached(priority: .userInitiated) {
            try CryptoEngine.seal(document: docSnapshot, masterPassword: newPassword)
        }.value

        try persistEnvelope(sealed.envelope)
        self.activeKey = sealed.key
        self.activeSalt = sealed.salt
        self.activeIterations = sealed.envelope.iterations
        showToast("主密码已更新并重新加密密码库")
    }

    func exportEncryptedBackup(to destinationURL: URL) throws {
        recordActivity()
        guard saveVault() else {
            throw CryptoEngineError.encodingFailed
        }
        let data = try Data(contentsOf: vaultFileURL)
        try data.write(to: destinationURL, options: .atomic)
        showToast("加密备份已导出")
    }

    func importEncryptedBackup(from sourceURL: URL, masterPassword: String) async throws {
        let (envelope, opened) = try await Task.detached(priority: .userInitiated) {
            let data = try Data(contentsOf: sourceURL)
            let envelope = try CryptoEngine.decodeEnvelope(data)
            let opened = try CryptoEngine.open(envelope: envelope, masterPassword: masterPassword)
            return (envelope, opened)
        }.value

        try persistEnvelope(envelope)
        self.pendingUnlock = nil
        self.document = opened.document
        self.activeKey = opened.key
        self.activeSalt = opened.salt
        self.activeIterations = envelope.iterations
        self.lockState = .unlocked
        self.lastActivityDate = Date()
        setUnlockTOTPFlag(opened.document.unlockTOTP != nil)
        showToast("已从加密备份恢复 \(opened.document.items.count) 条记录")
    }

    func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: settingsKey)
        }
    }

    private func loadSettings() {
        if let data = UserDefaults.standard.data(forKey: settingsKey),
           let decoded = try? JSONDecoder().decode(VaultSettings.self, from: data)
        {
            self.settings = decoded
        }
    }

    // MARK: - Secure Clipboard & Toast

    func copySensitive(_ value: String, label: String) {
        recordActivity()
        guard !value.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
        pb.declareTypes([.string, concealedType, transientType], owner: nil)
        pb.setString(value, forType: .string)
        pb.setData(Data(), forType: concealedType)
        pb.setData(Data(), forType: transientType)

        let expectedChangeCount = pb.changeCount
        lastCopiedChangeCount = expectedChangeCount
        hasPendingSensitiveClipboard = true

        clipboardClearWorkItem?.cancel()
        let clearSeconds = settings.clipboardClearSeconds
        if clearSeconds > 0 {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                if NSPasteboard.general.changeCount == expectedChangeCount {
                    NSPasteboard.general.clearContents()
                    self.hasPendingSensitiveClipboard = false
                    self.lastCopiedChangeCount = nil
                    self.showToast("已自动清空剪贴板")
                } else {
                    self.hasPendingSensitiveClipboard = false
                }
            }
            clipboardClearWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(clearSeconds), execute: work)
            showToast("已复制\(label)（\(clearSeconds) 秒后自动清空）")
        } else {
            showToast("已复制\(label)")
        }
    }

    func clearClipboardNow() {
        clipboardClearWorkItem?.cancel()
        clipboardClearWorkItem = nil
        NSPasteboard.general.clearContents()
        lastCopiedChangeCount = nil
        hasPendingSensitiveClipboard = false
        showToast("已清空剪贴板")
    }

    private func clearClipboardIfOwned() {
        clipboardClearWorkItem?.cancel()
        clipboardClearWorkItem = nil
        if let expected = lastCopiedChangeCount, NSPasteboard.general.changeCount == expected {
            NSPasteboard.general.clearContents()
        }
        lastCopiedChangeCount = nil
        hasPendingSensitiveClipboard = false
    }

    func showToast(_ message: String, style: ToastStyle = .success) {
        toastMessage = message
        toastStyle = style
        toastClearWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.toastMessage = nil
        }
        toastClearWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8, execute: work)
    }

    // MARK: - Persistence & Lifecycle

    @discardableResult
    private func saveVault() -> Bool {
        guard let key = activeKey, let salt = activeSalt else { return false }
        do {
            let envelope = try CryptoEngine.seal(
                document: document,
                key: key,
                salt: salt,
                iterations: activeIterations
            )
            try persistEnvelope(envelope)
            errorMessage = nil
            return true
        } catch {
            errorMessage = "保存密码库失败：\(error.localizedDescription)"
            showToast("保存失败：\(error.localizedDescription)", style: .error)
            return false
        }
    }

    private func persistEnvelope(_ envelope: EncryptedVaultEnvelope) throws {
        try FileManager.default.createDirectory(
            at: vaultDirectoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let data = try CryptoEngine.encodeEnvelope(envelope)
        try data.write(to: vaultFileURL, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: vaultFileURL.path
        )
    }

    private func setupLifecycleMonitors() {
        autoLockTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.lockState == .awaitingTOTP,
                   let pending = self.pendingUnlock,
                   Date().timeIntervalSince(pending.createdAt) >= 120
                {
                    self.cancelPendingTOTP()
                    return
                }
                guard self.lockState == .unlocked else { return }
                let minutes = self.settings.autoLockMinutes
                guard minutes > 0 else { return }
                if Date().timeIntervalSince(self.lastActivityDate) >= Double(minutes * 60) {
                    self.lock()
                }
            }
        }

        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.lockState == .unlocked, self.settings.lockOnBackground else { return }
                self.lock()
            }
        }

        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.clearClipboardIfOwned()
            }
        }
    }
}
