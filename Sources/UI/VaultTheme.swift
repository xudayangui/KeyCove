import AppKit
import Combine
import SwiftUI

// MARK: - Keyboard Shortcut Notifications

extension Notification.Name {
    static let keyCoveNewItem = Notification.Name("KeyCove.NewItem")
    static let keyCoveFocusSearch = Notification.Name("KeyCove.FocusSearch")
    static let keyCoveEditSelected = Notification.Name("KeyCove.EditSelected")
    static let keyCoveCopyPassword = Notification.Name("KeyCove.CopyPassword")
    static let keyCoveDeleteSelected = Notification.Name("KeyCove.DeleteSelected")
    static let keyCoveOpenSettings = Notification.Name("KeyCove.OpenSettings")
    static let keyCoveOpenImport = Notification.Name("KeyCove.OpenImport")
}

// MARK: - Design Tokens

enum VaultTheme {
    static let minimumMasterPasswordLength = 8

    static func cardBackground(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.white.opacity(0.055)
            : Color(nsColor: .controlBackgroundColor)
    }

    static func cardBorder(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.white.opacity(0.11)
            : Color(nsColor: .separatorColor).opacity(0.55)
    }

    static func subtleSurface(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.white.opacity(0.04)
            : Color.black.opacity(0.04)
    }

    static func strengthColor(_ strength: PasswordStrength) -> Color {
        switch strength {
        case .weak: return .red
        case .fair: return .orange
        case .strong: return .blue
        case .veryStrong: return .green
        }
    }

    /// 跨进程稳定的字节哈希，保证重启 App 后同一条目头像颜色不变
    static func stableAvatarColor(for title: String) -> Color {
        let palette: [Color] = [
            Color(red: 0.14, green: 0.48, blue: 0.90),
            Color(red: 0.08, green: 0.62, blue: 0.58),
            Color(red: 0.44, green: 0.36, blue: 0.86),
            Color(red: 0.86, green: 0.48, blue: 0.14),
            Color(red: 0.82, green: 0.28, blue: 0.44),
            Color(red: 0.20, green: 0.66, blue: 0.38),
            Color(red: 0.24, green: 0.44, blue: 0.72),
            Color(red: 0.64, green: 0.32, blue: 0.78),
        ]
        var hash: UInt64 = 14695981039346656037
        for byte in title.lowercased().utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return palette[Int(hash % UInt64(palette.count))]
    }
}

// MARK: - Avatar Badge

struct AvatarBadge: View {
    let title: String
    var size: CGFloat = 34
    var isOnAccentBackground: Bool = false

    private var initial: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.first.map { String($0).uppercased() } ?? "?"
    }

    var body: some View {
        let color = VaultTheme.stableAvatarColor(for: title)
        let cornerRadius = max(7, size * 0.24)
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(isOnAccentBackground ? Color.white.opacity(0.24) : color.opacity(0.16))
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(isOnAccentBackground ? Color.white.opacity(0.40) : color.opacity(0.24), lineWidth: 0.8)
            Text(initial)
                .font(.system(size: size * 0.44, weight: .semibold, design: .rounded))
                .foregroundStyle(isOnAccentBackground ? Color.white : color)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Password Strength Bar

struct StrengthBarView: View {
    let password: String

    var body: some View {
        let strength = PasswordGenerator.evaluateStrength(password)
        let color = VaultTheme.strengthColor(strength)
        HStack(spacing: 6) {
            ForEach(0..<4, id: \.self) { idx in
                Capsule()
                    .fill(idx <= strength.rawValue ? color : Color.secondary.opacity(0.18))
                    .frame(height: 4)
            }
            Text(strength.label)
                .font(.caption)
                .foregroundStyle(color)
                .fixedSize(horizontal: true, vertical: false)
        }
    }
}

// MARK: - Flow Layout for Tags

struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: min(maxWidth, x == 0 ? 0 : x - spacing), height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + spacing
                lineHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

// MARK: - Shared Password Generator Popover

struct PasswordGeneratorPopover: View {
    @Binding var options: PasswordGeneratorOptions
    let onGenerate: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "wand.and.stars")
                    .foregroundStyle(Color.accentColor)
                Text("强密码生成器")
                    .font(.headline)
            }

            HStack {
                Text("长度：\(options.length) 位")
                    .font(.subheadline)
                    .monospacedDigit()
                Slider(
                    value: Binding(
                        get: { Double(options.length) },
                        set: { options.length = Int($0) }
                    ),
                    in: 8...48,
                    step: 1
                )
            }

            VStack(alignment: .leading, spacing: 6) {
                Toggle("包含大写字母 (A-Z)", isOn: $options.includeUppercase)
                Toggle("包含小写字母 (a-z)", isOn: $options.includeLowercase)
                Toggle("包含数字 (0-9)", isOn: $options.includeDigits)
                Toggle("包含特殊符号 (!@#$...)", isOn: $options.includeSymbols)
                Toggle("排除易混淆字符 (0/O/1/l/I)", isOn: $options.excludeAmbiguous)
            }
            .font(.subheadline)

            Button {
                onGenerate(PasswordGenerator.generate(options: options))
            } label: {
                Label("立即生成并填入", systemImage: "sparkles")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
        .padding(16)
        .frame(width: 280)
    }
}

// MARK: - Copy Action Button with Micro Feedback

@MainActor
private final class CopyButtonState: ObservableObject {
    @Published var copied = false
    var resetTask: DispatchWorkItem?
}

struct CopyActionButton: View {
    let helpText: String
    let action: () -> Void
    @StateObject private var ui = CopyButtonState()

    var body: some View {
        Button {
            action()
            let state = ui
            state.copied = true
            state.resetTask?.cancel()
            let task = DispatchWorkItem { [weak state] in
                state?.copied = false
            }
            state.resetTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: task)
        } label: {
            Image(systemName: ui.copied ? "checkmark" : "doc.on.doc")
                .foregroundStyle(ui.copied ? Color.green : Color.secondary)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.borderless)
        .help(helpText)
    }
}

// MARK: - Toast Banner

struct ToastBanner: View {
    let message: String
    let style: ToastStyle

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: style == .success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(style == .success ? Color.green : Color.orange)
            Text(message)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(
                    style == .success ? Color.primary.opacity(0.10) : Color.orange.opacity(0.35),
                    lineWidth: 0.8
                )
        )
        .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
        .allowsHitTesting(false)
    }
}
