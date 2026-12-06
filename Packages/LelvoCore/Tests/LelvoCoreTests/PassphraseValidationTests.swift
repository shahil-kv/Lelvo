import Testing
@testable import LelvoCore

struct PassphraseValidationTests {
    @Test func requiresAtLeastEightCharacters() {
        let seven = PassphraseValidation.evaluate(passphrase: "1234567", confirm: "1234567")
        #expect(!seven.meetsLength)
        #expect(!seven.isPassphraseValid)
        #expect(seven.strength == .tooShort)
        #expect(seven.problem(acknowledged: true) != nil)

        let eight = PassphraseValidation.evaluate(passphrase: "12345678", confirm: "12345678")
        #expect(eight.meetsLength)
        #expect(eight.isPassphraseValid)
        #expect(eight.matches)
        #expect(eight.strength == .fair)
        #expect(eight.problem(acknowledged: true) == nil)
    }

    @Test func detectsLeadingAndTrailingWhitespace() {
        let leading = PassphraseValidation.evaluate(passphrase: " secretpass", confirm: " secretpass")
        #expect(leading.hasEdgeWhitespace)
        #expect(!leading.isPassphraseValid)
        #expect(leading.problem(acknowledged: true)?.contains("spaces") == true)

        let innerSpace = PassphraseValidation.evaluate(passphrase: "two words", confirm: "two words")
        #expect(!innerSpace.hasEdgeWhitespace)
        #expect(innerSpace.isPassphraseValid)
        #expect(innerSpace.matches)
    }

    @Test func tracksConfirmDivergenceWithoutPrematureMismatch() {
        let typingPrefix = PassphraseValidation.evaluate(passphrase: "correct-horse", confirm: "correct")
        #expect(!typingPrefix.matches)
        #expect(!typingPrefix.confirmDiverges)

        let typo = PassphraseValidation.evaluate(passphrase: "correct-horse", confirm: "correkt")
        #expect(!typo.matches)
        #expect(typo.confirmDiverges)
    }

    @Test func scoresStrengthInformationalTiers() {
        #expect(PassphraseValidation.evaluate(passphrase: "abcdefgh", confirm: "").strength == .fair)
        #expect(PassphraseValidation.evaluate(passphrase: "Abcdefg1", confirm: "").strength == .good)
        #expect(PassphraseValidation.evaluate(passphrase: "correct horse battery", confirm: "").strength == .strong)
        #expect(PassphraseValidation.evaluate(passphrase: "Abcdef1234!@", confirm: "").strength == .strong)
    }
}
