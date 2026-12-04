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

    /// "your Telegram", "your Google Drive", "Lelvo Cloud", or "your storage".
    public var yourPlace: String {
        switch kind {
        case .telegram?: "your Telegram"
        case .drive?: "your Google Drive"
        case .lelvoCloud?: "Lelvo Cloud"
        case nil: "your storage"
        }
    }

    /// Status line while looking for existing libraries during setup.
    public var checkingPlace: String {
        switch kind {
        case .telegram?: "Checking your Telegram channels"
        case .drive?: "Checking your Google Drive"
        case .lelvoCloud?: "Checking Lelvo Cloud"
        case nil: "Checking your storage"
        }
    }

    /// Subtitle when creating the first library on this storage.
    public var createLibraryDescription: String {
        switch kind {
        case .telegram?: "Lelvo makes a private, encrypted channel in your Telegram. Only you can open what's in it."
        case .drive?: "Lelvo makes a folder named Lelvo in your Google Drive, with your library inside. Only you can open what's in it."
        case .lelvoCloud?: "Lelvo creates an encrypted library in Lelvo Cloud. Only you can open what's in it."
        case nil: "Lelvo creates an encrypted library in your storage. Only you can open what's in it."
        }
    }

    /// Danger-zone footer in Settings before deleting a library.
    public func deleteSummary(libraryName: String, deviceName: String) -> String {
        switch kind {
        case .drive?:
            "Moves “\(libraryName)” and every photo in it to your Google Drive trash. Photos on this \(deviceName) stay."
        case .telegram?, .lelvoCloud?, nil:
            "Deletes “\(libraryName)” and every photo in it from \(yourLibrary). Photos on this \(deviceName) stay."
        }
    }

    /// Confirmation line after a library has been deleted.
    public func deletedConfirmation(title: String, deviceName: String) -> String {
        switch kind {
        case .drive?:
            "“\(title)” is in your Google Drive trash. Your photos are still on this \(deviceName)."
        case .telegram?, .lelvoCloud?, nil:
            "“\(title)” is gone from \(name). Your photos are still on this \(deviceName)."
        }
    }

    /// One-line description in Settings › About.
    public var aboutStorage: String {
        switch kind {
        case .telegram?:
            "Lelvo backs up your photos to a private channel in your own Telegram account. No servers, no analytics, no ads."
        case .drive?:
            "Lelvo backs up your photos to a folder in your own Google Drive, end-to-end encrypted. No servers, no analytics, no ads."
        case .lelvoCloud?:
            "Lelvo backs up your photos to Lelvo Cloud, end-to-end encrypted. No analytics, no ads."
        case nil:
            "Lelvo backs up your photos to your own storage, end-to-end encrypted. No analytics, no ads."
        }
    }

    /// Cache row label in Settings › Storage.
    public var cachedFilesLabel: String {
        switch kind {
        case .telegram?: "Videos & Telegram files"
        case .drive?, .lelvoCloud?, nil: "Videos & cached files"
        }
    }
}
