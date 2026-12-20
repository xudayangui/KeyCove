import AppKit
import SwiftUI

@main
struct KeyCoveApp: App {
    @StateObject private var store = VaultStore()

    var body: some Scene {
        WindowGroup(id: "main") {
            Group {
                if store.lockState == .unlocked {
                    MainVaultView()
                } else {
                    LockScreenView()
                }
            }
            .environmentObject(store)
            .frame(minWidth: 700, minHeight: 540)
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 840, height: 620)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建密码") {
                    NotificationCenter.default.post(name: .keyCoveNewItem, object: nil)
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(store.lockState != .unlocked)

                Button("导入浏览器 / 文本密码...") {
                    NotificationCenter.default.post(name: .keyCoveOpenImport, object: nil)
                }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(store.lockState != .unlocked)

                Divider()

                Button("立即锁定密码库") {
                    store.lock()
                }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(store.lockState != .unlocked)
            }

            CommandMenu("条目") {
                Button("搜索密码库") {
                    NotificationCenter.default.post(name: .keyCoveFocusSearch, object: nil)
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(store.lockState != .unlocked)

                Button("编辑选中条目") {
                    NotificationCenter.default.post(name: .keyCoveEditSelected, object: nil)
                }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(store.lockState != .unlocked)

                Button("复制密码 / 助记词") {
                    NotificationCenter.default.post(name: .keyCoveCopyPassword, object: nil)
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(store.lockState != .unlocked)

                Divider()

                Button("移入回收站") {
                    NotificationCenter.default.post(name: .keyCoveDeleteSelected, object: nil)
                }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(store.lockState != .unlocked)
            }

            CommandGroup(replacing: .appSettings) {
                Button("安全设置与备份...") {
                    NotificationCenter.default.post(name: .keyCoveOpenSettings, object: nil)
                }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(store.lockState != .unlocked)
            }
        }

        MenuBarExtra(
            "KeyCove",
            systemImage: store.lockState == .unlocked ? "lock.shield.fill" : "lock.shield"
        ) {
            MenuBarContentView(store: store)
        }
    }
}

private struct MenuBarContentView: View {
    @ObservedObject var store: VaultStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(store.lockState == .unlocked ? "打开 KeyCove" : "打开并解锁 KeyCove") {
            bringMainWindowToFront()
        }

        Divider()

        if store.lockState == .unlocked {
            let activeCount = store.document.items.filter { !$0.isDeleted }.count
            Text("已解锁 · \(activeCount) 条记录")

            Button("新建密码") {
                bringMainWindowToFront()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    NotificationCenter.default.post(name: .keyCoveNewItem, object: nil)
                }
            }

            if store.hasPendingSensitiveClipboard {
                Button("立即清空剪贴板") {
                    store.clearClipboardNow()
                }
            }

            Button("立即锁定") {
                store.lock()
            }
        } else {
            Text("密码库已锁定")
        }

        Divider()

        Button("退出 KeyCove") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
    }

    private func bringMainWindowToFront() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible }) {
            window.makeKeyAndOrderFront(nil)
        } else if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
    }
}
