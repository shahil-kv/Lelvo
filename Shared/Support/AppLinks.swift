import Foundation

/// Web pages the app links to (About, Settings, error screens). One place to change if the repository moves.
enum AppLinks {
    static let repository = URL.literal("https://github.com/shahil-kv/Lelvo")
    static let faq = URL.literal("https://github.com/shahil-kv/Lelvo/blob/main/docs/FAQ.md")
    static let privacyPolicy = URL.literal("https://lelvo.app/privacy")
    static let termsOfUse = URL.literal("https://lelvo.app/terms")
    static let license = URL.literal("https://www.gnu.org/licenses/gpl-3.0.html")
    /// The chat login codes arrive in: Telegram's official service account (blue tick), number 42777 for every user.
    /// Hardcoded because sign-in happens before the app can ask Telegram anything. Tested on iPhone: opens the chat
    /// itself; `tg://user?id=777000` only opened its profile and `tg://openmessage` only the chat list.
    static let telegramCodeChat = URL.literal("tg://resolve?phone=42777")

    /// Who Report a problem and Suggest a feature write to, by email.
    static let developerName = "Shahil"
    static let developerEmail = "support@lelvo.app"

    /// The Lelvo group on Telegram: bugs, ideas and help, read by the founder.
    static let community = URL.literal("https://t.me/lelvo_chat")
    /// The Lelvo community on WhatsApp.
    static let whatsappCommunity = URL.literal("https://chat.whatsapp.com/D9CeS2TPXwQ5HZU4QgffXi")
    /// The Lelvo community on Discord.
    static let discord = URL.literal("https://discord.gg/dGbG776T6P")
    /// Official Instagram page (tracking params stripped).
    static let instagram = URL.literal("https://www.instagram.com/lelvo.app")
    /// Founder's X profile (tracking params stripped).
    static let xProfile = URL.literal("https://x.com/shahileee")
    /// The template pinned at the top of each topic. A message link opens its topic in Telegram, scrolled to the
    /// template, just above where the user pastes. If those pinned messages are ever deleted, these need new numbers.
    static let communityBugs = URL.literal("https://t.me/lelvo_chat/16")
    static let communityIdeas = URL.literal("https://t.me/lelvo_chat/18")
}

/// Third-party code shipped inside the app, with the license each one is under.
enum Acknowledgement: CaseIterable, Identifiable {
    case tdlib, tdlibKit, tdlibFramework, openssl, argon2, thumbHash

    var id: Self { self }

    var name: String {
        switch self {
        case .tdlib: return "TDLib"
        case .tdlibKit: return "TDLibKit"
        case .tdlibFramework: return "TDLibFramework"
        case .openssl: return "OpenSSL"
        case .argon2: return "Argon2"
        case .thumbHash: return "ThumbHash"
        }
    }

    var detail: String {
        switch self {
        case .tdlib: return "Telegram Database Library, © Aliaksei Levin and Arseny Smirnov. Boost Software License 1.0."
        case .tdlibKit: return "Swift bindings for TDLib, © 2021 Sergey Akentev. MIT License."
        case .tdlibFramework: return "TDLib packaged for Apple platforms, © 2024 Sergey Akentev. MIT License."
        case .openssl: return "Cryptography used by TDLib, © The OpenSSL Project Authors. Apache License 2.0."
        case .argon2: return "Passphrase key derivation, © 2015 Daniel Dinu, Dmitry Khovratovich, Jean-Philippe Aumasson and Samuel Neves. CC0 1.0 or Apache License 2.0."
        case .thumbHash: return "Placeholder previews, © 2023 Evan Wallace. MIT License."
        }
    }

    var url: URL {
        switch self {
        case .tdlib: return .literal("https://github.com/tdlib/td/blob/master/LICENSE_1_0.txt")
        case .tdlibKit: return .literal("https://github.com/Swiftgram/TDLibKit/blob/main/LICENSE")
        case .tdlibFramework: return .literal("https://github.com/Swiftgram/TDLibFramework/blob/main/LICENSE")
        case .openssl: return .literal("https://www.openssl.org/source/license.html")
        case .argon2: return .literal("https://github.com/P-H-C/phc-winner-argon2/blob/master/LICENSE")
        case .thumbHash: return .literal("https://github.com/evanw/thumbhash/blob/main/LICENSE.md")
        }
    }
}
