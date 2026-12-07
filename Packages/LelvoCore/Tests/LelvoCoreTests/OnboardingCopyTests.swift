import Testing
import LelvoCore

@Suite struct OnboardingCopyTests {
    let release = OnboardingCopy(kinds: [.telegram], deviceName: "iPhone", isMac: false)
    let withDrive = OnboardingCopy(kinds: [.telegram, .drive], deviceName: "iPhone", isMac: false)

    func allText(_ c: OnboardingCopy) -> [String] {
        var t = [c.hookTitle, c.hookBody, c.hookTrust, c.hookButton, c.learnMore, c.hookFootnote,
                 c.independenceTitle, c.independenceBody, c.independenceSection,
                 c.compareTitle, c.compareBody, c.lelvoColumn, c.othersColumn, c.compareLink, c.fullCompareTitle,
                 c.featuresTitle, c.featuresBody, c.featuresLink, c.everythingTitle,
                 c.privacyTitle, c.privacyBody, c.questionsLink, c.questionsTitle, c.questionsSubtitle,
                 c.sealCaption, c.memoriesHeadline, c.continueButton, c.finishButton, c.spaceNote, c.deniedBody,
                 c.permissionTitle, c.permissionBody, c.permissionNote ?? "", c.limitedNote, c.limitedButton, c.deniedTitle,
                 c.backupCardTitle, c.backupCardBody, c.noStorageBackupBody, c.backupCardButton, c.chooserTitle, c.chooserSubtitle]
        t += c.providers.flatMap { [$0.name, $0.detail] }
        t += c.summaryRows.flatMap { [$0.title, $0.others] }
        for g in c.compareGroups {
            t.append(g.title)
            for r in g.rows {
                t.append(r.title)
                if let d = r.detail { t.append(d) }
                if case .text(let s) = r.others { t.append(s) }
            }
        }
        t += c.tiles.flatMap { [$0.title, $0.subtitle, $0.detail] }
        for g in c.everything { t.append(g.title); t += g.rows.flatMap { [$0.title, $0.detail] } }
        if let f = c.everythingFootnote { t.append(f) }
        t += c.storageRows.flatMap { [$0.title, $0.badge ?? "", $0.chooserTitle, $0.chooserDetail] }
        t += c.questions.flatMap { [$0.question, $0.answer] }
        return t
    }

    func joined(_ c: OnboardingCopy) -> String { allText(c).joined(separator: "\n").lowercased() }

    @Test func fivePagesAndSpecCounts() {
        for c in [release, withDrive] {
            #expect(c.steps == [.hook, .compare, .features, .privacy, .memories])
            #expect(c.summaryRows.count == 8)
            #expect(c.compareGroups.count == 4)
            #expect(c.compareGroups.map(\.rows.count).reduce(0, +) == 23)
            #expect(c.tiles.count == 8)
            #expect(c.everything.map(\.rows.count).reduce(0, +) == 17)
            #expect(c.questions.count == 8)
        }
    }

    @Test func telegramOnlyNamesOnlyTelegram() {
        #expect(release.kinds == [.telegram])
        #expect(release.storageRows.map(\.kind) == [.telegram])
        #expect(release.providers.map(\.name) == ["Telegram"])
        #expect(release.hookFootnote.contains("uses the Telegram API and is part of the Telegram ecosystem"))
        #expect(release.questions.last?.question == "Is Lelvo made by Telegram?")
        let choose = release.compareGroups[1].rows[0]
        #expect(choose.detail == "An account you already have")
        let text = joined(release)
        for word in ["google", "drive storage", "your own cloud", "lelvo cloud", "plus", "pro "] {
            #expect(!text.contains(word), "Release names \(word)")
        }
    }

    @Test func telegramAndDriveNameBothEverywhere() {
        #expect(withDrive.storageRows.map(\.kind) == [.telegram, .drive])
        #expect(withDrive.storageRows.map(\.chooserTitle) == ["Telegram", "Google Drive"])
        #expect(withDrive.providers.map(\.name) == ["Telegram", "Google Drive"])
        #expect(withDrive.providers[1].detail == "Not affiliated with or endorsed by Google.")
        #expect(withDrive.compareGroups[1].rows[0].detail == "An account you already have or your own cloud")
        let cost = withDrive.questions.first { $0.question == "What does storage cost?" }?.answer ?? ""
        #expect(cost.contains("no storage bill") && cost.contains("your own cloud"))
        #expect(!cost.contains("Lelvo Cloud"))
        #expect(!joined(withDrive).contains("lelvo cloud"))
    }

    @Test func plusAndProTagsOnlyOnceTheyCanBeBought() {
        #expect(withDrive.storageRows[1].badge == nil)
        #expect(withDrive.everythingFootnote == nil)
        let selling = OnboardingCopy(kinds: [.telegram, .drive, .lelvoCloud], deviceName: "iPhone", isMac: false,
                                     plusOnSale: true, proOnSale: true)
        #expect(selling.storageRows.map(\.badge) == ["No storage bill", "Plus", "Pro"])
        #expect(selling.everythingFootnote == "Plus features have a Plus tag.")
        #expect(selling.compareGroups[1].rows[0].detail == "An account you already have, your own cloud, or Lelvo Cloud")
    }

    @Test func beachSearchLineOnlyWhenThatSearchWorks() {
        #expect(!joined(release).contains("beach"))
        let full = OnboardingCopy(deviceName: "iPhone", isMac: false, thingsSearch: true)
        #expect(full.tiles.first { $0.icon == .search }?.detail.contains("also finds shore, ocean and sand") == true)
    }

    @Test func storeSafeOnEveryVariant() {
        let banned = ["unlimited", "free storage", "never lose", "coming soon", "!", "beta", "android",
                      "google photos", "icloud", " ente ", "— free"]
        let variants = [release, withDrive,
                        OnboardingCopy(kinds: StorageKind.allCases, deviceName: "Mac", isMac: true,
                                       thingsSearch: true, plusOnSale: true, proOnSale: true)]
        for c in variants {
            for line in allText(c) {
                let lower = " \(line.lowercased()) "
                for word in banned { #expect(!lower.contains(word), "'\(word)' in: \(line)") }
                #expect(line != "Free", "Free badge next to storage (F4)")
            }
        }
    }

    @Test func macSaysMacAndDropsOnMacNote() {
        let mac = OnboardingCopy(deviceName: "Mac", isMac: true)
        #expect(mac.privacyBody == "Every photo is locked on your Mac before upload, on any storage you choose.")
        #expect(mac.summaryRows[4].title == "Keep a second copy on a drive")
        #expect(release.summaryRows[4].title == "Keep a second copy on a drive (on Mac)")
        #expect(mac.questions[2].question == "Will Lelvo delete photos from my Mac?")
        #expect(!joined(mac).contains("iphone's"))
    }

    @Test func parsesDebugKindsAndFallsBackToRelease() {
        #expect(StorageKind.parseList(nil) == OnboardingCopy.releaseKinds)
        #expect(StorageKind.parseList("nonsense") == OnboardingCopy.releaseKinds)
        #expect(StorageKind.parseList("telegram, drive") == [.telegram, .drive])
        #expect(OnboardingCopy(kinds: [.drive, .drive, .telegram], deviceName: "iPhone", isMac: false).kinds == [.drive, .telegram])
        #expect(OnboardingCopy(kinds: [], deviceName: "iPhone", isMac: false).kinds == OnboardingCopy.releaseKinds)
    }

    @Test func coverCaptions() {
        #expect(OnboardingCopy.yearRange(first: 2018, last: 2026) == "2018 – 2026")
        #expect(OnboardingCopy.yearRange(first: 2026, last: 2026) == "2026")
        #expect(OnboardingCopy.yearsCaption(8) == "Eight years of memories")
        #expect(OnboardingCopy.yearsCaption(1) == "A year of memories")
        #expect(OnboardingCopy.yearsCaption(24) == "24 years of memories")
    }

    @Test func driveSetupPageIsPlainAndStoreSafe() {
        let d = withDrive.driveSetup
        let all = ([d.title, d.body, d.button, d.footnote] + d.points).joined(separator: " ").lowercased()
        for banned in ["unlimited", "free storage", "never lose", "!"] { #expect(!all.contains(banned), "\(banned)") }
        #expect(d.footnote == "Not affiliated with or endorsed by Google.")
        #expect(d.body.contains("only the files it puts there"))
    }

    @Test func storageWordsFollowTheLibrary() {
        let tg = StorageWords(kind: .telegram), dr = StorageWords(kind: .drive), none = StorageWords(kind: nil)
        #expect(tg.yourLibrary == "your Telegram library" && tg.YourLibrary == "Your Telegram library")
        #expect(dr.yourLibrary == "your Google Drive library" && dr.name == "Google Drive" && dr.theLibrary == "the Google Drive library")
        #expect(none.yourLibrary == "your library" && none.YourLibrary == "Your library" && none.theLibrary == "the library")
        // A Drive library never says Telegram.
        for s in [dr.name, dr.yourLibrary, dr.YourLibrary, dr.theLibrary] { #expect(!s.contains("Telegram")) }
    }
}
