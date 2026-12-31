import Foundation

/// The words for where the library lives, so every screen says "your Google Drive library" for a Drive library and
/// "your Telegram library" for a channel (AGENTS.md style: say "your Telegram library"). Without a library yet the
/// words stay neutral. Android mirrors these strings.
public struct StorageWords: Equatable, Sendable {
    public let kind: StorageKind?

    public init(kind: StorageKind?) { self.kind = kind }

    /// "Telegram", "Google Drive", "Dropbox", "OneDrive", or "your storage" before one is chosen.
    public var name: String {
        switch kind {
        case .telegram?: "Telegram"
        case .drive?: "Google Drive"
        case .dropbox?: "Dropbox"
        case .onedrive?: "OneDrive"
        case .s3?: "S3 Storage"
        case .webdav?: "WebDAV Server"
        case .lelvoCloud?: "Lelvo Cloud"
        case nil: "your storage"
        }
    }

    /// "your Telegram library", "your Google Drive library", "your library".
    public var yourLibrary: String {
        switch kind {
        case .telegram?: "your Telegram library"
        case .drive?: "your Google Drive library"
        case .dropbox?: "your Dropbox library"
        case .onedrive?: "your OneDrive library"
        case .s3?: "your S3 library"
        case .webdav?: "your server library"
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

    /// "your Telegram", "your Google Drive", "your Dropbox", "your OneDrive", "Lelvo Cloud", or "your storage".
    public var yourPlace: String {
        switch kind {
        case .telegram?: "your Telegram"
        case .drive?: "your Google Drive"
        case .dropbox?: "your Dropbox"
        case .onedrive?: "your OneDrive"
        case .s3?: "your S3 bucket"
        case .webdav?: "your server"
        case .lelvoCloud?: "Lelvo Cloud"
        case nil: "your storage"
        }
    }

    /// Status line while looking for existing libraries during setup.
    public var checkingPlace: String {
        switch kind {
        case .telegram?: "Checking your Telegram channels"
        case .drive?: "Checking your Google Drive"
        case .dropbox?: "Checking your Dropbox"
        case .onedrive?: "Checking your OneDrive"
        case .s3?: "Checking your S3 bucket"
        case .webdav?: "Checking your server"
        case .lelvoCloud?: "Checking Lelvo Cloud"
        case nil: "Checking your storage"
        }
    }

    /// Subtitle when creating the first library on this storage.
    public var createLibraryDescription: String {
        switch kind {
        case .telegram?: "Lelvo makes a private, encrypted channel in your Telegram. Only you can open what's in it."
        case .drive?: "Lelvo makes a folder named Lelvo in your Google Drive, with your library inside. Only you can open what's in it."
        case .dropbox?: "Lelvo keeps your encrypted library in its own Apps/Lelvo folder in your Dropbox. Only you can open what's in it."
        case .onedrive?: "Lelvo keeps your encrypted library in its own Apps/Lelvo folder in your OneDrive. Only you can open what's in it."
        case .s3?: "Lelvo stores your encrypted library inside your S3 bucket. Only you can open what's in it."
        case .webdav?: "Lelvo stores your encrypted library in a folder on your WebDAV server. Only you can open what's in it."
        case .lelvoCloud?: "Lelvo creates an encrypted library in Lelvo Cloud. Only you can open what's in it."
        case nil: "Lelvo creates an encrypted library in your storage. Only you can open what's in it."
        }
    }

    /// Danger-zone footer in Settings before deleting a library.
    public func deleteSummary(libraryName: String, deviceName: String) -> String {
        switch kind {
        case .drive?:
            "Moves “\(libraryName)” and every photo in it to your Google Drive trash. Photos on this \(deviceName) stay."
        case .dropbox?:
            "Removes “\(libraryName)” and every photo in it from your Dropbox app folder. Photos on this \(deviceName) stay."
        case .onedrive?:
            "Moves “\(libraryName)” and every photo in it to your OneDrive recycle bin. Photos on this \(deviceName) stay."
        case .s3?:
            "Deletes “\(libraryName)” and every encrypted file in it from your S3 bucket. Photos on this \(deviceName) stay."
        case .webdav?:
            "Deletes “\(libraryName)” and every encrypted file in it from your WebDAV server. Photos on this \(deviceName) stay."
        case .telegram?, .lelvoCloud?, nil:
            "Deletes “\(libraryName)” and every photo in it from \(yourLibrary). Photos on this \(deviceName) stay."
        }
    }

    /// Confirmation line after a library has been deleted.
    public func deletedConfirmation(title: String, deviceName: String) -> String {
        switch kind {
        case .drive?:
            "“\(title)” is in your Google Drive trash. Your photos are still on this \(deviceName)."
        case .dropbox?:
            "“\(title)” was removed from your Dropbox app folder. Your photos are still on this \(deviceName)."
        case .onedrive?:
            "“\(title)” is in your OneDrive recycle bin. Your photos are still on this \(deviceName)."
        case .s3?:
            "“\(title)” was removed from your S3 bucket. Your photos are still on this \(deviceName)."
        case .webdav?:
            "“\(title)” was removed from your WebDAV server. Your photos are still on this \(deviceName)."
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
        case .dropbox?:
            "Lelvo backs up your photos to its own app folder in your Dropbox, end-to-end encrypted. No servers, no analytics, no ads."
        case .onedrive?:
            "Lelvo backs up your photos to its own app folder in your OneDrive, end-to-end encrypted. No servers, no analytics, no ads."
        case .s3?:
            "Lelvo backs up your photos to your own S3-compatible bucket, end-to-end encrypted. No Lelvo servers, no analytics, no ads."
        case .webdav?:
            "Lelvo backs up your photos to your own WebDAV server or NAS, end-to-end encrypted. No Lelvo servers, no analytics, no ads."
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
        case .drive?, .dropbox?, .onedrive?, .s3?, .webdav?, .lelvoCloud?, nil: "Videos & cached files"
        }
    }
}
