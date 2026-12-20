import Foundation

enum ImportConflictStrategy: String, CaseIterable, Identifiable {
    case skip = "跳过重复"
    case overwrite = "覆盖更新"
    case keepBoth = "保留两者"

    var id: String { rawValue }
}

struct ImportCandidate: Identifiable, Equatable {
    let id: UUID
    var item: VaultItem
    var selected: Bool
    var isDuplicate: Bool
    var sourceHint: String

    init(
        id: UUID = UUID(),
        item: VaultItem,
        selected: Bool = true,
        isDuplicate: Bool = false,
        sourceHint: String = ""
    ) {
        self.id = id
        self.item = item
        self.selected = selected
        self.isDuplicate = isDuplicate
        self.sourceHint = sourceHint
    }
}

enum ImportParser {
    // MARK: - RFC 4180 CSV Parser

    static func parseCSVRows(_ rawText: String) -> [[String]] {
        var text = rawText
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }

        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false

        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        currentField.append("\"")
                        i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    currentField.append(ch)
                }
            } else {
                if ch == "\"" && currentField.isEmpty {
                    inQuotes = true
                } else if ch == "," {
                    currentRow.append(currentField)
                    currentField = ""
                } else if ch == "\r" {
                    if i + 1 < chars.count && chars[i + 1] == "\n" {
                        i += 1
                    }
                    currentRow.append(currentField)
                    if !currentRow.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                        rows.append(currentRow)
                    }
                    currentRow = []
                    currentField = ""
                } else if ch == "\n" {
                    currentRow.append(currentField)
                    if !currentRow.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                        rows.append(currentRow)
                    }
                    currentRow = []
                    currentField = ""
                } else {
                    currentField.append(ch)
                }
            }
            i += 1
        }

        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(currentField)
            if !currentRow.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                rows.append(currentRow)
            }
        }

        return rows
    }

    static func parseBrowserCSV(
        _ rawText: String,
        existingFingerprints: Set<String> = []
    ) -> [ImportCandidate] {
        let rows = parseCSVRows(rawText)
        guard rows.count >= 2 else { return [] }

        let headers = rows[0].map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }

        var usedColumns: Set<Int> = []
        func findColumn(_ aliases: [String]) -> Int? {
            for alias in aliases {
                for (i, h) in headers.enumerated() where h == alias && !usedColumns.contains(i) {
                    usedColumns.insert(i)
                    return i
                }
            }
            for alias in aliases {
                for (i, h) in headers.enumerated() where !usedColumns.contains(i) && h.contains(alias) {
                    usedColumns.insert(i)
                    return i
                }
            }
            return nil
        }

        let passIdx = findColumn(["password", "login_password", "pass", "pwd", "密码"])
        let userIdx = findColumn(["username", "login_username", "user", "login", "email", "account", "账号", "用户名"])
        let totpIdx = findColumn(["otpauth", "totp", "login_totp", "otp", "2fa", "验证器"])
        let noteIdx = findColumn(["note", "notes", "extra", "comment", "memo", "备注"])
        let urlIdx = findColumn(["url", "origin", "login_uri", "website", "host", "网址", "链接"])
        let titleIdx = findColumn(["name", "title", "service", "site", "名称", "标题", "网站"])

        guard passIdx != nil || userIdx != nil || totpIdx != nil else {
            return []
        }

        func cell(_ row: [String], _ idx: Int?, trim: Bool = true) -> String {
            guard let idx, idx < row.count else { return "" }
            return trim ? row[idx].trimmingCharacters(in: .whitespacesAndNewlines) : row[idx]
        }

        var results: [ImportCandidate] = []
        var seenFingerprints = existingFingerprints
        for (lineIndex, row) in rows.dropFirst().enumerated() {
            let rawTitle = cell(row, titleIdx)
            let url = cell(row, urlIdx)
            let username = cell(row, userIdx)
            // 保留密码首尾空格，防止误破坏真实密码
            let password = cell(row, passIdx, trim: false)
            let notes = cell(row, noteIdx)
            let totpRaw = cell(row, totpIdx)

            if rawTitle.isEmpty && url.isEmpty && username.isEmpty && password.isEmpty && totpRaw.isEmpty {
                continue
            }

            let totpConfig = parseTOTPField(totpRaw, issuerFallback: rawTitle, accountFallback: username)
            let title = deriveTitle(rawTitle: rawTitle, url: url, username: username, index: lineIndex + 1)
            let item = VaultItem(
                title: title,
                url: url,
                username: username,
                password: password,
                notes: notes,
                category: .login,
                totp: totpConfig
            )
            let isDup = seenFingerprints.contains(item.dedupFingerprint)
            seenFingerprints.insert(item.dedupFingerprint)
            results.append(
                ImportCandidate(
                    item: item,
                    selected: !isDup,
                    isDuplicate: isDup,
                    sourceHint: "CSV 第 \(lineIndex + 2) 行"
                )
            )
        }

        return results
    }

    // MARK: - Free-form Text Parser

    static func parseText(
        _ rawText: String,
        existingFingerprints: Set<String> = []
    ) -> [ImportCandidate] {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // 优先检测是否为标准浏览器 CSV
        let csvAttempt = parseBrowserCSV(trimmed, existingFingerprints: existingFingerprints)
        if !csvAttempt.isEmpty {
            return csvAttempt
        }

        // 检测是否为键值对段落（例如：网站: xxx / 账号: xxx / 密码: xxx）
        let kvItems = parseKeyValueBlocks(trimmed, existingFingerprints: existingFingerprints)
        if !kvItems.isEmpty {
            return kvItems
        }

        // 按行解析（支持 Tab / | / , / ; / 多空格 / otpauth://）
        let lines = trimmed.components(separatedBy: .newlines)
        var candidates: [ImportCandidate] = []
        var seenFingerprints = existingFingerprints

        for (idx, rawLine) in lines.enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("//") {
                continue
            }

            if line.lowercased().hasPrefix("otpauth://") {
                if let cfg = try? TOTPGenerator.parseOTPAuthURI(line) {
                    let title = cfg.issuer.isEmpty ? (cfg.account.isEmpty ? "验证器 \(idx + 1)" : cfg.account) : cfg.issuer
                    let item = VaultItem(
                        title: title,
                        username: cfg.account,
                        category: .login,
                        totp: cfg
                    )
                    let isDup = seenFingerprints.contains(item.dedupFingerprint)
                    seenFingerprints.insert(item.dedupFingerprint)
                    candidates.append(ImportCandidate(item: item, selected: !isDup, isDuplicate: isDup, sourceHint: "第 \(idx + 1) 行 (OTP)"))
                }
                continue
            }

            var parts = splitTextLine(line)
            guard parts.count >= 2 else { continue }

            var title = ""
            var url = ""
            var username = ""
            var password = ""
            var notes = ""
            var totp: TOTPConfig?

            if let lastPart = parts.last, lastPart.lowercased().hasPrefix("otpauth://") {
                totp = try? TOTPGenerator.parseOTPAuthURI(lastPart)
                if totp != nil {
                    parts.removeLast()
                }
            }

            if parts.count == 1 {
                title = parts[0]
            } else if parts.count == 2 {
                if looksLikeURL(parts[0]) {
                    url = parts[0]
                    title = deriveTitle(rawTitle: "", url: url, username: "", index: idx + 1)
                    password = parts[1]
                } else {
                    title = parts[0]
                    username = parts[0]
                    password = parts[1]
                }
            } else if parts.count == 3 {
                if looksLikeURL(parts[0]) {
                    url = parts[0]
                    title = deriveTitle(rawTitle: "", url: url, username: parts[1], index: idx + 1)
                } else {
                    title = parts[0]
                }
                username = parts[1]
                password = parts[2]
            } else {
                title = parts[0]
                if looksLikeURL(parts[1]) {
                    url = parts[1]
                    username = parts[2]
                    password = parts[3]
                    if parts.count > 4 {
                        notes = parts[4...].joined(separator: " ")
                    }
                } else {
                    username = parts[1]
                    password = parts[2]
                    notes = parts[3...].joined(separator: " ")
                }
            }

            let item = VaultItem(
                title: deriveTitle(rawTitle: title, url: url, username: username, index: idx + 1),
                url: url,
                username: username,
                password: password,
                notes: notes,
                category: .login,
                totp: totp
            )
            let isDup = seenFingerprints.contains(item.dedupFingerprint)
            seenFingerprints.insert(item.dedupFingerprint)
            candidates.append(
                ImportCandidate(
                    item: item,
                    selected: !isDup,
                    isDuplicate: isDup,
                    sourceHint: "第 \(idx + 1) 行"
                )
            )
        }

        return candidates
    }

    // MARK: - Helpers

    private static func parseTOTPField(_ raw: String, issuerFallback: String, accountFallback: String) -> TOTPConfig? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasPrefix("otpauth://") {
            return try? TOTPGenerator.parseOTPAuthURI(trimmed)
        }
        let normalized = TOTPGenerator.normalizeSecret(trimmed)
        if (try? TOTPGenerator.decodeBase32(normalized)) != nil {
            return TOTPConfig(secret: normalized, issuer: issuerFallback, account: accountFallback)
        }
        return nil
    }

    private static func deriveTitle(rawTitle: String, url: String, username: String, index: Int) -> String {
        if !rawTitle.isEmpty { return rawTitle }
        if !url.isEmpty {
            let withScheme = url.contains("://") ? url : "https://\(url)"
            if let host = URL(string: withScheme)?.host, !host.isEmpty {
                return host.replacingOccurrences(of: "www.", with: "")
            }
            return url
        }
        if !username.isEmpty { return username }
        return "导入条目 \(index)"
    }

    private static func looksLikeURL(_ str: String) -> Bool {
        let lower = str.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("www.") {
            return true
        }
        if !lower.contains("@") && lower.contains(".") && !lower.contains(" ") {
            let parts = lower.split(separator: ".")
            if let tld = parts.last, tld.count >= 2 && tld.count <= 6 && tld.allSatisfy({ $0.isLetter }) {
                return true
            }
        }
        return false
    }

    private static func splitTextLine(_ line: String) -> [String] {
        let delimiters: [Character] = ["\t", "|", ",", ";"]
        for delim in delimiters {
            if line.contains(delim) {
                let parts = line.split(separator: delim, omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                if parts.count >= 2 {
                    return parts
                }
            }
        }
        return line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    private static func parseKeyValueBlocks(
        _ text: String,
        existingFingerprints: Set<String>
    ) -> [ImportCandidate] {
        let lines = text.components(separatedBy: .newlines)
        var blocks: [[(String, String)]] = []
        var current: [(String, String)] = []

        func parseKV(_ line: String) -> (String, String)? {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let sepRange = trimmed.range(of: "：") ?? trimmed.range(of: ":")
            guard let sep = sepRange else { return nil }
            let key = String(trimmed[..<sep.lowerBound]).trimmingCharacters(in: .whitespaces).lowercased()
            let val = String(trimmed[sep.upperBound...]).trimmingCharacters(in: .whitespaces)
            // 避免把 https://... 当成键值对
            if key == "http" || key == "https" || key == "otpauth" {
                return nil
            }
            guard !key.isEmpty && !val.isEmpty else { return nil }
            return (key, val)
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("---") {
                if !current.isEmpty {
                    blocks.append(current)
                    current = []
                }
                continue
            }
            if let kv = parseKV(trimmed) {
                // 如果同一个块里再次遇到“网站/名称/title”，自动切新块
                let isStartKey = ["网站", "站点", "名称", "标题", "title", "name", "site"].contains(kv.0)
                if isStartKey && current.contains(where: { ["密码", "password", "pwd"].contains($0.0) }) {
                    blocks.append(current)
                    current = []
                }
                current.append(kv)
            }
        }
        if !current.isEmpty {
            blocks.append(current)
        }

        var results: [ImportCandidate] = []
        var seenFingerprints = existingFingerprints
        for (idx, block) in blocks.enumerated() {
            var title = ""
            var url = ""
            var username = ""
            var password = ""
            var notes: [String] = []
            var totpRaw = ""

            for (k, v) in block {
                if ["网站", "站点", "名称", "标题", "应用", "title", "name", "site", "service"].contains(k) {
                    if title.isEmpty { title = v } else { notes.append("\(k): \(v)") }
                } else if ["网址", "链接", "地址", "url", "website", "link"].contains(k) {
                    url = v
                } else if ["账号", "帐号", "用户名", "邮箱", "手机", "user", "username", "account", "email", "login"].contains(k) {
                    username = v
                } else if ["密码", "口令", "password", "pass", "pwd"].contains(k) {
                    password = v
                } else if ["验证器", "totp", "otp", "2fa", "secret", "密钥"].contains(k) {
                    totpRaw = v
                } else if ["备注", "说明", "note", "notes", "memo"].contains(k) {
                    notes.append(v)
                } else {
                    notes.append("\(k): \(v)")
                }
            }

            guard !password.isEmpty || !totpRaw.isEmpty else { continue }
            let totp = parseTOTPField(totpRaw, issuerFallback: title, accountFallback: username)
            let item = VaultItem(
                title: deriveTitle(rawTitle: title, url: url, username: username, index: idx + 1),
                url: url,
                username: username,
                password: password,
                notes: notes.joined(separator: "\n"),
                category: .login,
                totp: totp
            )
            let isDup = seenFingerprints.contains(item.dedupFingerprint)
            seenFingerprints.insert(item.dedupFingerprint)
            results.append(
                ImportCandidate(
                    item: item,
                    selected: !isDup,
                    isDuplicate: isDup,
                    sourceHint: "文本段落 #\(idx + 1)"
                )
            )
        }

        return results
    }
}
