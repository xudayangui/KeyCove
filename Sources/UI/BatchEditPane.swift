import Combine
import SwiftUI

@MainActor
private final class BatchEditFormState: ObservableObject {
    @Published var changeCategory = false
    @Published var category: VaultCategory = .login
    @Published var favoriteAction: BatchFavoriteAction = .unchanged
    @Published var addTagsText = ""
    @Published var removeTagsText = ""

    @Published var titleMode: BatchTitleMode = .unchanged
    @Published var title = ""
    @Published var updateUsername = false
    @Published var username = ""
    @Published var updateURL = false
    @Published var url = ""
    @Published var updatePassword = false
    @Published var password = ""
    @Published var showPassword = false

    @Published var notesMode: BatchNotesMode = .unchanged
    @Published var notes = ""

    @Published var showGenerator = false
    @Published var genOptions = PasswordGeneratorOptions()
    @Published var validationError: String?
    @Published var showPermanentDeleteConfirm = false

    func reset() {
        changeCategory = false
        category = .login
        favoriteAction = .unchanged
        addTagsText = ""
        removeTagsText = ""
        titleMode = .unchanged
        title = ""
        updateUsername = false
        username = ""
        updateURL = false
        url = ""
        updatePassword = false
        password = ""
        notesMode = .unchanged
        notes = ""
        validationError = nil
    }

    func buildPatch() -> BatchItemPatch {
        func splitTags(_ raw: String) -> [String] {
            raw.replacingOccurrences(of: "，", with: ",")
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }

        return BatchItemPatch(
            titleMode: titleMode,
            title: title,
            category: changeCategory ? category : nil,
            favoriteAction: favoriteAction,
            addTags: splitTags(addTagsText),
            removeTags: splitTags(removeTagsText),
            updateUsername: updateUsername,
            username: username,
            updateURL: updateURL,
            url: url,
            updatePassword: updatePassword,
            password: password,
            notesMode: notesMode,
            notes: notes
        )
    }

    func validateBeforeApply() -> String? {
        if updateUsername && username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "已勾选「统一修改账号」，请输入新账号或取消勾选（避免误清空）"
        }
        if updateURL && url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "已勾选「统一修改网址」，请输入新网址或取消勾选（避免误清空）"
        }
        if updatePassword && password.isEmpty {
            return "已勾选「统一修改密码」，请输入新密码或取消勾选（避免误清空）"
        }
        return nil
    }
}

struct BatchEditPane: View {
    @EnvironmentObject private var store: VaultStore
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var ui = BatchEditFormState()

    let selectedItems: [VaultItem]
    let isTrashMode: Bool
    let onClearSelection: () -> Void
    var onClose: (() -> Void)? = nil

    private var selectedIDs: Set<UUID> {
        Set(selectedItems.map(\.id))
    }

    private var existingCommonTags: [String] {
        var counts: [String: Int] = [:]
        for item in selectedItems {
            for tag in item.tags {
                counts[tag, default: 0] += 1
            }
        }
        return counts.keys.sorted { (counts[$0] ?? 0) > (counts[$1] ?? 0) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.accentColor.opacity(0.16))
                        .frame(width: 40, height: 40)
                    Image(systemName: "checklist")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("已选择 \(selectedItems.count) 条记录 · 共同编辑")
                        .font(.title3.bold())
                    Text(isTrashMode ? "回收站多选：可批量恢复或永久删除" : "仅勾选或填写的字段会应用到所有选中条目，未勾选字段保持原值")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer()

                Button("关闭") {
                    if let onClose {
                        onClose()
                    } else {
                        onClearSelection()
                    }
                }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)
            }
            .padding(18)
            .overlay(Divider(), alignment: .bottom)

            if isTrashMode {
                trashBatchView
            } else {
                activeBatchForm
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .confirmationDialog(
            "确定永久删除这 \(selectedItems.count) 条记录吗？",
            isPresented: $ui.showPermanentDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("永久删除 \(selectedItems.count) 条", role: .destructive) {
                store.batchPermanentlyDelete(ids: selectedIDs)
                onClearSelection()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("永久删除后无法恢复。")
        }
    }

    private var trashBatchView: some View {
        VStack(spacing: 20) {
            selectedPreviewChips
                .padding(.top, 20)

            HStack(spacing: 12) {
                Button {
                    store.batchRestoreFromTrash(ids: selectedIDs)
                    onClearSelection()
                } label: {
                    Label("批量恢复 \(selectedItems.count) 条", systemImage: "arrow.uturn.backward")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button(role: .destructive) {
                    ui.showPermanentDeleteConfirm = true
                } label: {
                    Label("永久删除 \(selectedItems.count) 条", systemImage: "trash.slash")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }

            Spacer()
        }
        .padding(.horizontal, 24)
    }

    private var activeBatchForm: some View {
        let patch = ui.buildPatch()
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    selectedPreviewChips

                    // 1. 分类与收藏
                    groupCard("分类与收藏") {
                        HStack {
                            Toggle("统一修改分类", isOn: $ui.changeCategory)
                                .frame(width: 112, alignment: .leading)
                            Picker("", selection: $ui.category) {
                                ForEach(VaultCategory.allCases.filter { $0 != .wallet }) { cat in
                                    Label(cat.displayName, systemImage: cat.systemImage).tag(cat)
                                }
                            }
                            .labelsHidden()
                            .disabled(!ui.changeCategory)
                            Spacer()
                        }

                        Divider()

                        HStack {
                            Text("收藏状态")
                                .frame(width: 112, alignment: .leading)
                            Picker("", selection: $ui.favoriteAction) {
                                ForEach(BatchFavoriteAction.allCases) { action in
                                    Text(action.rawValue).tag(action)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(maxWidth: 280)
                            Spacer()
                        }
                    }

                    // 2. 标签批量管理
                    groupCard("标签管理（逗号分隔）") {
                        HStack {
                            Text("追加标签")
                                .frame(width: 90, alignment: .leading)
                            TextField("例如：工作, 常用, 服务器", text: $ui.addTagsText)
                                .textFieldStyle(.roundedBorder)
                        }

                        HStack {
                            Text("移除标签")
                                .frame(width: 90, alignment: .leading)
                            TextField("输入要从选中条目中移除的标签", text: $ui.removeTagsText)
                                .textFieldStyle(.roundedBorder)
                        }

                        if !existingCommonTags.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("点击下方已有标签快速加入移除列表：")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                FlowLayout(spacing: 6) {
                                    ForEach(existingCommonTags, id: \.self) { tag in
                                        Button {
                                            appendToRemoveTags(tag)
                                        } label: {
                                            HStack(spacing: 4) {
                                                Text(tag)
                                                Image(systemName: "minus.circle")
                                                    .font(.caption2)
                                            }
                                            .font(.caption)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(Color.secondary.opacity(0.14), in: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }

                    // 3. 共同字段覆盖（窄窗口自适应两行布局）
                    groupCard("共同字段覆盖（启用后生效，防止误改）") {
                        if selectedItems.contains(where: \.hasWallet) {
                            Text("注：选中项包含钱包助记词，修改分类/账号/网址/密码时将自动跳过钱包条目。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("统一修改标题")
                                    .font(.callout)
                                Spacer()
                                Picker("", selection: $ui.titleMode) {
                                    ForEach(BatchTitleMode.allCases) { mode in
                                        Text(mode.rawValue).tag(mode)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 165)
                            }
                            if ui.titleMode != .unchanged {
                                TextField(
                                    ui.titleMode == .replace ? "输入统一的新标题" : (ui.titleMode == .prepend ? "输入前缀（如 [工作] ）" : "输入后缀（如 -备份）"),
                                    text: $ui.title
                                )
                                .textFieldStyle(.roundedBorder)
                            }
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 8) {
                            Toggle("统一修改账号", isOn: $ui.updateUsername)
                            if ui.updateUsername {
                                TextField("输入新的共同账号 / 邮箱", text: $ui.username)
                                    .textFieldStyle(.roundedBorder)
                            }
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 8) {
                            Toggle("统一修改网址", isOn: $ui.updateURL)
                            if ui.updateURL {
                                TextField("输入新的共同网址（如 https://company.com）", text: $ui.url)
                                    .textFieldStyle(.roundedBorder)
                            }
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 8) {
                            Toggle("统一修改密码", isOn: $ui.updatePassword)
                            if ui.updatePassword {
                                HStack(spacing: 8) {
                                    Group {
                                        if ui.showPassword {
                                            TextField("新的共同密码（旧密码自动保留至历史记录）", text: $ui.password)
                                        } else {
                                            SecureField("新的共同密码（旧密码自动保留至历史记录）", text: $ui.password)
                                        }
                                    }
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(.body, design: .monospaced))

                                    Button {
                                        ui.showPassword.toggle()
                                    } label: {
                                        Image(systemName: ui.showPassword ? "eye.slash" : "eye")
                                    }
                                    .help(ui.showPassword ? "隐藏密码" : "显示密码")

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

                        Divider()

                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("备注处理")
                                    .font(.callout)
                                Spacer()
                                Picker("", selection: $ui.notesMode) {
                                    ForEach(BatchNotesMode.allCases) { mode in
                                        Text(mode.rawValue).tag(mode)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 165)
                            }

                            if ui.notesMode != .unchanged {
                                TextEditor(text: $ui.notes)
                                    .font(.body)
                                    .frame(height: 70)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6)
                                            .strokeBorder(VaultTheme.cardBorder(colorScheme), lineWidth: 1)
                                    )
                            }
                        }
                    }

                    if let err = ui.validationError {
                        Label(err, systemImage: "exclamationmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                .padding(20)
            }

            HStack(spacing: 12) {
                Button(role: .destructive) {
                    store.batchMoveToTrash(ids: selectedIDs)
                    onClearSelection()
                } label: {
                    Label("移入回收站 (\(selectedItems.count))", systemImage: "trash")
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("重置表单") {
                    ui.reset()
                }
                .disabled(!patch.hasChanges)

                Button {
                    if let err = ui.validateBeforeApply() {
                        ui.validationError = err
                        return
                    }
                    ui.validationError = nil
                    store.applyBatchPatch(patch, to: selectedIDs)
                    ui.reset()
                    onClose?()
                } label: {
                    Label("应用修改到 \(selectedItems.count) 条", systemImage: "checkmark.shield.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!patch.hasChanges)
            }
            .padding(16)
            .overlay(Divider(), alignment: .top)
        }
    }

    private var selectedPreviewChips: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("选中条目预览")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(selectedItems.prefix(20)) { item in
                        HStack(spacing: 4) {
                            Image(systemName: item.category.systemImage)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(item.title)
                                .font(.caption)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(VaultTheme.cardBackground(colorScheme), in: Capsule())
                        .overlay(Capsule().strokeBorder(VaultTheme.cardBorder(colorScheme), lineWidth: 1))
                    }
                    if selectedItems.count > 20 {
                        Text("等共 \(selectedItems.count) 条")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func groupCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VaultTheme.cardBackground(colorScheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(VaultTheme.cardBorder(colorScheme), lineWidth: 1)
        )
    }

    private func appendToRemoveTags(_ tag: String) {
        let existing = ui.removeTagsText
            .replacingOccurrences(of: "，", with: ",")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !existing.contains(tag) else { return }
        ui.removeTagsText = (existing + [tag]).joined(separator: ", ")
    }
}
