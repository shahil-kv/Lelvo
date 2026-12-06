import Foundation

/// Validation state for creating or changing a library passphrase. Pure logic so onboarding, Settings, and unit tests
/// share the exact same rules.
public struct PassphraseValidation: Equatable, Sendable {
    public static let minimumLength = 8

    public enum Strength: Int, Equatable, Sendable, Comparable {
        case tooShort = 0
        case fair = 1
        case good = 2
        case strong = 3

        public static func < (lhs: Strength, rhs: Strength) -> Bool { lhs.rawValue < rhs.rawValue }

        public var label: String {
            switch self {
            case .tooShort: "Too short"
            case .fair: "Fair"
            case .good: "Good"
            case .strong: "Strong"
            }
        }
    }

    public let isEmpty: Bool
    public let hasEdgeWhitespace: Bool
    public let meetsLength: Bool
    public let isConfirmEmpty: Bool
    public let confirmDiverges: Bool
    public let matches: Bool
    public let strength: Strength

    public var isPassphraseValid: Bool { meetsLength && !hasEdgeWhitespace }

    public static func evaluate(passphrase rawPassphrase: String, confirm rawConfirm: String) -> PassphraseValidation {
        // Compared as they'll be used: Smart Punctuation (Show on in one field, off in the other) isn't a mismatch.
        let passphrase = Passphrase.normalized(rawPassphrase)
        let confirm = Passphrase.normalized(rawConfirm)
        let trimmed = passphrase.trimmingCharacters(in: .whitespacesAndNewlines)

        let isEmpty = passphrase.isEmpty
        let hasEdgeWhitespace = !isEmpty && trimmed != passphrase
        let meetsLength = !trimmed.isEmpty && passphrase.count >= minimumLength
        let isPassphraseValid = meetsLength && !hasEdgeWhitespace

        let isConfirmEmpty = confirm.isEmpty
        let matches = isPassphraseValid && !isConfirmEmpty && passphrase == confirm
        let confirmDiverges = !isConfirmEmpty && !passphrase.hasPrefix(confirm)

        let strength = Self.strength(of: passphrase, meetsLength: meetsLength)

        return PassphraseValidation(
            isEmpty: isEmpty,
            hasEdgeWhitespace: hasEdgeWhitespace,
            meetsLength: meetsLength,
            isConfirmEmpty: isConfirmEmpty,
            confirmDiverges: confirmDiverges,
            matches: matches,
            strength: strength
        )
    }

    /// Why the passphrase isn't ready yet (nil = ready).
    public func problem(acknowledged: Bool) -> String? {
        if hasEdgeWhitespace {
            return "Remove spaces at the start or end so typing it later always matches."
        }
        if !meetsLength {
            return "Use at least \(Self.minimumLength) characters. A few random words work well."
        }
        if !matches {
            return "The passphrases don't match."
        }
        if !acknowledged {
            return "Confirm you understand that losing both the passphrase and the recovery key means losing your photos."
        }
        return nil
    }

    private static func strength(of passphrase: String, meetsLength: Bool) -> Strength {
        guard meetsLength else { return .tooShort }
        let length = passphrase.count
        var classes = 0
        if passphrase.contains(where: \.isLowercase) { classes += 1 }
        if passphrase.contains(where: \.isUppercase) { classes += 1 }
        if passphrase.contains(where: \.isNumber) { classes += 1 }
        if passphrase.contains(where: { !$0.isLetter && !$0.isNumber }) { classes += 1 }

        if length >= 16 || (length >= 12 && classes >= 3) { return .strong }
        if length >= 11 || classes >= 3 { return .good }
        return .fair
    }
}
