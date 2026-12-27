import Foundation
import LelvoCore

/// Persisted record of an active encrypted share link created by the user (for management & 1-tap revoke).
struct ActiveShareLink: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let urlString: String
    let manifestFileId: String
    let blobFileIds: [String]
    let itemCount: Int
    let createdAt: Date
    let expiresAt: Date?
    let allowDownload: Bool

    var allRemoteFileIds: [String] { [manifestFileId] + blobFileIds }
    var isExpired: Bool {
        guard let expiresAt else { return false }
        return Date() >= expiresAt
    }
}

/// Manages zero-knowledge encrypted share links on Google Drive (Step 7, Plus).
/// - Strictly Drive/S3 only — NEVER Telegram (Telegram API terms).
/// - Generates a fresh 256-bit `shareKey` per link (never touches or shares the library master key).
/// - One-tap revoke deletes the encrypted manifest and every shared blob file from Drive.
@MainActor
final class ShareLinkService: ObservableObject {
    static let shared = ShareLinkService()

    @Published private(set) var activeLinks: [ActiveShareLink] = []
    @Published private(set) var isWorking = false
    @Published private(set) var progress: (done: Int, total: Int)?
    @Published var errorMessage: String?

    private nonisolated static let sharesFolderTagKey = "lelvoShares"
    private nonisolated static let sharesFolderTagValue = "v1"

    private init() {
        activeLinks = Self.loadLinks()
    }

    var canCreateShareLink: Bool {
        PlusStore.shared.isPlus && GoogleSignIn.isSignedIn && AppEnvironment.shared.driveClient() != nil
    }

    struct ShareInput: Sendable {
        let id: String
        let name: String
        let mime: String
        let width: Int
        let height: Int
        let data: Data
        /// Optional web-viewable JPEG preview for non-web originals (e.g. HEIC, RAW, TIFF) so every browser displays
        /// the photo inline while Download still delivers the untouched original.
        let previewData: Data?

        init(
            id: String,
            name: String,
            mime: String,
            width: Int,
            height: Int,
            data: Data,
            previewData: Data? = nil
        ) {
            self.id = id
            self.name = name
            self.mime = mime
            self.width = width
            self.height = height
            self.data = data
            self.previewData = previewData
        }
    }

    func clearError() {
        errorMessage = nil
    }

    /// Removes local share link records and any leftover staging files on sign-out / device reset.
    /// Does not delete remote Drive files.
    func reset() {
        activeLinks = []
        errorMessage = nil
        progress = nil
        let storage = Self.storageURL
        let staging = AppEnvironment.shared.stagingDirectory
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: storage)
            if let urls = try? FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil) {
                for url in urls where url.lastPathComponent.hasPrefix("share-") {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }
    }

    /// Encrypts `items` with a fresh 256-bit share key, uploads to Google Drive's `Lelvo Shares` folder,
    /// grants read-only access to the ciphertext files only, and returns the zero-knowledge `#fragment` link.
    func createLink(
        title: String,
        items: [ShareInput],
        expiry: ShareExpiry,
        allowDownload: Bool
    ) async -> ActiveShareLink? {
        errorMessage = nil
        guard PlusStore.shared.isPlus else {
            errorMessage = "Lelvo Plus is required to create encrypted share links."
            return nil
        }
        guard !items.isEmpty else {
            errorMessage = "Choose at least one photo to share."
            return nil
        }
        if items.contains(where: { $0.data.isEmpty }) {
            errorMessage = "One of the selected files couldn't be read."
            return nil
        }
        if items.contains(where: { Int64($0.data.count) > ShareLink.maxItemBytes }) {
            errorMessage = "Files over 100 MB can't be shared by encrypted link yet. Share the file directly instead."
            return nil
        }
        guard let client = AppEnvironment.shared.driveClient() else {
            errorMessage = "Sign in to Google Drive first. Encrypted share links use Google Drive, never Telegram."
            return nil
        }
        guard !isWorking else { return nil }
        isWorking = true
        progress = (0, items.count)
        defer {
            isWorking = false
            progress = nil
        }

        let staging = AppEnvironment.shared.stagingDirectory
        let shareKey = ShareLink.generateKey()
        let shareId = UUID().uuidString.lowercased()
        let now = Date()
        let expiresAt = expiry.expirationDate(from: now)

        var uploadedFileIds: [String] = []
        var uploadedBlobIds: [String] = []
        do {
            let folderId = try await ensureSharesFolder(client: client)
            var entries: [SharedMediaEntry] = []
            entries.reserveCapacity(items.count)

            for (idx, item) in items.enumerated() {
                // Encrypt & write ciphertext off the main actor (AGENTS.md Rule 5).
                let (tmp, encryptedSize) = try await Task.detached(priority: .userInitiated) { () -> (URL, Int64) in
                    let encrypted = try ShareLink.encryptBlob(item.data, key: shareKey, itemId: item.id)
                    let url = staging.appendingPathComponent("share-\(UUID().uuidString).lvb")
                    try encrypted.write(to: url, options: .atomic)
                    return (url, Int64(encrypted.count))
                }.value
                defer { try? FileManager.default.removeItem(at: tmp) }

                let uploaded = try await client.upload(
                    file: tmp,
                    size: encryptedSize,
                    name: "\(shareId)_\(idx).lvb",
                    description: nil,
                    parent: folderId,
                    sessions: nil,
                    sessionKey: nil,
                    progress: { _ in }
                )
                // Track immediately before makeAnyoneReader so any permission failure still rolls back the Drive file.
                uploadedFileIds.append(uploaded.id)
                uploadedBlobIds.append(uploaded.id)
                try await client.makeAnyoneReader(uploaded.id)

                var thumbFileId: String?
                if let previewData = item.previewData, !previewData.isEmpty {
                    let thumbAadId = ShareLink.thumbItemId(for: item.id)
                    let (thumbTmp, thumbSize) = try await Task.detached(priority: .userInitiated) { () -> (URL, Int64) in
                        let encrypted = try ShareLink.encryptBlob(previewData, key: shareKey, itemId: thumbAadId)
                        let url = staging.appendingPathComponent("share-\(UUID().uuidString).lvt")
                        try encrypted.write(to: url, options: .atomic)
                        return (url, Int64(encrypted.count))
                    }.value
                    defer { try? FileManager.default.removeItem(at: thumbTmp) }

                    let thumbUploaded = try await client.upload(
                        file: thumbTmp,
                        size: thumbSize,
                        name: "\(shareId)_\(idx)_preview.lvt",
                        description: nil,
                        parent: folderId,
                        sessions: nil,
                        sessionKey: nil,
                        progress: { _ in }
                    )
                    uploadedFileIds.append(thumbUploaded.id)
                    uploadedBlobIds.append(thumbUploaded.id)
                    try await client.makeAnyoneReader(thumbUploaded.id)
                    thumbFileId = thumbUploaded.id
                }

                entries.append(SharedMediaEntry(
                    id: item.id,
                    name: item.name,
                    mime: item.mime,
                    size: Int64(item.data.count),
                    width: item.width,
                    height: item.height,
                    objectId: uploaded.id,
                    thumbId: thumbFileId
                ))
                progress = (idx + 1, items.count)
            }

            let manifest = ShareManifest(
                id: shareId,
                title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Shared Photos" : title.trimmingCharacters(in: .whitespacesAndNewlines),
                createdAt: now,
                expiresAt: expiresAt,
                allowDownload: allowDownload,
                items: entries
            )
            let (manifestTmp, manifestSize) = try await Task.detached(priority: .userInitiated) { () -> (URL, Int64) in
                let sealed = try ShareLink.encryptManifest(manifest, key: shareKey)
                let url = staging.appendingPathComponent("share-\(UUID().uuidString).lvs")
                try sealed.write(to: url, options: .atomic)
                return (url, Int64(sealed.count))
            }.value
            defer { try? FileManager.default.removeItem(at: manifestTmp) }

            let manifestFile = try await client.upload(
                file: manifestTmp,
                size: manifestSize,
                name: "\(shareId).lvs",
                description: nil,
                parent: folderId,
                sessions: nil,
                sessionKey: nil,
                progress: { _ in }
            )
            uploadedFileIds.append(manifestFile.id)
            try await client.makeAnyoneReader(manifestFile.id)

            let url = try ShareLink.buildURL(host: .drive, manifestObjectId: manifestFile.id, key: shareKey)
            let record = ActiveShareLink(
                id: shareId,
                title: manifest.title,
                urlString: url.absoluteString,
                manifestFileId: manifestFile.id,
                blobFileIds: uploadedBlobIds,
                itemCount: entries.count,
                createdAt: now,
                expiresAt: expiresAt,
                allowDownload: allowDownload
            )
            activeLinks.insert(record, at: 0)
            let snapshot = activeLinks
            Task.detached(priority: .utility) { Self.saveLinks(snapshot) }
            AppLog.shared.log("ShareLink: created encrypted Drive link (\(entries.count) items)")
            return record
        } catch {
            // Roll back partially uploaded share files on failure so no orphans are left behind.
            for id in uploadedFileIds { try? await client.delete(id) }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't create the share link. Try again."
            AppLog.shared.warn("ShareLink: create failed (\(error.localizedDescription))")
            return nil
        }
    }

    /// Immediately revokes a share link by deleting its encrypted manifest and all shared blobs on Drive.
    /// Keeps the link listed if remote deletion fails so the user never thinks an active link was revoked.
    func revoke(_ link: ActiveShareLink) async {
        errorMessage = nil
        guard !isWorking else { return }
        guard let client = AppEnvironment.shared.driveClient() else {
            errorMessage = "Reconnect Google Drive to revoke this link."
            return
        }
        isWorking = true
        defer { isWorking = false }
        var failedCount = 0
        for fileId in link.allRemoteFileIds {
            do {
                try await client.delete(fileId)
            } catch StorageError.notFound {
                // Already deleted on Drive.
            } catch {
                failedCount += 1
                AppLog.shared.warn("ShareLink: revoke delete failed (\(error.localizedDescription))")
            }
        }
        if failedCount > 0 {
            errorMessage = "Couldn't delete all shared files from Google Drive. Check your connection and try again."
            return
        }
        activeLinks.removeAll { $0.id == link.id }
        let snapshot = activeLinks
        Task.detached(priority: .utility) { Self.saveLinks(snapshot) }
        AppLog.shared.log("ShareLink: revoked encrypted Drive link (\(link.allRemoteFileIds.count) files deleted)")
    }

    private func ensureSharesFolder(client: DriveClient) async throws -> String {
        let existing = try await client.tagged(Self.sharesFolderTagKey, Self.sharesFolderTagValue)
        if let first = existing.first { return first.id }
        let made = try await client.createFolder(
            named: "Lelvo Shares",
            appProperties: [Self.sharesFolderTagKey: Self.sharesFolderTagValue]
        )
        return made.id
    }

    private nonisolated static var storageURL: URL {
        AppPaths.support.appendingPathComponent("active-share-links.json")
    }

    private nonisolated static func loadLinks() -> [ActiveShareLink] {
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([ActiveShareLink].self, from: data) else { return [] }
        return decoded
    }

    private nonisolated static func saveLinks(_ links: [ActiveShareLink]) {
        guard let data = try? JSONEncoder().encode(links) else { return }
        var url = storageURL
        #if os(iOS)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: url, options: .atomic)
        #endif
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}
