import Foundation
import Security

enum PasswordStrength: Int {
    case weak = 0
    case fair = 1
    case strong = 2
    case veryStrong = 3

    var label: String {
        switch self {
        case .weak: return "弱"
        case .fair: return "中"
        case .strong: return "强"
        case .veryStrong: return "极强"
        }
    }
}

struct PasswordGeneratorOptions: Equatable {
    var length: Int = 18
    var includeUppercase: Bool = true
    var includeLowercase: Bool = true
    var includeDigits: Bool = true
    var includeSymbols: Bool = true
    var excludeAmbiguous: Bool = true
}

enum PasswordGenerator {
    private static let uppercase = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
    private static let lowercase = "abcdefghijklmnopqrstuvwxyz"
    private static let digits = "0123456789"
    private static let symbols = "!@#$%^&*-_=+?"
    private static let ambiguous: Set<Character> = ["0", "O", "o", "1", "l", "I"]

    private static func secureRandomInt(upperBound: Int) -> Int {
        guard upperBound > 1 else { return 0 }
        var value: UInt32 = 0
        let bound = UInt32(upperBound)
        let limit = UInt32.max - (UInt32.max % bound)
        repeat {
            _ = SecRandomCopyBytes(kSecRandomDefault, MemoryLayout<UInt32>.size, &value)
        } while value >= limit
        return Int(value % bound)
    }

    static func generate(options: PasswordGeneratorOptions = PasswordGeneratorOptions()) -> String {
        let targetLength = max(6, min(64, options.length))
        var pools: [[Character]] = []

        func filter(_ str: String) -> [Character] {
            options.excludeAmbiguous ? str.filter { !ambiguous.contains($0) } : Array(str)
        }

        if options.includeUppercase { pools.append(filter(uppercase)) }
        if options.includeLowercase { pools.append(filter(lowercase)) }
        if options.includeDigits { pools.append(filter(digits)) }
        if options.includeSymbols { pools.append(Array(symbols)) }

        if pools.isEmpty {
            pools = [filter(lowercase), filter(digits)]
        }

        let allChars = pools.flatMap { $0 }
        var result: [Character] = []
        result.reserveCapacity(targetLength)

        for pool in pools where !pool.isEmpty && result.count < targetLength {
            result.append(pool[secureRandomInt(upperBound: pool.count)])
        }

        while result.count < targetLength {
            result.append(allChars[secureRandomInt(upperBound: allChars.count)])
        }

        for i in stride(from: result.count - 1, through: 1, by: -1) {
            let j = secureRandomInt(upperBound: i + 1)
            result.swapAt(i, j)
        }

        return String(result)
    }

    static func evaluateStrength(_ password: String) -> PasswordStrength {
        guard !password.isEmpty else { return .weak }
        var score = 0
        if password.count >= 8 { score += 1 }
        if password.count >= 12 { score += 1 }
        if password.count >= 16 { score += 1 }

        let hasUpper = password.rangeOfCharacter(from: .uppercaseLetters) != nil
        let hasLower = password.rangeOfCharacter(from: .lowercaseLetters) != nil
        let hasDigit = password.rangeOfCharacter(from: .decimalDigits) != nil
        let hasSymbol = password.rangeOfCharacter(from: CharacterSet.alphanumerics.inverted) != nil

        let variety = [hasUpper, hasLower, hasDigit, hasSymbol].filter { $0 }.count
        score += variety

        switch score {
        case 0...2: return .weak
        case 3...4: return .fair
        case 5: return .strong
        default: return .veryStrong
        }
    }
}
