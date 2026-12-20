import CommonCrypto
import CryptoKit
import Foundation
import Security

enum CryptoEngineError: LocalizedError, Equatable {
    case emptyMasterPassword
    case keyDerivationFailed
    case randomGenerationFailed
    case invalidEnvelope
    case decryptionFailed
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .emptyMasterPassword:
            return "主密码不能为空"
        case .keyDerivationFailed:
            return "密钥派生失败"
        case .randomGenerationFailed:
            return "安全随机数生成失败"
        case .invalidEnvelope:
            return "密码库文件格式无效或已损坏"
        case .decryptionFailed:
            return "主密码错误或密码库数据已被篡改"
        case .encodingFailed:
            return "数据编码失败"
        }
    }
}

enum CryptoEngine {
    static let currentFormatVersion = 1
    static let defaultKDF = "PBKDF2-HMAC-SHA256"
    static let defaultIterations = 600_000
    static let minIterations = 10_000
    static let maxIterations = 5_000_000
    static let keyByteCount = 32
    static let saltByteCount = 32

    static func envelopeAAD(
        formatVersion: Int,
        kdf: String,
        iterations: Int,
        saltBase64: String
    ) -> Data {
        Data("keycove:v\(formatVersion):\(kdf):\(iterations):\(saltBase64)".utf8)
    }

    static func validateEnvelopeHeader(_ envelope: EncryptedVaultEnvelope) throws -> Data {
        guard
            envelope.formatVersion == currentFormatVersion,
            envelope.kdf == defaultKDF,
            envelope.iterations >= minIterations,
            envelope.iterations <= maxIterations,
            let salt = Data(base64Encoded: envelope.salt),
            salt.count >= 16
        else {
            throw CryptoEngineError.invalidEnvelope
        }
        return salt
    }

    static func randomBytes(count: Int) throws -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { ptr -> OSStatus in
            guard let base = ptr.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, count, base)
        }
        guard status == errSecSuccess else {
            throw CryptoEngineError.randomGenerationFailed
        }
        return data
    }

    static func deriveKey(
        masterPassword: String,
        salt: Data,
        iterations: Int = defaultIterations
    ) throws -> SymmetricKey {
        guard !masterPassword.isEmpty else {
            throw CryptoEngineError.emptyMasterPassword
        }
        guard iterations >= minIterations && iterations <= maxIterations else {
            throw CryptoEngineError.invalidEnvelope
        }
        let passwordData = Data(masterPassword.utf8)
        var derived = Data(count: keyByteCount)

        let status: Int32 = derived.withUnsafeMutableBytes { derivedPtr in
            salt.withUnsafeBytes { saltPtr in
                passwordData.withUnsafeBytes { passPtr in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passPtr.bindMemory(to: Int8.self).baseAddress,
                        passwordData.count,
                        saltPtr.bindMemory(to: UInt8.self).baseAddress,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations),
                        derivedPtr.bindMemory(to: UInt8.self).baseAddress,
                        keyByteCount
                    )
                }
            }
        }

        guard status == kCCSuccess else {
            throw CryptoEngineError.keyDerivationFailed
        }
        return SymmetricKey(data: derived)
    }

    static func seal(
        document: VaultDocument,
        key: SymmetricKey,
        salt: Data,
        iterations: Int = defaultIterations
    ) throws -> EncryptedVaultEnvelope {
        guard iterations >= minIterations && iterations <= maxIterations else {
            throw CryptoEngineError.invalidEnvelope
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let plaintext = try? encoder.encode(document) else {
            throw CryptoEngineError.encodingFailed
        }

        let saltBase64 = salt.base64EncodedString()
        let aad = envelopeAAD(
            formatVersion: currentFormatVersion,
            kdf: defaultKDF,
            iterations: iterations,
            saltBase64: saltBase64
        )
        let nonce = AES.GCM.Nonce()
        let sealed = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: aad)

        return EncryptedVaultEnvelope(
            formatVersion: currentFormatVersion,
            kdf: defaultKDF,
            iterations: iterations,
            salt: saltBase64,
            nonce: Data(nonce).base64EncodedString(),
            ciphertext: sealed.ciphertext.base64EncodedString(),
            tag: sealed.tag.base64EncodedString(),
            updatedAt: Date()
        )
    }

    static func seal(
        document: VaultDocument,
        masterPassword: String,
        iterations: Int = defaultIterations
    ) throws -> (envelope: EncryptedVaultEnvelope, key: SymmetricKey, salt: Data) {
        let salt = try randomBytes(count: saltByteCount)
        let key = try deriveKey(masterPassword: masterPassword, salt: salt, iterations: iterations)
        let envelope = try seal(document: document, key: key, salt: salt, iterations: iterations)
        return (envelope, key, salt)
    }

    static func open(
        envelope: EncryptedVaultEnvelope,
        masterPassword: String
    ) throws -> (document: VaultDocument, key: SymmetricKey, salt: Data) {
        let salt = try validateEnvelopeHeader(envelope)
        let key = try deriveKey(
            masterPassword: masterPassword,
            salt: salt,
            iterations: envelope.iterations
        )
        let document = try open(envelope: envelope, key: key)
        return (document, key, salt)
    }

    static func open(
        envelope: EncryptedVaultEnvelope,
        key: SymmetricKey
    ) throws -> VaultDocument {
        _ = try validateEnvelopeHeader(envelope)
        guard
            let nonceData = Data(base64Encoded: envelope.nonce),
            let ciphertext = Data(base64Encoded: envelope.ciphertext),
            let tag = Data(base64Encoded: envelope.tag),
            let nonce = try? AES.GCM.Nonce(data: nonceData)
        else {
            throw CryptoEngineError.invalidEnvelope
        }

        do {
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            let aad = envelopeAAD(
                formatVersion: envelope.formatVersion,
                kdf: envelope.kdf,
                iterations: envelope.iterations,
                saltBase64: envelope.salt
            )
            let plaintext: Data
            if let verified = try? AES.GCM.open(box, using: key, authenticating: aad) {
                plaintext = verified
            } else {
                // 向下兼容旧版未绑定 AAD 的 v1 本地密码库
                plaintext = try AES.GCM.open(box, using: key)
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(VaultDocument.self, from: plaintext)
        } catch {
            throw CryptoEngineError.decryptionFailed
        }
    }

    static func encodeEnvelope(_ envelope: EncryptedVaultEnvelope) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(envelope)
    }

    static func decodeEnvelope(_ data: Data) throws -> EncryptedVaultEnvelope {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(EncryptedVaultEnvelope.self, from: data)
        } catch {
            throw CryptoEngineError.invalidEnvelope
        }
    }
}
