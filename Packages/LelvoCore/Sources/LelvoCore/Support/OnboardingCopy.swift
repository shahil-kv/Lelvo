import Foundation

/// A place a Lelvo library can be kept. Only kinds that ship in the running build go into `OnboardingCopy`, so Release
/// text can't name a provider that isn't there (D-009). Release is `[.telegram]` until another kind ships.
public enum StorageKind: String, CaseIterable, Sendable {
    case telegram
    /// Google Drive (included free).
    case drive
    /// Dropbox App Folder (Plus).
    case dropbox
    /// Microsoft OneDrive Personal App Folder (Plus).
    case onedrive
    /// S3-compatible object storage (Cloudflare R2, Backblaze B2, AWS S3, Wasabi, MinIO) (Plus).
    case s3
    /// Personal server or NAS over WebDAV (Nextcloud, Synology, Hetzner Storage Box, custom server) (Plus).
    case webdav
    /// Lelvo Cloud (Phase 8). Pro.
    case lelvoCloud

    /// Whether using this provider as a cloud destination requires Lelvo Plus.
    public var requiresPlus: Bool {
        switch self {
        case .dropbox, .onedrive, .s3, .webdav: true
        case .telegram, .drive, .lelvoCloud: false
        }
    }

    /// Parses a Debug launch value like `"telegram,drive,dropbox,onedrive,s3,webdav"`. Unknown names are skipped; nothing valid means Release.
    public static func parseList(_ spec: String?) -> [StorageKind] {
        let parsed = (spec ?? "").split(separator: ",").compactMap { token -> StorageKind? in
            switch token.trimmingCharacters(in: .whitespaces).lowercased() {
            case "telegram": return .telegram
            case "drive", "googledrive", "owncloud", "cloud": return .drive
            case "dropbox": return .dropbox
            case "onedrive", "microsoft": return .onedrive
            case "s3", "r2", "b2": return .s3
            case "webdav", "nas", "nextcloud": return .webdav
            case "lelvocloud", "pro": return .lelvoCloud
            default: return nil
            }
        }
        return parsed.isEmpty ? OnboardingCopy.releaseKinds : parsed
    }
}

/// The five pages of the welcome flow (`docs/phase2/phase-1-onboarding.md`).
public enum IntroStep: Int, CaseIterable, Sendable {
    case hook, compare, features, privacy, memories
}

/// Which SF Symbol a tile or row uses. The view maps these; core stays free of UI types.
public enum OnboardingIcon: String, Sendable {
    case backup = "icloud.and.arrow.up"
    case space = "internaldrive"
    case duplicates = "square.on.square"
    case restore = "arrow.counterclockwise"
    case play = "play.fill"
    case search = "magnifyingglass"
    case memories = "sparkles"
    case map = "map"
    case autoBackup = "arrow.triangle.2.circlepath"
    case secondCopy = "externaldrive"
    case trash = "trash"
    case albums = "rectangle.stack"
    case lock = "lock.fill"
    case key = "key.fill"
    case openSource = "chevron.left.forwardslash.chevron.right"
    case devices = "laptopcomputer.and.iphone"
    case importLibrary = "square.and.arrow.down"
}

/// Copy for every page and sheet of the welcome flow, the "Back up your photos" card and the storage chooser on
/// iPhone and Mac. Every line that names a storage kind or a paid plan is built from the inputs, so Debug and Release
/// can't drift (store-policy findings F1–F5 in the spec). Kotlin twin: `android/core/.../onboarding/OnboardingCopy.kt`.
public struct OnboardingCopy: Sendable {
    public struct SummaryRow: Equatable, Sendable {
        public let title: String
        public let others: String
    }

    /// "Most clouds" column in the full comparison: a check, or a short text.
    public enum Others: Equatable, Sendable {
        case check
        case text(String)
    }

    public struct CompareRow: Equatable, Sendable {
        public let title: String
        public let detail: String?
        public let lelvo: Bool
        public let others: Others
    }

    public struct Group<Row: Equatable & Sendable>: Equatable, Sendable {
        public let title: String
        public let rows: [Row]
    }

    public struct Tile: Equatable, Sendable {
        public let icon: OnboardingIcon
        public let title: String
        public let subtitle: String
        public let detail: String
    }

    public struct Feature: Equatable, Sendable {
        public let icon: OnboardingIcon
        public let title: String
        public let detail: String
    }

    public struct StorageRow: Equatable, Sendable {
        public let kind: StorageKind
        /// Page 4 and chooser row title ("An account you already have").
        public let title: String
        /// Page 4 trailing label ("Private channel", "Plus", "Pro"); nil when there's nothing true to say yet.
        public let badge: String?
        /// Storage chooser row: the provider's name and one line.
        public let chooserTitle: String
        public let chooserDetail: String
    }

    public struct Provider: Equatable, Sendable {
        public let kind: StorageKind
        public let name: String
        public let detail: String
    }

    public struct Question: Equatable, Sendable {
        public let question: String
        public let answer: String
    }

    public static let releaseKinds: [StorageKind] = [.telegram, .drive]

    /// Distinct kinds, in the order given.
    public let kinds: [StorageKind]
    /// "iPhone", "iPad" or "Mac" (`Device.name`).
    public let deviceName: String
    public let isMac: Bool
    /// Search for things in a photo ("beach" finds shore, ocean, sand) can be used in this build (F3). Today it needs
    /// Pro, and Pro isn't offered.
    public let thingsSearch: Bool
    /// Plus can be bought in this build, so Plus tags and the Plus footnote are true (F5).
    public let plusOnSale: Bool
    /// Pro (Lelvo Cloud) can be bought in this build.
    public let proOnSale: Bool

    public init(kinds: [StorageKind] = OnboardingCopy.releaseKinds, deviceName: String, isMac: Bool,
                thingsSearch: Bool = false, plusOnSale: Bool = false, proOnSale: Bool = false) {
        var seen = Set<StorageKind>()
        let distinct = kinds.filter { seen.insert($0).inserted }
        self.kinds = distinct.isEmpty ? Self.releaseKinds : distinct
        self.deviceName = deviceName
        self.isMac = isMac
        self.thingsSearch = thingsSearch
        self.plusOnSale = plusOnSale
        self.proOnSale = proOnSale
    }

    public var steps: [IntroStep] { IntroStep.allCases }
    public var hasTelegram: Bool { kinds.contains(.telegram) }

    /// "(on Mac)" after a Mac-only feature, everywhere but the Mac.
    private var onMac: String { isMac ? "" : " (on Mac)" }

    // MARK: Page 1

    /// Line break placed by hand so the title never orphans a word (spec, "Layout and hierarchy").
    public let hookTitle = "One app for\nevery photo."
    public let hookBody = "Back up every original, free up space, and keep it all private."
    public let hookTrust = "End-to-end encrypted · Open source"
    public let hookButton = "Get started"
    public let learnMore = "Learn more"

    /// Always visible on page 1 while Telegram is offered: Telegram API terms 2.2 ask for it in the in-app intro.
    public var hookFootnote: String {
        hasTelegram
            ? "Lelvo uses the Telegram API and is part of the Telegram ecosystem. It's independent of every storage company."
            : "Lelvo is independent of every storage company."
    }

    public let independenceTitle = "Independent, by design"
    public let independenceBody = "Lelvo is an independent, open-source app. It isn't made, endorsed or approved by any storage company, and none of them can open your photos."
    public let independenceSection = "Storage Lelvo works with"

    public var providers: [Provider] {
        kinds.map { kind in
            switch kind {
            case .telegram:
                Provider(kind: kind, name: "Telegram",
                         detail: "Lelvo uses the Telegram API and is part of the Telegram ecosystem. Not made, reviewed or approved by Telegram.")
            case .drive:
                Provider(kind: kind, name: "Google Drive", detail: "Not affiliated with or endorsed by Google.")
            case .dropbox:
                Provider(kind: kind, name: "Dropbox", detail: "Not affiliated with or endorsed by Dropbox.")
            case .onedrive:
                Provider(kind: kind, name: "OneDrive", detail: "Not affiliated with or endorsed by Microsoft.")
            case .s3:
                Provider(kind: kind, name: "S3-Compatible Storage", detail: "Your own Cloudflare R2, Backblaze B2, Amazon S3, Wasabi, or MinIO bucket.")
            case .webdav:
                Provider(kind: kind, name: "Personal Server (WebDAV)", detail: "Your own Nextcloud, Synology NAS, Hetzner Storage Box, or WebDAV server.")
            case .lelvoCloud:
                Provider(kind: kind, name: "Lelvo Cloud",
                         detail: "Run by Lelvo. Your photos are locked on your \(deviceName) before upload, so we can't open them.")
            }
        }
    }

    // MARK: Page 2

    public let compareTitle = "How Lelvo compares"
    public let compareBody = "What you get, next to most photo clouds."
    public let lelvoColumn = "Lelvo"
    public let othersColumn = "Most clouds"
    public let compareLink = "See the full comparison"
    public let fullCompareTitle = "Lelvo and other photo clouds"

    public var summaryRows: [SummaryRow] {
        [
            SummaryRow(title: "End-to-end encrypted, always", others: "Usually not"),
            SummaryRow(title: "Choose where it's stored", others: "No"),
            SummaryRow(title: "Every original, full quality", others: "Not always"),
            SummaryRow(title: "No ads, no tracking", others: "Not always"),
            SummaryRow(title: "Keep a second copy on a drive\(onMac)", others: "Rarely"),
            SummaryRow(title: "Import from another photo service", others: "Rarely"),
            SummaryRow(title: "Readable without the app", others: "Rarely"),
            SummaryRow(title: "Open source", others: "Rarely"),
        ]
    }

    /// "An account you already have, your own cloud, or Lelvo Cloud", only the kinds that ship.
    var storageChoices: String {
        let names = kinds.map { kind -> String in
            switch kind {
            case .telegram: "an account you already have"
            case .drive: "your own cloud"
            case .dropbox: "Dropbox"
            case .onedrive: "OneDrive"
            case .s3: "S3 storage"
            case .webdav: "your own server"
            case .lelvoCloud: "Lelvo Cloud"
            }
        }
        let joined: String
        switch names.count {
        case 1: joined = names[0]
        case 2: joined = "\(names[0]) or \(names[1])"
        default: joined = names.dropLast().joined(separator: ", ") + ", or " + names[names.count - 1]
        }
        return joined.prefix(1).uppercased() + joined.dropFirst()
    }

    public var compareGroups: [Group<CompareRow>] {
        func row(_ title: String, _ detail: String?, lelvo: Bool = true, _ others: Others) -> CompareRow {
            CompareRow(title: title, detail: detail, lelvo: lelvo, others: others)
        }
        func row(_ title: String, lelvo: Bool = true, _ others: Others) -> CompareRow {
            CompareRow(title: title, detail: nil, lelvo: lelvo, others: others)
        }
        return [
            Group(title: "Privacy", rows: [
                row("End-to-end encrypted, always", "No setting to turn it off", .text("Usually not")),
                row("Locked on your \(deviceName) before upload", .text("Usually not")),
                row("Search runs on your \(deviceName)", "Your photos aren't scanned in the cloud", .text("Often in the cloud")),
                row("No ads, no tracking", .text("Not always")),
                row("Open source", "Anyone can check the code", .text("Rarely")),
            ]),
            Group(title: "Storage", rows: [
                row("Choose where it's stored", storageChoices, .text("No")),
                row("Every original, full quality", "Nothing compressed", .text("Not always")),
                row("Readable without the app", "A documented format", .text("Rarely")),
                row("Download everything, any time", .check),
                row("Keep a second copy on a drive\(onMac)", "External drive, NAS or folder", .text("Rarely")),
            ]),
            Group(title: "Photos and videos", rows: [
                row("Phone and cloud in one timeline", .check),
                row("Free up space safely", "Only what's checked as backed up", .check),
                row("Search by places, dates and kinds", .check),
                row("Memories and a map", .check),
                row("Albums and favorites", "Stay in sync with Photos", .check),
                row("Duplicates and similar photos", .text("Sometimes")),
                row("Videos play at once", "No full download", .check),
                row("Live Photos kept", .check),
                row("Import from another photo service", .text("Rarely")),
            ]),
            Group(title: "Where others are ahead", rows: [
                row("Search by faces and people", lelvo: false, .check),
                row("Edit photos in the app", "Use Photos for edits", lelvo: false, .check),
                row("Web app", lelvo: false, .check),
                row("Shared albums", lelvo: false, .check),
            ]),
        ]
    }

    // MARK: Page 3

    public let featuresTitle = "Everything in one app"
    public let featuresBody = "Tap any feature to learn more."
    public let featuresLink = "See everything Lelvo does"
    public let everythingTitle = "Everything Lelvo does"

    public var tiles: [Tile] {
        let search = thingsSearch
            ? "Search by place, date, album and kind of photo. Searching \u{201C}beach\u{201D} also finds shore, ocean and sand. It all runs on your \(deviceName)."
            : "Search by place, date, album and kind of photo. It all runs on your \(deviceName)."
        return [
            Tile(icon: .backup, title: "Every original, backed up", subtitle: "Full quality, nothing compressed",
                 detail: "The same files you took, at full quality, with their dates, places, albums, favorites and Live Photos. Big videos are split automatically."),
            Tile(icon: .space, title: "Free up space safely", subtitle: "Only what's backed up",
                 detail: "Remove photos from your \(deviceName) only when you choose, and only after Lelvo checks each one is complete in your backup. They stay in Recently Deleted for 30 days."),
            Tile(icon: .duplicates, title: "Duplicates and similar", subtitle: "Pick the extras to delete",
                 detail: "Lelvo finds exact copies and near-identical shots. You pick the extras to delete, and see each one marked before anything goes."),
            // F1, App Review 2.3.10: Apple builds don't name other mobile platforms.
            Tile(icon: .restore, title: "Easy restore", subtitle: "Everything on a new \(isMac ? "Mac" : "phone")",
                 detail: "Sign in on a new iPhone or Mac, pick your library, unlock it, and everything is there."),
            Tile(icon: .play, title: "Videos play at once", subtitle: "No full download",
                 detail: "Long videos start in a moment, streamed from your backup without a full download. AirPlay and playback speed work too."),
            Tile(icon: .search, title: "Find any photo", subtitle: "Places, dates and kinds", detail: search),
            Tile(icon: .memories, title: "Your best days", subtitle: "Picked for you",
                 detail: "Memories gathers your best days and trips, picked for you on your \(deviceName)."),
            Tile(icon: .map, title: "Every trip on a map", subtitle: "See where you were",
                 detail: "See every photo where it was taken, from the place saved in each photo."),
        ]
    }

    public var everything: [Group<Feature>] {
        func f(_ icon: OnboardingIcon, _ title: String, _ detail: String) -> Feature {
            Feature(icon: icon, title: title, detail: detail)
        }
        return [
            Group(title: "Backup", rows: [
                f(.backup, "Every original, backed up", "Full quality, with dates, places, albums and Live Photos"),
                f(.autoBackup, "Automatic backup", "New photos are backed up in the background"),
                f(.restore, "Easy restore", "Sign in on a new iPhone or Mac and everything is there"),
                f(.secondCopy, "A second copy on a drive\(onMac)", "External drive, NAS or folder"),
            ]),
            Group(title: "Space", rows: [
                f(.space, "Free up space safely", "Only items checked as backed up, and you confirm each time"),
                f(.duplicates, "Duplicates and similar photos", "Pick the extras to delete"),
                f(.trash, "Recently Deleted on all devices", "Change your mind for 30 days"),
            ]),
            Group(title: "Find and relive", rows: [
                f(.search, "Search", "Places, dates, albums and kinds of photos, on your \(deviceName)"),
                f(.memories, "Memories", "Your best days and trips, picked for you"),
                f(.map, "Map", "Every photo where it was taken"),
                f(.albums, "Albums and favorites", "Stay in sync with Photos"),
                f(.play, "Videos play at once", "AirPlay and playback speed"),
            ]),
            Group(title: "Privacy", rows: [
                f(.lock, "End-to-end encrypted, always", "Locked on your \(deviceName) before upload"),
                f(.key, "Passphrase and recovery key", "Saved in Passwords if you like"),
                f(.openSource, "Open source", "Anyone can check the code"),
            ]),
            Group(title: "Everywhere", rows: [
                f(.devices, "iPhone and Mac", "One library on both"),
                f(.importLibrary, "Import from another photo service", "Bring your old library with you"),
            ]),
        ]
    }

    /// Only once Plus can be bought (F5); nil hides the footnote.
    public var everythingFootnote: String? { plusOnSale ? "Plus features have a Plus tag." : nil }

    // MARK: Page 4

    /// Broken so each line fits at 34 pt on a 6.1" iPhone; "End-to-end encrypted." alone doesn't.
    public let privacyTitle = "End-to-end\nencrypted. Always."
    public var privacyBody: String { "Every photo is locked on your \(deviceName) before upload, on any storage you choose." }
    public let questionsLink = "Questions?"
    public let questionsTitle = "Questions"
    public let questionsSubtitle = "Straight answers, including the parts that aren't in our favor."
    public let sealFileName = "094f94fb.cge"
    public let sealCaption = "Only you can open it"

    /// The page before Google's sign-in opens (phase-3-drive.md, flow step 2; Google API Services User Data Policy:
    /// say what Lelvo accesses, in context). Android mirrors these strings.
    public struct DriveSetup: Equatable, Sendable {
        public let title: String
        public let body: String
        public let points: [String]
        public let button: String
        public let footnote: String

        public init(kind: StorageKind = .drive) {
            switch kind {
            case .dropbox:
                self.title = "Back up to Dropbox"
                self.body = "Lelvo keeps your library inside its own Apps/Lelvo folder in your Dropbox. It can see only the files in that folder."
                self.points = [
                    "Everything in it is end-to-end encrypted. Dropbox can't see your photos.",
                    "You can rename your library folder. Please don't edit the files inside.",
                    "It uses the storage plan you have in Dropbox.",
                ]
                self.button = "Continue with Dropbox"
                self.footnote = "Not affiliated with or endorsed by Dropbox."
            case .onedrive:
                self.title = "Back up to OneDrive"
                self.body = "Lelvo keeps your library inside its own Apps/Lelvo folder in your personal OneDrive. It can see only the files in that folder."
                self.points = [
                    "Everything in it is end-to-end encrypted. Microsoft can't see your photos.",
                    "You can rename your library folder. Please don't edit the files inside.",
                    "It uses the storage plan you have in OneDrive.",
                ]
                self.button = "Continue with OneDrive"
                self.footnote = "Not affiliated with or endorsed by Microsoft."
            default:
                self.title = "Back up to Google Drive"
                self.body = "Lelvo makes a folder named Lelvo in your Google Drive, with your library inside. It can see only the files it puts there."
                self.points = [
                    "Everything in it is end-to-end encrypted. Google can't see your photos.",
                    "You can rename or move the folder. Please don't edit the files inside.",
                    "It uses the storage plan you have in Google Drive.",
                ]
                self.button = "Continue with Google"
                self.footnote = "Not affiliated with or endorsed by Google."
            }
        }
    }

    public var driveSetup: DriveSetup { DriveSetup(kind: .drive) }
    public func cloudSetup(for kind: StorageKind) -> DriveSetup { DriveSetup(kind: kind) }

    public var storageRows: [StorageRow] {
        kinds.map { kind in
            switch kind {
            case .telegram:
                StorageRow(kind: kind, title: "An account you already have", badge: "Private channel",
                           chooserTitle: "Telegram",
                           chooserDetail: "Private channel in your Telegram account.")
            case .drive:
                StorageRow(kind: kind, title: "Your own cloud", badge: plusOnSale ? "Plus" : nil,
                           chooserTitle: "Google Drive", chooserDetail: "Uses the storage plan you have there.")
            case .dropbox:
                StorageRow(kind: kind, title: "Dropbox", badge: plusOnSale ? "Plus" : nil,
                           chooserTitle: "Dropbox", chooserDetail: "Private Apps/Lelvo folder in your Dropbox.")
            case .onedrive:
                StorageRow(kind: kind, title: "OneDrive", badge: plusOnSale ? "Plus" : nil,
                           chooserTitle: "OneDrive", chooserDetail: "Private Apps/Lelvo folder in your personal OneDrive.")
            case .s3:
                StorageRow(kind: kind, title: "S3-Compatible Cloud", badge: plusOnSale ? "Plus" : nil,
                           chooserTitle: "S3 Storage", chooserDetail: "Cloudflare R2, Backblaze B2, Amazon S3, Wasabi, or MinIO.")
            case .webdav:
                StorageRow(kind: kind, title: "Personal Server (WebDAV)", badge: plusOnSale ? "Plus" : nil,
                           chooserTitle: "WebDAV Server", chooserDetail: "Nextcloud, Synology NAS, Hetzner Storage Box, or your own server.")
            case .lelvoCloud:
                StorageRow(kind: kind, title: "Lelvo Cloud", badge: proOnSale ? "Pro" : nil,
                           chooserTitle: "Lelvo Cloud", chooserDetail: "We keep your locked library for you.")
            }
        }
    }

    public var questions: [Question] {
        var cost = "It depends on where you keep your library."
        if kinds.contains(.telegram) { cost += " With Telegram, photos live in a private channel in your own account." }
        if kinds.contains(.drive) { cost += " With your own cloud, it uses your plan there." }
        if kinds.contains(.lelvoCloud) { cost += " With Lelvo Cloud, you pick a plan in the app." }
        var list = [
            Question(question: "Can Lelvo see my photos?",
                     answer: "No. Every photo is locked on your \(deviceName) before upload, and only your passphrase opens it. We have no way to see your library."),
            Question(question: "Can the storage company see them?",
                     answer: "No. Wherever you keep your library, it only stores files it can't open."),
            Question(question: "Will Lelvo delete photos from my \(deviceName)?",
                     answer: "Only when you choose Free Up Space, and only items Lelvo has checked are complete in your backup. You confirm every deletion, and they stay in Recently Deleted for 30 days."),
            Question(question: "What does storage cost?", answer: cost),
            Question(question: "What if I forget my passphrase?",
                     answer: "Your recovery key opens the library and lets you set a new passphrase. If you lose both, nobody can open your photos, including us. Keep them in a password manager."),
            Question(question: "What if I lose my storage account?",
                     answer: "Your library goes with it. For a second copy, download a copy of your library to a drive or folder at any time."),
            Question(question: "What if Lelvo stops being developed?",
                     answer: "Your photos stay where you keep them, as normal files in a documented format. The code is open source, so anyone can keep it going."),
        ]
        if hasTelegram {
            list.append(Question(question: "Is Lelvo made by Telegram?",
                                 answer: "No. Lelvo uses the Telegram API and is part of the Telegram ecosystem, but it's an independent project, not made or approved by Telegram."))
        }
        return list
    }

    // MARK: Page 5

    /// Photos pre-prompt (App Review 5.1.1(iv): one "Continue" button, no skip).
    public let permissionTitle = "See your memories"
    public var permissionBody: String {
        "Lelvo needs access to Photos to show your library and back it up. Everything is counted on this \(deviceName), and nothing is uploaded until you turn on backup."
    }
    /// The iPhone prompt offers limited access; the Mac's doesn't.
    public var permissionNote: String? {
        isMac ? nil : "Choose Full Access so every photo can be backed up. You can change it in Settings at any time."
    }
    public let limitedNote = "Lelvo sees only the photos you picked."
    public let limitedButton = "Allow full access in Settings"
    public let deniedTitle = "No access to Photos"
    public let openSettings = "Open Settings"
    public let photosLabel = "Photos"
    public let videosLabel = "Videos"
    public let yearsLabel = "Years"
    public var onDevice: String { "on this \(deviceName)" }
    public let toFree = "to free"
    public let memoriesHeadline = "memories. Let's keep them safe."
    public let continueButton = "Continue"
    public let finishButton = "Start using Lelvo"
    public var spaceNote: String {
        "You can free that space once it's backed up. Counted on this \(deviceName); nothing is uploaded yet."
    }
    public var deniedBody: String {
        "You can still use Lelvo and turn on backup later. To see this \(deviceName)'s photos, allow access in Settings."
    }

    /// "2018 – 2026" on the memories cover.
    public static func yearRange(first: Int, last: Int) -> String {
        first == last ? String(first) : "\(first) – \(last)"
    }

    /// "Eight years of memories", spelled out up to twenty, then digits ("24 years of memories").
    public static func yearsCaption(_ years: Int) -> String {
        let n = max(years, 1)
        if n == 1 { return "A year of memories" }
        let words = ["", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven",
                     "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty"]
        let count = n < words.count ? words[n].prefix(1).uppercased() + words[n].dropFirst() : String(n)
        return "\(count) years of memories"
    }

    // MARK: In the app

    public let backupCardTitle = "Back up your photos"
    public let backupCardBody = "Choose where to keep them."
    public let backupCardButton = "Turn on backup"
    /// The Backup tab (Mac: Backup page) before any storage is connected.
    public var noStorageBackupBody: String {
        "Nothing is uploaded yet. Choose where to keep your library, and Lelvo backs up every original, locked on this \(deviceName) first."
    }
    public let chooserTitle = "Choose where to back up"
    public var chooserSubtitle: String {
        "Your photos are locked on your \(deviceName) before upload. You can change or add storage later."
    }
}
