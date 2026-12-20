import AppKit
import CoreImage
import CryptoKit
import Foundation
import Security

enum TOTPError: LocalizedError, Equatable {
    case invalidBase32Secret
    case invalidURI

    var errorDescription: String? {
        switch self {
        case .invalidBase32Secret:
            return "无效的 Base32 密钥，请检查是否包含非法字符"
        case .invalidURI:
            return "无法识别的 otpauth:// 验证器链接"
        }
    }
}

struct TOTPCodeSnapshot: Equatable {
    let rawCode: String
    let formattedCode: String
    let remainingSeconds: Int
    let period: Int
    let progress: Double
}

enum TOTPGenerator {
    private static let base32Alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
    private static let base32Lookup: [Character: UInt8] = {
        var map: [Character: UInt8] = [:]
        for (idx, ch) in base32Alphabet.enumerated() {
            map[ch] = UInt8(idx)
        }
        return map
    }()

    static func normalizeSecret(_ raw: String) -> String {
        raw.uppercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decodeBase32(_ input: String) throws -> Data {
        let cleaned = normalizeSecret(input)
        guard !cleaned.isEmpty else {
            throw TOTPError.invalidBase32Secret
        }

        var buffer: UInt32 = 0
        var bitsLeft = 0
        var output = Data()
        output.reserveCapacity(cleaned.count * 5 / 8)

        for char in cleaned {
            guard let val = base32Lookup[char] else {
                throw TOTPError.invalidBase32Secret
            }
            buffer = (buffer << 5) | UInt32(val)
            bitsLeft += 5
            if bitsLeft >= 8 {
                bitsLeft -= 8
                let byte = UInt8((buffer >> bitsLeft) & 0xFF)
                output.append(byte)
            }
        }

        guard !output.isEmpty else {
            throw TOTPError.invalidBase32Secret
        }
        return output
    }

    static func generate(config: TOTPConfig, at date: Date = Date()) throws -> TOTPCodeSnapshot {
        let period = max(1, config.period)
        let digits = (config.digits == 8) ? 8 : 6
        let keyData = try decodeBase32(config.secret)
        let timestamp = UInt64(max(0, floor(date.timeIntervalSince1970)))
        let counter = timestamp / UInt64(period)

        var bigEndianCounter = counter.bigEndian
        let counterData = Data(bytes: &bigEndianCounter, count: MemoryLayout<UInt64>.size)

        let digestBytes: [UInt8]
        let symKey = SymmetricKey(data: keyData)
        switch config.algorithm {
        case .sha1:
            let mac = HMAC<Insecure.SHA1>.authenticationCode(for: counterData, using: symKey)
            digestBytes = Array(mac)
        case .sha256:
            let mac = HMAC<SHA256>.authenticationCode(for: counterData, using: symKey)
            digestBytes = Array(mac)
        case .sha512:
            let mac = HMAC<SHA512>.authenticationCode(for: counterData, using: symKey)
            digestBytes = Array(mac)
        }

        let offset = Int(digestBytes[digestBytes.count - 1] & 0x0F)
        let truncated: UInt32 =
            (UInt32(digestBytes[offset] & 0x7F) << 24) |
            (UInt32(digestBytes[offset + 1]) << 16) |
            (UInt32(digestBytes[offset + 2]) << 8) |
            UInt32(digestBytes[offset + 3])

        let modulo: UInt32 = (digits == 8) ? 100_000_000 : 1_000_000
        let otp = truncated % modulo
        let rawCode = String(format: "%0*u", digits, otp)
        let formattedCode: String
        if digits == 6 {
            let idx = rawCode.index(rawCode.startIndex, offsetBy: 3)
            formattedCode = "\(rawCode[..<idx]) \(rawCode[idx...])"
        } else {
            let idx = rawCode.index(rawCode.startIndex, offsetBy: 4)
            formattedCode = "\(rawCode[..<idx]) \(rawCode[idx...])"
        }

        let elapsedInPeriod = date.timeIntervalSince1970.truncatingRemainder(dividingBy: Double(period))
        let remainingExact = Double(period) - elapsedInPeriod
        let remainingSeconds = max(1, Int(ceil(remainingExact)))
        let progress = max(0.0, min(1.0, remainingExact / Double(period)))

        return TOTPCodeSnapshot(
            rawCode: rawCode,
            formattedCode: formattedCode,
            remainingSeconds: remainingSeconds,
            period: period,
            progress: progress
        )
    }

    static func parseOTPAuthURI(_ raw: String) throws -> TOTPConfig {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            let components = URLComponents(string: trimmed),
            components.scheme?.lowercased() == "otpauth",
            components.host?.lowercased() == "totp"
        else {
            throw TOTPError.invalidURI
        }

        let queryItems = components.queryItems ?? []
        func queryValue(_ name: String) -> String? {
            queryItems.first { $0.name.lowercased() == name.lowercased() }?.value
        }

        guard let secretRaw = queryValue("secret"), !secretRaw.isEmpty else {
            throw TOTPError.invalidURI
        }
        let secret = normalizeSecret(secretRaw)
        _ = try decodeBase32(secret)

        var label = components.path
        if label.hasPrefix("/") {
            label.removeFirst()
        }

        var labelIssuer = ""
        var account = label
        if let colonIdx = label.firstIndex(of: ":") {
            labelIssuer = String(label[..<colonIdx]).trimmingCharacters(in: .whitespaces)
            account = String(label[label.index(after: colonIdx)...]).trimmingCharacters(in: .whitespaces)
        }

        let issuer = queryValue("issuer")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalIssuer = (issuer?.isEmpty == false) ? issuer! : labelIssuer

        let algStr = (queryValue("algorithm") ?? "SHA1").uppercased()
        let algorithm = TOTPAlgorithm(rawValue: algStr) ?? .sha1

        let digits = Int(queryValue("digits") ?? "6") ?? 6
        let period = Int(queryValue("period") ?? "30") ?? 30

        return TOTPConfig(
            secret: secret,
            issuer: finalIssuer,
            account: account,
            algorithm: algorithm,
            digits: (digits == 8) ? 8 : 6,
            period: max(1, period)
        )
    }

    static func buildOTPAuthURI(for config: TOTPConfig, fallbackTitle: String) -> String {
        let issuer = config.issuer.isEmpty ? fallbackTitle : config.issuer
        let account = config.account.isEmpty ? "account" : config.account
        let label = issuer.isEmpty ? account : "\(issuer):\(account)"
        var components = URLComponents()
        components.scheme = "otpauth"
        components.host = "totp"
        components.path = "/\(label)"
        var items: [URLQueryItem] = [
            URLQueryItem(name: "secret", value: normalizeSecret(config.secret)),
            URLQueryItem(name: "algorithm", value: config.algorithm.rawValue),
            URLQueryItem(name: "digits", value: String(config.digits)),
            URLQueryItem(name: "period", value: String(config.period)),
        ]
        if !issuer.isEmpty {
            items.insert(URLQueryItem(name: "issuer", value: issuer), at: 1)
        }
        components.queryItems = items
        return components.string ?? ""
    }

    // MARK: - Unlock 2FA Helpers (Secret, Verify, Recovery Codes, QR Image)

    static func encodeBase32(_ data: Data) -> String {
        var result = ""
        var buffer: UInt32 = 0
        var bitsLeft = 0
        for byte in data {
            buffer = (buffer << 8) | UInt32(byte)
            bitsLeft += 8
            while bitsLeft >= 5 {
                bitsLeft -= 5
                let idx = Int((buffer >> bitsLeft) & 0x1F)
                result.append(base32Alphabet[idx])
            }
        }
        if bitsLeft > 0 {
            let idx = Int((buffer << (5 - bitsLeft)) & 0x1F)
            result.append(base32Alphabet[idx])
        }
        return result
    }

    static func generateRandomBase32Secret(byteCount: Int = 20) throws -> String {
        var bytes = Data(count: byteCount)
        let status = bytes.withUnsafeMutableBytes { ptr -> OSStatus in
            guard let base = ptr.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, byteCount, base)
        }
        guard status == errSecSuccess else {
            throw TOTPError.invalidBase32Secret
        }
        return encodeBase32(bytes)
    }

    /// 校验 6 位谷歌验证码，默认允许 ±1 个周期（±30 秒）时钟容错
    static func verifyCode(
        _ input: String,
        secret: String,
        at date: Date = Date(),
        window: Int = 1
    ) -> Bool {
        let cleaned = input.filter(\.isNumber)
        guard cleaned.count == 6 else { return false }
        let config = TOTPConfig(secret: secret, algorithm: .sha1, digits: 6, period: 30)
        for offset in -window...window {
            let checkDate = date.addingTimeInterval(Double(offset * config.period))
            if let snap = try? generate(config: config, at: checkDate), snap.rawCode == cleaned {
                return true
            }
        }
        return false
    }

    static func generateRecoveryCodes(count: Int = 6) throws -> [String] {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var codes: [String] = []
        for _ in 0..<count {
            var raw = ""
            for _ in 0..<8 {
                var value: UInt32 = 0
                let status = SecRandomCopyBytes(kSecRandomDefault, MemoryLayout<UInt32>.size, &value)
                guard status == errSecSuccess else {
                    throw TOTPError.invalidBase32Secret
                }
                raw.append(alphabet[Int(value) % alphabet.count])
            }
            let mid = raw.index(raw.startIndex, offsetBy: 4)
            codes.append("\(raw[..<mid])-\(raw[mid...])")
        }
        return codes
    }

    static func hashRecoveryCode(_ code: String) -> String {
        let normalized = code
            .uppercased()
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let digest = SHA256.hash(data: Data(normalized.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func generateQRCodeImage(from text: String, size: CGFloat = 220) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let outputImage = filter.outputImage else { return nil }

        let extent = outputImage.extent
        let scale = min(size / extent.width, size / extent.height)
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: size, height: size))
    }
}
