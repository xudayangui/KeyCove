import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

enum ImportTab: String, CaseIterable, Identifiable {
    case file = "文件导入"
    case plainText = "粘贴文本"

    var id: String { rawValue }
}

@MainActor
private final class ImportSheetState: ObservableObject {
    @Published var selectedTab: ImportTab = .file
    @Published var rawInputText = ""
    @Published var candidates: [ImportCandidate] = []
    @Published var parseNotice: String?
    @Published var conflictStrategy: ImportConflictStrategy = .skip
    @Published var isDropTargeted = false
}

struct ImportSheet: View {
    @EnvironmentObject private var store: VaultStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var ui = ImportSheetState()

    private var hasPreview: Bool {
        !ui.candidates.isEmpty
    }

    private var selectedCount: Int {
        ui.candidates.filter(\.selected).count
    }

    private var duplicateCount: Int {
        ui.candidates.filter(\.isDuplicate).count
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部栏
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("导入密码")
                        .font(.headline)
                    Text(hasPreview ? "勾选要导入的条目并确认" : "支持 Chrome / Edge / Safari / Firefox 导出的 CSV 或文本")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if hasPreview {
                    Button {
                        ui.candidates = []
                        ui.parseNotice = nil
                    } label: {
                        Label("重新选择", systemImage: "chevron.left")
                    }
                    .controlSize(.small)
                } else {
                    Picker("", selection: $ui.selectedTab) {
                        ForEach(ImportTab.allCases) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 190)
                }
            }
            .padding(16)
            .overlay(Divider(), alignment: .bottom)

            // 主体区域：两步切换，零视觉堆砌
            Group {
                if hasPreview {
                    previewStepView
                } else if ui.selectedTab == .file {
                    fileDropStepView
                } else {
                    pasteTextStepView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onDrop(of: [.fileURL], isTargeted: $ui.isDropTargeted) { providers in
                handleFileDrop(providers)
            }

            // 底部栏
            HStack(spacing: 10) {
                if hasPreview && duplicateCount > 0 {
                    Picker("重复项", selection: $ui.conflictStrategy) {
                        ForEach(ImportConflictStrategy.allCases) { strategy in
                            Text(strategy.rawValue).tag(strategy)
                        }
                    }
                    .frame(width: 155)
                    .controlSize(.small)
                } else if hasPreview {
                    Text("导入后请及时删除电脑上的明文文件")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)

                if hasPreview {
                    Button("加密导入 \(selectedCount) 条") {
                        let chosen = ui.candidates.filter(\.selected).map(\.item)
                        store.importItems(chosen, conflictStrategy: ui.conflictStrategy)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(selectedCount == 0)
                } else if ui.selectedTab == .plainText {
                    Button("下一步：解析预览") {
                        runParse()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(ui.rawInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(16)
            .overlay(Divider(), alignment: .top)
        }
        .frame(width: 560, height: 440)
    }

    // MARK: - Step 1A: File Drop

    private var fileDropStepView: some View {
        VStack(spacing: 14) {
            VStack(spacing: 12) {
                Image(systemName: "arrow.down.doc.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(ui.isDropTargeted ? Color.accentColor : Color.secondary)

                Text(ui.isDropTargeted ? "松开即可解析文件" : "拖入浏览器 CSV 或文本文件到这里")
                    .font(.headline)

                Text("支持 .csv / .txt / .rtf / .md，自动识别 Chrome、Safari、Edge、Firefox 格式")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button {
                    pickFile()
                } label: {
                    Label("选择本地文件", systemImage: "folder")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                (ui.isDropTargeted ? Color.accentColor.opacity(0.10) : VaultTheme.cardBackground(colorScheme)),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        ui.isDropTargeted ? Color.accentColor : VaultTheme.cardBorder(colorScheme),
                        style: StrokeStyle(lineWidth: ui.isDropTargeted ? 2 : 1.2, dash: [6])
                    )
            )

            if let notice = ui.parseNotice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(18)
    }

    // MARK: - Step 1B: Paste Text

    private var pasteTextStepView: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("每行一条（如 网站 账号 密码、逗号/竖线分隔）或键值对段落（网站：xxx / 账号：xxx / 密码：xxx）：")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextEditor(text: $ui.rawInputText)
                .font(.system(.callout, design: .monospaced))
                .padding(6)
                .background(VaultTheme.cardBackground(colorScheme), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(VaultTheme.cardBorder(colorScheme), lineWidth: 1)
                )

            if let notice = ui.parseNotice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(18)
    }

    // MARK: - Step 2: Preview List

    private var previewStepView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("共识别 \(ui.candidates.count) 条，已选 \(selectedCount) 条")
                    .font(.caption.weight(.semibold))
                if duplicateCount > 0 {
                    Text("· 含 \(duplicateCount) 条重复")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Spacer()
                Button("全选") {
                    for idx in ui.candidates.indices { ui.candidates[idx].selected = true }
                }
                .buttonStyle(.link)
                .font(.caption)
                Button("仅选非重复") {
                    for idx in ui.candidates.indices { ui.candidates[idx].selected = !ui.candidates[idx].isDuplicate }
                }
                .buttonStyle(.link)
                .font(.caption)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(VaultTheme.subtleSurface(colorScheme))
            .overlay(Divider(), alignment: .bottom)

            List {
                ForEach($ui.candidates) { $cand in
                    HStack(spacing: 10) {
                        Toggle("", isOn: $cand.selected)
                            .labelsHidden()
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(cand.item.title)
                                    .fontWeight(.medium)
                                    .lineLimit(1)
                                if cand.isDuplicate {
                                    Text("重复")
                                        .font(.system(size: 9, weight: .bold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.orange.opacity(0.18), in: Capsule())
                                        .foregroundStyle(.orange)
                                }
                            }
                            Text(cand.item.username.isEmpty ? (cand.item.domainHost.isEmpty ? "(无账号)" : cand.item.domainHost) : cand.item.username)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text(cand.item.password.isEmpty ? "-" : String(repeating: "•", count: min(cand.item.password.count, 10)))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.vertical, 2)
                }
            }
            .listStyle(.inset)
        }
    }

    // MARK: - File & Parsing

    private func pickFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .plainText, .rtf, .text]
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loadFile(from: url)
    }

    private func loadFile(from url: URL) {
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            if let size = attrs[.size] as? Int64, size > 10 * 1024 * 1024 {
                ui.parseNotice = "文件超过 10MB 上限，请拆分后导入"
                return
            }

            let content: String
            let ext = url.pathExtension.lowercased()
            if ext == "rtf" || ext == "rtfd" {
                let attr = try NSAttributedString(
                    url: url,
                    options: [.documentType: NSAttributedString.DocumentType.rtf],
                    documentAttributes: nil
                )
                content = attr.string
            } else {
                let data = try Data(contentsOf: url)
                let raw = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .utf16)
                    ?? String(decoding: data, as: UTF8.self)
                if raw.hasPrefix("{\\rtf"),
                   let attr = try? NSAttributedString(
                       data: data,
                       options: [.documentType: NSAttributedString.DocumentType.rtf],
                       documentAttributes: nil
                   )
                {
                    content = attr.string
                } else {
                    content = raw
                }
            }
            ui.rawInputText = content
            runParse()
        } catch {
            ui.parseNotice = "读取文件失败：\(error.localizedDescription)"
        }
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: URL.self) }) else {
            return false
        }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            Task { @MainActor in
                loadFile(from: url)
            }
        }
        return true
    }

    private func runParse() {
        ui.parseNotice = nil
        let existing = store.activeFingerprints
        let csv = ImportParser.parseBrowserCSV(ui.rawInputText, existingFingerprints: existing)
        let parsed = csv.isEmpty ? ImportParser.parseText(ui.rawInputText, existingFingerprints: existing) : csv
        ui.candidates = parsed
        if parsed.isEmpty {
            ui.parseNotice = "未能识别出有效密码记录，请检查文件内容或格式"
        }
    }
}
