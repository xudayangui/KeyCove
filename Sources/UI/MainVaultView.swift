import AppKit
import Combine
import SwiftUI

enum SidebarFilter: Hashable {
    case all
    case favorites
    case duplicates
    case category(VaultCategory)
    case tag(String)
    case trash
}

enum ItemSortOrder: String, CaseIterable, Identifiable {
    case updatedDesc = "最近更新"
    case titleAsc = "名称 A-Z"
    case titleDesc = "名称 Z-A"

    var id: String { rawValue }
}

enum ItemGroupMode: String, CaseIterable, Identifiable {
    case none = "不分组"
    case byCategory = "按分类聚合"
    case byTitle = "按标题聚合"

    var id: String { rawValue }
}

enum PendingDestructiveAction: Equatable {
    case emptyTrash
    case permanentDelete(Set<UUID>)
}

@MainActor
private final class MainVaultUIState: ObservableObject {
    @Published var selectedFilter: SidebarFilter = .all
    @Published var selectedItemIDs: Set<UUID> = []
    @Published var searchText = ""
    @Published var sortOrder: ItemSortOrder = .updatedDesc
    @Published var groupMode: ItemGroupMode = .none

    @Published var inspectingItemID: UUID?
    @Published var showBatchEditSheet = false
    @Published var showAddSheet = false
    @Published var addSheetDefaultCategory: VaultCategory = .login
    @Published var editingItem: VaultItem?
    @Published var showImportSheet = false
    @Published var showSettingsSheet = false

    @Published var pendingDestructive: PendingDestructiveAction?
    @Published var showDestructiveConfirm = false
    @Published var showSaveErrorAlert = false
}

struct MainVaultView: View {
    @EnvironmentObject private var store: VaultStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var controlActiveState
    @StateObject private var ui = MainVaultUIState()
    @FocusState private var isSearchFocused: Bool

    private var activeItems: [VaultItem] {
        store.document.items.filter { !$0.isDeleted }
    }

    private var trashItems: [VaultItem] {
        store.document.items.filter { $0.isDeleted }
    }

    /// 按「标题 + 账号」归一化查重键
    private func duplicateKey(for item: VaultItem) -> String {
        let titleKey = item.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let accountKey: String
        if let wallet = item.wallet, !wallet.words.isEmpty {
            accountKey = (wallet.address.isEmpty ? wallet.network : wallet.address)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
        } else {
            accountKey = item.username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        return "\(titleKey)|\(accountKey)"
    }

    /// 存在重复（同标题 + 同账号 >= 2 条）的条目 ID 集合
    private var duplicateItemIDs: Set<UUID> {
        var buckets: [String: [UUID]] = [:]
        for item in activeItems {
            let key = duplicateKey(for: item)
            guard key != "|" else { continue }
            buckets[key, default: []].append(item.id)
        }
        var result: Set<UUID> = []
        for ids in buckets.values where ids.count > 1 {
            result.formUnion(ids)
        }
        return result
    }

    private var duplicateItems: [VaultItem] {
        activeItems
            .filter { duplicateItemIDs.contains($0.id) }
            .sorted { a, b in
                let ka = duplicateKey(for: a)
                let kb = duplicateKey(for: b)
                if ka != kb { return ka.localizedStandardCompare(kb) == .orderedAscending }
                return a.updatedAt > b.updatedAt
            }
    }

    private var groupedFilteredItems: [(title: String, items: [VaultItem])] {
        switch ui.groupMode {
        case .none:
            return [("", filteredItems)]
        case .byCategory:
            var result: [(String, [VaultItem])] = []
            for cat in VaultCategory.allCases {
                let matched = filteredItems.filter { $0.category == cat }
                if !matched.isEmpty {
                    result.append((cat.displayName, matched))
                }
            }
            return result
        case .byTitle:
            var dict: [String: [VaultItem]] = [:]
            var order: [String] = []
            for item in filteredItems {
                let key = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let groupTitle = key.isEmpty ? "未命名" : key
                if dict[groupTitle] == nil {
                    order.append(groupTitle)
                }
                dict[groupTitle, default: []].append(item)
            }
            return order.map { ($0, dict[$0] ?? []) }
        }
    }

    private var allTagsWithCount: [(tag: String, count: Int)] {
        var counts: [String: Int] = [:]
        for item in activeItems {
            for tag in item.tags {
                counts[tag, default: 0] += 1
            }
        }
        return counts
            .map { (tag: $0.key, count: $0.value) }
            .sorted { a, b in
                if a.count != b.count { return a.count > b.count }
                return a.tag.localizedStandardCompare(b.tag) == .orderedAscending
            }
    }

    private var filteredItems: [VaultItem] {
        let base: [VaultItem]
        switch ui.selectedFilter {
        case .all:
            base = activeItems
        case .favorites:
            base = activeItems.filter { $0.isFavorite }
        case .duplicates:
            base = duplicateItems
        case .category(let cat):
            base = activeItems.filter { $0.category == cat }
        case .tag(let tagName):
            base = activeItems.filter { $0.tags.contains(tagName) }
        case .trash:
            base = trashItems
        }

        let query = ui.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let searched: [VaultItem]
        if query.isEmpty {
            searched = base
        } else {
            searched = base.filter { item in
                item.title.lowercased().contains(query) ||
                item.username.lowercased().contains(query) ||
                item.url.lowercased().contains(query) ||
                item.notes.lowercased().contains(query) ||
                (item.wallet?.network.lowercased().contains(query) ?? false) ||
                (item.wallet?.address.lowercased().contains(query) ?? false) ||
                item.tags.contains(where: { $0.lowercased().contains(query) })
            }
        }

        if ui.selectedFilter == .duplicates {
            return searched
        }

        switch ui.sortOrder {
        case .updatedDesc:
            return searched.sorted { $0.updatedAt > $1.updatedAt }
        case .titleAsc:
            return searched.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .titleDesc:
            return searched.sorted { $0.title.localizedStandardCompare($1.title) == .orderedDescending }
        }
    }

    private var selectedItems: [VaultItem] {
        guard !ui.selectedItemIDs.isEmpty else { return [] }
        return filteredItems.filter { ui.selectedItemIDs.contains($0.id) }
    }

    private var selectedItem: VaultItem? {
        guard selectedItems.count == 1 else { return nil }
        return selectedItems.first
    }

    private var inspectingItemBinding: Binding<VaultItem?> {
        Binding(
            get: {
                guard let id = ui.inspectingItemID else { return nil }
                return store.document.items.first { $0.id == id }
            },
            set: { newVal in
                ui.inspectingItemID = newVal?.id
            }
        )
    }

    private var currentNewItemCategory: VaultCategory {
        if case .category(let cat) = ui.selectedFilter {
            return cat
        }
        return .login
    }

    private var newButtonTitle: String {
        switch currentNewItemCategory {
        case .wallet: return "新建钱包"
        case .license: return "新建密钥"
        case .login: return "新建密码"
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            NavigationSplitView {
                sidebarView
            } detail: {
                itemListView
            }
            .navigationSplitViewStyle(.balanced)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        ui.addSheetDefaultCategory = currentNewItemCategory
                        ui.showAddSheet = true
                    } label: {
                        Label(newButtonTitle, systemImage: "plus")
                            .labelStyle(.titleAndIcon)
                    }
                    .help("\(newButtonTitle) (⌘N)")

                    if currentNewItemCategory != .wallet {
                        Button {
                            ui.showImportSheet = true
                        } label: {
                            Label("导入密码", systemImage: "square.and.arrow.down")
                                .labelStyle(.titleAndIcon)
                        }
                        .help("从浏览器 CSV 或文本导入 (⌘I)")
                    }
                }
            }

            if let toast = store.toastMessage {
                ToastBanner(message: toast, style: store.toastStyle)
                    .padding(.bottom, 18)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.toastMessage)
        .onChange(of: ui.selectedFilter) { _, _ in
            ui.selectedItemIDs.removeAll()
            store.recordActivity()
        }
        .onChange(of: ui.searchText) { _, _ in
            let visibleIDs = Set(filteredItems.map(\.id))
            ui.selectedItemIDs = ui.selectedItemIDs.intersection(visibleIDs)
            store.recordActivity()
        }
        .onChange(of: store.errorMessage) { _, newValue in
            if newValue != nil {
                ui.showSaveErrorAlert = true
            }
        }
        .alert("密码库保存失败", isPresented: $ui.showSaveErrorAlert) {
            Button("我知道了", role: .cancel) {
                store.errorMessage = nil
            }
        } message: {
            Text(store.errorMessage ?? "写入本地加密文件时发生错误，请检查磁盘空间或目录权限。")
        }
        .confirmationDialog(
            destructiveDialogTitle,
            isPresented: $ui.showDestructiveConfirm,
            titleVisibility: .visible
        ) {
            Button(destructiveDialogButtonTitle, role: .destructive) {
                executePendingDestructive()
            }
            Button("取消", role: .cancel) {
                ui.pendingDestructive = nil
            }
        } message: {
            Text("此操作不可撤销，记录将从本地加密库中永久移除。")
        }
        .sheet(item: inspectingItemBinding) { item in
            ItemDetailSheet(
                item: item,
                onEdit: {
                    ui.inspectingItemID = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                        ui.editingItem = item
                    }
                },
                onSelectTag: { tag in
                    ui.inspectingItemID = nil
                    ui.selectedFilter = .tag(tag)
                },
                onRequestPermanentDelete: { id in
                    ui.inspectingItemID = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                        requestDestructive(.permanentDelete([id]))
                    }
                }
            )
        }
        .sheet(isPresented: $ui.showBatchEditSheet) {
            BatchEditPane(
                selectedItems: selectedItems,
                isTrashMode: ui.selectedFilter == .trash,
                onClearSelection: {
                    ui.selectedItemIDs.removeAll()
                    ui.showBatchEditSheet = false
                },
                onClose: {
                    ui.showBatchEditSheet = false
                }
            )
            .frame(width: 560, height: 580)
        }
        .sheet(isPresented: $ui.showAddSheet) {
            ItemEditorSheet(existingItem: nil, defaultCategory: ui.addSheetDefaultCategory) { newItem in
                store.addItem(newItem)
                ui.selectedItemIDs = [newItem.id]
            }
        }
        .sheet(item: $ui.editingItem) { item in
            ItemEditorSheet(existingItem: item, defaultCategory: item.category) { updated in
                store.updateItem(updated)
            }
        }
        .sheet(isPresented: $ui.showImportSheet) {
            ImportSheet()
        }
        .sheet(isPresented: $ui.showSettingsSheet) {
            SettingsSheet()
        }
        .onReceive(NotificationCenter.default.publisher(for: .keyCoveNewItem)) { _ in
            ui.addSheetDefaultCategory = currentNewItemCategory
            ui.showAddSheet = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .keyCoveFocusSearch)) { _ in
            isSearchFocused = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .keyCoveEditSelected)) { _ in
            if let item = selectedItem, !item.isDeleted {
                ui.editingItem = item
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .keyCoveCopyPassword)) { _ in
            if let item = selectedItem {
                if let wallet = item.wallet, !wallet.words.isEmpty {
                    store.copySensitive(wallet.phraseText, label: "助记词")
                } else if !item.password.isEmpty {
                    store.copySensitive(item.password, label: "密码")
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .keyCoveDeleteSelected)) { _ in
            let targets = Set(selectedItems.map(\.id))
            guard !targets.isEmpty else { return }
            if ui.selectedFilter == .trash {
                requestDestructive(.permanentDelete(targets))
            } else if targets.count == 1, let only = targets.first {
                store.moveToTrash(id: only)
                ui.selectedItemIDs.remove(only)
            } else {
                store.batchMoveToTrash(ids: targets)
                ui.selectedItemIDs.removeAll()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .keyCoveOpenImport)) { _ in
            ui.showImportSheet = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .keyCoveOpenSettings)) { _ in
            ui.showSettingsSheet = true
        }
    }

    private var destructiveDialogTitle: String {
        switch ui.pendingDestructive {
        case .emptyTrash:
            return "确定清空回收站中的 \(trashItems.count) 条记录吗？"
        case .permanentDelete(let ids):
            return ids.count > 1 ? "确定永久删除选中的 \(ids.count) 条记录吗？" : "确定永久删除这条记录吗？"
        case .none:
            return "确认删除"
        }
    }

    private var destructiveDialogButtonTitle: String {
        switch ui.pendingDestructive {
        case .emptyTrash:
            return "清空回收站"
        case .permanentDelete(let ids):
            return ids.count > 1 ? "永久删除 \(ids.count) 条" : "永久删除"
        case .none:
            return "删除"
        }
    }

    private func requestDestructive(_ action: PendingDestructiveAction) {
        ui.pendingDestructive = action
        ui.showDestructiveConfirm = true
    }

    private func executePendingDestructive() {
        defer { ui.pendingDestructive = nil }
        switch ui.pendingDestructive {
        case .emptyTrash:
            store.emptyTrash()
            ui.selectedItemIDs.removeAll()
        case .permanentDelete(let ids):
            if ids.count == 1, let only = ids.first {
                store.permanentlyDelete(id: only)
                ui.selectedItemIDs.remove(only)
            } else {
                store.batchPermanentlyDelete(ids: ids)
                ui.selectedItemIDs.subtract(ids)
            }
        case .none:
            break
        }
    }

    // MARK: - Sidebar

    private var sidebarView: some View {
        VStack(spacing: 0) {
            List(selection: $ui.selectedFilter) {
                Section("密码库") {
                    sidebarRow("全部项目", icon: "tray.full.fill", count: activeItems.count, tint: .blue)
                        .tag(SidebarFilter.all)

                    sidebarRow("收藏夹", icon: "star.fill", count: activeItems.filter(\.isFavorite).count, tint: .yellow)
                        .tag(SidebarFilter.favorites)

                    sidebarRow(
                        "重复条目",
                        icon: "doc.on.doc.fill",
                        count: duplicateItemIDs.count,
                        tint: duplicateItemIDs.isEmpty ? .secondary : .orange
                    )
                    .tag(SidebarFilter.duplicates)
                }

                Section("分类") {
                    ForEach(VaultCategory.allCases) { cat in
                        let count = activeItems.filter { $0.category == cat }.count
                        sidebarRow(cat.displayName, icon: cat.systemImage, count: count, tint: .secondary)
                            .tag(SidebarFilter.category(cat))
                    }
                }

                if !allTagsWithCount.isEmpty {
                    Section("标签") {
                        ForEach(allTagsWithCount, id: \.tag) { entry in
                            sidebarRow(entry.tag, icon: "tag.fill", count: entry.count, tint: .accentColor)
                                .tag(SidebarFilter.tag(entry.tag))
                        }
                    }
                }

                Section("其他") {
                    sidebarRow("回收站", icon: "trash.fill", count: trashItems.count, tint: .red)
                        .tag(SidebarFilter.trash)
                }
            }
            .listStyle(.sidebar)

            Divider()

            VStack(spacing: 6) {
                if store.hasPendingSensitiveClipboard {
                    Button {
                        store.clearClipboardNow()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "clipboard.fill")
                                .foregroundStyle(.orange)
                            Text("立即清空剪贴板")
                                .font(.caption.weight(.medium))
                            Spacer()
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 8) {
                    Button {
                        ui.showSettingsSheet = true
                    } label: {
                        Label("设置与备份", systemImage: "gearshape")
                            .font(.caption.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("谷歌验证器、自动锁定与备份设置 (⌘,)")

                    Button {
                        store.lock()
                    } label: {
                        Label("锁定", systemImage: "lock.fill")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("立即锁定密码库 (⌘L)")
                }
            }
            .padding(10)
        }
        .navigationSplitViewColumnWidth(min: 190, ideal: 215, max: 250)
    }

    private func sidebarRow(_ title: String, icon: String, count: Int, tint: Color) -> some View {
        HStack {
            Label {
                Text(title)
                    .lineLimit(1)
            } icon: {
                Image(systemName: icon)
                    .foregroundStyle(tint)
            }
            Spacer()
            if count > 0 {
                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.14), in: Capsule())
            }
        }
    }

    // MARK: - Main Item List (Right Pane)

    private var itemListView: some View {
        VStack(spacing: 0) {
            // 搜索槽 + 排序
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("搜索名称、账号、地址或备注… (⌘F)", text: $ui.searchText)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .focused($isSearchFocused)
                    if !ui.searchText.isEmpty {
                        Button {
                            ui.searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(VaultTheme.subtleSurface(colorScheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                Menu {
                    Picker("聚合方式", selection: $ui.groupMode) {
                        ForEach(ItemGroupMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                } label: {
                    Image(systemName: ui.groupMode == .none ? "rectangle.3.group" : "rectangle.3.group.fill")
                        .font(.caption)
                        .foregroundStyle(ui.groupMode == .none ? Color.secondary : Color.accentColor)
                        .frame(width: 30, height: 30)
                        .background(
                            ui.groupMode == .none ? VaultTheme.subtleSurface(colorScheme) : Color.accentColor.opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 30, height: 30)
                .help("聚合：\(ui.groupMode.rawValue)")

                Menu {
                    Picker("排序方式", selection: $ui.sortOrder) {
                        ForEach(ItemSortOrder.allCases) { order in
                            Text(order.rawValue).tag(order)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .background(VaultTheme.subtleSurface(colorScheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 30, height: 30)
                .help("排序：\(ui.sortOrder.rawValue)")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .overlay(Divider(), alignment: .bottom)

            // 多选操作条（仅选中 2 条以上时出现）
            if selectedItems.count > 1 {
                HStack(spacing: 10) {
                    Text("已选 \(selectedItems.count) / \(filteredItems.count) 条")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)

                    Button {
                        ui.showBatchEditSheet = true
                    } label: {
                        Label(ui.selectedFilter == .trash ? "批量处理" : "共同编辑", systemImage: "pencil.and.list.clipboard")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    if ui.selectedFilter != .trash {
                        Button(role: .destructive) {
                            store.batchMoveToTrash(ids: Set(selectedItems.map(\.id)))
                            ui.selectedItemIDs.removeAll()
                        } label: {
                            Label("移入回收站", systemImage: "trash")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    Spacer()

                    if selectedItems.count == filteredItems.count {
                        Button("取消全选") {
                            ui.selectedItemIDs.removeAll()
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    } else {
                        Button("全选") {
                            ui.selectedItemIDs = Set(filteredItems.map(\.id))
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Color.accentColor.opacity(0.09))
                .overlay(Divider(), alignment: .bottom)
            }

            if ui.selectedFilter == .trash && !trashItems.isEmpty {
                HStack {
                    Text("回收站条目不参与去重与导出")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("清空回收站", role: .destructive) {
                        requestDestructive(.emptyTrash)
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Color.red.opacity(0.06))
                .overlay(Divider(), alignment: .bottom)
            }

            if filteredItems.isEmpty {
                ContentUnavailableView {
                    Label(emptyListTitle, systemImage: emptyListIcon)
                } description: {
                    Text(emptyListDescription)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
            } else {
                List(selection: $ui.selectedItemIDs) {
                    if ui.groupMode == .none {
                        ForEach(filteredItems) { item in
                            selectableRow(item)
                        }
                    } else {
                        ForEach(groupedFilteredItems, id: \.title) { group in
                            Section {
                                ForEach(group.items) { item in
                                    selectableRow(item)
                                }
                            } header: {
                                HStack(spacing: 6) {
                                    Text(group.title)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                    Text("\(group.items.count)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Color.secondary.opacity(0.14), in: Capsule())
                                }
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("KeyCove")
        .navigationSubtitle("\(filteredItems.count) 条记录")
    }

    private func selectableRow(_ item: VaultItem) -> some View {
        itemRowView(item)
            .tag(item.id)
            .contentShape(Rectangle())
            .onTapGesture {
                let modifiers = NSEvent.modifierFlags.intersection([.command, .shift])
                if modifiers.isEmpty {
                    ui.selectedItemIDs = [item.id]
                    ui.inspectingItemID = item.id
                } else if modifiers.contains(.command) {
                    if ui.selectedItemIDs.contains(item.id) {
                        ui.selectedItemIDs.remove(item.id)
                    } else {
                        ui.selectedItemIDs.insert(item.id)
                    }
                } else if modifiers.contains(.shift) {
                    extendRangeSelection(to: item.id)
                }
            }
            .contextMenu {
                let visibleSelectedIDs = Set(selectedItems.map(\.id))
                let targetIDs = visibleSelectedIDs.contains(item.id) ? visibleSelectedIDs : [item.id]
                if targetIDs.count > 1 {
                    if ui.selectedFilter == .trash {
                        Button("批量恢复 (\(targetIDs.count) 条)") {
                            store.batchRestoreFromTrash(ids: targetIDs)
                            ui.selectedItemIDs.removeAll()
                        }
                        Button("批量永久删除 (\(targetIDs.count) 条)", role: .destructive) {
                            requestDestructive(.permanentDelete(targetIDs))
                        }
                    } else {
                        Button("共同编辑 (\(targetIDs.count) 条)...") {
                            ui.showBatchEditSheet = true
                        }
                        Button("批量移入回收站 (\(targetIDs.count) 条)", role: .destructive) {
                            store.batchMoveToTrash(ids: targetIDs)
                            ui.selectedItemIDs.removeAll()
                        }
                    }
                } else if item.isDeleted {
                    Button("查看详情") { ui.inspectingItemID = item.id }
                    Button("恢复") { store.restoreFromTrash(id: item.id) }
                    Button("永久删除", role: .destructive) {
                        requestDestructive(.permanentDelete([item.id]))
                    }
                } else {
                    Button("查看详情") { ui.inspectingItemID = item.id }
                    if let wallet = item.wallet, !wallet.words.isEmpty {
                        if !wallet.address.isEmpty {
                            Button("复制钱包地址") { store.copySensitive(wallet.address, label: "钱包地址") }
                        }
                        Button("复制助记词") { store.copySensitive(wallet.phraseText, label: "助记词") }
                    } else {
                        if !item.username.isEmpty {
                            Button("复制账号") { store.copySensitive(item.username, label: "账号") }
                        }
                        if !item.password.isEmpty {
                            Button("复制密码") { store.copySensitive(item.password, label: "密码") }
                        }
                    }
                    Divider()
                    Button(item.isFavorite ? "取消收藏" : "加入收藏") {
                        store.toggleFavorite(id: item.id)
                    }
                    Button("编辑") { ui.editingItem = item }
                    Button("移入回收站", role: .destructive) {
                        store.moveToTrash(id: item.id)
                        ui.selectedItemIDs.remove(item.id)
                    }
                }
            }
    }

    private func extendRangeSelection(to targetID: UUID) {
        guard
            let targetIdx = filteredItems.firstIndex(where: { $0.id == targetID }),
            let anchorID = ui.selectedItemIDs.first,
            let anchorIdx = filteredItems.firstIndex(where: { $0.id == anchorID })
        else {
            ui.selectedItemIDs.insert(targetID)
            return
        }
        let lower = min(anchorIdx, targetIdx)
        let upper = max(anchorIdx, targetIdx)
        for i in lower...upper {
            ui.selectedItemIDs.insert(filteredItems[i].id)
        }
    }

    private var emptyListTitle: String {
        if !ui.searchText.isEmpty { return "未找到匹配结果" }
        if ui.selectedFilter == .duplicates { return "没有重复条目" }
        if ui.selectedFilter == .trash { return "回收站为空" }
        return "暂无记录"
    }

    private var emptyListIcon: String {
        if !ui.searchText.isEmpty { return "magnifyingglass" }
        if ui.selectedFilter == .duplicates { return "checkmark.circle" }
        return "key.slash"
    }

    private var emptyListDescription: String {
        if !ui.searchText.isEmpty { return "试试换一个关键词搜索" }
        if ui.selectedFilter == .duplicates { return "所有条目的标题与账号组合均唯一" }
        if ui.selectedFilter == .trash { return "删除的记录会先移入这里" }
        return ""
    }

    private func itemRowView(_ item: VaultItem) -> some View {
        let isSelected = ui.selectedItemIDs.contains(item.id)
        let isActiveSelected = isSelected && controlActiveState == .key
        return HStack(spacing: 12) {
            AvatarBadge(title: item.title, size: 36, isOnAccentBackground: isActiveSelected)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    if item.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(isActiveSelected ? .white : .yellow)
                    }
                    if let wallet = item.wallet, !wallet.words.isEmpty {
                        Text("\(wallet.words.count)词")
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(isActiveSelected ? Color.white.opacity(0.24) : Color.purple.opacity(0.16), in: Capsule())
                            .foregroundStyle(isActiveSelected ? .white : .purple)
                    }
                    if !item.isDeleted && duplicateItemIDs.contains(item.id) {
                        Text("重复")
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(isActiveSelected ? Color.white.opacity(0.24) : Color.orange.opacity(0.18), in: Capsule())
                            .foregroundStyle(isActiveSelected ? .white : .orange)
                    }
                }
                Text(rowSubtitle(for: item))
                    .font(.caption)
                    .foregroundStyle(isActiveSelected ? AnyShapeStyle(Color.white.opacity(0.84)) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
            }

            Spacer(minLength: 12)

            if !item.isDeleted {
                HStack(spacing: 6) {
                    if let wallet = item.wallet, !wallet.words.isEmpty {
                        if !wallet.address.isEmpty {
                            Button {
                                store.copySensitive(wallet.address, label: "钱包地址")
                            } label: {
                                Image(systemName: "qrcode")
                                    .font(.callout)
                                    .foregroundStyle(isActiveSelected ? Color.white.opacity(0.9) : Color.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help("复制钱包地址")
                        }
                        Button {
                            store.copySensitive(wallet.phraseText, label: "助记词")
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.callout)
                                .foregroundStyle(isActiveSelected ? Color.white.opacity(0.9) : Color.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help("复制助记词")
                    } else {
                        if !item.username.isEmpty {
                            Button {
                                store.copySensitive(item.username, label: "账号")
                            } label: {
                                Image(systemName: "person.crop.circle")
                                    .font(.callout)
                                    .foregroundStyle(isActiveSelected ? Color.white.opacity(0.9) : Color.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help("复制账号")
                        }
                        if !item.password.isEmpty {
                            Button {
                                store.copySensitive(item.password, label: "密码")
                            } label: {
                                Image(systemName: "key")
                                    .font(.callout)
                                    .foregroundStyle(isActiveSelected ? Color.white.opacity(0.9) : Color.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help("复制密码")
                        }
                    }
                }
            }
        }
        .padding(.vertical, 5)
    }

    private func rowSubtitle(for item: VaultItem) -> String {
        if let wallet = item.wallet, !wallet.words.isEmpty {
            if !wallet.network.isEmpty && !wallet.address.isEmpty {
                return "\(wallet.network) · \(wallet.address)"
            }
            if !wallet.network.isEmpty { return wallet.network }
            if !wallet.address.isEmpty { return wallet.address }
            return "虚拟钱包助记词"
        }
        return item.username.isEmpty ? (item.domainHost.isEmpty ? item.category.displayName : item.domainHost) : item.username
    }
}

// MARK: - Item Detail Sheet

@MainActor
private final class ItemDetailSheetState: ObservableObject {
    @Published var showPasswordPlaintext = false
    @Published var showMnemonicPlaintext = false
    @Published var showWalletPassphrase = false
    @Published var showHistoryExpanded = false
    @Published var revealedHistoryIDs: Set<UUID> = []
}

struct ItemDetailSheet: View {
    @EnvironmentObject private var store: VaultStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var ui = ItemDetailSheetState()

    let item: VaultItem
    let onEdit: () -> Void
    let onSelectTag: (String) -> Void
    let onRequestPermanentDelete: (UUID) -> Void

    private var hasAnyPrimaryFields: Bool {
        !item.username.isEmpty || !item.password.isEmpty || !item.url.isEmpty || !item.tags.isEmpty || !item.notes.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部标题与操作
            HStack(spacing: 12) {
                AvatarBadge(title: item.title, size: 42)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.title3.bold())
                        .lineLimit(1)
                    Text(item.category.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if item.isDeleted {
                    Button("恢复") {
                        store.restoreFromTrash(id: item.id)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    Button("永久删除", role: .destructive) {
                        onRequestPermanentDelete(item.id)
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button {
                        store.toggleFavorite(id: item.id)
                    } label: {
                        Image(systemName: item.isFavorite ? "star.fill" : "star")
                            .foregroundStyle(item.isFavorite ? .yellow : .secondary)
                    }
                    .buttonStyle(.bordered)
                    .help(item.isFavorite ? "取消收藏" : "收藏")

                    Button("编辑") {
                        onEdit()
                    }
                    .buttonStyle(.borderedProminent)

                    Button(role: .destructive) {
                        store.moveToTrash(id: item.id)
                        dismiss()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)
                    .help("移入回收站")
                }
            }
            .padding(18)
            .overlay(Divider(), alignment: .bottom)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let wallet = item.wallet, !wallet.words.isEmpty {
                        walletDetailSection(wallet)
                    }

                    if hasAnyPrimaryFields && !item.hasWallet {
                        let hasPassword = !item.password.isEmpty
                        let hasURL = !item.url.isEmpty
                        let hasTags = !item.tags.isEmpty
                        let hasNotes = !item.notes.isEmpty

                        VStack(spacing: 0) {
                            if !item.username.isEmpty {
                                fieldRow(title: "账号 / 用户名", value: item.username, monospaced: false) {
                                    CopyActionButton(helpText: "复制账号") {
                                        store.copySensitive(item.username, label: "账号")
                                    }
                                }
                                if hasPassword || hasURL || hasTags || hasNotes {
                                    Divider().padding(.leading, 14)
                                }
                            }

                            if hasPassword {
                                let strength = PasswordGenerator.evaluateStrength(item.password)
                                fieldRow(
                                    title: "密码（强度：\(strength.label)）",
                                    value: ui.showPasswordPlaintext ? item.password : String(repeating: "•", count: min(max(item.password.count, 8), 20)),
                                    monospaced: true
                                ) {
                                    HStack(spacing: 10) {
                                        Button {
                                            ui.showPasswordPlaintext.toggle()
                                        } label: {
                                            Image(systemName: ui.showPasswordPlaintext ? "eye.slash" : "eye")
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.borderless)
                                        .help(ui.showPasswordPlaintext ? "隐藏密码" : "显示明文")

                                        CopyActionButton(helpText: "复制密码") {
                                            store.copySensitive(item.password, label: "密码")
                                        }
                                    }
                                }
                                if hasURL || hasTags || hasNotes {
                                    Divider().padding(.leading, 14)
                                }
                            }

                            if hasURL {
                                fieldRow(title: "网址", value: item.url, monospaced: false) {
                                    HStack(spacing: 10) {
                                        if let safeURL = safeHTTPURL(from: item.url) {
                                            Button {
                                                NSWorkspace.shared.open(safeURL)
                                            } label: {
                                                Image(systemName: "arrow.up.right.square")
                                                    .foregroundStyle(.secondary)
                                            }
                                            .buttonStyle(.borderless)
                                            .help("在浏览器中打开")
                                        }
                                        CopyActionButton(helpText: "复制网址") {
                                            store.copySensitive(item.url, label: "网址")
                                        }
                                    }
                                }
                                if hasTags || hasNotes {
                                    Divider().padding(.leading, 14)
                                }
                            }

                            if hasTags {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("标签")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    FlowLayout(spacing: 6) {
                                        ForEach(item.tags, id: \.self) { tag in
                                            Button {
                                                onSelectTag(tag)
                                            } label: {
                                                Text(tag)
                                                    .font(.caption.weight(.medium))
                                                    .padding(.horizontal, 9)
                                                    .padding(.vertical, 3)
                                                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                                                    .foregroundStyle(Color.accentColor)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                if hasNotes {
                                    Divider().padding(.leading, 14)
                                }
                            }

                            if hasNotes {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("备注")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(item.notes)
                                        .font(.body)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(14)
                            }
                        }
                        .background(VaultTheme.cardBackground(colorScheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(VaultTheme.cardBorder(colorScheme), lineWidth: 1)
                        )
                    }

                    if !item.passwordHistory.isEmpty {
                        DisclosureGroup("历史密码记录（\(item.passwordHistory.count)）", isExpanded: $ui.showHistoryExpanded) {
                            VStack(spacing: 6) {
                                ForEach(item.passwordHistory) { entry in
                                    let revealed = ui.revealedHistoryIDs.contains(entry.id)
                                    HStack(spacing: 8) {
                                        Text(revealed ? entry.password : String(repeating: "•", count: min(max(entry.password.count, 8), 16)))
                                            .font(.system(.callout, design: .monospaced))
                                            .textSelection(.enabled)
                                        Spacer()
                                        Text(entry.changedAt.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                        Button {
                                            if revealed {
                                                ui.revealedHistoryIDs.remove(entry.id)
                                            } else {
                                                ui.revealedHistoryIDs.insert(entry.id)
                                            }
                                        } label: {
                                            Image(systemName: revealed ? "eye.slash" : "eye")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.borderless)
                                        CopyActionButton(helpText: "复制历史密码") {
                                            store.copySensitive(entry.password, label: "历史密码")
                                        }
                                    }
                                    .padding(.vertical, 3)
                                }
                            }
                            .padding(.top, 6)
                        }
                        .padding(14)
                        .background(VaultTheme.cardBackground(colorScheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(VaultTheme.cardBorder(colorScheme), lineWidth: 1)
                        )
                    }

                    HStack(spacing: 16) {
                        Text("创建于 \(item.createdAt.formatted(date: .abbreviated, time: .shortened))")
                        Text("更新于 \(item.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                    }
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                }
                .padding(18)
            }

            HStack {
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .overlay(Divider(), alignment: .top)
        }
        .overlay(alignment: .bottom) {
            if let toast = store.toastMessage {
                ToastBanner(message: toast, style: store.toastStyle)
                    .padding(.bottom, 54)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.toastMessage)
        .frame(width: 500, height: item.hasWallet ? 480 : 420)
    }

    private func walletDetailSection(_ wallet: WalletMnemonicInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("助记词（\(wallet.words.count) 词）", systemImage: "wallet.pass.fill")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button {
                        ui.showMnemonicPlaintext.toggle()
                    } label: {
                        Label(ui.showMnemonicPlaintext ? "隐藏" : "显示助记词", systemImage: ui.showMnemonicPlaintext ? "eye.slash" : "eye")
                            .font(.caption)
                    }
                    .controlSize(.small)

                    CopyActionButton(helpText: "复制完整助记词") {
                        store.copySensitive(wallet.phraseText, label: "助记词")
                    }
                }

                LazyVGrid(
                    columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                    spacing: 8
                ) {
                    ForEach(Array(wallet.words.enumerated()), id: \.offset) { idx, word in
                        HStack(spacing: 5) {
                            Text("\(idx + 1).")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 20, alignment: .trailing)
                            if ui.showMnemonicPlaintext {
                                Text(word)
                                    .font(.system(.footnote, design: .monospaced).weight(.medium))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .textSelection(.enabled)
                            } else {
                                Text("•••••")
                                    .font(.system(.footnote, design: .monospaced).weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(VaultTheme.subtleSurface(colorScheme), in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
            .padding(14)
            .background(VaultTheme.cardBackground(colorScheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(VaultTheme.cardBorder(colorScheme), lineWidth: 1)
            )

            let hasNetwork = !wallet.network.isEmpty
            let hasAddress = !wallet.address.isEmpty
            let hasPassphrase = !wallet.passphrase.isEmpty
            let hasTags = !item.tags.isEmpty
            let hasNotes = !item.notes.isEmpty
            if hasNetwork || hasAddress || hasPassphrase || hasTags || hasNotes {
                VStack(spacing: 0) {
                    if hasNetwork {
                        fieldRow(title: "所属链 / 钱包", value: wallet.network, monospaced: false) {
                            EmptyView()
                        }
                        if hasAddress || hasPassphrase || hasTags || hasNotes { Divider().padding(.leading, 14) }
                    }
                    if hasAddress {
                        fieldRow(title: "钱包地址", value: wallet.address, monospaced: true) {
                            CopyActionButton(helpText: "复制钱包地址") {
                                store.copySensitive(wallet.address, label: "钱包地址")
                            }
                        }
                        if hasPassphrase || hasTags || hasNotes { Divider().padding(.leading, 14) }
                    }
                    if hasPassphrase {
                        fieldRow(
                            title: "BIP-39 额外口令",
                            value: ui.showWalletPassphrase ? wallet.passphrase : String(repeating: "•", count: min(max(wallet.passphrase.count, 8), 16)),
                            monospaced: true
                        ) {
                            HStack(spacing: 10) {
                                Button {
                                    ui.showWalletPassphrase.toggle()
                                } label: {
                                    Image(systemName: ui.showWalletPassphrase ? "eye.slash" : "eye")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                CopyActionButton(helpText: "复制额外口令") {
                                    store.copySensitive(wallet.passphrase, label: "额外口令")
                                }
                            }
                        }
                        if hasTags || hasNotes { Divider().padding(.leading, 14) }
                    }
                    if hasTags {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("标签")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            FlowLayout(spacing: 6) {
                                ForEach(item.tags, id: \.self) { tag in
                                    Button {
                                        onSelectTag(tag)
                                    } label: {
                                        Text(tag)
                                            .font(.caption.weight(.medium))
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 3)
                                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                                            .foregroundStyle(Color.accentColor)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if hasNotes { Divider().padding(.leading, 14) }
                    }
                    if hasNotes {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("备注")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(item.notes)
                                .font(.body)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(14)
                    }
                }
                .background(VaultTheme.cardBackground(colorScheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(VaultTheme.cardBorder(colorScheme), lineWidth: 1)
                )
            }
        }
    }

    private func fieldRow<Trailing: View>(
        title: String,
        value: String,
        monospaced: Bool,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(monospaced ? .system(.body, design: .monospaced) : .body)
                    .textSelection(.enabled)
            }
            Spacer()
            trailing()
        }
        .padding(14)
    }

    private func safeHTTPURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard
            let url = URL(string: candidate),
            let scheme = url.scheme?.lowercased(),
            (scheme == "http" || scheme == "https"),
            url.host?.isEmpty == false
        else {
            return nil
        }
        return url
    }
}
