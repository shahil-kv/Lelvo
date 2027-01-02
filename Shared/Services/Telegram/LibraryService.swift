import Foundation
import CryptoKit
import TDLibKit
import LelvoCore

enum LibraryError: LocalizedError {
    case noLibrary
    case notALibrary
    case locked
    case wrongPassphrase
    case wrongRecoveryKey
    case noRecoveryKey
    case newerVersion
    case damagedHeader
    case headerNotSaved
    case samePassphrase

    var errorDescription: String? {
        switch self {
        case .noLibrary: return "Choose or create your Lelvo library first."
        case .notALibrary:
            return StorageWords.current.kind == .telegram
                ? "That channel isn't a Lelvo library. Pick another channel or create a new library."
                : "That folder isn't a Lelvo library. Pick another library or create a new one."
        case .locked: return "This library is end-to-end encrypted. Enter your passphrase to unlock it."
        case .wrongPassphrase: return "That passphrase or recovery key doesn't open this library."
        case .wrongRecoveryKey: return "That recovery key doesn't open this library. Check each group of four characters and try again."
        case .noRecoveryKey: return "This older library doesn't have a recovery key yet. Open it on a device where it's already unlocked and add one in Settings."
        case .newerVersion: return "This library was set up by a newer version of Lelvo. Update Lelvo to open it."
        case .damagedHeader:
            return StorageWords.current.kind == .telegram
                ? "This library's header can't be read. Check the pinned message in your Telegram channel, or pick another library."
                : "This library's header can't be read. Check the library folder in \(StorageWords.current.name), or pick another library."
        case .headerNotSaved: return "\(StorageWords.current.name) didn't save the change. Check your connection and try again; your library still opens as before."
        case .samePassphrase: return "Choose a different passphrase from your current one."
        }
    }
}

/// Live state for a progressive background library restore so the gallery can show a non-blocking banner.
@MainActor
final class RestoreActivity: ObservableObject {
    static let shared = RestoreActivity()
    @Published var isRestoring = false
    @Published var found = 0
    @Published var error: String?

    var showsBanner: Bool {
        isRestoring || (error != nil && AppEnvironment.shared.library.hasPendingRestore)
    }

    func reset() {
        isRestoring = false
        found = 0
        error = nil
    }
}

/// The user's library channel: creating or choosing it, its header and E2E keys, and rebuilding the
/// local index by scanning channel history (the channel is the source of truth).
final class LibraryService: @unchecked Sendable {
    /// Message id → the document thumbnail's remote file id, learned while scanning (saves a message lookup per tile).
    let thumbnails = ThumbnailIdStore()

    static let titleDefault = "Lelvo Library"
    private static let chatIdKey = "libraryChatId"
    private static let headerKey = "libraryHeader"
    private static let lastScanKey = "libraryLastScannedMessageId"
    private static let duplicatesKey = "libraryDuplicateMessageIds"
    private static let repairedKey = "fastVersionScanRepaired"
    /// Message id cursor and count saved between pages during an initial restore so closing the app resumes instead of starting over.
    private static let restoreCursorKey = "libraryRestoreCursor"
    private static let restoreCountKey = "libraryRestoreCount"
    /// The library the stored E2E key was saved for in this install. A key in the Keychain counts only for that library:
    /// one left by an earlier install (which a reset can't always delete on a Mac) must not unlock silently.
    private static let keysChatKey = "libraryKeysChatId"
    /// The current library as a `LibraryLocation` (JSON). Telegram libraries also keep `chatIdKey`, so earlier builds
    /// and every Telegram-only path read them as before.
    private static let locationKey = "libraryLocation"
    /// `LibraryLocation.key` of the library the stored E2E key belongs to (any provider).
    private static let keysLocationKey = "libraryKeysLocation"
    /// Plain display title of the active library, persisted so Passwords AutoFill and PDFs never wait on a fetch.
    private static let titleKey = "libraryTitle"

    /// Plain display title of the active library.
    var currentTitle: String {
        if let mem = lock.withLock({ cachedCurrentTitle }), !mem.isEmpty { return mem }
        let saved = (UserDefaults.standard.string(forKey: Self.titleKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return saved.isEmpty ? Self.titleDefault : saved
    }

    /// Distinct username for Passwords AutoFill (`"Family (#a4f2)"`) so two libraries never overwrite each other.
    var autofillAccount: String {
        location?.autofillAccount(title: currentTitle) ?? LibraryLocation.autofillAccount(title: currentTitle)
    }

    private func saveTitle(_ title: String) {
        let plain = LibraryNames.plain(title)
        guard !plain.isEmpty else { return }
        UserDefaults.standard.set(plain, forKey: Self.titleKey)
        lock.withLock { cachedCurrentTitle = plain }
    }

    /// Extra copies of already-stored parts found by the last full scan (safe to delete; the first copy stays).
    var duplicateMessageIds: [Int64] {
        ((UserDefaults.standard.array(forKey: Self.duplicatesKey) as? [NSNumber]) ?? []).map(\.int64Value)
    }

    private let td: TDService
    private let store: LibraryStore
    private let lock = NSLock()
    private var cachedKeys: E2EKeys?
    /// Last discovered library choices in memory so reopening Settings → Libraries renders immediately.
    private var cachedChoicesByProvider: [Bool: [ChannelChoice]] = [:]
    private var cachedCurrentTitle: String?

    init(td: TDService, store: LibraryStore) {
        self.td = td
        self.store = store
        // Installs set up before keys were tied to their library keep the key they use: the app was set up, so the key
        // in the Keychain is the one it stored for this library.
        if UserDefaults.standard.object(forKey: Self.keysChatKey) == nil, let chatId, Prefs.onboardingComplete,
           KeychainStore.data(for: .e2eMasterKey) != nil {
            UserDefaults.standard.set(NSNumber(value: chatId), forKey: Self.keysChatKey)
        }
        td.observeChannels { [weak self] event in self?.channelChanged(event) }
        td.observeAuth { [weak self] step in
            guard step == .ready, let self, let chatId = self.chatId else { return }
            Task { await self.td.openChat(chatId) }
        }
        NotificationCenter.default.addObserver(forName: TDService.didReconnect, object: nil, queue: nil) { [weak self] _ in
            guard let self, let chatId = self.chatId, self.isConfigured, self.isUnlocked else { return }
            Task.detached(priority: .utility) {
                await self.td.openChat(chatId)
                await TrashSync.shared.onOpen()
            }
        }
    }

    // MARK: - State

    /// Where the current library lives. Installs from before Phase 3 have only the chat id: a Telegram library.
    var location: LibraryLocation? {
        if let data = UserDefaults.standard.data(forKey: Self.locationKey) {
            // A location this build can't read (from a newer version) is no library, never a guess.
            return try? JSONDecoder().decode(LibraryLocation.self, from: data)
        }
        return (UserDefaults.standard.object(forKey: Self.chatIdKey) as? NSNumber).map { .telegram(chatId: $0.int64Value) }
    }

    /// A saved location this build can't read (from a newer version): not Telegram, and never treated as one.
    var hasUnreadableLocation: Bool {
        guard let data = UserDefaults.standard.data(forKey: Self.locationKey) else { return false }
        return (try? JSONDecoder().decode(LibraryLocation.self, from: data)) == nil
    }

    /// The library's channel, nil when the library isn't on Telegram: every Telegram-only path stops there.
    var chatId: Int64? { location?.telegramChatId }

    var header: LibraryHeader? {
        UserDefaults.standard.string(forKey: Self.headerKey).flatMap { LibraryHeader.parse($0) }
    }

    var isConfigured: Bool { location != nil && header != nil }
    var isEncrypted: Bool { header?.encrypted == true }
    var isUnlocked: Bool { !isEncrypted || keys != nil }

    /// E2E keys from the Keychain (nil for plain libraries or when locked).
    var keys: E2EKeys? {
        lock.lock(); defer { lock.unlock() }
        if let cachedKeys { return cachedKeys }
        guard let location, keysBelong(to: location),
              let raw = KeychainStore.data(for: .e2eMasterKey), raw.count == 32 else { return nil }
        cachedKeys = E2EKeys(master: SymmetricKey(data: raw))
        return cachedKeys
    }

    var captionKey: SymmetricKey? { isEncrypted ? keys?.captionKey : nil }

    /// The stored key counts only for the library it was saved for in this install.
    private func keysBelong(to location: LibraryLocation) -> Bool {
        if let saved = UserDefaults.standard.string(forKey: Self.keysLocationKey) { return saved == location.key }
        // Saved by a build before Phase 3: a Telegram chat id.
        guard let chatId = location.telegramChatId else { return false }
        return (UserDefaults.standard.object(forKey: Self.keysChatKey) as? NSNumber)?.int64Value == chatId
    }

    private func save(chatId: Int64, header: LibraryHeader) {
        save(location: .telegram(chatId: chatId), header: header)
    }

    private func save(location: LibraryLocation, header: LibraryHeader) {
        let switched = self.location != location
        if let data = try? JSONEncoder().encode(location) { UserDefaults.standard.set(data, forKey: Self.locationKey) }
        if let chatId = location.telegramChatId {
            UserDefaults.standard.set(NSNumber(value: chatId), forKey: Self.chatIdKey)
        } else {
            // Never leave an old channel id behind: a Telegram-only path would act on it.
            UserDefaults.standard.removeObject(forKey: Self.chatIdKey)
        }
        UserDefaults.standard.set(header.line, forKey: Self.headerKey)
        if switched {
            if let chatId = location.telegramChatId { Task { await td.openChat(chatId) } }
            Task { @MainActor in
                MultiCopyService.shared.reloadForCurrentLibrary()
                LinkedDevicesService.shared.reloadForCurrentLibrary()
            }
        }
    }

    func forget() {
        lock.withLock {
            backgroundRestoreTask?.cancel()
            backgroundRestoreTask = nil
            backgroundRestoreToken = nil
        }
        store.setMeta(Self.restoreCursorKey, nil)
        store.setMeta(Self.restoreCountKey, nil)
        UserDefaults.standard.removeObject(forKey: Self.locationKey)
        UserDefaults.standard.removeObject(forKey: Self.keysLocationKey)
        UserDefaults.standard.removeObject(forKey: Self.chatIdKey)
        UserDefaults.standard.removeObject(forKey: Self.headerKey)
        UserDefaults.standard.removeObject(forKey: Self.lastScanKey)
        UserDefaults.standard.removeObject(forKey: Self.duplicatesKey) // ids of the old library's channel
        UserDefaults.standard.removeObject(forKey: Self.keysChatKey)
        UserDefaults.standard.removeObject(forKey: Self.titleKey)
        KeychainStore.set(nil as Data?, for: .e2eMasterKey)
        lock.withLock {
            cachedKeys = nil
            cachedChoicesByProvider.removeAll()
            cachedCurrentTitle = nil
        }
        Task { @MainActor in
            RestoreActivity.shared.reset()
            MultiCopyService.shared.reloadForCurrentLibrary()
            LinkedDevicesService.shared.reloadForCurrentLibrary()
        }
    }

    // MARK: - Choosing / creating

    struct ChannelChoice: Identifiable, Hashable {
        let id: Int64
        let title: String
        let isLibrary: Bool
        var encrypted = false
        /// Set for a library in Google Drive; `id` is then only its place in the list.
        var drive: DriveProvider.Library?
        /// Pre-verified header parsed during discovery so opening a Drive library doesn't repeat network calls.
        var cachedHeader: LibraryHeader?
        /// Set for a library in Dropbox, OneDrive, S3, or WebDAV; `id` is then only its place in the list.
        var cloud: CloudFolderCatalog.Library?

        static func == (lhs: ChannelChoice, rhs: ChannelChoice) -> Bool {
            lhs.id == rhs.id
                && lhs.title == rhs.title
                && lhs.isLibrary == rhs.isLibrary
                && lhs.encrypted == rhs.encrypted
                && lhs.drive == rhs.drive
                && lhs.cloud == rhs.cloud
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(id)
            hasher.combine(title)
            hasher.combine(isLibrary)
            hasher.combine(encrypted)
            hasher.combine(drive)
            hasher.combine(cloud)
        }

        var location: LibraryLocation {
            if let drive { return .drive(folderId: drive.folderId, libraryId: drive.libraryId) }
            if let cloud { return cloud.location }
            return .telegram(chatId: id)
        }

        var shortId: String { location.shortId }
        var createdAt: Foundation.Date? { drive?.createdTime }
        var modifiedAt: Foundation.Date? { drive?.modifiedTime }
        var hasCloudRecoveryKey: Bool { encrypted && KeychainStore.hasCloudRecoveryKey(for: location.key) }
    }

    /// Immediately available library choices (cached from last discovery, or at least the currently open library)
    /// so Settings → Libraries renders with zero spinner delay while refreshing in the background.
    func cachedChoices(usesTelegram: Bool) -> [ChannelChoice] {
        let (cached, currentTitle) = lock.withLock {
            (cachedChoicesByProvider[usesTelegram], cachedCurrentTitle)
        }
        if let cached, !cached.isEmpty { return cached }
        switch location {
        case .telegram(let chatId)? where usesTelegram:
            return [ChannelChoice(id: chatId, title: currentTitle ?? Self.titleDefault, isLibrary: true, encrypted: isEncrypted)]
        case .drive(let folderId, let libraryId)? where !usesTelegram:
            let lib = DriveProvider.Library(folderId: folderId, libraryId: libraryId, title: currentTitle ?? Self.titleDefault)
            return [ChannelChoice(id: 1, title: lib.title, isLibrary: true, encrypted: true, drive: lib)]
        case .dropbox(let folderId, let libraryId)? where !usesTelegram:
            let lib = CloudFolderCatalog.Library(kind: .dropbox, folderId: folderId, libraryId: libraryId, title: currentTitle ?? Self.titleDefault)
            return [ChannelChoice(id: 1, title: lib.title, isLibrary: true, encrypted: true, cloud: lib)]
        case .onedrive(let folderId, let libraryId)? where !usesTelegram:
            let lib = CloudFolderCatalog.Library(kind: .onedrive, folderId: folderId, libraryId: libraryId, title: currentTitle ?? Self.titleDefault)
            return [ChannelChoice(id: 1, title: lib.title, isLibrary: true, encrypted: true, cloud: lib)]
        case .s3(let bucket, let prefix)? where !usesTelegram:
            let lib = CloudFolderCatalog.Library(kind: .s3, folderId: bucket, libraryId: prefix, title: currentTitle ?? bucket)
            return [ChannelChoice(id: 1, title: lib.title, isLibrary: true, encrypted: true, cloud: lib)]
        case .webdav(let endpoint, let folder)? where !usesTelegram:
            let lib = CloudFolderCatalog.Library(kind: .webdav, folderId: endpoint, libraryId: folder, title: currentTitle ?? folder)
            return [ChannelChoice(id: 1, title: lib.title, isLibrary: true, encrypted: true, cloud: lib)]
        default:
            return []
        }
    }

    /// Discovers existing libraries for Dropbox or OneDrive.
    func cloudChoices(for kind: StorageKind) async throws -> [ChannelChoice] {
        let started = Date()
        let libs: [CloudFolderCatalog.Library]
        switch kind {
        case .dropbox:
            guard let client = AppEnvironment.shared.dropboxClient() else { throw StorageError.authExpired }
            libs = try await DropboxProvider.libraries(client)
        case .onedrive:
            guard let client = AppEnvironment.shared.onedriveClient() else { throw StorageError.authExpired }
            libs = try await OneDriveProvider.libraries(client)
        case .s3:
            guard let (cfg, _) = S3ConnectionService.loadSavedConfigAndCredentials(),
                  let provider = AppEnvironment.shared.s3Provider() else { throw StorageError.authExpired }
            if let record = try await provider.readHeader(), !record.lines.isEmpty {
                let title = (try? await provider.title()) ?? cfg.bucket
                libs = [CloudFolderCatalog.Library(kind: .s3, folderId: cfg.bucket, libraryId: cfg.prefix, title: title)]
            } else {
                libs = []
            }
        case .webdav:
            guard let (cfg, _) = WebDAVConnectionService.loadSavedConfigAndCredentials(),
                  let provider = AppEnvironment.shared.webdavProvider() else { throw StorageError.authExpired }
            if let record = try await provider.readHeader(), !record.lines.isEmpty {
                let title = (try? await provider.title()) ?? cfg.displayHost
                libs = [CloudFolderCatalog.Library(kind: .webdav, folderId: cfg.serverURL, libraryId: cfg.folder, title: title)]
            } else {
                libs = []
            }
        default:
            return try await driveChoices()
        }
        let out = libs.enumerated().map { idx, lib in
            ChannelChoice(id: Int64(idx + 1), title: lib.title, isLibrary: true, encrypted: true, cloud: lib)
        }
        lock.withLock { cachedChoicesByProvider[false] = out }
        appLog(String(format: "%@ discovery: found %d library(s) in %.2f s",
                      StorageWords(kind: kind).name, out.count, Date().timeIntervalSince(started)))
        return out
    }

    /// Drive libraries with a readable header, as choices for the library step. A tagged folder without a header (setup
    /// stopped half-way) isn't offered; it is never deleted.
    /// Uses the inline verified header copy from `appProperties` (1 Drive API request total) and falls back to parallel
    /// `library.cg` reads only for legacy folders that predate the `appProperties` copy.
    func driveChoices() async throws -> [ChannelChoice] {
        let started = Date()
        guard let client = AppEnvironment.shared.driveClient() else { throw StorageError.authExpired }
        let entries = try await DriveProvider.librariesWithDiscoveryInfo(client)

        var validByIndex: [Int: (DriveProvider.Library, LibraryHeader)] = [:]
        var needsHeaderCheck: [(Int, DriveProvider.Library, [String: String])] = []
        for (i, entry) in entries.enumerated() {
            if let header = entry.header {
                validByIndex[i] = (entry.library, header)
            } else {
                needsHeaderCheck.append((i, entry.library, entry.appProperties))
            }
        }

        if !needsHeaderCheck.isEmpty {
            try await withThrowingTaskGroup(of: (Int, DriveProvider.Library, LibraryHeader?).self) { group in
                for (i, lib, props) in needsHeaderCheck {
                    group.addTask { [self] in
                        let header = try await self.readDriveHeader(lib, knownAppProperties: props)
                        return (i, lib, header)
                    }
                }
                for try await (i, lib, header) in group {
                    if let header { validByIndex[i] = (lib, header) }
                }
            }
        }

        let out = validByIndex.keys.sorted().compactMap { i -> ChannelChoice? in
            guard let (lib, header) = validByIndex[i] else { return nil }
            return ChannelChoice(id: Int64(i + 1), title: lib.title, isLibrary: true, encrypted: true, drive: lib, cachedHeader: header)
        }.sorted { a, b in
            if a.hasCloudRecoveryKey != b.hasCloudRecoveryKey { return a.hasCloudRecoveryKey }
            let ad = a.modifiedAt ?? a.createdAt ?? .distantPast
            let bd = b.modifiedAt ?? b.createdAt ?? .distantPast
            if ad != bd { return ad > bd }
            return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
        }
        lock.withLock { cachedChoicesByProvider[false] = out }
        appLog(String(format: "Drive discovery: found %d library(s) (%d inline, %d verified) in %.2f s",
                      out.count, entries.count - needsHeaderCheck.count, needsHeaderCheck.count, Date().timeIntervalSince(started)))
        return out
    }

    /// The library channel's or cloud folder's current name.
    func title() async -> String {
        let resolved: String
        if let location, location.isCloudFolder {
            resolved = (try? await AppEnvironment.shared.storage?.title()) ?? Self.titleDefault
        } else if let chatId, let chat = try? await td.chat(chatId) {
            resolved = LibraryNames.plain(chat.title)
        } else {
            resolved = Self.titleDefault
        }
        saveTitle(resolved)
        return resolved
    }

    /// Renames the current library (Telegram channel or cloud folder). Libraries are recognised by header/tag, never name.
    func rename(_ title: String) async throws {
        switch location {
        case .telegram(let chatId)?:
            try await rename(chatId: chatId, to: title)
        case .drive(let folderId, let libraryId)?:
            try await rename(drive: DriveProvider.Library(folderId: folderId, libraryId: libraryId, title: ""), to: title)
        case .dropbox(let folderId, _)?:
            guard let provider = AppEnvironment.shared.dropboxProvider(folderId: folderId) else { throw StorageError.authExpired }
            try await provider.rename(to: LibraryNames.plain(title))
        case .onedrive(let folderId, _)?:
            guard let provider = AppEnvironment.shared.onedriveProvider(folderId: folderId) else { throw StorageError.authExpired }
            try await provider.rename(to: LibraryNames.plain(title))
        case .s3?, .webdav?:
            // Bucket/folder names are fixed in server settings; title is local display metadata only.
            break
        case nil:
            throw LibraryError.noLibrary
        }
    }

    func rename(chatId: Int64, to title: String) async throws {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        do { _ = try await td.api().setChatTitle(chatId: chatId, title: LibraryNames.channelTitle(clean)) } catch { throw error.asTD }
        appLog("Renamed library channel")
    }

    /// Channels the user owns or administers, marking ones that already hold a Lelvo header.
    func candidateChannels() async throws -> [ChannelChoice] {
        let started = Date()
        let api = try td.api()
        var seen = Set<Int64>()

        // Seed the currently open library's header locally so discovery doesn't re-fetch it over the network.
        var knownHeaders: [Int64: LibraryHeader] = [:]
        if let currentId = chatId, let currentHeader = header {
            knownHeaders[currentId] = currentHeader
        }

        func inspect(_ chatIds: [Int64], inlineHeaders: [Int64: LibraryHeader] = [:]) async throws -> [ChannelChoice] {
            var uniqueIds: [Int64] = []
            for id in chatIds where seen.insert(id).inserted {
                uniqueIds.append(id)
            }
            guard !uniqueIds.isEmpty else { return [] }
            let mergedHeaders = knownHeaders.merging(inlineHeaders) { _, new in new }

            // Inspect up to 6 chats concurrently so TDLib's local cache and header reads finish in parallel
            // without overwhelming TDLib or Telegram pacing.
            var found: [ChannelChoice] = []
            let maxConcurrent = 6
            try await withThrowingTaskGroup(of: ChannelChoice?.self) { group in
                var nextIndex = 0
                func enqueueNext() {
                    guard nextIndex < uniqueIds.count else { return }
                    let id = uniqueIds[nextIndex]
                    nextIndex += 1
                    group.addTask { [self] in
                        try Task.checkCancellation()
                        guard let chat = try? await self.td.chat(id),
                              case .chatTypeSupergroup(let sg) = chat.type, sg.isChannel,
                              let groupInfo = try? await api.getSupergroup(supergroupId: sg.supergroupId) else { return nil }
                        switch groupInfo.status {
                        case .chatMemberStatusCreator, .chatMemberStatusAdministrator: break
                        default: return nil
                        }
                        let header: LibraryHeader?
                        if let inline = mergedHeaders[id] {
                            header = inline
                        } else {
                            header = await self.readHeader(chatId: id)
                        }
                        return ChannelChoice(id: id, title: LibraryNames.plain(chat.title),
                                             isLibrary: header != nil, encrypted: header?.encrypted == true)
                    }
                }
                for _ in 0..<min(maxConcurrent, uniqueIds.count) { enqueueNext() }
                for try await choice in group {
                    if let choice { found.append(choice) }
                    enqueueNext()
                }
            }
            return found
        }

        // Fast path: server-side hashtag search finds real Lelvo libraries (including empty, archived, or deep channels)
        // in under a second without paging through hundreds of unrelated chats. Parse the returned header inline to
        // avoid extra per-channel network round trips.
        var out: [ChannelChoice] = []
        if let found = try? await api.searchMessages(chatList: nil, chatTypeFilter: nil, filter: nil, limit: 50,
                                                     maxDate: 0, minDate: 0, offset: "", query: "#cloudgallery-library") {
            var inlineHeaders: [Int64: LibraryHeader] = [:]
            for msg in found.messages {
                if case .messageText(let t) = msg.content,
                   case .found(let h) = LibraryHeader.parseResult(t.text.text) {
                    inlineHeaders[msg.chatId] = h
                }
            }
            var fastIds = found.messages.map(\.chatId)
            if let currentId = chatId { fastIds.append(currentId) }
            let matches = try await inspect(fastIds, inlineHeaders: inlineHeaders)
            out.append(contentsOf: matches)
            if out.contains(where: \.isLibrary) {
                let sorted = out.sorted { ($0.isLibrary ? 0 : 1, $0.title) < ($1.isLibrary ? 0 : 1, $1.title) }
                lock.withLock { cachedChoicesByProvider[true] = sorted }
                appLog(String(format: "Library discovery: hashtag fast path found %d library(s) in %.2f s",
                              sorted.filter(\.isLibrary).count, Date().timeIntervalSince(started)))
                return sorted
            }
        }

        // Fallback when hashtag search returned no libraries (brand-new user or unindexed channel):
        // load a bounded slice of Main and Archive instead of paging through 1,000+ chats.
        for (list, pages) in [(ChatList.chatListMain, 2), (ChatList.chatListArchive, 1)] {
            for _ in 0..<pages {
                try Task.checkCancellation()
                do {
                    _ = try await api.loadChats(chatList: list, limit: 100)
                } catch {
                    break
                }
            }
        }
        // Main chat list must succeed so a failed lookup is never mistaken for "no existing library".
        let mainChats: Chats
        do { mainChats = try await api.getChats(chatList: .chatListMain, limit: 200) } catch { throw error.asTD }
        var fallbackIds = mainChats.chatIds
        if let archived = try? await api.getChats(chatList: .chatListArchive, limit: 100) {
            fallbackIds.append(contentsOf: archived.chatIds)
        }
        if let currentId = chatId { fallbackIds.insert(currentId, at: 0) }
        out.append(contentsOf: try await inspect(fallbackIds))
        let sorted = out.sorted { ($0.isLibrary ? 0 : 1, $0.title) < ($1.isLibrary ? 0 : 1, $1.title) }
        lock.withLock { cachedChoicesByProvider[true] = sorted }
        appLog(String(format: "Library discovery: fallback inspected %d chat(s), found %d library(s) in %.2f s",
                      fallbackIds.count, sorted.filter(\.isLibrary).count, Date().timeIntervalSince(started)))
        return sorted
    }

    /// Creates a private channel with the format-1 header (pinned message + description).
    /// Returns the recovery key of an encrypted library, to show once; nothing stores it.
    @discardableResult
    func createLibrary(title: String = titleDefault, passphrase: String?) async throws -> (chatId: Int64, recoveryKey: RecoveryKey?) {
        let api = try td.api()
        let header: LibraryHeader
        var keys: E2EKeys?
        var recovery: RecoveryKey?
        if let passphrase {
            (header, keys, recovery) = try await Self.makeEncryptedHeader(passphrase: passphrase)
        } else {
            header = .plain
        }
        let chat: Chat
        do {
            chat = try await api.createNewSupergroupChat(description: "Lelvo Library · do not edit\n" + header.line,
                                                         forImport: false, isChannel: true, isForum: false, location: nil,
                                                         messageAutoDeleteTime: 0, title: LibraryNames.channelTitle(title))
        } catch { throw error.asTD }
        let headerMessage = try await td.sendText(chatId: chat.id, text: header.messageText)
        do {
            _ = try await api.pinChatMessage(chatId: chat.id, disableNotification: true, messageId: headerMessage.id, onlyForSelf: false)
        } catch {
            AppLog.shared.warn("Pinning the library header failed: \(error.asTD.localizedDescription)")
        }
        await decorate(chatId: chat.id)
        // Only now that the channel exists: the previous library's scan position, duplicates and key go, so nothing of
        // it is applied to the new one (a failure above leaves the previous library as it was).
        forget()
        save(chatId: chat.id, header: header)
        if let keys { storeKeys(keys) }
        if let recovery { _ = saveLocalRecoveryKey(recovery) }
        appLog("Created library channel (\(header.encrypted ? "E2E, header format \(header.version)" : "plain"))")
        return (chat.id, recovery)
    }

    /// Creates a private Telegram channel carrying an existing `LibraryHeader` for Multi-Copy Backup (Copy 2),
    /// without changing or forgetting the active primary library (e.g. Google Drive).
    func createSecondaryTelegramChannel(title: String, header: LibraryHeader) async throws -> Int64 {
        try await td.waitUntilReady(timeout: 15)
        let api = try td.api()
        let chat: Chat
        do {
            chat = try await api.createNewSupergroupChat(
                description: "Lelvo Library · do not edit\n" + header.line,
                forImport: false,
                isChannel: true,
                isForum: false,
                location: nil,
                messageAutoDeleteTime: 0,
                title: LibraryNames.channelTitle(title)
            )
        } catch { throw error.asTD }
        let headerMessage = try await td.sendText(chatId: chat.id, text: header.messageText)
        do {
            _ = try await api.pinChatMessage(chatId: chat.id, disableNotification: true, messageId: headerMessage.id, onlyForSelf: false)
        } catch {
            AppLog.shared.warn("Pinning the second-copy library header failed: \(error.asTD.localizedDescription)")
        }
        await decorate(chatId: chat.id)
        appLog("Created Telegram second-copy channel (E2E, header format \(header.version))")
        return chat.id
    }

    /// Gives a new library the Lelvo logo and pins it to the top of the Telegram chat list, so it's easy to find and
    /// hard to mistake for a chat to clear out. Both are extras: the library works without them.
    private func decorate(chatId: Int64) async {
        guard let api = try? td.api() else { return }
        if let path = Bundle.main.path(forResource: "library_photo", ofType: "jpg") {
            let photo = InputChatPhoto.inputChatPhotoStatic(InputChatPhotoStatic(photo: .inputFileLocal(InputFileLocal(path: path))))
            do { _ = try await api.setChatPhoto(chatId: chatId, photo: photo) } catch {
                AppLog.shared.warn("Setting the library photo failed: \(error.asTD.localizedDescription)")
            }
        }
        // Mute notifications so backup uploads don't buzz the user's other Telegram devices.
        let muted = ChatNotificationSettings(
            disableMentionNotifications: true,
            disablePinnedMessageNotifications: true,
            muteFor: Int(Int32.max),
            muteStories: true,
            showPreview: false,
            showStoryPoster: false,
            soundId: 0,
            storySoundId: 0,
            useDefaultDisableMentionNotifications: false,
            useDefaultDisablePinnedMessageNotifications: false,
            useDefaultMuteFor: false,
            useDefaultMuteStories: true,
            useDefaultShowPreview: true,
            useDefaultShowStoryPoster: true,
            useDefaultSound: true,
            useDefaultStorySound: true
        )
        do { _ = try await api.setChatNotificationSettings(chatId: chatId, notificationSettings: muted) } catch {
            appLog("Library not muted in Telegram: \(error.asTD.localizedDescription)")
        }
        // Telegram refuses when the user's pinned chats are full; it never unpins another chat, so a refusal just
        // leaves the library unpinned.
        do { _ = try await api.toggleChatIsPinned(chatId: chatId, chatList: .chatListMain, isPinned: true) } catch {
            appLog("Library not pinned in the chat list: \(error.asTD.localizedDescription)")
        }
    }

    /// Reads the header of an existing channel (pinned header message first, then the description).
    /// For lists: never waits out a FLOOD_WAIT, so one slowed-down channel can't hold the whole list for minutes.
    func readHeader(chatId: Int64) async -> LibraryHeader? {
        try? await readHeaderChecked(chatId: chatId, waitOutFlood: false)
    }

    /// nil only when Telegram answered and the channel has no header. A failed read (FLOOD_WAIT, no network) throws,
    /// and a damaged header throws `LibraryError.damagedHeader` so nothing ever treats it as headerless and writes a
    /// plain header over an encrypted library.
    func readHeaderChecked(chatId: Int64, waitOutFlood: Bool = true) async throws -> LibraryHeader? {
        switch try await readHeaderResult(chatId: chatId, waitOutFlood: waitOutFlood) {
        case .missing: return nil
        case .found(let header): return header
        case .newer(let version): return .newer(version: version)
        case .damaged: throw LibraryError.damagedHeader
        }
    }

    private func readHeaderResult(chatId: Int64, waitOutFlood: Bool = true) async throws -> HeaderParseResult {
        let api = try td.api()
        await td.ensureChat(chatId)
        let waits = waitOutFlood ? 3 : 0
        if let pinned = try await Self.unlessNotFound(waits: waits, { try await api.getChatPinnedMessage(chatId: chatId) }),
           case .messageText(let t) = pinned.content {
            let parsed = LibraryHeader.parseResult(t.text.text)
            if parsed != .missing { return parsed }
        }
        let chat = try await Self.waitingOutFlood(waits: waits) { try await self.td.chat(chatId) }
        guard case .chatTypeSupergroup(let sg) = chat.type else { return .missing }
        let info = try await Self.waitingOutFlood(waits: waits) { try await api.getSupergroupFullInfo(supergroupId: sg.supergroupId) }
        return LibraryHeader.parseResult(info.description)
    }

    /// The pinned message, or nil when there is none (TDLib answers 404). Other errors throw.
    private static func unlessNotFound<T>(waits: Int = 3, _ read: @escaping () async throws -> T) async throws -> T? {
        do { return try await waitingOutFlood(waits: waits, read) } catch {
            if case .telegram(let code, _)? = error as? TDServiceError, code == 404 { return nil }
            throw error
        }
    }

    /// Waits out a short FLOOD_WAIT exactly as asked and reads again, up to three times. A long one, or a fourth,
    /// throws, so the screen says how long to wait instead of spinning.
    private static func waitingOutFlood<T>(waits limit: Int = 3, _ read: @escaping () async throws -> T) async throws -> T {
        var waits = 0
        while true {
            do { return try await read() } catch {
                let td = error.asTD
                guard case .floodWait(let seconds)? = (td as? TDServiceError)?.kind, seconds <= 60, waits < limit else { throw td }
                waits += 1
                AppLog.shared.warn("Telegram asked to wait \(seconds) s before reading the library header")
                try await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
            }
        }
    }

    /// Uses an existing channel. Channels without a header are turned into a plain library (header added).
    func useExisting(chatId: Int64) async throws -> LibraryHeader {
        if let header = try await readHeaderChecked(chatId: chatId) {
            // Never store it or "repair" it with a header of our own: that would put a plain header on a library this
            // version doesn't understand.
            if header.isNewerVersion { throw LibraryError.newerVersion }
            save(chatId: chatId, header: header)
            if header.encrypted { KeychainStore.set(nil as Data?, for: .e2eMasterKey); lock.withLock { cachedKeys = nil } }
            return header
        }
        let message = try await td.sendText(chatId: chatId, text: LibraryHeader.plain.messageText)
        _ = try? await td.api().pinChatMessage(chatId: chatId, disableNotification: true, messageId: message.id, onlyForSelf: false)
        save(chatId: chatId, header: .plain)
        return .plain
    }

    /// Opens the library with its passphrase, or with its recovery key (format 2) when that's what was typed.
    /// Argon2id takes a large amount of memory and up to a second, so this always runs off the main thread.
    /// If the cached header rejects `secret`, refreshes the header once in case another device changed the passphrase
    /// or recovery key while this device was sitting on the unlock screen.
    func unlock(secret: String) async throws {
        guard let header, header.encrypted else { return }
        let shortId = location?.shortId
        do {
            storeKeys(try await Self.keys(for: header, secret: secret, expectedShortId: shortId))
        } catch LibraryError.wrongPassphrase {
            if let fresh = try? await refreshHeader(), fresh != header {
                storeKeys(try await Self.keys(for: fresh, secret: secret, expectedShortId: shortId))
                if let recovery = RecoveryKey.parseQR(secret)?.recoveryKey { _ = saveLocalRecoveryKey(recovery) }
                return
            }
            throw LibraryError.wrongPassphrase
        }
        if let recovery = RecoveryKey.parseQR(secret)?.recoveryKey { _ = saveLocalRecoveryKey(recovery) }
    }

    private static func keys(for header: LibraryHeader, secret: String, expectedShortId: String? = nil) async throws -> E2EKeys {
        let keys = try await Task.detached(priority: .userInitiated) { () throws -> E2EKeys? in
            // Device-pairing QR carrying a 32-byte master key (used when the source device unlocked with a passphrase).
            if secret.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("lelvo-mk:"),
               let payload = RecoveryKey.parseQR(secret),
               let masterKey = payload.masterKeyData,
               payload.matchesLibrary(shortId: expectedShortId),
               let keys = header.unlock(masterKey: masterKey) {
                return keys
            }
            // Something shaped like a recovery key is tried as one first: that's instant, while trying it as a
            // passphrase first meant a full Argon2id run (seconds) before the recovery key was even tried.
            if let recovery = RecoveryKey.parseQR(secret)?.recoveryKey, let keys = header.unlock(recoveryKey: recovery) { return keys }
            return try header.unlock(passphrase: secret)
        }.value
        guard let keys else { throw LibraryError.wrongPassphrase }
        return keys
    }

    /// Another library, checked without touching the current one: its header, and its keys when it's encrypted.
    /// nil for a channel without a header (`useExisting` turns it into a library).
    struct VerifiedLibrary {
        let location: LibraryLocation
        let header: LibraryHeader
        let keys: E2EKeys?
        var chatId: Int64? { location.telegramChatId }
    }

    /// Switching checks the other library first, so a wrong passphrase or an unreadable header leaves the open library
    /// and its key as they were (forgetting first left it locked).
    func verify(chatId: Int64, secret: String?) async throws -> VerifiedLibrary? {
        guard let header = try await readHeaderChecked(chatId: chatId) else { return nil }
        return try await verified(.telegram(chatId: chatId), header: header, secret: secret)
    }

    private func verified(_ location: LibraryLocation, header: LibraryHeader, secret: String?) async throws -> VerifiedLibrary {
        if header.isNewerVersion { throw LibraryError.newerVersion }
        guard header.encrypted else { return VerifiedLibrary(location: location, header: header, keys: nil) }
        guard let secret, !secret.isEmpty else { throw LibraryError.locked }
        return VerifiedLibrary(location: location, header: header, keys: try await Self.keys(for: header, secret: secret, expectedShortId: location.shortId))
    }

    // MARK: - Google Drive libraries (CLOUD_FORMAT §10, phase-3-drive.md)

    /// The Drive libraries this Google account holds, wherever the user moved them. Throws when Drive can't say.
    func driveLibraries() async throws -> [DriveProvider.Library] {
        guard let client = AppEnvironment.shared.driveClient() else { throw StorageError.authExpired }
        return try await DriveProvider.libraries(client)
    }

    /// Reads a Drive library's header (§10.1). Drive libraries are end-to-end encrypted only: one without `e2e:1` is
    /// treated like a newer version, never read or repaired.
    func readDriveHeader(_ library: DriveProvider.Library, knownAppProperties: [String: String]? = nil) async throws -> LibraryHeader? {
        guard let provider = AppEnvironment.shared.driveProvider(folderId: library.folderId) else { throw StorageError.authExpired }
        guard let record = try await provider.readHeader(knownAppProperties: knownAppProperties) else { return nil }
        let header: LibraryHeader
        switch LibraryHeader.parseResult(record.lines.joined(separator: "\n")) {
        case .found(let h): header = h
        case .newer: throw LibraryError.newerVersion
        case .damaged, .missing: throw LibraryError.damagedHeader
        }
        guard header.encrypted else { throw LibraryError.damagedHeader }
        return header
    }

    /// Checks a Drive library with its passphrase or recovery key, leaving the current library as it is.
    func verify(drive library: DriveProvider.Library, secret: String?) async throws -> VerifiedLibrary? {
        guard let header = try await readDriveHeader(library) else { return nil }
        return try await verified(.drive(folderId: library.folderId, libraryId: library.libraryId), header: header, secret: secret)
    }

    /// The local index is a cache of one library. Before another library becomes the current one, an index that
    /// belongs to a different library goes, as in a Telegram switch: otherwise its photos would show as backed up in
    /// a library that doesn't hold them. With no library set up, backed-up rows can only be left from a demo or a test.
    private func clearIndexIfFromAnotherLibrary(becoming new: LibraryLocation) {
        let previous = location
        if let previous, previous.isSameLibrary(as: new) { return }
        let hasCloudRows = (try? store.counts()).map { ($0[.backedUp] ?? 0) + ($0[.trashed] ?? 0) > 0 } ?? true
        guard previous != nil || hasCloudRows else { return }
        do {
            try store.deleteAll()
            appLog("Cleared the local index of another library before opening this one")
        } catch {
            AppLog.shared.warn("Couldn't clear the old library's index: \(error.localizedDescription)")
        }
    }

    /// Uses an existing Drive library: its header is kept, its key comes with the passphrase on the unlock step.
    /// When `cachedHeader` was already parsed during discovery, skips redundant Drive network calls for instant open.
    func useExisting(drive library: DriveProvider.Library, cachedHeader: LibraryHeader? = nil) async throws -> LibraryHeader {
        let header: LibraryHeader
        if let cachedHeader {
            header = cachedHeader
        } else {
            guard let fetched = try await readDriveHeader(library) else { throw LibraryError.noLibrary }
            header = fetched
        }
        let location = LibraryLocation.drive(folderId: library.folderId, libraryId: library.libraryId)
        clearIndexIfFromAnotherLibrary(becoming: location)
        forget()
        save(location: location, header: header)
        saveTitle(library.title)
        return header
    }

    /// Renames a Drive library: its folder's name in Drive. Its tag, and so the library, stays the same.
    func rename(drive library: DriveProvider.Library, to title: String) async throws {
        guard let client = AppEnvironment.shared.driveClient() else { throw StorageError.authExpired }
        let name = LibraryNames.plain(title).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let clipped = String(name.prefix(128))
        try await client.rename(library.folderId, to: clipped)
        if case .drive(_, let currentId)? = location, currentId == library.libraryId { saveTitle(clipped) }
    }

    /// Derives a new library's Argon2id-locked header off the main thread so UI spinners stay smooth.
    private static func makeEncryptedHeader(passphrase: String) async throws -> (LibraryHeader, E2EKeys, RecoveryKey) {
        try await Task.detached(priority: .userInitiated) {
            try LibraryHeader.newLibrary(passphrase: passphrase)
        }.value
    }

    /// Makes a new end-to-end encrypted library in Drive (My Drive → Lelvo → `title`) and makes it the current one.
    /// Returns the recovery key, to show once. A failure after the folder exists leaves an empty folder with no header,
    /// which is never listed as a library to open (no header) and never deleted by Lelvo.
    func createDriveLibrary(
        title: String = titleDefault,
        passphrase: String,
        onStage: (@MainActor @Sendable (String) -> Void)? = nil
    ) async throws -> (LibraryLocation, RecoveryKey?) {
        guard let client = AppEnvironment.shared.driveClient() else { throw StorageError.authExpired }
        let staging = AppEnvironment.shared.stagingDirectory
        let plainTitle = LibraryNames.plain(title)
        await onStage?("Creating library…")
        // Derive Argon2id keys off the main thread in parallel with creating the Drive folders.
        async let derivedHeader = Self.makeEncryptedHeader(passphrase: passphrase)
        async let createdFolder = DriveProvider.createLibrary(client, title: plainTitle, staging: staging, writeReadMe: false)
        let ((header, keys, recovery), made) = try await (derivedHeader, createdFolder)
        guard let provider = AppEnvironment.shared.driveProvider(folderId: made.folderId) else { throw StorageError.authExpired }
        await onStage?("Securing library…")
        let lines = header.messageText.split(whereSeparator: \.isNewline).map(String.init)
        try await provider.writeInitialHeader(lines, staging: staging)
        // Courtesy README never blocks setup.
        Task.detached(priority: .utility) {
            await DriveProvider.writeReadMe(client, folderId: made.folderId, staging: staging)
        }
        let location = LibraryLocation.drive(folderId: made.folderId, libraryId: made.libraryId)
        clearIndexIfFromAnotherLibrary(becoming: location)
        forget()
        save(location: location, header: header)
        saveTitle(made.title)
        storeKeys(keys)
        _ = saveLocalRecoveryKey(recovery)
        appLog("Created a Google Drive library (E2E, header format \(header.version))")
        return (location, recovery)
    }

    // MARK: - Dropbox & OneDrive libraries

    func readCloudHeader(_ library: CloudFolderCatalog.Library) async throws -> LibraryHeader? {
        let provider: (any StorageProvider)?
        switch library.kind {
        case .dropbox: provider = AppEnvironment.shared.dropboxProvider(folderId: library.folderId)
        case .onedrive: provider = AppEnvironment.shared.onedriveProvider(folderId: library.folderId)
        case .s3: provider = AppEnvironment.shared.s3Provider()
        case .webdav: provider = AppEnvironment.shared.webdavProvider()
        default: provider = AppEnvironment.shared.driveProvider(folderId: library.folderId)
        }
        guard let provider else { throw StorageError.authExpired }
        guard let record = try await provider.readHeader() else { return nil }
        let header: LibraryHeader
        switch LibraryHeader.parseResult(record.lines.joined(separator: "\n")) {
        case .found(let h): header = h
        case .newer: throw LibraryError.newerVersion
        case .damaged, .missing: throw LibraryError.damagedHeader
        }
        guard header.encrypted else { throw LibraryError.damagedHeader }
        return header
    }

    func verify(cloud library: CloudFolderCatalog.Library, secret: String?) async throws -> VerifiedLibrary? {
        guard let header = try await readCloudHeader(library) else { return nil }
        return try await verified(library.location, header: header, secret: secret)
    }

    func useExisting(cloud library: CloudFolderCatalog.Library) async throws -> LibraryHeader {
        guard let header = try await readCloudHeader(library) else { throw LibraryError.noLibrary }
        let location = library.location
        clearIndexIfFromAnotherLibrary(becoming: location)
        forget()
        save(location: location, header: header)
        saveTitle(library.title)
        return header
    }

    func createCloudLibrary(
        kind: StorageKind,
        title: String = titleDefault,
        passphrase: String,
        onStage: (@MainActor @Sendable (String) -> Void)? = nil
    ) async throws -> (LibraryLocation, RecoveryKey?) {
        await onStage?("Securing key…")
        let (header, keys, recovery) = try await Self.makeEncryptedHeader(passphrase: passphrase)
        let lines = header.messageText.split(whereSeparator: \.isNewline).map(String.init)
        await onStage?("Creating library…")
        let location: LibraryLocation
        switch kind {
        case .dropbox:
            guard let client = AppEnvironment.shared.dropboxClient() else { throw StorageError.authExpired }
            let made = try await DropboxProvider.createLibrary(client, title: LibraryNames.plain(title))
            guard let provider = AppEnvironment.shared.dropboxProvider(folderId: made.folderId) else { throw StorageError.authExpired }
            try await provider.writeHeader(lines)
            location = made.location
        case .onedrive:
            guard let client = AppEnvironment.shared.onedriveClient() else { throw StorageError.authExpired }
            let made = try await OneDriveProvider.createLibrary(client, title: LibraryNames.plain(title))
            guard let provider = AppEnvironment.shared.onedriveProvider(folderId: made.folderId) else { throw StorageError.authExpired }
            try await provider.writeHeader(lines)
            location = made.location
        case .s3:
            guard let (cfg, _) = S3ConnectionService.loadSavedConfigAndCredentials(),
                  let provider = AppEnvironment.shared.s3Provider() else { throw StorageError.authExpired }
            try await provider.writeHeader(lines)
            location = .s3(bucket: cfg.bucket, prefix: cfg.prefix)
        case .webdav:
            guard let (cfg, _) = WebDAVConnectionService.loadSavedConfigAndCredentials(),
                  let provider = AppEnvironment.shared.webdavProvider() else { throw StorageError.authExpired }
            try await provider.writeHeader(lines)
            location = cfg.location
        default:
            return try await createDriveLibrary(title: title, passphrase: passphrase)
        }
        clearIndexIfFromAnotherLibrary(becoming: location)
        forget()
        save(location: location, header: header)
        storeKeys(keys)
        _ = saveLocalRecoveryKey(recovery)
        appLog("Created a \(StorageWords(kind: kind).name) library (E2E, header format \(header.version))")
        return (location, recovery)
    }

    /// Makes a verified library the current one, with its key.
    func use(_ verified: VerifiedLibrary) {
        forget()
        save(location: verified.location, header: verified.header)
        if let keys = verified.keys { storeKeys(keys) }
        Task { @MainActor in
            LockedFolderStore.shared.reloadForLibrary()
            MultiCopyService.shared.reloadForCurrentLibrary()
        }
    }

    // MARK: - Passphrase and recovery key (header format 2, docs/CLOUD_FORMAT.md §6.1)

    /// Header format 1: no recovery key, and the passphrase can't change until the header is upgraded.
    var needsHeaderUpgrade: Bool { isEncrypted && header?.version == 1 }

    /// Reads the header from Telegram and keeps it, so passphrase and recovery key changes act on the channel's
    /// current header. A copy saved earlier can be stale (another device upgraded the library, or settings left by an
    /// older install), and acting on it would replace a header that already has a recovery key with a new one.
    @discardableResult
    func refreshHeader() async throws -> LibraryHeader {
        guard let location else { throw LibraryError.noLibrary }
        let current: LibraryHeader
        switch location {
        case .telegram(let chatId):
            guard let found = try await readHeaderChecked(chatId: chatId) else { throw LibraryError.notALibrary }
            current = found
        case .drive(let folderId, _):
            guard let provider = AppEnvironment.shared.driveProvider(folderId: folderId),
                  let record = try await provider.readHeader() else { throw LibraryError.notALibrary }
            switch LibraryHeader.parseResult(record.lines.joined(separator: "\n")) {
            case .found(let found): current = found
            case .newer: throw LibraryError.newerVersion
            case .damaged: throw LibraryError.damagedHeader
            case .missing: throw LibraryError.notALibrary
            }
        case .dropbox(let folderId, _):
            guard let provider = AppEnvironment.shared.dropboxProvider(folderId: folderId),
                  let record = try await provider.readHeader() else { throw LibraryError.notALibrary }
            switch LibraryHeader.parseResult(record.lines.joined(separator: "\n")) {
            case .found(let found): current = found
            case .newer: throw LibraryError.newerVersion
            case .damaged: throw LibraryError.damagedHeader
            case .missing: throw LibraryError.notALibrary
            }
        case .onedrive(let folderId, _):
            guard let provider = AppEnvironment.shared.onedriveProvider(folderId: folderId),
                  let record = try await provider.readHeader() else { throw LibraryError.notALibrary }
            switch LibraryHeader.parseResult(record.lines.joined(separator: "\n")) {
            case .found(let found): current = found
            case .newer: throw LibraryError.newerVersion
            case .damaged: throw LibraryError.damagedHeader
            case .missing: throw LibraryError.notALibrary
            }
        case .s3:
            guard let provider = AppEnvironment.shared.s3Provider(),
                  let record = try await provider.readHeader() else { throw LibraryError.notALibrary }
            switch LibraryHeader.parseResult(record.lines.joined(separator: "\n")) {
            case .found(let found): current = found
            case .newer: throw LibraryError.newerVersion
            case .damaged: throw LibraryError.damagedHeader
            case .missing: throw LibraryError.notALibrary
            }
        case .webdav:
            guard let provider = AppEnvironment.shared.webdavProvider(),
                  let record = try await provider.readHeader() else { throw LibraryError.notALibrary }
            switch LibraryHeader.parseResult(record.lines.joined(separator: "\n")) {
            case .found(let found): current = found
            case .newer: throw LibraryError.newerVersion
            case .damaged: throw LibraryError.damagedHeader
            case .missing: throw LibraryError.notALibrary
            }
        }
        if current.isNewerVersion { throw LibraryError.newerVersion }
        // Never allow an encrypted library to silently downgrade to unencrypted if the channel header was replaced.
        if isEncrypted && !current.encrypted { throw LibraryError.damagedHeader }
        if current != header { save(location: location, header: current) }
        return current
    }

    /// Upgrades a format 1 library: locks the master key it already has with `passphrase` and a new recovery key.
    /// Files and captions don't change. Returns the recovery key to show.
    func upgradeHeader(passphrase: String) async throws -> RecoveryKey {
        let header = try await refreshHeader()
        return try await upgradeHeader(header: header, passphrase: passphrase)
    }

    private func upgradeHeader(header: LibraryHeader, passphrase: String) async throws -> RecoveryKey {
        guard header.encrypted, header.version == 1 else { throw LibraryError.notALibrary }
        let (upgraded, recovery) = try await Task.detached(priority: .userInitiated) { () throws -> (LibraryHeader, RecoveryKey) in
            guard let keys = try header.unlock(passphrase: passphrase) else { throw LibraryError.wrongPassphrase }
            return try LibraryHeader.locking(keys, passphrase: passphrase)
        }.value
        try await replaceHeader(with: upgraded)
        _ = saveLocalRecoveryKey(recovery)
        appLog("Upgraded the library header to format 2 (recovery key added)")
        return recovery
    }

    /// A new passphrase. A format 1 library is upgraded on the way and gets a recovery key, which is returned to show.
    /// `current` can also be the recovery key: someone who forgot the passphrase sets a new one with it.
    func changePassphrase(current: String, to new: String) async throws -> RecoveryKey? {
        if Passphrase.normalized(new).precomposedStringWithCanonicalMapping == Passphrase.normalized(current).precomposedStringWithCanonicalMapping {
            throw LibraryError.samePassphrase
        }
        let header = try await refreshHeader()
        guard header.encrypted else { throw LibraryError.notALibrary }
        let (changed, recovery) = try await Task.detached(priority: .userInitiated) { () throws -> (LibraryHeader, RecoveryKey?) in
            let byRecoveryKey = RecoveryKey(text: current).flatMap { header.unlock(recoveryKey: $0) }
            guard let keys = try byRecoveryKey ?? header.unlock(passphrase: current) else { throw LibraryError.wrongPassphrase }
            if header.version == 1 {
                let (upgraded, recovery) = try LibraryHeader.locking(keys, passphrase: new)
                return (upgraded, recovery)
            }
            return (try header.changingPassphrase(keys, to: new), nil)
        }.value
        try await replaceHeader(with: changed)
        if let recovery { _ = saveLocalRecoveryKey(recovery) }
        appLog("Changed the library passphrase")
        return recovery
    }

    /// Unlocks a library with its recovery key and sets a new passphrase in one step ("Forgot passphrase?").
    /// The recovery key keeps working, and the library is left unlocked on this device.
    func resetPassphrase(recoveryKey: String, to new: String) async throws {
        let header = try await refreshHeader()
        guard header.encrypted else { throw LibraryError.notALibrary }
        guard header.version >= 2 else { throw LibraryError.noRecoveryKey }
        let (changed, keys) = try await Task.detached(priority: .userInitiated) { () throws -> (LibraryHeader, E2EKeys) in
            guard let recovery = RecoveryKey(text: recoveryKey),
                  let keys = header.unlock(recoveryKey: recovery) else { throw LibraryError.wrongRecoveryKey }
            return (try header.changingPassphrase(keys, to: new), keys)
        }.value
        try await replaceHeader(with: changed)
        storeKeys(keys)
        if let recovery = RecoveryKey(text: recoveryKey) { _ = saveLocalRecoveryKey(recovery) }
        appLog("Reset the library passphrase using recovery key")
    }

    /// A new recovery key; the old one stops working. The passphrase confirms it's the owner asking.
    func newRecoveryKey(passphrase: String) async throws -> RecoveryKey {
        let header = try await refreshHeader()
        guard header.encrypted else { throw LibraryError.notALibrary }
        if header.version == 1 { return try await upgradeHeader(header: header, passphrase: passphrase) }
        let (replaced, recovery) = try await Task.detached(priority: .userInitiated) { () throws -> (LibraryHeader, RecoveryKey) in
            guard let keys = try header.unlock(passphrase: passphrase) else { throw LibraryError.wrongPassphrase }
            return try header.replacingRecoveryKey(keys)
        }.value
        try await replaceHeader(with: replaced)
        _ = saveLocalRecoveryKey(recovery)
        // If this library had an iCloud Keychain recovery backup, update it so it never goes stale.
        if hasCloudRecoveryKey { _ = saveCloudRecoveryKey(recovery) }
        appLog("Replaced the library recovery key")
        return recovery
    }

    // MARK: - Opt-in iCloud Keychain & local Keychain recovery backup

    var hasCloudRecoveryKey: Bool {
        guard let key = location?.key else { return false }
        return KeychainStore.hasCloudRecoveryKey(for: key)
    }

    func cloudRecoveryKey() -> RecoveryKey? {
        guard let key = location?.key else { return nil }
        return cloudRecoveryKey(for: key)
    }

    func cloudRecoveryKey(for locationKey: String) -> RecoveryKey? {
        guard let text = KeychainStore.readCloudRecoveryKey(for: locationKey) else { return nil }
        return RecoveryKey(text: text)
    }

    @discardableResult
    func saveCloudRecoveryKey(_ recovery: RecoveryKey) -> Bool {
        guard let key = location?.key else { return false }
        _ = KeychainStore.saveLocalRecoveryKey(recovery.text, for: key)
        return KeychainStore.saveCloudRecoveryKey(recovery.text, for: key)
    }

    @discardableResult
    func deleteCloudRecoveryKey() -> Bool {
        guard let key = location?.key else { return true }
        return KeychainStore.deleteCloudRecoveryKey(for: key)
    }

    func localRecoveryKey() -> RecoveryKey? {
        guard let key = location?.key,
              let text = KeychainStore.readLocalRecoveryKey(for: key) else { return nil }
        return RecoveryKey(text: text)
    }

    @discardableResult
    func saveLocalRecoveryKey(_ recovery: RecoveryKey) -> Bool {
        guard let key = location?.key else { return false }
        return KeychainStore.saveLocalRecoveryKey(recovery.text, for: key)
    }

    /// True whenever this unlocked device can display a "Link a device" QR code (via local recovery key, iCloud
    /// Keychain recovery key, or the active unlocked master key).
    var canShowPairingQR: Bool {
        guard let location, header?.encrypted == true else { return false }
        return localRecoveryKey() != nil || hasCloudRecoveryKey || (keys != nil && !location.shortId.isEmpty)
    }

    /// Builds the QR payload for "Link a device". Prefers the full 52-char recovery key (so the receiving device also
    /// gets recovery capability); falls back to a master-key pairing QR (`lelvo-mk:1:`) when this device unlocked via
    /// passphrase only, without ever modifying or invalidating the user's existing Recovery Sheet PDF.
    func pairingQRPayload() -> String? {
        guard let location else { return nil }
        if let rk = localRecoveryKey() ?? cloudRecoveryKey() {
            return rk.qrPayload(shortId: location.shortId)
        }
        return keys?.pairingQRPayload(shortId: location.shortId)
    }

    /// Writes `new` to the active library (Telegram: description + pinned message; Drive: `library.cg` + `appProperties`).
    /// Honours `FLOOD_WAIT` on writes, and saves locally once the write itself succeeds so a newly generated recovery key
    /// is never discarded if a trailing read hiccups.
    private func replaceHeader(with new: LibraryHeader) async throws {
        guard let location else { throw LibraryError.noLibrary }
        switch location {
        case .drive(let folderId, _):
            guard let provider = AppEnvironment.shared.driveProvider(folderId: folderId) else { throw StorageError.authExpired }
            let lines = new.messageText.split(whereSeparator: \.isNewline).map(String.init)
            do {
                try await provider.replaceHeader(lines, staging: AppEnvironment.shared.stagingDirectory)
            } catch {
                AppLog.shared.error("Writing the Drive library header failed: \(error.localizedDescription)")
                throw LibraryError.headerNotSaved
            }
            save(location: location, header: new)
        case .dropbox(let folderId, _):
            guard let provider = AppEnvironment.shared.dropboxProvider(folderId: folderId) else { throw StorageError.authExpired }
            let lines = new.messageText.split(whereSeparator: \.isNewline).map(String.init)
            do {
                try await provider.replaceHeader(lines)
            } catch {
                AppLog.shared.error("Writing the Dropbox library header failed: \(error.localizedDescription)")
                throw LibraryError.headerNotSaved
            }
            save(location: location, header: new)
        case .onedrive(let folderId, _):
            guard let provider = AppEnvironment.shared.onedriveProvider(folderId: folderId) else { throw StorageError.authExpired }
            let lines = new.messageText.split(whereSeparator: \.isNewline).map(String.init)
            do {
                try await provider.replaceHeader(lines)
            } catch {
                AppLog.shared.error("Writing the OneDrive library header failed: \(error.localizedDescription)")
                throw LibraryError.headerNotSaved
            }
            save(location: location, header: new)
        case .s3:
            guard let provider = AppEnvironment.shared.s3Provider() else { throw StorageError.authExpired }
            let lines = new.messageText.split(whereSeparator: \.isNewline).map(String.init)
            do {
                try await provider.writeHeader(lines)
            } catch {
                AppLog.shared.error("Writing the S3 library header failed: \(error.localizedDescription)")
                throw LibraryError.headerNotSaved
            }
            save(location: location, header: new)
        case .webdav:
            guard let provider = AppEnvironment.shared.webdavProvider() else { throw StorageError.authExpired }
            let lines = new.messageText.split(whereSeparator: \.isNewline).map(String.init)
            do {
                try await provider.writeHeader(lines)
            } catch {
                AppLog.shared.error("Writing the WebDAV library header failed: \(error.localizedDescription)")
                throw LibraryError.headerNotSaved
            }
            save(location: location, header: new)
        case .telegram(let chatId):
            let api = try td.api()
            await td.ensureChat(chatId)
            do {
                _ = try await Self.waitingOutFlood { try await api.setChatDescription(chatId: chatId, description: "Lelvo Library · do not edit\n" + new.line) }
                let text = InputMessageContent.inputMessageText(InputMessageText(
                    clearDraft: false, linkPreviewOptions: nil, text: FormattedText(entities: [], text: new.messageText)))
                // A failed read must not look like "no pinned header": that sent a second header and left the old one readable.
                if let pinned = try await Self.unlessNotFound({ try await api.getChatPinnedMessage(chatId: chatId) }),
                   case .messageText(let t) = pinned.content, LibraryHeader.parseResult(t.text.text) != .missing {
                    _ = try await Self.waitingOutFlood { try await api.editMessageText(chatId: chatId, inputMessageContent: text, messageId: pinned.id, replyMarkup: nil) }
                } else {
                    let message = try await Self.waitingOutFlood { try await self.td.sendText(chatId: chatId, text: new.messageText) }
                    _ = try await Self.waitingOutFlood { try await api.pinChatMessage(chatId: chatId, disableNotification: true, messageId: message.id, onlyForSelf: false) }
                }
            } catch {
                AppLog.shared.error("Writing the library header failed: \(error.asTD.localizedDescription)")
                throw LibraryError.headerNotSaved
            }
            // Both Telegram writes succeeded: persist locally before the best-effort readback so a transient read error
            // never discards a newly generated recovery key that Telegram already committed.
            save(location: location, header: new)
        }
    }

    private func storeKeys(_ keys: E2EKeys) {
        KeychainStore.set(keys.masterData, for: .e2eMasterKey)
        if let location { UserDefaults.standard.set(location.key, forKey: Self.keysLocationKey) }
        // Also the old key, so an earlier build installed over this one still finds the key it expects.
        if let chatId { UserDefaults.standard.set(NSNumber(value: chatId), forKey: Self.keysChatKey) }
        lock.withLock { cachedKeys = keys }
        if let location {
            LinkedDevicesService.shared.recordLocalUnlock(for: location)
        }
    }

    // MARK: - Scanning

    struct ScanSummary {
        var messages = 0
        var items = 0
        var incomplete = 0
        var orphans: [Int64] = []
        var unreadable = 0
    }

    /// Reads every Lelvo document in the channel and rebuilds the local index.
    /// The one-time full scan that repairs items from test builds hasn't run yet (see `scan`).
    var needsRepairScan: Bool { isConfigured && store.meta(Self.repairedKey) == nil && !hasPendingRestore }

    /// True while a progressive initial restore still has older channel pages left to read.
    var hasPendingRestore: Bool { isConfigured && store.meta(Self.restoreCursorKey) != nil }

    /// Cumulative messages found so far by an in-progress progressive restore.
    var pendingRestoreCount: Int { Int(store.meta(Self.restoreCountKey) ?? "") ?? 0 }

    struct InitialScanResult {
        var summary: ScanSummary
        var continuingInBackground: Bool
    }

    /// Reads the newest pages of the library so onboarding can open the gallery within seconds, then continues
    /// restoring older pages in the background while persisting each batch to SQLite.
    func scanInitial(initialPages: Int = 2, progress: ((Int) -> Void)? = nil) async throws -> InitialScanResult {
        await scanGate.acquire()
        let result: InitialScanResult
        do {
            if location?.isCloudFolder == true {
                result = try await scanDriveProgressive(maxPages: 1, progress: progress)
            } else {
                result = try await scanChannelProgressive(maxPages: initialPages, progress: progress)
            }
        } catch {
            await scanGate.release()
            throw error
        }
        await scanGate.release()
        if result.continuingInBackground {
            resumeRestoreInBackground()
        }
        return result
    }

    /// Resumes an interrupted or ongoing progressive restore in the background without blocking the UI.
    func resumeRestoreInBackground() {
        guard hasPendingRestore, isUnlocked, let startedLocation = location else { return }
        let token = UUID()
        let claimed: Bool = lock.withLock {
            guard backgroundRestoreToken == nil else { return false }
            backgroundRestoreToken = token
            return true
        }
        guard claimed else { return }
        let initialFound = pendingRestoreCount
        Task { @MainActor in
            RestoreActivity.shared.isRestoring = true
            RestoreActivity.shared.found = initialFound
            RestoreActivity.shared.error = nil
        }
        let task = Task.detached(priority: .utility) { [self] in
            defer {
                lock.withLock {
                    if backgroundRestoreToken == token {
                        backgroundRestoreToken = nil
                        backgroundRestoreTask = nil
                    }
                }
            }
            do {
                try await AppEnvironment.shared.waitForStorage(timeout: 30)
                await scanGate.acquire()
                let result: InitialScanResult
                do {
                    if startedLocation.isCloudFolder {
                        result = try await scanDriveProgressive(maxPages: nil) { n in
                            Task { @MainActor in RestoreActivity.shared.found = n }
                        }
                    } else {
                        result = try await scanChannelProgressive(maxPages: nil) { n in
                            Task { @MainActor in RestoreActivity.shared.found = n }
                        }
                    }
                } catch {
                    await scanGate.release()
                    throw error
                }
                await scanGate.release()
                if !result.continuingInBackground {
                    AppEnvironment.shared.engine.relinkRestoredItems()
                    await MainActor.run {
                        RestoreActivity.shared.isRestoring = false
                        RestoreActivity.shared.error = nil
                        guard AppModel.shared.onboardingComplete, !DemoMode.isActive, !UITestSupport.isDemo else { return }
                        guard Prefs.autoBackup, !Prefs.backupPaused else { return }
                        #if os(iOS)
                        AutoStart.onOpen()
                        #else
                        if !BackupActivity.shared.isRunning, !BackupActivity.shared.isStarting {
                            ContinuedBackup.start(everything: true)
                        }
                        #endif
                    }
                } else {
                    await MainActor.run {
                        RestoreActivity.shared.isRestoring = false
                    }
                }
            } catch {
                AppLog.shared.warn("Background library restore paused: \(error.localizedDescription)")
                await MainActor.run {
                    RestoreActivity.shared.isRestoring = false
                    RestoreActivity.shared.error = error.localizedDescription
                }
            }
        }
        lock.withLock {
            if backgroundRestoreToken == token { backgroundRestoreTask = task }
        }
    }

    /// `full == false` only reads messages newer than the last scan (cheap; used before resuming uploads).
    @discardableResult
    func scan(full requestedFull: Bool, progress: ((Int) -> Void)? = nil) async throws -> ScanSummary {
        // One scan at a time. Launch, the backup, Settings and a library switch can each start one; two at once read the
        // whole channel twice and wrote into the index together. A full scan of this library that finished while this
        // request waited has already done its work (a full scan covers a recent one too).
        let asked = Foundation.Date()
        await scanGate.acquire()
        defer { Task { await scanGate.release() } }
        if let last = lock.withLock({ lastFullScan }), last.library == location?.key, last.finished > asked { return last.summary }
        // A recent scan (e.g. right after login or app open) just checked this library; avoid stalling Back up now.
        if !requestedFull, store.meta(Self.repairedKey) != nil,
           let last = lock.withLock({ lastRecentScan }), last.library == location?.key,
           Foundation.Date().timeIntervalSince(last.finished) < 15 {
            return last.summary
        }
        let result: ScanSummary
        if location?.isCloudFolder == true { result = try await scanDrive(full: requestedFull, progress: progress) }
        else { result = try await scanChannel(full: requestedFull, progress: progress) }
        if let key = location?.key {
            lock.withLock { lastRecentScan = (key, Foundation.Date(), result) }
        }
        return result
    }

    private let scanGate = AsyncGate()
    private var backgroundRestoreTask: Task<Void, Never>?
    private var backgroundRestoreToken: UUID?
    /// The last full scan: which library (`LibraryLocation.key`), when it finished, and what it found.
    private var lastFullScan: (library: String, finished: Foundation.Date, summary: ScanSummary)?
    /// The last scan of any kind, so tapping Back up right after login/app-open doesn't immediately re-scan.
    private var lastRecentScan: (library: String, finished: Foundation.Date, summary: ScanSummary)?

    private func scanChannel(full requestedFull: Bool, progress: ((Int) -> Void)?) async throws -> ScanSummary {
        guard let chatId else { throw LibraryError.noLibrary }
        let startedLocation = self.location
        // Recent scans in test builds before this fix could copy a fast version's name, size and hash onto its item;
        // one full scan rebuilds every item from its own captions.
        let full = requestedFull || store.meta(Self.repairedKey) == nil
        guard isUnlocked else { throw LibraryError.locked }
        guard let provider = AppEnvironment.shared.storage(for: chatId) as? TelegramProvider else { throw LibraryError.noLibrary }
        let stopAt: Int64 = full ? 0 : Int64(UserDefaults.standard.integer(forKey: Self.lastScanKey))
        // A device with an empty index (new phone, reinstall) can take everything older than the newest snapshot from it.
        let allowSnapshot = full && !((try? store.hasAnyCloudParts()) ?? false)
        var fromSnapshot: IndexSnapshot.Body?
        var summary = ScanSummary()
        var cloud: [CloudMessage] = []
        var foundNotes: [FoundNote] = []
        var foundMetaNotes: [FoundNote] = []
        var foundDeviceObjects: [StoredObject] = []
        var thumbnailIds: [Int64: String] = [:]
        var from: Int64 = 0
        var newest: Int64 = 0
        var paging = ScanPaging()
        var reachedEnd = false
        scanLoop: while true {
            guard self.location == startedLocation, self.chatId == chatId else {
                appLog("Library scan aborted: library changed")
                return summary
            }
            // Gentle pacing between history pages so a freshly logged-in session doesn't burst getChatHistory calls.
            if from != 0 {
                let paceNs: UInt64 = td.isFreshLoginSession ? 600_000_000 : 250_000_000
                try? await Task.sleep(nanoseconds: paceNs)
            }
            let page: ObjectPage
            do {
                page = try await provider.list(after: from == 0 ? nil : ListCursor(String(from)), pageSize: 100)
            } catch {
                if case .floodWait(let s)? = error.backupKind {
                    AppEnvironment.shared.engine.holdForFlood(s)
                    try await Task.sleep(nanoseconds: UInt64(s) * 1_000_000_000)
                    continue
                }
                throw error
            }
            for object in page.objects {
                // Telegram objects are document messages: the ref id is the message id.
                guard let messageId = Int64(object.ref.id) else { throw StorageError.integrityMismatch }
                newest = max(newest, messageId)
                if messageId <= stopAt { break scanLoop }
                summary.messages += 1
                let caption = object.meta.caption
                let date = Int(object.date.timeIntervalSince1970)
                if allowSnapshot, IndexSnapshot.isSnapshot(caption),
                   let snapshot = await readSnapshot(caption: caption, fileId: try await provider.tdFileId(object.ref)) {
                    fromSnapshot = snapshot
                    break scanLoop
                }
                if TrashLog.isNote(caption) {
                    foundNotes.append(FoundNote(messageId: messageId, date: date, caption: caption, fileId: try await provider.tdFileId(object.ref)))
                    continue
                }
                if MetaLog.isNote(caption) {
                    foundMetaNotes.append(FoundNote(messageId: messageId, date: date, caption: caption, fileId: try await provider.tdFileId(object.ref)))
                    continue
                }
                if DeviceLog.isNote(caption) {
                    foundDeviceObjects.append(object)
                    continue
                }
                guard CaptionCodec.isLelvo(caption) else { continue }
                do {
                    let meta = try CaptionCodec.decode(caption, captionKey: captionKey)
                    if let thumb = object.previewHandle { thumbnailIds[messageId] = thumb }
                    cloud.append(CloudMessage(messageId: messageId, meta: meta, fileId: object.readHandle ?? "",
                                              uniqueId: object.contentId ?? "", size: object.size))
                } catch {
                    summary.unreadable += 1
                }
            }
            progress?(summary.messages)
            let nextFrom = ScanPaging.nextFromMessageId(page.next, from: from)
            switch paging.step(from: from, nextFromMessageId: nextFrom, pageWasEmpty: page.objects.isEmpty) {
            case .next(let id): from = id
            case .finished: reachedEnd = true; break scanLoop
            case .gaveUp: break scanLoop
            }
        }
        // Only a scan that reached Telegram's end may decide that something is gone from the channel. One that stopped
        // early treats itself as a recent scan, and the next one starts again from the top.
        let covered = full && reachedEnd
        if full, !reachedEnd, fromSnapshot == nil { appLog("Library scan stopped before the end of the channel; nothing was marked missing") }
        guard self.location == startedLocation, self.chatId == chatId else {
            appLog("Library scan discarded: library changed")
            return summary
        }

        thumbnails.record(thumbnailIds, chatId: chatId)
        // Before the scan position moves: a note that couldn't be downloaded is read again by the next scan.
        try await readNotes(foundNotes)
        // A full scan sees every note again, so it decides afresh whether any can't be read.
        if full { skippedMetaNotes = false }
        let newMetaIds = try await readMetaNotes(foundMetaNotes)
        if let loc = startedLocation {
            LinkedDevicesService.shared.ingest(objects: foundDeviceObjects, full: covered, location: loc, captionKey: captionKey)
        }
        guard self.location == startedLocation, self.chatId == chatId else {
            appLog("Library scan discarded after reading notes: library changed")
            return summary
        }
        if let fromSnapshot {
            // Newer messages read above win over the snapshot's copy of the same message.
            let read = Set(cloud.map(\.messageId))
            cloud += fromSnapshot.messages.map(\.message).filter { !read.contains($0.messageId) }
            try merge(cloud: cloud, full: false, summary: &summary)
            try applyTrashNotes(messagesSeen: false)
            try applyMetaNotes(only: nil)
            if newest > 0 { UserDefaults.standard.set(Int(newest), forKey: Self.lastScanKey) }
            appLog("Library restored from the index snapshot up to message \(fromSnapshot.upto): \(summary.items) items, \(summary.messages) newer messages read; checking the whole channel next")
            // The channel is the truth: a full scan in the background catches anything deleted since the snapshot.
            // On a freshly logged-in session, wait a minute first so Telegram only sees 1–2 requests right after login.
            let delayFresh = td.isFreshLoginSession
            Task.detached(priority: .utility) { [self] in
                if delayFresh { try? await Task.sleep(nanoseconds: 60_000_000_000) }
                _ = try? await self.scan(full: true)
            }
            return summary
        }
        try merge(cloud: cloud, full: covered, summary: &summary)
        if covered {
            // Notes no longer in the channel: removed by a device whose 30 days were over, or in the Telegram app.
            store.setMeta(Self.lastFullScanAtKey, String(Foundation.Date().timeIntervalSince1970))
            let inChannel = Set(foundNotes.map(\.messageId))
            // Only up to where this scan read: a note sent during the scan is newer, and dropping it would undo that delete.
            try store.removeTrashNotes(messageIds: try store.trashNotes().map(\.messageId).filter { !inChannel.contains($0) && $0 <= newest })
            let metaInChannel = Set(foundMetaNotes.map(\.messageId))
            try store.removeMetaNotes(messageIds: try store.metaNotes().map(\.messageId).filter { !metaInChannel.contains($0) && $0 <= newest })
        }
        try applyTrashNotes(messagesSeen: covered)
        // After the merge, which takes favorites and albums from the captions: notes and waiting changes go on top. A
        // recent scan only touches the items it read and the items in new notes; a full scan checks every one.
        try applyMetaNotes(only: full ? nil : newMetaIds.union(cloud.map(\.meta.id)))
        if covered { UserDefaults.standard.set(summary.orphans.map { NSNumber(value: $0) }, forKey: Self.duplicatesKey) }
        if newest > 0 { UserDefaults.standard.set(Int(newest), forKey: Self.lastScanKey) }
        if covered {
            store.setMeta(Self.restoreCursorKey, nil)
            store.setMeta(Self.restoreCountKey, nil)
            store.setMeta(Self.repairedKey, "1")
            let found = summary
            lock.withLock { lastFullScan = (String(chatId), Foundation.Date(), found) }
        }
        appLog("Library scan (\(full ? "full" : "recent")): \(summary.messages) messages, \(summary.items) items, \(summary.incomplete) incomplete, \(summary.orphans.count) duplicates")
        return summary
    }

    /// Streams Telegram channel history into SQLite one page at a time, saving the paging cursor after every page
    /// so an interrupted restore resumes instead of restarting at 0, and so onboarding can open the gallery after
    /// the first couple of pages (~200 items).
    private func scanChannelProgressive(maxPages: Int?, progress: ((Int) -> Void)?) async throws -> InitialScanResult {
        guard let chatId else { throw LibraryError.noLibrary }
        let startedLocation = self.location
        guard isUnlocked else { throw LibraryError.locked }
        guard let provider = AppEnvironment.shared.storage(for: chatId) as? TelegramProvider else { throw LibraryError.noLibrary }

        let resumeFrom = Int64(store.meta(Self.restoreCursorKey) ?? "") ?? 0
        let resumeCount = Int(store.meta(Self.restoreCountKey) ?? "") ?? 0
        let allowSnapshot = resumeFrom == 0 && !((try? store.hasAnyCloudParts()) ?? false)

        var summary = ScanSummary()
        summary.messages = resumeCount
        var from: Int64 = resumeFrom
        var newest: Int64 = Int64(UserDefaults.standard.integer(forKey: Self.lastScanKey))
        var paging = ScanPaging()
        var reachedEnd = false
        var pagesFetched = 0
        var accumulatedForSnapshot: [CloudMessage] = []

        scanLoop: while true {
            try Task.checkCancellation()
            guard self.location == startedLocation, self.chatId == chatId else {
                appLog("Progressive library restore aborted: library changed")
                return InitialScanResult(summary: summary, continuingInBackground: false)
            }
            if pagesFetched > 0 {
                let paceNs: UInt64 = td.isFreshLoginSession ? 600_000_000 : 250_000_000
                try? await Task.sleep(nanoseconds: paceNs)
            }
            let page: ObjectPage
            do {
                page = try await provider.list(after: from == 0 ? nil : ListCursor(String(from)), pageSize: 100)
            } catch {
                if case .floodWait(let s)? = error.backupKind {
                    AppEnvironment.shared.engine.holdForFlood(s)
                    try await Task.sleep(nanoseconds: UInt64(s) * 1_000_000_000)
                    continue
                }
                throw error
            }
            pagesFetched += 1

            var pageCloud: [CloudMessage] = []
            var pageNotes: [FoundNote] = []
            var pageMetaNotes: [FoundNote] = []
            var pageDeviceObjects: [StoredObject] = []
            var pageThumbs: [Int64: String] = [:]
            var fromSnapshot: IndexSnapshot.Body?

            for object in page.objects {
                guard let messageId = Int64(object.ref.id) else { throw StorageError.integrityMismatch }
                newest = max(newest, messageId)
                summary.messages += 1
                let caption = object.meta.caption
                let date = Int(object.date.timeIntervalSince1970)
                if allowSnapshot, IndexSnapshot.isSnapshot(caption),
                   let snapshot = await readSnapshot(caption: caption, fileId: try await provider.tdFileId(object.ref)) {
                    fromSnapshot = snapshot
                    break
                }
                if TrashLog.isNote(caption) {
                    pageNotes.append(FoundNote(messageId: messageId, date: date, caption: caption, fileId: try await provider.tdFileId(object.ref)))
                    continue
                }
                if MetaLog.isNote(caption) {
                    pageMetaNotes.append(FoundNote(messageId: messageId, date: date, caption: caption, fileId: try await provider.tdFileId(object.ref)))
                    continue
                }
                if DeviceLog.isNote(caption) {
                    pageDeviceObjects.append(object)
                    continue
                }
                guard CaptionCodec.isLelvo(caption) else { continue }
                do {
                    let meta = try CaptionCodec.decode(caption, captionKey: captionKey)
                    if let thumb = object.previewHandle { pageThumbs[messageId] = thumb }
                    pageCloud.append(CloudMessage(messageId: messageId, meta: meta, fileId: object.readHandle ?? "",
                                                  uniqueId: object.contentId ?? "", size: object.size))
                } catch {
                    summary.unreadable += 1
                }
            }

            guard self.location == startedLocation, self.chatId == chatId else {
                appLog("Progressive library restore discarded: library changed")
                return InitialScanResult(summary: summary, continuingInBackground: false)
            }

            if !pageThumbs.isEmpty { thumbnails.record(pageThumbs, chatId: chatId) }
            if !pageNotes.isEmpty { try await readNotes(pageNotes) }
            let newMetaIds = pageMetaNotes.isEmpty ? Set<String>() : try await readMetaNotes(pageMetaNotes)
            if !pageDeviceObjects.isEmpty, let loc = startedLocation {
                LinkedDevicesService.shared.ingest(objects: pageDeviceObjects, full: false, location: loc, captionKey: captionKey)
            }

            if let fromSnapshot {
                var mergedCloud = accumulatedForSnapshot + pageCloud
                let read = Set(mergedCloud.map(\.messageId))
                mergedCloud += fromSnapshot.messages.map(\.message).filter { !read.contains($0.messageId) }
                try merge(cloud: mergedCloud, full: false, summary: &summary)
                try applyTrashNotes(messagesSeen: false)
                try applyMetaNotes(only: nil)
                store.setMeta(Self.restoreCursorKey, nil)
                store.setMeta(Self.restoreCountKey, nil)
                if newest > 0 { UserDefaults.standard.set(Int(newest), forKey: Self.lastScanKey) }
                progress?(summary.messages)
                appLog("Library restored from the index snapshot up to message \(fromSnapshot.upto): \(summary.items) items, \(summary.messages) newer messages read; checking the whole channel next")
                let delayFresh = td.isFreshLoginSession
                Task.detached(priority: .utility) { [self] in
                    if delayFresh { try? await Task.sleep(nanoseconds: 60_000_000_000) }
                    _ = try? await self.scan(full: true)
                }
                return InitialScanResult(summary: summary, continuingInBackground: false)
            }

            if allowSnapshot { accumulatedForSnapshot += pageCloud }
            if !pageCloud.isEmpty {
                var pageSummary = ScanSummary()
                try merge(cloud: pageCloud, full: false, summary: &pageSummary)
                // Link each restored batch to matching photos on this device right away so phone photos
                // never flash as duplicate cloud-only tiles while older pages are still restoring.
                AppEnvironment.shared.engine.relinkRestoredItems()
                summary.items += pageSummary.items
                summary.incomplete += pageSummary.incomplete
            }
            if !pageNotes.isEmpty { try applyTrashNotes(messagesSeen: false) }
            if !newMetaIds.isEmpty || !pageCloud.isEmpty {
                try applyMetaNotes(only: newMetaIds.union(pageCloud.map(\.meta.id)))
            }
            if newest > 0 { UserDefaults.standard.set(Int(newest), forKey: Self.lastScanKey) }

            let nextFrom = ScanPaging.nextFromMessageId(page.next, from: from)
            switch paging.step(from: from, nextFromMessageId: nextFrom, pageWasEmpty: page.objects.isEmpty) {
            case .next(let id):
                from = id
                store.setMeta(Self.restoreCursorKey, String(from))
                store.setMeta(Self.restoreCountKey, String(summary.messages))
            case .finished:
                reachedEnd = true
                break scanLoop
            case .gaveUp:
                break scanLoop
            }

            progress?(summary.messages)
            if let maxPages, pagesFetched >= maxPages {
                appLog("Initial restore batch ready after \(pagesFetched) pages (\(summary.messages) files found); continuing in background")
                return InitialScanResult(summary: summary, continuingInBackground: true)
            }
        }

        if reachedEnd {
            store.setMeta(Self.restoreCursorKey, nil)
            store.setMeta(Self.restoreCountKey, nil)
            store.setMeta(Self.lastFullScanAtKey, String(Foundation.Date().timeIntervalSince1970))
            store.setMeta(Self.repairedKey, "1")
            try applyTrashNotes(messagesSeen: false)
            try applyMetaNotes(only: nil)
            let found = summary
            lock.withLock {
                lastFullScan = (String(chatId), Foundation.Date(), found)
                lastRecentScan = (String(chatId), Foundation.Date(), found)
            }
            progress?(summary.messages)
            appLog("Progressive library restore finished: \(summary.messages) messages scanned")
        }
        return InitialScanResult(summary: summary, continuingInBackground: !reachedEnd && hasPendingRestore)
    }

    /// Newest `createdTime` a Drive listing has seen in this library (seconds since 1970), for quick scans.
    private static let driveSeenUpToKey = "driveSeenUpTo"
    /// A quick scan looks this far back before the newest object seen: an upload that started earlier on another device
    /// can finish later. Anything older still turns up in the weekly full read.
    private static let driveQuickOverlap: TimeInterval = 6 * 3600

    /// Reads a Drive library (CLOUD_FORMAT §10.5) in object order (§10.4), then the same indexer and merge as Telegram.
    /// `full`: the whole folder, and only a listing that reached its end may decide something is gone. Otherwise (the scan
    /// before each backup) only objects created since the last listing, and nothing is ever dropped: no whole-library
    /// read in automatic paths.
    /// Not yet (phase-3-drive.md, stage 2): Recently Deleted and favorites/albums notes on Drive. Their objects are
    /// skipped, never deleted.
    /// Libraries whose header was checked this launch (EDGE_CASES F1).
    private var headerCheckedFor: Set<String> = []

    /// Puts back a Drive library's `library.cg` or its copy in the folder's tags when the user deleted one in Drive
    /// (CLOUD_FORMAT §10.1), once a launch, from the header this unlocked device holds. Never blocks the scan.
    private func repairDriveHeaderOnce(_ provider: DriveProvider, location: LibraryLocation) {
        guard let header, header.encrypted else { return }
        let first = lock.withLock { headerCheckedFor.insert(location.key).inserted }
        guard first else { return }
        let lines = header.messageText.split(whereSeparator: \.isNewline).map(String.init)
        let staging = AppEnvironment.shared.stagingDirectory
        Task.detached(priority: .utility) { [self] in
            do {
                let done = try await provider.repairHeader(lines, staging: staging)
                if done.contains(.file) { appLog("Put back this Google Drive library's key file (library.cg), which was missing") }
                if done.contains(.copy) { appLog("Saved a spare copy of this Google Drive library's key file") }
            } catch {
                // Offline or Drive busy: try again on the next scan.
                lock.withLock { _ = headerCheckedFor.remove(location.key) }
            }
        }
    }

    /// Reads Google Drive in pages so onboarding can open the timeline within seconds, then continues restoring
    /// remaining pages in the background while persisting each batch to SQLite.
    private func scanDriveProgressive(maxPages: Int?, progress: ((Int) -> Void)?) async throws -> InitialScanResult {
        guard let startedLocation = location, startedLocation.isCloudFolder else { throw LibraryError.noLibrary }
        guard isUnlocked else { throw LibraryError.locked }
        guard let provider = AppEnvironment.shared.storage(for: startedLocation) else { throw StorageError.authExpired }

        if let driveProvider = provider as? DriveProvider {
            repairDriveHeaderOnce(driveProvider, location: startedLocation)
        }
        var cursor: ListCursor? = store.meta(Self.restoreCursorKey).map(ListCursor.init)
        let resumeCount = Int(store.meta(Self.restoreCountKey) ?? "") ?? 0
        var summary = ScanSummary()
        summary.messages = resumeCount
        var newestSeen = store.meta(Self.driveSeenUpToKey).flatMap(Double.init).map(Foundation.Date.init(timeIntervalSince1970:)) ?? .distantPast
        var reachedEnd = false
        var pagesFetched = 0

        while true {
            try Task.checkCancellation()
            guard self.location == startedLocation else {
                appLog("Progressive Drive restore aborted: library changed")
                return InitialScanResult(summary: summary, continuingInBackground: false)
            }
            // Fetch a small first batch so the timeline opens right away, then larger pages in the background.
            let pageSize = maxPages != nil ? 200 : 1000
            let page = try await provider.list(after: cursor, pageSize: pageSize)
            pagesFetched += 1
            summary.messages += page.objects.count

            let keyed = page.objects.map { (DriveFormat.OrderKey(created: $0.date, fileId: $0.ref.id), $0) }
            let ranks = DriveFormat.orderedRanks(keyed.map(\.0))
            var pageCloud: [CloudMessage] = []
            var pageTrash: [StoredObject] = []
            var pageMeta: [StoredObject] = []
            var pageDevices: [StoredObject] = []
            for (key, object) in keyed {
                if object.date > newestSeen { newestSeen = object.date }
                let caption = object.meta.caption
                if TrashLog.isNote(caption) { pageTrash.append(object); continue }
                if MetaLog.isNote(caption) { pageMeta.append(object); continue }
                if DeviceLog.isNote(caption) { pageDevices.append(object); continue }
                guard CaptionCodec.isLelvo(caption) else { continue }
                do {
                    let meta = try CaptionCodec.decode(caption, captionKey: captionKey)
                    pageCloud.append(CloudMessage(messageId: ranks[key] ?? 0, meta: meta, fileId: "", uniqueId: "", size: object.size,
                                                  objectRef: object.ref))
                } catch {
                    summary.unreadable += 1
                }
            }

            guard self.location == startedLocation else {
                appLog("Progressive Drive restore discarded: library changed")
                return InitialScanResult(summary: summary, continuingInBackground: false)
            }

            if !pageCloud.isEmpty {
                var pageSummary = ScanSummary()
                try merge(cloud: pageCloud, full: false, summary: &pageSummary)
                AppEnvironment.shared.engine.relinkRestoredItems()
                summary.items += pageSummary.items
                summary.incomplete += pageSummary.incomplete
            }
            if !pageTrash.isEmpty {
                try await readDriveTrashNotes(pageTrash, provider: provider)
                try applyTrashNotes(messagesSeen: false)
            }
            let newMetaIds = pageMeta.isEmpty ? Set<String>() : try await readDriveMetaNotes(pageMeta, provider: provider)
            if !pageDevices.isEmpty {
                LinkedDevicesService.shared.ingest(objects: pageDevices, full: false, location: startedLocation, captionKey: captionKey)
            }
            if !newMetaIds.isEmpty || !pageCloud.isEmpty {
                try applyMetaNotes(only: newMetaIds.union(pageCloud.map(\.meta.id)))
            }
            if newestSeen > .distantPast {
                store.setMeta(Self.driveSeenUpToKey, String(newestSeen.timeIntervalSince1970))
            }

            if let next = page.next {
                cursor = next
                store.setMeta(Self.restoreCursorKey, next.value)
                store.setMeta(Self.restoreCountKey, String(summary.messages))
            } else {
                reachedEnd = true
                break
            }

            progress?(summary.messages)
            if let maxPages, pagesFetched >= maxPages {
                appLog("Initial Drive restore batch ready after \(pagesFetched) page (\(summary.messages) files found); continuing in background")
                return InitialScanResult(summary: summary, continuingInBackground: true)
            }
        }

        if reachedEnd {
            store.setMeta(Self.restoreCursorKey, nil)
            store.setMeta(Self.restoreCountKey, nil)
            store.setMeta(Self.lastFullScanAtKey, String(Foundation.Date().timeIntervalSince1970))
            store.setMeta(Self.repairedKey, "1")
            try applyTrashNotes(messagesSeen: false)
            try applyMetaNotes(only: nil)
            let found = summary
            lock.withLock {
                lastFullScan = (startedLocation.key, Foundation.Date(), found)
                lastRecentScan = (startedLocation.key, Foundation.Date(), found)
            }
            progress?(summary.messages)
            appLog("Progressive \(StorageWords(kind: startedLocation.kind).name) restore finished: \(summary.messages) objects scanned")
            if let driveProvider = provider as? DriveProvider {
                await followDriveChanges(driveProvider)
            }
        }
        return InitialScanResult(summary: summary, continuingInBackground: !reachedEnd && hasPendingRestore)
    }

    private func scanDrive(full requestedFull: Bool, progress: ((Int) -> Void)?) async throws -> ScanSummary {
        guard let location, location.isCloudFolder else { throw LibraryError.noLibrary }
        guard isUnlocked else { throw LibraryError.locked }
        guard let provider = AppEnvironment.shared.storage(for: location) else { throw StorageError.authExpired }
        let scanStarted = Foundation.Date()
        let driveProvider = provider as? DriveProvider
        if let driveProvider {
            repairDriveHeaderOnce(driveProvider, location: location)
        }
        let seenUpTo = store.meta(Self.driveSeenUpToKey).flatMap(Double.init).map(Foundation.Date.init(timeIntervalSince1970:))
        // Drive supports incremental `listCreated(after:)`; Dropbox and OneDrive use fast catalog-cached full listing.
        let full = driveProvider == nil || requestedFull || seenUpTo == nil || store.meta(Self.repairedKey) == nil
        let since = seenUpTo.map { $0.addingTimeInterval(-Self.driveQuickOverlap) }
        var summary = ScanSummary()
        var objects: [StoredObject] = []
        var cursor: ListCursor?
        var reachedEnd = false
        while true {
            try Task.checkCancellation()
            let page: ObjectPage
            if let driveProvider, !full, let since {
                page = try await driveProvider.listCreated(after: since, cursor: cursor, pageSize: 1000)
            } else {
                page = try await provider.list(after: cursor, pageSize: 1000)
            }
            objects += page.objects
            summary.messages = objects.count
            progress?(summary.messages)
            guard let next = page.next else { reachedEnd = true; break }
            cursor = next
        }
        // Object order in place of message ids: lowest rank = first copy of a part, kept by the indexer.
        let keyed = objects.map { (DriveFormat.OrderKey(created: $0.date, fileId: $0.ref.id), $0) }
        let ranks = DriveFormat.orderedRanks(keyed.map(\.0))
        var cloud: [CloudMessage] = []
        var trashFound: [StoredObject] = []
        var metaFound: [StoredObject] = []
        var deviceFound: [StoredObject] = []
        for (key, object) in keyed {
            let caption = object.meta.caption
            if TrashLog.isNote(caption) { trashFound.append(object); continue }
            if MetaLog.isNote(caption) { metaFound.append(object); continue }
            if DeviceLog.isNote(caption) { deviceFound.append(object); continue }
            guard CaptionCodec.isLelvo(caption) else { continue }
            do {
                let meta = try CaptionCodec.decode(caption, captionKey: captionKey)
                cloud.append(CloudMessage(messageId: ranks[key] ?? 0, meta: meta, fileId: "", uniqueId: "", size: object.size,
                                          objectRef: object.ref))
            } catch {
                summary.unreadable += 1
            }
        }
        // Only a full listing Drive says is complete may decide that something is gone.
        let covered = full && reachedEnd
        guard self.location == location else {
            appLog("Drive library read discarded: library changed")
            return summary
        }
        try merge(cloud: cloud, full: covered, summary: &summary)
        // Ranks mean nothing after this listing: duplicates on Drive are not recorded for removal.
        summary.orphans = []
        if !trashFound.isEmpty { try await readDriveTrashNotes(trashFound, provider: provider) }
        if full { skippedMetaNotes = false }
        let newMetaIds = metaFound.isEmpty ? Set<String>() : try await readDriveMetaNotes(metaFound, provider: provider)
        LinkedDevicesService.shared.ingest(objects: deviceFound, full: covered, location: location, captionKey: captionKey)
        guard self.location == location else {
            appLog("Drive library read discarded after reading notes: library changed")
            return summary
        }
        if covered {
            // Notes no longer in Drive (removed after 30 days, compacted, or deleted while changes token was missing).
            // Cap the cutoff at `scanStarted` (and newest listed object) so a note sent while listing is never pruned.
            let cutoff = min(scanStarted, objects.map(\.date).max() ?? scanStarted)
            let trashInDrive = Set(trashFound.map(\.ref.id))
            let staleTrash = try store.trashNotes().filter { !$0.storageKey.isEmpty && !trashInDrive.contains($0.storageKey) && $0.date <= cutoff }.map(\.storageKey)
            if !staleTrash.isEmpty { try store.removeTrashNotes(keys: staleTrash) }
            let metaInDrive = Set(metaFound.map(\.ref.id))
            let staleMeta = try store.metaNotes().filter { !$0.storageKey.isEmpty && !metaInDrive.contains($0.storageKey) && $0.date <= cutoff }.map(\.storageKey)
            if !staleMeta.isEmpty { try store.removeMetaNotes(keys: staleMeta) }
        }
        try applyTrashNotes(messagesSeen: covered)
        try applyMetaNotes(only: full ? nil : newMetaIds.union(cloud.map(\.meta.id)))
        if let newest = objects.map(\.date).max(), newest > (seenUpTo ?? .distantPast) {
            store.setMeta(Self.driveSeenUpToKey, String(newest.timeIntervalSince1970))
        }
        if covered {
            store.setMeta(Self.lastFullScanAtKey, String(Foundation.Date().timeIntervalSince1970))
            store.setMeta(Self.repairedKey, "1")
            let found = summary
            lock.withLock { lastFullScan = (location.key, Foundation.Date(), found) }
        }
        appLog("\(StorageWords(kind: location.kind).name) library read (\(full ? "full" : "recent")): \(summary.messages) objects, \(summary.items) items, \(summary.incomplete) incomplete")
        if let driveProvider {
            await followDriveChanges(driveProvider)
        }
        return summary
    }

    /// Downloads unread Recently Deleted notes from a cloud-folder provider (docs/CLOUD_FORMAT.md §10.2, §10.4).
    private func readDriveTrashNotes(_ found: [StoredObject], provider: any StorageProvider) async throws {
        let known = Set(try store.trashNotes().map(\.storageKey))
        for obj in found where !known.contains(obj.ref.id) {
            let captionText = obj.meta.caption
            guard isEncrypted == captionText.hasPrefix(TrashLog.encryptedPrefix),
                  let caption = TrashLog.parseCaption(captionText, captionKey: captionKey),
                  obj.size > 0 else {
                AppLog.shared.warn("Skipped a Recently Deleted note that can't be read")
                continue
            }
            var data = try await provider.read(obj.ref, range: 0..<obj.size, priority: 32)
            if isEncrypted {
                guard let master = keys?.master, let opened = try? FileCrypto.decrypt(data: data, masterKey: master) else {
                    AppLog.shared.warn("Skipped a Recently Deleted note that can't be opened")
                    continue
                }
                data = opened
            }
            guard let body = TrashLog.read(data, caption: caption) else {
                AppLog.shared.warn("Skipped a Recently Deleted note that doesn't check out")
                continue
            }
            try store.addTrashNote(TrashLog.Note(messageId: 0, date: obj.date, op: body.op, ids: body.ids, objectId: obj.ref.id))
        }
    }

    /// Downloads unread favorites, albums and Locked Folder notes from a cloud-folder provider (docs/CLOUD_FORMAT.md §10.2, §10.4).
    private func readDriveMetaNotes(_ found: [StoredObject], provider: any StorageProvider) async throws -> Set<String> {
        let known = Set(try store.metaNotes().map(\.storageKey))
        var touched = Set<String>()
        for obj in found where !known.contains(obj.ref.id) {
            let captionText = obj.meta.caption
            guard isEncrypted == captionText.hasPrefix(MetaLog.encryptedPrefix),
                  let caption = MetaLog.parseCaption(captionText, captionKey: captionKey),
                  obj.size > 0 else {
                skippedMetaNotes = true
                AppLog.shared.warn("Skipped a favorites and albums note that can't be read")
                continue
            }
            var data = try await provider.read(obj.ref, range: 0..<obj.size, priority: 32)
            if isEncrypted {
                guard let master = keys?.master, let opened = try? FileCrypto.decrypt(data: data, masterKey: master) else {
                    skippedMetaNotes = true
                    AppLog.shared.warn("Skipped a favorites and albums note that can't be opened")
                    continue
                }
                data = opened
            }
            guard let body = MetaLog.read(data, caption: caption) else {
                skippedMetaNotes = true
                AppLog.shared.warn("Skipped a favorites, albums or Locked Folder note that doesn't check out")
                continue
            }
            try store.addMetaNote(MetaLog.Note(messageId: 0, date: obj.date, op: body.op, ids: body.ids, album: body.album, objectId: obj.ref.id))
            touched.formUnion(body.ids)
        }
        return touched
    }

    private static let driveChangesKey = "driveChangesToken"

    /// Files deleted or trashed in Drive since the last look (the Drive website, another device: EDGE_CASES F9). A
    /// listing only finds new files, so without this an item deleted on the website stayed "backed up" until the
    /// weekly full scan. Offline or Drive busy: the next scan tries again.
    private func followDriveChanges(_ provider: DriveProvider) async {
        do {
            guard let found = try await provider.goneSince(store.meta(Self.driveChangesKey)) else {
                // Drive no longer knows where this device was: the next scan reads the whole library, which finds it.
                store.setMeta(Self.driveChangesKey, nil)
                store.setMeta(Self.repairedKey, nil)
                return
            }
            if !found.gone.isEmpty {
                let knownTrash = Set((try? store.trashNotes().map(\.storageKey)) ?? [])
                let removedTrash = !found.gone.isDisjoint(with: knownTrash)
                try? store.removeTrashNotes(keys: found.gone)
                try? store.removeMetaNotes(keys: found.gone)
                applyDriveDeletes(found.gone)
                // Run after `scanDrive` returns and releases `scanGate` — `followOtherDevice` calls `scan(full: false)`
                // which would otherwise deadlock waiting on the same gate.
                if removedTrash { Task.detached { await TrashSync.shared.followOtherDevice() } }
            }
            store.setMeta(Self.driveChangesKey, found.next)
        } catch {
            AppLog.shared.warn("Couldn't check Google Drive for changes: \(error.localizedDescription)")
        }
    }

    /// `applyDeletes` for a Drive library: the same rules as a full scan for the items that owned these files.
    private func applyDriveDeletes(_ objects: Set<String>) {
        guard let items = try? store.allItems() else { return }
        var changed: [MediaItem] = []
        var removed = 0
        for item in items {
            switch LibraryIndexer.afterDeleting(objects: objects, from: item) {
            case .unchanged: break
            case .update(let rebuilt): changed.append(rebuilt)
            case .remove:
                if item.status == .trashed { try? store.forgetDeletedItem(item) } else { try? store.delete(id: item.id) }
                removed += 1
            }
        }
        try? store.upsert(changed)
        if !changed.isEmpty || removed > 0 {
            appLog("Deleted in Google Drive outside this device: \(removed) items removed, \(changed.count) updated")
        }
    }

    // MARK: - Recently Deleted across devices (docs/CLOUD_FORMAT.md §7.2)

    private static let lastFullScanAtKey = "lastChannelFullScanAt"

    private struct FoundNote {
        let messageId: Int64
        let date: Int
        let caption: String
        /// TDLib's local file id, for downloading the note.
        let fileId: Int
    }

    /// Brings this device up to date before a decision that depends on it. Throws when that can't be done.
    func catchUp() async throws {
        // Opening the chat makes TDLib ask Telegram what changed while it wasn't listening.
        if let chatId { await td.openChat(chatId) }
        let last = store.meta(Self.lastFullScanAtKey).flatMap(Double.init).map(Foundation.Date.init(timeIntervalSince1970:))
        try await scan(full: TrashLog.needsFullScan(lastFullScan: last, now: Foundation.Date()))
    }

    /// Downloads notes this device hasn't read. A network failure throws; a note that is damaged or from a newer version
    /// is skipped, which changes nothing.
    private func readNotes(_ found: [FoundNote]) async throws {
        let known = Set(try store.trashNotes().map(\.messageId))
        for note in found where !known.contains(note.messageId) {
            guard isEncrypted == note.caption.hasPrefix(TrashLog.encryptedPrefix),
                  let caption = TrashLog.parseCaption(note.caption, captionKey: captionKey) else {
                AppLog.shared.warn("Skipped a Recently Deleted note that can't be read")
                continue
            }
            let path: URL
            var floodRetries = 0
            while true {
                do {
                    path = try await td.download(fileId: note.fileId, priority: 32)
                    break
                } catch {
                    let mapped = error.asTD
                    guard case .floodWait(let s)? = (mapped as? TDServiceError)?.kind, floodRetries < 5 else { throw mapped }
                    floodRetries += 1
                    AppEnvironment.shared.engine.holdForFlood(s)
                    try await Task.sleep(nanoseconds: UInt64(s) * 1_000_000_000)
                }
            }
            defer { Task { await td.deleteLocalCopy(fileId: note.fileId) } }
            var data = try Data(contentsOf: path)
            if isEncrypted {
                guard let master = keys?.master, let opened = try? FileCrypto.decrypt(data: data, masterKey: master) else {
                    AppLog.shared.warn("Skipped a Recently Deleted note that can't be opened")
                    continue
                }
                data = opened
            }
            guard let body = TrashLog.read(data, caption: caption) else {
                AppLog.shared.warn("Skipped a Recently Deleted note that doesn't check out")
                continue
            }
            try store.addTrashNote(TrashLog.Note(messageId: note.messageId, date: Foundation.Date(timeIntervalSince1970: TimeInterval(note.date)),
                                                 op: body.op, ids: body.ids))
        }
    }

    /// Makes the index follow the newest note of each item. Notes stay stored, so one that arrived before its photo, or
    /// during its upload, takes effect later. Changes this device hasn't sent yet are newer than any note.
    func applyTrashNotes(messagesSeen: Bool) throws {
        let earlier = try store.trashNotes()
        guard !earlier.isEmpty else { return }
        // This order, as a send may finish meanwhile: an item's change is queued with it, and its note is stored before the
        // row goes. So each item read here is either in `waiting` or its note is in `notes`.
        let items = try store.items(ids: Array(TrashLog.latest(earlier).keys))
        let waiting = try location.map { Set(try store.queuedTrashChanges(libraryKey: $0.key).values.flatMap { $0 }) } ?? []
        let notes = try store.trashNotes()
        let newest = TrashLog.latest(notes)
        var changed: [MediaItem] = []
        var removed = 0
        for item in items where newest[item.id] != nil && !waiting.contains(item.id) {
            guard let note = newest[item.id] else { continue }
            let action = TrashLog.action(for: item, note: note, messagesSeen: messagesSeen)
            if action == .remove {
                try store.forgetDeletedItem(item)
                removed += 1
                continue
            }
            var updated = item
            if TrashLog.apply(action, to: &updated) { changed.append(updated) }
        }
        try store.upsert(changed)
        if !changed.isEmpty || removed > 0 { appLog("Recently Deleted synced: \(changed.count) items updated, \(removed) removed") }
    }

    /// Sends one note and records it. Only a note the storage confirmed counts.
    func sendTrashNote(_ op: TrashLog.Op, itemIds: [String], location: LibraryLocation) async throws {
        // These ids belong to that library; a switch while this waited must not send them to the new one.
        guard self.location?.isSameLibrary(as: location) == true else { throw LibraryError.noLibrary }
        guard isUnlocked else { throw LibraryError.locked }
        let plain = try TrashLog.encode(TrashLog.Body(op: op, ids: itemIds))
        let caption = try TrashLog.caption(.init(n: itemIds.count, h: IndexCodec.sha256Hex(plain)), captionKey: captionKey)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("note-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let isCloud = location.isCloudFolder
        let fileName = isCloud ? DriveFormat.newObjectName() : (isEncrypted ? "recently-deleted.cge" : "recently-deleted.json")
        let url = dir.appendingPathComponent(fileName)
        let bytes: Data
        if isEncrypted {
            guard let master = keys?.master else { throw LibraryError.locked }
            bytes = try FileCrypto.encrypt(data: plain, masterKey: master)
        } else {
            bytes = plain
        }
        try bytes.write(to: url)
        let size = Int64(bytes.count)
        switch location {
        case .telegram(let chatId):
            let message = try await td.sendDocument(chatId: chatId, fileURL: url, caption: caption, thumbnail: nil)
            guard case .messageDocument(let doc) = message.content, doc.document.document.size == size else {
                try? await td.deleteMessages(chatId: chatId, ids: [message.id])
                throw TDServiceError.notReady
            }
            guard self.location?.isSameLibrary(as: location) == true else { throw LibraryError.noLibrary }
            try store.addTrashNote(TrashLog.Note(messageId: message.id, date: Foundation.Date(timeIntervalSince1970: TimeInterval(message.date)),
                                                 op: op, ids: itemIds))
            await td.deleteLocalCopy(fileId: doc.document.document.id)
        case .drive, .dropbox, .onedrive, .s3, .webdav:
            guard let provider = AppEnvironment.shared.storage(for: location) else { throw LibraryError.noLibrary }
            let outgoing = OutgoingObject(name: fileName, file: url, size: size, meta: .caption(caption),
                                          sha256: IndexCodec.sha256Hex(bytes))
            let stored = try await provider.put(outgoing) { _ in }
            guard StorageConfirmation.confirms(stored, sent: outgoing, requireChecksum: provider.limits.requiresChecksum) else {
                try? await provider.delete([stored.ref])
                throw StorageError.integrityMismatch
            }
            guard self.location?.isSameLibrary(as: location) == true else { throw LibraryError.noLibrary }
            try store.addTrashNote(TrashLog.Note(messageId: 0, date: stored.date, op: op, ids: itemIds, objectId: stored.ref.id))
        }
        appLog("Sent a Recently Deleted note: \(op.rawValue), \(itemIds.count) items")
    }

    // MARK: - Favorites and albums across devices (docs/CLOUD_FORMAT.md §7.3)

    /// Downloads favorites and albums notes this device hasn't read. A network failure throws; a damaged note or one
    /// from a newer version is skipped, which changes nothing.
    /// Whether the last read skipped a favorites and albums note (damaged, or from a newer version). Compaction waits,
    /// so it can't overwrite what such a note says.
    private(set) var skippedMetaNotes = false

    /// Returns the items the new notes are about.
    @discardableResult
    private func readMetaNotes(_ found: [FoundNote]) async throws -> Set<String> {
        let known = Set(try store.metaNotes().map(\.messageId))
        var touched = Set<String>()
        for note in found where !known.contains(note.messageId) {
            guard isEncrypted == note.caption.hasPrefix(MetaLog.encryptedPrefix),
                  let caption = MetaLog.parseCaption(note.caption, captionKey: captionKey) else {
                skippedMetaNotes = true
                AppLog.shared.warn("Skipped a favorites and albums note that can't be read")
                continue
            }
            let path: URL
            var floodRetries = 0
            while true {
                do {
                    path = try await td.download(fileId: note.fileId, priority: 32)
                    break
                } catch {
                    let mapped = error.asTD
                    guard case .floodWait(let s)? = (mapped as? TDServiceError)?.kind, floodRetries < 5 else { throw mapped }
                    floodRetries += 1
                    AppEnvironment.shared.engine.holdForFlood(s)
                    try await Task.sleep(nanoseconds: UInt64(s) * 1_000_000_000)
                }
            }
            defer { Task { await td.deleteLocalCopy(fileId: note.fileId) } }
            var data = try Data(contentsOf: path)
            if isEncrypted {
                guard let master = keys?.master, let opened = try? FileCrypto.decrypt(data: data, masterKey: master) else {
                    skippedMetaNotes = true
                AppLog.shared.warn("Skipped a favorites and albums note that can't be opened")
                    continue
                }
                data = opened
            }
            guard let body = MetaLog.read(data, caption: caption) else {
                skippedMetaNotes = true
                // Hash / id-count mismatch: keep going, but a later full scan (Locked Folder open) re-reads these.
                AppLog.shared.warn("Skipped a favorites, albums or Locked Folder note that doesn't check out (message \(note.messageId))")
                continue
            }
            try store.addMetaNote(MetaLog.Note(messageId: note.messageId, date: Foundation.Date(timeIntervalSince1970: TimeInterval(note.date)),
                                               op: body.op, ids: body.ids, album: body.album))
            touched.formUnion(body.ids)
        }
        return touched
    }

    /// Makes each item's favorite and albums follow its newest notes, with changes this device hasn't sent yet on top.
    /// Each item is changed in place, so an upload finishing meanwhile isn't undone. `only`: just these items (and any
    /// with changes waiting), so a live update while another device backs up doesn't walk every noted item.
    func applyMetaNotes(only: Set<String>? = nil) throws {
        let notes = try store.metaNotes()
        let waiting = try location.map { try store.queuedMetaChanges(libraryKey: $0.key) } ?? [:]
        guard !notes.isEmpty || !waiting.isEmpty else { return }
        let latest = MetaLog.latest(notes)
        var ids = only.map { $0.intersection(latest.keys) } ?? Set(latest.keys)
        ids.formUnion(waiting.keys)
        guard !ids.isEmpty else { return }
        var changed = 0
        for item in try store.items(ids: Array(ids)) {
            let values = MetaLog.values(for: item.id, latest: latest, waiting: waiting[item.id])
            var copy = item
            guard MetaLog.apply(values, to: &copy) else { continue }
            _ = try store.update(id: item.id) { MetaLog.apply(values, to: &$0) }
            changed += 1
        }
        if changed > 0 {
            appLog("Favorites, albums and Locked Folder synced: \(changed) items updated")
            // Gallery / Locked Folder refresh off LibraryStore.didChange; also poke the session store so the
            // Mac sidebar count and Locked empty-state update without waiting for the next timeline rebuild.
            Task { @MainActor in
                LockedFolderStore.shared.refreshSyncedLockedIds()
                NotificationCenter.default.post(name: LockedFolderStore.didChange, object: nil)
            }
        }
    }

    /// Sends one favorites and albums note and records it. Only a note the storage confirmed counts.
    func sendMetaNote(_ body: MetaLog.Body, location: LibraryLocation) async throws {
        guard self.location?.isSameLibrary(as: location) == true else { throw LibraryError.noLibrary }
        guard isUnlocked else { throw LibraryError.locked }
        let plain = try MetaLog.encode(body)
        let caption = try MetaLog.caption(.init(n: body.ids.count, h: IndexCodec.sha256Hex(plain)), captionKey: captionKey)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("note-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let isCloud = location.isCloudFolder
        let fileName = isCloud ? DriveFormat.newObjectName() : (isEncrypted ? "favorites-albums.cge" : "favorites-albums.json")
        let url = dir.appendingPathComponent(fileName)
        let bytes: Data
        if isEncrypted {
            guard let master = keys?.master else { throw LibraryError.locked }
            bytes = try FileCrypto.encrypt(data: plain, masterKey: master)
        } else {
            bytes = plain
        }
        try bytes.write(to: url)
        let size = Int64(bytes.count)
        switch location {
        case .telegram(let chatId):
            let message = try await td.sendDocument(chatId: chatId, fileURL: url, caption: caption, thumbnail: nil)
            guard case .messageDocument(let doc) = message.content, doc.document.document.size == size else {
                try? await td.deleteMessages(chatId: chatId, ids: [message.id])
                throw TDServiceError.notReady
            }
            guard self.location?.isSameLibrary(as: location) == true else { throw LibraryError.noLibrary }
            try store.addMetaNote(MetaLog.Note(messageId: message.id, date: Foundation.Date(timeIntervalSince1970: TimeInterval(message.date)),
                                               op: body.op, ids: body.ids, album: body.album))
            await td.deleteLocalCopy(fileId: doc.document.document.id)
        case .drive, .dropbox, .onedrive, .s3, .webdav:
            guard let provider = AppEnvironment.shared.storage(for: location) else { throw LibraryError.noLibrary }
            let outgoing = OutgoingObject(name: fileName, file: url, size: size, meta: .caption(caption),
                                          sha256: IndexCodec.sha256Hex(bytes))
            let stored = try await provider.put(outgoing) { _ in }
            guard StorageConfirmation.confirms(stored, sent: outgoing, requireChecksum: provider.limits.requiresChecksum) else {
                try? await provider.delete([stored.ref])
                throw StorageError.integrityMismatch
            }
            guard self.location?.isSameLibrary(as: location) == true else { throw LibraryError.noLibrary }
            try store.addMetaNote(MetaLog.Note(messageId: 0, date: stored.date, op: body.op, ids: body.ids, album: body.album,
                                               objectId: stored.ref.id))
        }
        appLog("Sent a favorites and albums note: \(body.op.rawValue), \(body.ids.count) items")
    }

    // MARK: - Live changes from the other device

    /// Message ids deleted elsewhere, waiting for `applyDeletes`.
    private var pendingDeletes = Set<Int64>()
    private var liveScanScheduled = false, deletesScheduled = false

    /// Uploads and deletes made on the user's other device show here while the app is open, instead of at the next scan.
    /// Both are batched over a second: a backup on the other device sends a message every few seconds, and a bulk delete
    /// arrives in many updates. Scans stay the catch-up path for whatever happened while the app wasn't running.
    private func channelChanged(_ event: TDService.ChannelEvent) {
        switch event {
        case .added(let chat):
            guard chat == chatId else { return }
            let start: Bool = lock.withLock {
                defer { liveScanScheduled = true }
                return !liveScanScheduled
            }
            guard start else { return }
            Task.detached(priority: .utility) { [self] in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                lock.withLock { liveScanScheduled = false }
                guard isConfigured, isUnlocked else { return }
                if (try? await scan(full: false)) != nil {
                    _ = AppEnvironment.shared.engine.relinkRestoredItems()
                }
            }
        case .deleted(let chat, let ids):
            guard chat == chatId, !ids.isEmpty else { return }
            let start: Bool = lock.withLock {
                pendingDeletes.formUnion(ids)
                defer { deletesScheduled = true }
                return !deletesScheduled
            }
            guard start else { return }
            Task.detached(priority: .utility) { [self] in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                applyDeletes()
            }
        }
    }

    /// Applies the same rules as a full scan to the items that owned the deleted messages (this device's own deletes are
    /// filtered out by `TDService`).
    private func applyDeletes() {
        let ids: Set<Int64> = lock.withLock {
            defer { pendingDeletes.removeAll(); deletesScheduled = false }
            return pendingDeletes
        }
        let notesBefore = (try? store.trashNotes().count) ?? 0
        try? store.removeTrashNotes(messageIds: ids)
        // Favorites and albums notes go only once newer ones decide everything they did: nothing to follow.
        try? store.removeMetaNotes(messageIds: ids)
        // A note went: the other device recovered or deleted these items, so this one must follow.
        if ((try? store.trashNotes().count) ?? 0) < notesBefore {
            Task.detached(priority: .utility) { await TrashSync.shared.followOtherDevice() }
        }
        guard let items = try? store.allItems() else { return }
        var changed: [MediaItem] = []
        var removed = 0
        for item in items {
            switch LibraryIndexer.afterDeleting(ids, from: item) {
            case .unchanged: break
            case .update(let rebuilt): changed.append(rebuilt)
            case .remove:
                if item.status == .trashed { try? store.forgetDeletedItem(item) } else { try? store.delete(id: item.id) }
                removed += 1
            }
        }
        try? store.upsert(changed)
        if !changed.isEmpty || removed > 0 {
            appLog("Deleted on another device: \(ids.count) messages, \(removed) items removed, \(changed.count) updated")
        }
    }

    // MARK: - Index snapshots (docs/CLOUD_FORMAT.md §7.1)

    private static let snapshotMessageKey = "indexSnapshotMessageId"
    private static let snapshotUptoKey = "indexSnapshotUpto"
    /// A new snapshot after this many Lelvo messages not in the last one (or the first once a library is this big).
    static let snapshotEvery = 500

    /// Downloads and checks a snapshot; nil (and a full scan instead) when anything about it is off.
    private func readSnapshot(caption: String, fileId: Int) async -> IndexSnapshot.Body? {
        guard isEncrypted == caption.hasPrefix(IndexSnapshot.encryptedPrefix),
              let info = IndexSnapshot.parseCaption(caption, captionKey: captionKey) else { return nil }
        do {
            let path = try await td.download(fileId: fileId, priority: 32)
            defer { Task { await self.td.deleteLocalCopy(fileId: fileId) } }
            let size = ((try? FileManager.default.attributesOfItem(atPath: path.path)[.size]) as? NSNumber)?.int64Value ?? 0
            guard size > 0, size <= 64 << 20 else { return nil }
            var data = try Data(contentsOf: path)
            if isEncrypted {
                guard let master = keys?.master else { return nil }
                data = try FileCrypto.decrypt(data: data, masterKey: master)
            }
            guard IndexCodec.sha256Hex(data) == info.h else {
                AppLog.shared.warn("Index snapshot doesn't match its checksum; reading the whole channel instead")
                return nil
            }
            let body = try IndexSnapshot.decode(data)
            guard body.upto == info.upto, body.messages.count == info.n,
                  body.messages.allSatisfy({ $0.m <= body.upto && $0.c.v == 1 && UUID(uuidString: $0.c.id) != nil && $0.c.h.count == 64 && (!isEncrypted || $0.c.isEncrypted) }) else {
                return nil
            }
            return body
        } catch {
            AppLog.shared.warn("Couldn't read the index snapshot (\(error.localizedDescription)); reading the whole channel instead")
            return nil
        }
    }

    /// After a backup run: uploads a new snapshot when enough has changed since the last one, then deletes the previous
    /// one. Optional: a failure only means a new device reads more of the channel.
    func writeSnapshotIfDue() async {
        guard let chatId, isUnlocked, !DemoMode.isActive else { return }
        let items = (try? store.allItems()) ?? []
        let known = items.flatMap { ($0.cloudParts ?? [:]).values.flatMap { $0.map(\.messageId) } }
        guard let upto = known.max() else { return }
        let lastUpto = Int64(store.meta(Self.snapshotUptoKey) ?? "") ?? 0
        let newer = known.filter { $0 > lastUpto }.count
        guard newer >= Self.snapshotEvery else { return }
        let started = Date()
        let body = IndexSnapshot.body(items: items, upto: upto)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("snapshot-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let plain = try IndexSnapshot.encode(body)
            let caption = try IndexSnapshot.caption(.init(upto: upto, n: body.messages.count, h: IndexCodec.sha256Hex(plain)), captionKey: captionKey)
            let url = dir.appendingPathComponent(isEncrypted ? "library-index.cge" : "library-index.json.deflate")
            if isEncrypted {
                guard let master = keys?.master else { return }
                try FileCrypto.encrypt(data: plain, masterKey: master).write(to: url)
            } else {
                try plain.write(to: url)
            }
            let size = try CloudUploader.size(of: url)
            var sentMessage: Message?
            try await AppEnvironment.shared.engine.withNoteSlot { [td] in
                sentMessage = try await td.sendDocument(chatId: chatId, fileURL: url, caption: caption, thumbnail: nil)
            }
            guard let message = sentMessage,
                  case .messageDocument(let doc) = message.content, doc.document.document.size == size else {
                if let id = sentMessage?.id { try? await td.deleteMessages(chatId: chatId, ids: [id]) }
                return
            }
            let previous = Int64(store.meta(Self.snapshotMessageKey) ?? "")
            store.setMeta(Self.snapshotMessageKey, String(message.id))
            store.setMeta(Self.snapshotUptoKey, String(upto))
            if let previous { try? await td.deleteMessages(chatId: chatId, ids: [previous]) }
            await td.deleteLocalCopy(fileId: doc.document.document.id)
            appLog(String(format: "Uploaded the index snapshot: %d messages up to %lld, %@, in %.1f s",
                          body.messages.count, upto, Format.bytes(size), Date().timeIntervalSince(started)))
        } catch {
            AppLog.shared.warn("Index snapshot not uploaded: \(error.localizedDescription)")
        }
    }

    /// Merges scanned items into the store, keeping local links (asset identifiers) and pending work.
    private func merge(cloud: [CloudMessage], full: Bool, summary: inout ScanSummary) throws {
        // A partial scan only sees new messages; combine them with the parts already known.
        var messages = cloud
        // Only a full scan needs every item (to find the ones gone from the channel). A recent scan runs on every backup
        // and sync, so it reads just the items its messages belong to: not 40k rows each time.
        let known: [MediaItem] = full ? try store.allItems() : try store.items(ids: Set(cloud.map(\.meta.id)))
        if !full {
            // Telegram excludes by messageId; Drive excludes by objectRef (ranks are ephemeral per listing).
            let scannedIds = Set(cloud.filter { $0.objectRef == nil }.map(\.messageId))
            let scannedRefs = Set(cloud.compactMap(\.objectRef))
            for item in known {
                messages += LibraryIndexer.knownMessages(of: item, excluding: scannedIds).filter { msg in
                    guard let ref = msg.objectRef else { return true }
                    return !scannedRefs.contains(ref)
                }
            }
        }
        let result = LibraryIndexer.build(messages)
        summary.items = result.items.count
        summary.incomplete = result.items.filter { $0.status != .backedUp }.count
        summary.orphans = result.orphanMessageIds

        var merged: [MediaItem] = []
        let existing = Dictionary(uniqueKeysWithValues: known.map { ($0.id, $0) })
        for var item in result.items {
            if let local = existing[item.id] {
                item = item.keepingLocalState(from: local)
                // Incomplete ones too: Recently Deleted can hold an item missing a part.
                if local.status == .trashed {
                    // In Recently Deleted on this device: the messages are still there on purpose.
                    item.status = .trashed
                    item.trashedAt = local.trashedAt
                }
                if item.status != .backedUp, local.status == .uploading || local.status == .queued,
                   !item.isStrandedInCloud || local.isImportInFlight {
                    // Still being uploaded by this device: keep the queue state, update known parts. A Takeout import
                    // has no photo here, so its first parts look stranded; it is still uploading them.
                    item.status = local.status
                    item.lastError = local.lastError
                }
                if item == local { continue }
            }
            merged.append(item)
        }
        if full {
            // Items that vanished from the channel: keep phone-linked ones as failed so they re-upload.
            let seen = Set(result.items.map(\.id))
            // Deleted elsewhere while in Recently Deleted here: nothing left to recover.
            for item in existing.values where !seen.contains(item.id) && item.status == .trashed { try store.forgetDeletedItem(item) }
            for item in existing.values where !seen.contains(item.id) && item.cloudParts != nil && item.status == .backedUp {
                if item.localIdentifier != nil {
                    var missing = item
                    missing.status = .failed
                    missing.cloudParts = nil
                    missing.lastError = MediaItem.notInCloudError
                    merged.append(missing)
                } else {
                    try store.delete(id: item.id)
                }
            }
        }
        if !merged.isEmpty { try store.upsert(merged) }
    }

    /// Deletes the extra copies found by the last full scan, updating the stored list after each batch.
    func removeDuplicateMessages() async throws {
        var remaining = duplicateMessageIds
        guard let chatId, !remaining.isEmpty else {
            UserDefaults.standard.removeObject(forKey: Self.duplicatesKey)
            return
        }
        while !remaining.isEmpty {
            let batch = Array(remaining.prefix(100))
            try await deleteBatchHonouringFloodWait(chatId: chatId, ids: batch)
            remaining.removeFirst(batch.count)
            if remaining.isEmpty {
                UserDefaults.standard.removeObject(forKey: Self.duplicatesKey)
            } else {
                UserDefaults.standard.set(remaining.map { NSNumber(value: $0) }, forKey: Self.duplicatesKey)
            }
        }
        appLog("Removed duplicate messages from the library channel")
    }

    /// Deletes duplicate messages reported by a scan, honouring Telegram `FLOOD_WAIT` on each batch.
    func deleteOrphans(_ ids: [Int64]) async throws {
        guard let chatId else { return }
        for batch in stride(from: 0, to: ids.count, by: 100).map({ Array(ids[$0..<min($0 + 100, ids.count)]) }) {
            try await deleteBatchHonouringFloodWait(chatId: chatId, ids: batch)
        }
    }

    private func deleteBatchHonouringFloodWait(chatId: Int64, ids: [Int64]) async throws {
        while true {
            try Task.checkCancellation()
            do {
                try await td.deleteMessages(chatId: chatId, ids: ids)
                return
            } catch {
                let waitSeconds: Int?
                if case .floodWait(let s)? = (error as? TDServiceError)?.kind {
                    waitSeconds = s
                } else if case StorageError.rateLimited(let s) = error {
                    waitSeconds = s
                } else {
                    waitSeconds = nil
                }
                guard let waitSeconds else { throw error }
                appLog("FLOOD_WAIT \(waitSeconds) s while removing duplicate messages; waiting before retrying batch")
                try await Task.sleep(nanoseconds: UInt64(max(waitSeconds, 1)) * 1_000_000_000)
            }
        }
    }
}

/// Remembers each document's thumbnail remote id per library, on disk, so grid thumbnails download directly.
final class ThumbnailIdStore: @unchecked Sendable {
    private let lock = NSLock()
    private var chatId: Int64?
    private var ids: [Int64: String] = [:]

    private func url(_ chatId: Int64) -> URL {
        AppPaths.caches.appendingPathComponent("thumbnail-ids-\(chatId).json")
    }

    func record(_ found: [Int64: String], chatId: Int64) {
        guard !found.isEmpty else { return }
        let snapshot: [Int64: String] = lock.withLock {
            load(chatId)
            ids.merge(found) { $1 }
            return ids
        }
        if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url(chatId), options: .atomic) }
    }

    func remoteId(messageId: Int64, chatId: Int64) -> String? {
        lock.withLock {
            load(chatId)
            return ids[messageId]
        }
    }

    /// Caller holds the lock.
    private func load(_ chatId: Int64) {
        guard self.chatId != chatId else { return }
        self.chatId = chatId
        ids = (try? Data(contentsOf: url(chatId))).flatMap { try? JSONDecoder().decode([Int64: String].self, from: $0) } ?? [:]
    }
}
