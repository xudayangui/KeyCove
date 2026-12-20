import Foundation

enum VaultCategory: String, Codable, CaseIterable, Identifiable {
    case login = "login"
    case wallet = "wallet"
    case license = "license"

    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? "login"
        self = VaultCategory(rawValue: raw) ?? .login
    }

    var displayName: String {
        switch self {
        case .login: return "登录密码"
        case .wallet: return "钱包助记词"
        case .license: return "软件密钥"
        }
    }

    var systemImage: String {
        switch self {
        case .login: return "key.fill"
        case .wallet: return "wallet.pass.fill"
        case .license: return "checkmark.seal.fill"
        }
    }
}

struct WalletMnemonicInfo: Codable, Equatable, Hashable {
    var words: [String]
    var network: String
    var address: String
    var passphrase: String

    init(
        words: [String] = [],
        network: String = "",
        address: String = "",
        passphrase: String = ""
    ) {
        self.words = words
        self.network = network
        self.address = address
        self.passphrase = passphrase
    }

    var phraseText: String {
        words.joined(separator: " ")
    }

    var isStandardWordCount: Bool {
        [12, 15, 18, 21, 24].contains(words.count)
    }

    /// 清洗用户粘贴的助记词（支持空格、换行、逗号及 "1. word" / "1) word" 序号格式）
    static func parseWords(from raw: String) -> [String] {
        let normalized = raw
            .replacingOccurrences(of: "，", with: " ")
            .replacingOccurrences(of: ",", with: " ")
            .replacingOccurrences(of: "、", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")

        var tokens: [String] = []
        for piece in normalized.split(whereSeparator: { $0.isWhitespace }) {
            var s = String(piece).trimmingCharacters(in: .whitespacesAndNewlines)
            if let range = s.range(of: #"^#?\d+[\.\):：、]?"#, options: .regularExpression) {
                let stripped = String(s[range.upperBound...])
                if stripped.isEmpty {
                    continue
                }
                s = stripped
            }
            if !s.isEmpty {
                tokens.append(s.lowercased())
            }
        }
        return tokens
    }
}

enum TOTPAlgorithm: String, Codable, CaseIterable, Identifiable {
    case sha1 = "SHA1"
    case sha256 = "SHA256"
    case sha512 = "SHA512"

    var id: String { rawValue }
}

struct TOTPConfig: Codable, Equatable, Hashable {
    var secret: String
    var issuer: String
    var account: String
    var algorithm: TOTPAlgorithm
    var digits: Int
    var period: Int

    init(
        secret: String,
        issuer: String = "",
        account: String = "",
        algorithm: TOTPAlgorithm = .sha1,
        digits: Int = 6,
        period: Int = 30
    ) {
        self.secret = secret
        self.issuer = issuer
        self.account = account
        self.algorithm = algorithm
        self.digits = digits
        self.period = period
    }
}

struct PasswordHistoryEntry: Codable, Equatable, Identifiable {
    var id: UUID
    var password: String
    var changedAt: Date

    init(id: UUID = UUID(), password: String, changedAt: Date = Date()) {
        self.id = id
        self.password = password
        self.changedAt = changedAt
    }
}

struct VaultItem: Codable, Equatable, Identifiable {
    var id: UUID
    var title: String
    var url: String
    var username: String
    var password: String
    var notes: String
    var category: VaultCategory
    var tags: [String]
    var isFavorite: Bool
    var totp: TOTPConfig?
    var wallet: WalletMnemonicInfo?
    var passwordHistory: [PasswordHistoryEntry]
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?

    init(
        id: UUID = UUID(),
        title: String,
        url: String = "",
        username: String = "",
        password: String = "",
        notes: String = "",
        category: VaultCategory = .login,
        tags: [String] = [],
        isFavorite: Bool = false,
        totp: TOTPConfig? = nil,
        wallet: WalletMnemonicInfo? = nil,
        passwordHistory: [PasswordHistoryEntry] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        deletedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.url = url
        self.username = username
        self.password = password
        self.notes = notes
        self.category = category
        self.tags = tags
        self.isFavorite = isFavorite
        self.totp = totp
        self.wallet = wallet
        self.passwordHistory = passwordHistory
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }

    var isDeleted: Bool { deletedAt != nil }

    var hasTOTP: Bool {
        guard let secret = totp?.secret else { return false }
        return !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasWallet: Bool {
        guard let wallet else { return false }
        return !wallet.words.isEmpty
    }

    var domainHost: String {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let withScheme = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        return URL(string: withScheme)?.host ?? trimmed
    }

    var dedupFingerprint: String {
        let normTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normHost = domainHost.lowercased()
        let normUser = username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let key = normHost.isEmpty ? normTitle : normHost
        return "\(key)|\(normUser)"
    }
}

struct UnlockTOTPSettings: Codable, Equatable {
    var secret: String
    var issuer: String
    var account: String
    var recoveryCodeHashes: [String]
    var enabledAt: Date

    init(
        secret: String,
        issuer: String = "KeyCove",
        account: String = "本地密码库",
        recoveryCodeHashes: [String] = [],
        enabledAt: Date = Date()
    ) {
        self.secret = secret
        self.issuer = issuer
        self.account = account
        self.recoveryCodeHashes = recoveryCodeHashes
        self.enabledAt = enabledAt
    }
}

struct VaultDocument: Codable, Equatable {
    var version: Int
    var items: [VaultItem]
    var updatedAt: Date
    var unlockTOTP: UnlockTOTPSettings?

    init(
        version: Int = 1,
        items: [VaultItem] = [],
        updatedAt: Date = Date(),
        unlockTOTP: UnlockTOTPSettings? = nil
    ) {
        self.version = version
        self.items = items
        self.updatedAt = updatedAt
        self.unlockTOTP = unlockTOTP
    }
}

struct EncryptedVaultEnvelope: Codable, Equatable {
    var formatVersion: Int
    var kdf: String
    var iterations: Int
    var salt: String
    var nonce: String
    var ciphertext: String
    var tag: String
    var updatedAt: Date
}

struct VaultSettings: Codable, Equatable {
    var autoLockMinutes: Int
    var clipboardClearSeconds: Int
    var lockOnBackground: Bool

    static let `default` = VaultSettings(
        autoLockMinutes: 5,
        clipboardClearSeconds: 20,
        lockOnBackground: false
    )
}

enum BatchFavoriteAction: String, CaseIterable, Identifiable {
    case unchanged = "保持不变"
    case favorite = "全部收藏"
    case unfavorite = "取消收藏"

    var id: String { rawValue }
}

enum BatchTitleMode: String, CaseIterable, Identifiable {
    case unchanged = "保持不变"
    case replace = "统一替换为新标题"
    case prepend = "原标题前加前缀"
    case append = "原标题后加后缀"

    var id: String { rawValue }
}

enum BatchNotesMode: String, CaseIterable, Identifiable {
    case unchanged = "保持不变"
    case append = "追加到原备注末尾"
    case replace = "替换为新备注"

    var id: String { rawValue }
}

struct BatchItemPatch: Equatable {
    var titleMode: BatchTitleMode = .unchanged
    var title: String = ""
    var category: VaultCategory?
    var favoriteAction: BatchFavoriteAction = .unchanged
    var addTags: [String] = []
    var removeTags: [String] = []
    var updateUsername: Bool = false
    var username: String = ""
    var updateURL: Bool = false
    var url: String = ""
    var updatePassword: Bool = false
    var password: String = ""
    var notesMode: BatchNotesMode = .unchanged
    var notes: String = ""

    var hasChanges: Bool {
        (titleMode != .unchanged && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) ||
        category != nil ||
        favoriteAction != .unchanged ||
        !addTags.isEmpty ||
        !removeTags.isEmpty ||
        updateUsername ||
        updateURL ||
        updatePassword ||
        notesMode != .unchanged
    }

    func apply(to item: inout VaultItem, now: Date = Date()) {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty {
            switch titleMode {
            case .unchanged:
                break
            case .replace:
                item.title = trimmedTitle
            case .prepend:
                item.title = "\(title)\(item.title)"
            case .append:
                item.title = "\(item.title)\(title)"
            }
        }
        if let category, category != .wallet && !item.hasWallet {
            item.category = category
        }
        switch favoriteAction {
        case .unchanged:
            break
        case .favorite:
            item.isFavorite = true
        case .unfavorite:
            item.isFavorite = false
        }
        if !addTags.isEmpty {
            var existing = item.tags
            for tag in addTags where !tag.isEmpty && !existing.contains(tag) {
                existing.append(tag)
            }
            item.tags = existing
        }
        if !removeTags.isEmpty {
            let removeSet = Set(removeTags.map { $0.lowercased() })
            item.tags.removeAll { removeSet.contains($0.lowercased()) }
        }
        if !item.hasWallet {
            if updateUsername {
                item.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if updateURL {
                item.url = url.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if updatePassword {
                if !item.password.isEmpty && item.password != password {
                    item.passwordHistory.insert(PasswordHistoryEntry(password: item.password, changedAt: now), at: 0)
                    if item.passwordHistory.count > 20 {
                        item.passwordHistory = Array(item.passwordHistory.prefix(20))
                    }
                }
                item.password = password
            }
        }
        switch notesMode {
        case .unchanged:
            break
        case .append:
            let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                item.notes = item.notes.isEmpty ? trimmed : "\(item.notes)\n\(trimmed)"
            }
        case .replace:
            item.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        item.updatedAt = now
    }
}
