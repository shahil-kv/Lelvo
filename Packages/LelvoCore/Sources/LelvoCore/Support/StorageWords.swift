import Foundation

/// The words for where the library lives, so every screen says "your Google Drive library" for a Drive library and
/// "your Telegram library" for a channel (AGENTS.md style: say "your Telegram library"). Without a library yet the
/// words stay neutral. Android mirrors these strings.
public struct StorageWords: Equatable, Sendable {
    public let kind: StorageKind?

    public init(kind: StorageKind?) { self.kind = kind }

    /// "Telegram", "Google Drive", or "your storage" before one is chosen.
    public var name: String {
        switch kind {
        case .telegram?: "Telegram"
        case .drive?: "Google Drive"
        case .lelvoCloud?: "Lelvo Cloud"
        case nil: "your storage"
        }
    }

    /// "your Telegram library", "your Google Drive library", "your library".
    public var yourLibrary: String {
        switch kind {
        case .telegram?: "your Telegram library"
        case .drive?: "your Google Drive library"
        case .lelvoCloud?: "your Lelvo Cloud library"
        case nil: "your library"
        }
    }

    /// At the start of a sentence.
    public var YourLibrary: String { yourLibrary.prefix(1).uppercased() + yourLibrary.dropFirst() }

    /// "the Telegram library", for headings like "Re-scan the Telegram library".
    public var theLibrary: String {
        switch kind {
        case nil: "the library"
        default: "the \(name) library"
        }
    }
}
