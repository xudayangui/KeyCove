import Combine
import SwiftUI

@MainActor
private final class ItemEditorState: ObservableObject {
    @Published var title: String
    @Published var category: VaultCategory
    @Published var url: String
    @Published var username: String
    @Published var password: String
    @Published var showPassword = false
    @Published var notes: String
    @Published var isFavorite: Bool

    // 钱包助记词专属字段
    @Published var walletNetwork: String
    @Published var walletAddress: String
    @Published var walletMnemonicText: String
    @Published var walletPassphrase: String
    @Published var showWalletPassphrase = false

    @Published var showGenerator = false
    @Published var genOptions = PasswordGeneratorOptions()

    init(existingItem: VaultItem?, defaultCategory: VaultCategory) {
        self.title = existingItem?.title ?? ""
        self.category = existingItem?.category ?? defaultCategory
        self.url = existingItem?.url ?? ""
        self.username = existingItem?.username ?? ""
        self.password = existingItem?.password ?? ""
        self.notes = existingItem?.notes ?? ""
        self.isFavorite = existingItem?.isFavorite ?? false

        self.walletNetwork = existingItem?.wallet?.network ?? ""
        self.walletAddress = existingItem?.wallet?.address ?? ""
        self.walletMnemonicText = existingItem?.wallet?.phraseText ?? ""
        self.walletPassphrase = existingItem?.wallet?.passphrase ?? ""
    }
}

struct ItemEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    let existingItem: VaultItem?
    let onSave: (VaultItem) -> Void
    @StateObject private var ui: ItemEditorState

    init(
        existingItem: VaultItem?,
        defaultCategory: VaultCategory = .login,
        onSave: @escaping (VaultItem) -> Void
    ) {
        self.existingItem = existingItem
        self.onSave = onSave
        _ui = StateObject(wrappedValue: ItemEditorState(existingItem: existingItem, defaultCategory: defaultCategory))
    }

    private var parsedWalletWords: [String] {
        WalletMnemonicInfo.parseWords(from: ui.walletMnemonicText)
    }

    private var canSave: Bool {
        let hasTitle = !ui.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if ui.category == .wallet {
            return hasTitle && !parsedWalletWords.isEmpty
        }
        return hasTitle
    }

    private var sheetTitle: String {
        if existingItem != nil { return "编辑" }
        switch ui.category {
        case .login: return "新建密码"
        case .wallet: return "新建钱包"
        case .license: return "新建密钥"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部栏
            HStack(spacing: 10) {
                Text(sheetTitle)
                    .font(.headline)

                Spacer()

                Picker("", selection: $ui.category) {
                    ForEach(VaultCategory.allCases) { cat in
                        Text(cat.displayName).tag(cat)
                    }
                }
                .labelsHidden()
                .frame(width: 112)

                Button {
                    ui.isFavorite.toggle()
                } label: {
                    Image(systemName: ui.isFavorite ? "star.fill" : "star")
                        .foregroundStyle(ui.isFavorite ? .yellow : .secondary)
                }
                .buttonStyle(.bordered)
                .help(ui.isFavorite ? "取消收藏" : "收藏")
            }
            .padding(16)
            .overlay(Divider(), alignment: .bottom)

            // 干净的表单主体（充裕空间、不压盖）
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if ui.category == .wallet {
                        walletFields
                    } else {
                        loginFields
                    }
                }
                .padding(20)
            }

            // 底部按钮
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") { save() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSave)
            }
            .padding(16)
            .overlay(Divider(), alignment: .top)
        }
        .frame(width: 470, height: ui.category == .wallet ? 510 : 475)
    }

    // MARK: - Login / License Fields

    private var loginFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            labeledField("标题") {
                TextField("", text: $ui.title, prompt: Text("例如 GitHub、Steam"))
                    .textFieldStyle(.roundedBorder)
            }

            labeledField("账号") {
                TextField("", text: $ui.username, prompt: Text("邮箱 / 用户名 / 手机号"))
                    .textFieldStyle(.roundedBorder)
            }

            labeledField("密码") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        ZStack(alignment: .trailing) {
                            Group {
                                if ui.showPassword {
                                    TextField("", text: $ui.password, prompt: Text("输入密码"))
                                } else {
                                    SecureField("", text: $ui.password, prompt: Text("输入密码"))
                                }
                            }
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.body, design: .monospaced))

                            Button {
                                ui.showPassword.toggle()
                            } label: {
                                Image(systemName: ui.showPassword ? "eye.slash" : "eye")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 8)
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            ui.showGenerator.toggle()
                        } label: {
                            Label("生成", systemImage: "wand.and.stars")
                        }
                        .popover(isPresented: $ui.showGenerator) {
                            PasswordGeneratorPopover(options: $ui.genOptions) { generated in
                                ui.password = generated
                                ui.showPassword = true
                                ui.showGenerator = false
                            }
                        }
                    }

                    if !ui.password.isEmpty {
                        StrengthBarView(password: ui.password)
                    }
                }
            }

            labeledField("网址（可选）") {
                TextField("", text: $ui.url, prompt: Text(verbatim: "example.com"))
                    .textFieldStyle(.roundedBorder)
            }

            labeledField("备注（可选）") {
                TextField("", text: $ui.notes, prompt: Text("补充说明"), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(2...3)
            }
        }
    }

    // MARK: - Wallet Mnemonic Fields

    private var walletFields: some View {
        let count = parsedWalletWords.count
        let isStandard = [12, 15, 18, 21, 24].contains(count)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                labeledField("钱包名称") {
                    TextField("", text: $ui.title, prompt: Text("如 MetaMask 主钱包"))
                        .textFieldStyle(.roundedBorder)
                }

                labeledField("所属链（可选）") {
                    TextField("", text: $ui.walletNetwork, prompt: Text("ETH / BTC / SOL"))
                        .textFieldStyle(.roundedBorder)
                }
                .frame(width: 145)
            }

            labeledField("钱包地址（可选）") {
                TextField("", text: $ui.walletAddress, prompt: Text("0x... 或 bc1..."))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("助记词")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if count > 0 {
                        Label(
                            isStandard ? "已识别 \(count) 词" : "当前 \(count) 词（常见 12 / 24 词）",
                            systemImage: isStandard ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(isStandard ? .green : .orange)
                    } else {
                        Text("空格或换行分隔，支持带序号粘贴")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                TextEditor(text: $ui.walletMnemonicText)
                    .font(.system(.callout, design: .monospaced))
                    .frame(height: 88)
                    .padding(6)
                    .background(VaultTheme.cardBackground(colorScheme), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(VaultTheme.cardBorder(colorScheme), lineWidth: 1)
                    )
            }

            labeledField("额外口令 Passphrase（可选）") {
                ZStack(alignment: .trailing) {
                    Group {
                        if ui.showWalletPassphrase {
                            TextField("", text: $ui.walletPassphrase, prompt: Text("未设置请留空"))
                        } else {
                            SecureField("", text: $ui.walletPassphrase, prompt: Text("未设置请留空"))
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))

                    Button {
                        ui.showWalletPassphrase.toggle()
                    } label: {
                        Image(systemName: ui.showWalletPassphrase ? "eye.slash" : "eye")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                    }
                    .buttonStyle(.plain)
                }
            }

            labeledField("备注（可选）") {
                TextField("", text: $ui.notes, prompt: Text("派生路径或存放说明"))
                    .textFieldStyle(.roundedBorder)
            }
        }
    }

    private func labeledField<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func save() {
        let finalWallet: WalletMnemonicInfo?
        if ui.category == .wallet {
            finalWallet = WalletMnemonicInfo(
                words: parsedWalletWords,
                network: ui.walletNetwork.trimmingCharacters(in: .whitespacesAndNewlines),
                address: ui.walletAddress.trimmingCharacters(in: .whitespacesAndNewlines),
                passphrase: ui.walletPassphrase
            )
        } else {
            finalWallet = nil
        }

        let item = VaultItem(
            id: existingItem?.id ?? UUID(),
            title: ui.title.trimmingCharacters(in: .whitespacesAndNewlines),
            url: ui.category == .wallet ? "" : ui.url.trimmingCharacters(in: .whitespacesAndNewlines),
            username: ui.category == .wallet ? ui.walletNetwork.trimmingCharacters(in: .whitespacesAndNewlines) : ui.username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: ui.category == .wallet ? "" : ui.password,
            notes: ui.notes.trimmingCharacters(in: .whitespacesAndNewlines),
            category: ui.category,
            tags: existingItem?.tags ?? [],
            isFavorite: ui.isFavorite,
            totp: existingItem?.totp,
            wallet: finalWallet,
            passwordHistory: existingItem?.passwordHistory ?? [],
            createdAt: existingItem?.createdAt ?? Date(),
            updatedAt: Date(),
            deletedAt: existingItem?.deletedAt
        )
        onSave(item)
        dismiss()
    }
}
