import Foundation

/// Passphrase rules for new keys (issue #173).
///
/// Strength comes from length and the character pool actually used, following
/// NIST SP 800-63B: no composition rules (a long all-lowercase passphrase is
/// strong), but a minimum length and a blocklist of common passwords, including
/// decorated forms such as `Passw0rd!` or `password123`.
nonisolated enum PassphrasePolicy {
    static let minimumLength = 8

    static func issues(for passphrase: String) -> [PassphraseValidationIssue] {
        var issues: [PassphraseValidationIssue] = []

        if passphrase.count < minimumLength {
            issues.append(.tooShort(minimum: minimumLength))
        }

        if !passphrase.isEmpty && isCommon(passphrase) {
            issues.append(.commonPassword)
        }

        return issues
    }

    static func strength(of passphrase: String) -> PassphraseStrength {
        guard !passphrase.isEmpty else { return .none }
        guard issues(for: passphrase).isEmpty else { return .veryWeak }

        switch estimatedEntropyBits(passphrase) {
        case ..<30: return .veryWeak
        case ..<45: return .weak
        case ..<60: return .fair
        case ..<80: return .good
        default: return .strong
        }
    }

    /// Length × log2(size of the character pool in use). Runs of one repeated
    /// character count once, so `aaaaaaaa` is not mistaken for 8 characters of
    /// entropy.
    static func estimatedEntropyBits(_ passphrase: String) -> Double {
        var hasLower = false
        var hasUpper = false
        var hasDigit = false
        var hasASCIISymbol = false
        var hasOther = false

        for scalar in passphrase.unicodeScalars {
            switch scalar.value {
            case 0x61 ... 0x7A: hasLower = true
            case 0x41 ... 0x5A: hasUpper = true
            case 0x30 ... 0x39: hasDigit = true
            case 0x20 ... 0x7E: hasASCIISymbol = true
            default: hasOther = true
            }
        }

        var poolSize = 0
        if hasLower { poolSize += 26 }
        if hasUpper { poolSize += 26 }
        if hasDigit { poolSize += 10 }
        if hasASCIISymbol { poolSize += 33 }
        if hasOther { poolSize += 100 }
        guard poolSize > 1 else { return 0 }

        var effectiveLength = 0
        var previous: Character?
        for character in passphrase {
            if character != previous {
                effectiveLength += 1
            }
            previous = character
        }

        return Double(effectiveLength) * log2(Double(poolSize))
    }

    /// True when the passphrase is a common password, either verbatim or as a
    /// common word with leetspeak substitutions and leading/trailing digits or
    /// symbols (`P@ssw0rd!`, `123password`, `$unshine`, `@dmin123`).
    static func isCommon(_ passphrase: String) -> Bool {
        let lowercased = passphrase.lowercased()
        if commonPasswords.contains(lowercased) {
            return true
        }

        // A leetspeak character can be decoration (`password1!`) or part of the
        // word (`$unshine`), so try both orders of trimming and substituting.
        let nonLetters = CharacterSet.letters.inverted
        let withoutTrailing = String(lowercased.reversed().drop { isNonLetter($0, nonLetters) }.reversed())
        let candidates = [
            substituteLeet(lowercased.trimmingCharacters(in: nonLetters)),
            substituteLeet(withoutTrailing).trimmingCharacters(in: nonLetters),
            substituteLeet(lowercased).trimmingCharacters(in: nonLetters)
        ]
        return candidates.contains { commonPasswords.contains($0) }
    }

    private static func substituteLeet(_ text: String) -> String {
        String(text.map { leetSubstitutions[$0] ?? $0 })
    }

    private static func isNonLetter(_ character: Character, _ nonLetters: CharacterSet) -> Bool {
        character.unicodeScalars.allSatisfy { nonLetters.contains($0) }
    }

    private static let leetSubstitutions: [Character: Character] = [
        "0": "o", "1": "i", "3": "e", "4": "a", "5": "s", "7": "t", "@": "a", "$": "s", "!": "i"
    ]

    private static let commonPasswords: Set<String> = [
        "password", "passw", "passwd", "passphrase", "qwerty", "qwertyuiop", "asdfgh", "asdfghjkl",
        "zxcvbnm", "letmein", "welcome", "admin", "administrator", "iloveyou", "monkey", "dragon",
        "master", "sunshine", "princess", "football", "baseball", "soccer", "shadow", "superman",
        "batman", "trustno", "abc", "abcdef", "abcdefgh", "abcdefghij", "changeme", "secret",
        "login", "starwars", "whatever", "freedom", "computer", "internet", "hello", "default",
        "pgp", "openpgp", "gnupg", "macpgp", "senha", "contrasena", "motdepasse", "passwort",
        "12345678", "123456789", "1234567890", "87654321", "11111111", "00000000", "12341234",
        "11223344", "qwerty123", "1q2w3e4r", "1qaz2wsx"
    ]
}

nonisolated enum PassphraseValidationIssue {
    case tooShort(minimum: Int)
    case commonPassword

    var description: String {
        switch self {
        case .tooShort(let minimum):
            return "Must be at least \(minimum) characters"
        case .commonPassword:
            return "Is a common password"
        }
    }
}

nonisolated enum PassphraseStrength: Int, CaseIterable {
    case none = 0
    case veryWeak = 1
    case weak = 2
    case fair = 3
    case good = 4
    case strong = 5

    var description: String {
        switch self {
        case .none: return "No passphrase"
        case .veryWeak: return "Very Weak"
        case .weak: return "Weak"
        case .fair: return "Fair"
        case .good: return "Good"
        case .strong: return "Strong"
        }
    }

    var color: String {
        switch self {
        case .none: return "gray"
        case .veryWeak: return "red"
        case .weak: return "orange"
        case .fair: return "yellow"
        case .good: return "green"
        case .strong: return "blue"
        }
    }
}
