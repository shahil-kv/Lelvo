import Foundation
import LelvoCore

/// Sends Recently Deleted changes to the channel as notes (docs/CLOUD_FORMAT.md §7.2). Changes wait in the index, so they
/// survive the app closing. A burst shares one note and at most one goes every 10 seconds, so deleting photos one by one stays
/// light for Telegram.
final class TrashSync: @unchecked Sendable {
    static let shared = TrashSync()

    /// On from the first release with notes: there were no installs to update first. An app older than this ignores notes,
    /// so it can still offer a deleted photo for Free Up Space. Off, Recently Deleted works per device.
    static let sendsNotes = true

    private let lock = NSLock()
    private let gate = AsyncGate()
    private let openGate = AsyncGate()
    private var lastSent: Date?
    private var scheduled = false
    private var lastOpenCheck: Date?
    private var lastSyncCheck: Date?
    private var opening = false
    private var removingNotes = false
    private var drivePollTask: Task<Void, Never>?

    /// Minimum gap between lightweight delta catch-ups on foreground/focus.
    private static let foregroundSyncGap: TimeInterval = 15
    /// Foreground-only Drive poll interval (Drive has no push socket; Telegram uses TDLib live updates).
    /// Foreground Drive poll base interval; backs off when consecutive polls find no changes so an idle app
    /// doesn't re-list hundreds of Drive objects every minute.
    private static let drivePollInterval: TimeInterval = 60
    private static let drivePollMaxInterval: TimeInterval = 180

    private var env: AppEnvironment { AppEnvironment.shared }

    /// The library to queue notes for, nil when none are sent. Passed to `LibraryStore.changeTrashState`, which records a
    /// change and its note together.
    var noteLibraryKey: String? {
        guard Self.sendsNotes, !DemoMode.isActive else { return nil }
        return env.library.location?.key
    }

    func schedule() {
        let delay: TimeInterval? = lock.withLock {
            guard !scheduled else { return nil }
            scheduled = true
            return TrashLog.sendDelay(lastSent: lastSent, now: Date())
        }
        guard let delay else { return }
        Task.detached(priority: .utility) { [self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            lock.withLock { scheduled = false }
            await send()
        }
    }

    /// Sends everything waiting, one note per kind of change, honouring `FLOOD_WAIT` / rate limits. Whatever fails stays
    /// queued and is tried again a minute later. Also called when the app goes to the background, without waiting for the minute.
    func send() async {
        guard !DemoMode.isActive else { return }
        await gate.acquire()
        defer { Task { await gate.release() } }
        guard env.isConfigured, env.library.isUnlocked, let location = env.library.location,
              let queued = try? env.store.queuedTrashChanges(libraryKey: location.key), !queued.isEmpty else { return }
        if queued[.gone] != nil { try? env.store.dropRetiredTrashChanges() }
        var failed = false
        for op in [TrashLog.Op.delete, .recover] {
            guard let ids = queued[op], !ids.isEmpty else { continue }
            do {
                try await env.engine.withNoteSlot { [env] in try await env.library.sendTrashNote(op, itemIds: ids, location: location) }
                lock.withLock { lastSent = Date() }
                try env.store.clearTrashChanges(op, itemIds: ids)
            } catch {
                AppLog.shared.warn("Recently Deleted note not sent, will try again: \(error.localizedDescription)")
                failed = true
            }
        }
        // Every device now uses the date the storage put on the note, this one too.
        try? env.library.applyTrashNotes(messagesSeen: false)
        await removeFinishedNotes()
        // Something queued during the send keeps to the 10-second pace; a failure waits a minute.
        if failed { lock.withLock { lastSent = TrashLog.lastSentAfterFailure(now: Date()) } }
        if failed || (try? env.store.queuedTrashChanges(libraryKey: location.key).isEmpty) == false { schedule() }
    }

    /// Before leaving a library or signing out: give waiting changes a moment. A switch keeps what can't be sent with its
    /// library (`LibrarySnapshots.saveChoices`); after a sign out the photos stay normal backups on the other devices,
    /// which keeps data.
    func sendBeforeLeaving() async {
        _ = try? await withDeadline(seconds: 5) { await TrashSync.shared.send() }
    }

    /// When the app opens or regains focus: runs a lightweight delta catch-up (throttled to every 15 s) so new photos
    /// from other devices appear promptly, and runs the heavier note/favorite/30-day pass every 5 minutes (or immediately
    /// when `force` is true, e.g. pull-to-refresh or ⌘R). When `backgroundHousekeeping` is true (pull-to-refresh),
    /// returns right after `catchUp()` + relink so the spinner ends in < 1 s while note/trash housekeeping runs cleanly
    /// in the background.
    func onOpen(force: Bool = false, backgroundHousekeeping: Bool = false) async {
        guard !DemoMode.isActive else { await GalleryActions.emptyExpiredTrash(); return }
        guard env.isConfigured, env.library.isUnlocked else { return }
        let fullGap = min(5 * 60, CloudTrash.retention)
        if !force {
            let now = Date()
            let skip: Bool = lock.withLock {
                opening || (lastSyncCheck.map { now.timeIntervalSince($0) < Self.foregroundSyncGap } ?? false)
            }
            if skip { return }
        }
        await openGate.acquire()
        defer { Task { await openGate.release() } }
        let now = Date()
        let runFull: Bool = lock.withLock {
            if !force, let last = lastSyncCheck, now.timeIntervalSince(last) < Self.foregroundSyncGap {
                return false
            }
            opening = true
            return force || lastOpenCheck.map({ now.timeIntervalSince($0) >= fullGap }) ?? true
        }
        let started: Bool = lock.withLock { opening }
        guard started else { return }
        defer { lock.withLock { opening = false } }
        guard (try? await env.waitForStorage(timeout: 30)) != nil else { return }
        do { try await env.library.catchUp() } catch {
            AppLog.shared.warn("Couldn't check for changes from other devices: \(error.localizedDescription)")
            return
        }
        _ = env.engine.relinkRestoredItems()
        let finished = Date()
        lock.withLock {
            lastSyncCheck = finished
            if runFull { lastOpenCheck = finished }
        }
        if runFull {
            if backgroundHousekeeping {
                Task.detached(priority: .utility) { [self] in
                    await self.afterCatchUp()
                }
            } else {
                await afterCatchUp()
            }
        }
    }

    /// Starts the lightweight foreground-only poll for Google Drive libraries (Drive has no push socket; Telegram
    /// delivers real-time `updateNewMessage` updates through TDLib). Pauses immediately on background/resign.
    func startForegroundPolling() {
        lock.withLock {
            guard drivePollTask == nil else { return }
            drivePollTask = Task.detached(priority: .utility) { [self] in
                var currentInterval = Self.drivePollInterval
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(currentInterval * 1_000_000_000))
                    guard !Task.isCancelled else { break }
                    guard !DemoMode.isActive, env.isConfigured, env.library.isUnlocked, !env.usesTelegram else { continue }
                    let due = lock.withLock {
                        !opening && (lastSyncCheck.map({ Date().timeIntervalSince($0) >= Self.foregroundSyncGap }) ?? true)
                    }
                    guard due else { continue }
                    await openGate.acquire()
                    defer { Task { await openGate.release() } }
                    guard !Task.isCancelled, !DemoMode.isActive, env.isConfigured, env.library.isUnlocked, !env.usesTelegram else { continue }
                    do {
                        let before = try? env.store.counts()
                        _ = try await env.library.scan(full: false)
                        let after = try? env.store.counts()
                        if before != after {
                            _ = env.engine.relinkRestoredItems()
                            currentInterval = Self.drivePollInterval
                        } else {
                            currentInterval = min(currentInterval * 2, Self.drivePollMaxInterval)
                        }
                        lock.withLock { lastSyncCheck = Date() }
                    } catch {
                        // Offline or transient Drive error: silently skip this tick and retry next interval.
                    }
                }
            }
        }
    }

    /// Stops the foreground Drive poll immediately when the app leaves the foreground or signs out.
    func stopForegroundPolling() {
        let task: Task<Void, Never>? = lock.withLock {
            defer { drivePollTask = nil }
            return drivePollTask
        }
        task?.cancel()
    }

    /// Clears in-memory sync throttles on a library switch or sign-out so the next library catches up immediately
    /// instead of inheriting the previous library's timestamps. The poll keeps running: a switch happens while the app
    /// is in front, so nothing would restart it, and each tick re-checks the library kind. Sign-out stops it itself.
    func resetState() {
        lock.withLock {
            lastSyncCheck = nil
            lastOpenCheck = nil
        }
    }

    /// Everything that needs the channel just read: follow Recently Deleted, send and tidy up notes, and match favorites
    /// with Photos. On open and on "Re-scan the Telegram library". Returns how many favorites were matched.
    @discardableResult
    func afterCatchUp() async -> Int {
        // Each step timed: a 21-second stall on the Mac came from one of them (#99).
        var steps: [String] = []
        var mark = Date()
        func step(_ name: String) {
            steps.append(String(format: "%@ %.1f s", name, Date().timeIntervalSince(mark)))
            mark = Date()
        }
        do { try await followTelegram() } catch {
            AppLog.shared.warn("Couldn't check Recently Deleted with Telegram: \(error.localizedDescription)")
            return 0
        }
        step("follow")
        await send()
        step("send")
        await removeFinishedNotes()
        step("tidy")
        // The channel was just read, so favorites and albums can send, tidy up and compact safely.
        await MetaSync.shared.onOpen()
        step("favorites and albums")
        let favorites = await PhotosFavoriteSync.shared.run()
        step("Photos")
        await GalleryActions.emptyExpiredTrash()
        step("empty")
        let trash = (try? env.store.trashNotes().count) ?? 0, meta = (try? env.store.metaNotes().count) ?? 0
        appLog("Notes in \(StorageWords.current.yourLibrary): \(meta) favorites and albums, \(trash) Recently Deleted (\(steps.joined(separator: ", ")))")
        return favorites.setInPhotos + favorites.sent
    }

    /// Per library and not in the index, which a library switch clears: running this twice could put a photo the user
    /// recovered on another device back in Recently Deleted.
    private func addedOldItemsKey(_ libraryKey: String) -> String { "trashNotesForOldItemsAdded.\(libraryKey)" }

    /// Makes Recently Deleted match the storage. Only called right after catching up, so a note this device hasn't read
    /// can't be missed. Items from before notes existed get one, once. After that an item no note keeps here follows
    /// storage: objects gone means deleted for good, objects still there means recovered (or its note was removed
    /// outside Lelvo): either way, keeping the photo.
    func followTelegram() async throws {
        guard Self.sendsNotes, let location = env.library.location, !env.library.needsRepairScan else { return }
        let key = location.key
        // This order, as a send may finish meanwhile: an item's change is queued with it, and its note is stored before the
        // row goes. So each item read here is either in `waiting` or its note is in `notes`. The other way round, a photo
        // just deleted looked like one no note keeps, and came back.
        let trashed = try env.store.items(status: .trashed)
        let waiting = Set(try env.store.queuedTrashChanges(libraryKey: key).values.flatMap { $0 })
        var notes = try env.store.trashNotes()
        if !UserDefaults.standard.bool(forKey: addedOldItemsKey(key)) {
            let old = TrashLog.itemsNeedingANote(trashed: trashed, notes: notes, waiting: waiting)
            if !old.isEmpty {
                appLog("Adding \(old.count) items already in Recently Deleted to your other devices")
                try env.store.queueTrashChange(.delete, itemIds: old.map(\.id), libraryKey: key)
                schedule()
            }
            UserDefaults.standard.set(true, forKey: addedOldItemsKey(key))
            return
        }
        guard !trashed.isEmpty else { return }
        let toConfirm = TrashLog.notesToConfirmNotes(trashed: trashed, notes: notes, waiting: waiting)
        guard let storage = env.storage(for: location) else { return }
        let stillThereRefs = try await storage.exists(toConfirm.map(\.ref))
        // Switched library while asking: the index below is the other library's now.
        guard env.library.location?.isSameLibrary(as: location) == true else { return }
        let removedKeys = Set(toConfirm.filter { !stillThereRefs.contains($0.ref) }.map(\.storageKey))
        if !removedKeys.isEmpty {
            try env.store.removeTrashNotes(keys: removedKeys)
            notes.removeAll { removedKeys.contains($0.storageKey) }
        }
        let uncovered = TrashLog.uncovered(trashed: trashed, notes: notes, stillInStorage: Set(notes.map(\.storageKey)), waiting: waiting)
        guard !uncovered.isEmpty else { return }
        let refs = uncovered.flatMap(\.allRefs)
        // An object of another storage can't be checked here: it counts as still there.
        let inChannel = Set(refs.filter { $0.provider != storage.kind }).union(try await storage.exists(refs.filter { $0.provider == storage.kind }))
        guard env.library.location?.isSameLibrary(as: location) == true else { return }
        // The user may have acted during the wait for storage: their change is the newer one.
        let waitingNow = Set(try env.store.queuedTrashChanges(libraryKey: key).values.flatMap { $0 })
        var gone = 0, back = 0
        for item in uncovered where !waitingNow.contains(item.id) && !item.allRefs.isEmpty {
            if TrashLog.allObjectsGone(item, existing: inChannel) {
                try env.store.forgetDeletedItem(item)
                env.thumbnailCache.remove(CloudMediaService.thumbnailKey(item))
                gone += 1
            } else {
                let done = try TrashGate.shared.ifNotDeleting(item.id) { try env.store.update(id: item.id) { CloudTrash.recover(&$0) } }
                if done { back += 1 }
            }
        }
        appLog("Recently Deleted followed \(StorageWords.current.name): \(gone) deleted for good, \(back) back in your library")
    }

    /// Another device finished with a note while this one is open.
    func followOtherDevice() async {
        guard env.isConfigured, env.library.isUnlocked, !DemoMode.isActive else { return }
        do {
            try await env.library.scan(full: false)
            try await followTelegram()
        } catch {
            AppLog.shared.warn("Couldn't follow another device's change: \(error.localizedDescription)")
            return
        }
        await PhotosFavoriteSync.shared.run()
    }

    /// Deletes every note that has done its job, in batches, so nothing stays in the channel.
    func removeFinishedNotes() async {
        guard !DemoMode.isActive, env.library.isUnlocked, !env.library.needsRepairScan, let storage = env.storage,
              let notes = try? env.store.trashNotes(), !notes.isEmpty, let known = try? env.store.allItems() else { return }
        // One at a time, or the same notes would be deleted twice. What's left waits for the next call.
        guard lock.withLock({
            guard !removingNotes else { return false }
            removingNotes = true
            return true
        }) else { return }
        defer { lock.withLock { removingNotes = false } }
        let finished = TrashLog.notesToRemove(notes, known: known)
        for start in stride(from: 0, to: finished.count, by: CloudTrash.maxMessagesPerDelete) {
            let batch = Array(finished[start..<min(start + CloudTrash.maxMessagesPerDelete, finished.count)])
            if start > 0 { try? await Task.sleep(nanoseconds: UInt64(BackupEngine.uploadSpacing * 1_000_000_000)) }
            while true {
                do {
                    try await storage.delete(batch.map(\.ref))
                    try? env.store.removeTrashNotes(keys: batch.map(\.storageKey))
                    appLog("Removed \(batch.count) finished Recently Deleted notes")
                    break
                } catch {
                    guard case .floodWait(let seconds)? = error.backupKind else {
                        AppLog.shared.warn("Recently Deleted notes not removed, will try again: \(error.localizedDescription)")
                        return
                    }
                    env.engine.holdForFlood(seconds)
                    guard (try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)) != nil else { return }
                }
            }
        }
    }
}
