import Foundation
import CryptoKit
import LelvoCore
import TDLibKit

/// Tracks devices using the active Lelvo library (100% per-library, zero servers, encrypted with `captionKey`).
///
/// Respects every storage provider's limits:
/// - **Telegram:** publishes at most once every 7 days (or on first unlock / explicit sign-out), deleting its own
///   previous heartbeat message so each active device leaves at most 1 tiny message in the channel.
/// - **Google Drive / Dropbox / OneDrive / S3 / WebDAV:** publishes at most once every 24 hours, replacing its own
///   previous tiny heartbeat object.
/// - **Reading:** zero extra downloads — encrypted `CGD1E:` captions are parsed directly during normal library scans.
@MainActor
final class LinkedDevicesService: ObservableObject {
    static let shared = LinkedDevicesService()
    static let didRevokeCurrentDevice = Notification.Name("LelvoLinkedDevicesDidRevokeCurrentDevice")

    @Published private(set) var devices: [DeviceLog.Device] = []
    @Published private(set) var refreshing = false

    private static let deviceIdKey = "lelvo.linkedDevices.installId"
    private static let statePrefix = "lelvo.linkedDevices.state."

    private var activePublishTask: Task<Void, Never>?

    private struct PersistedState: Codable {
        var entries: [DeviceLog.Entry] = []
        var lastPublishedAt: Foundation.Date?
        var unlockedAt: Foundation.Date?
    }

    private init() {
        reloadForCurrentLibrary()
    }

    /// Stable random per-install id (never a hardware serial or personal identifier).
    nonisolated var currentDeviceId: String {
        if let existing = UserDefaults.standard.string(forKey: Self.deviceIdKey), !existing.isEmpty {
            return existing
        }
        let fresh = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
        UserDefaults.standard.set(fresh, forKey: Self.deviceIdKey)
        return fresh
    }

    /// Generic device model name (e.g. "iPhone 17", "MacBook Pro") — never the user's personal name.
    nonisolated var currentDeviceName: String {
        #if os(macOS)
        let key = "hw.model"
        let fallback = "Mac"
        #else
        let key = "hw.machine"
        let fallback = "iPhone"
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return DeviceModelNames.displayName(for: simulated, fallback: fallback)
        }
        #endif
        var size = 0
        guard sysctlbyname(key, nil, &size, nil, 0) == 0, size > 1 else { return fallback }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(key, &buf, &size, nil, 0) == 0 else { return fallback }
        return DeviceModelNames.displayName(for: String(cString: buf), fallback: fallback)
    }

    nonisolated var currentPlatform: DeviceLog.Platform {
        #if os(macOS)
        return .macos
        #else
        return .ios
        #endif
    }

    nonisolated var currentAppVersion: String? {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    }

    /// Reloads cached devices for whichever library is currently active. Always includes this device when unlocked.
    func reloadForCurrentLibrary() {
        guard let loc = AppEnvironment.shared.library.location, AppEnvironment.shared.library.isUnlocked else {
            devices = []
            return
        }
        let state = loadState(for: loc.key)
        devices = resolvedDevices(from: state, includeLocalFallback: true)
    }

    /// Records that this device freshly unlocked (or created) `location`, so older revoke notes never re-lock it.
    nonisolated func recordLocalUnlock(for location: LibraryLocation) {
        let now = Foundation.Date()
        var state = Self.loadStateNonisolated(for: location.key)
        state.unlockedAt = now
        Self.saveStateNonisolated(state, for: location.key)
        Task { @MainActor in
            self.reloadForCurrentLibrary()
            self.scheduleHeartbeatIfNeeded()
        }
    }

    /// Ingests `CGD1:`/`CGD1E:` objects discovered during any normal library scan (zero extra network calls).
    nonisolated func ingest(objects: [StoredObject], full: Bool, location: LibraryLocation, captionKey: SymmetricKey?) {
        var parsed: [DeviceLog.Entry] = []
        for obj in objects {
            if let payload = DeviceLog.parseCaption(obj.meta.caption, captionKey: captionKey) {
                parsed.append(DeviceLog.Entry(payload: payload, ref: obj.ref, date: obj.date))
            }
        }
        var state = Self.loadStateNonisolated(for: location.key)
        if full {
            state.entries = parsed
        } else if !parsed.isEmpty {
            var byRef = Dictionary(uniqueKeysWithValues: state.entries.map { ($0.ref, $0) })
            for item in parsed { byRef[item.ref] = item }
            state.entries = Array(byRef.values)
        }
        Self.saveStateNonisolated(state, for: location.key)

        let snap = DeviceLog.reduce(state.entries, currentDeviceId: currentDeviceId, localUnlockedAt: state.unlockedAt)
        Task { @MainActor in
            guard AppEnvironment.shared.library.location?.key == location.key else { return }
            self.devices = self.resolvedDevices(from: state, includeLocalFallback: true)
            if snap.currentDeviceRevoked {
                NotificationCenter.default.post(name: Self.didRevokeCurrentDevice, object: nil)
            } else {
                self.scheduleHeartbeatIfNeeded()
            }
        }
    }

    /// Publishes this device's heartbeat if the provider throttle interval has elapsed (7d Telegram / 24h cloud).
    func scheduleHeartbeatIfNeeded(force: Bool = false) {
        guard let loc = AppEnvironment.shared.library.location, AppEnvironment.shared.library.isUnlocked else { return }
        let state = loadState(for: loc.key)
        guard force || DeviceLog.shouldPublishHeartbeat(lastPublishedAt: state.lastPublishedAt, kind: loc.kind) else { return }
        guard activePublishTask == nil else { return }

        activePublishTask = Task.detached(priority: .utility) { [weak self] in
            defer { Task { @MainActor in self?.activePublishTask = nil } }
            guard let self else { return }
            await self.publishHeartbeat(location: loc)
        }
    }

    /// Refreshes the device list on demand when the user opens "Linked devices".
    func refresh() async {
        guard let loc = AppEnvironment.shared.library.location, AppEnvironment.shared.library.isUnlocked else {
            devices = []
            return
        }
        refreshing = true
        defer { refreshing = false }
        _ = try? await AppEnvironment.shared.library.scan(full: false)
        let state = loadState(for: loc.key)
        if DeviceLog.shouldPublishHeartbeat(lastPublishedAt: state.lastPublishedAt, kind: loc.kind) {
            await publishHeartbeat(location: loc)
        }
        reloadForCurrentLibrary()
    }

    /// Soft remote sign-out: posts an encrypted `revoke` note for `device` and deletes its old heartbeat object(s).
    func removeDevice(_ device: DeviceLog.Device) async throws {
        guard device.id != currentDeviceId else { return }
        guard let loc = AppEnvironment.shared.library.location, AppEnvironment.shared.library.isUnlocked else {
            throw LibraryError.locked
        }
        let now = Foundation.Date()
        let payload = DeviceLog.Payload(op: .revoke, id: device.id, ts: Int64(now.timeIntervalSince1970))
        let ref = try await uploadNote(payload: payload, location: loc)

        // Best-effort cleanup of the removed device's old `seen` object(s) so the library stays clutter-free.
        if !device.refs.isEmpty {
            await deleteRefs(device.refs, location: loc)
        }

        var state = loadState(for: loc.key)
        state.entries.removeAll { $0.payload.id == device.id && $0.payload.op == .seen }
        state.entries.append(DeviceLog.Entry(payload: payload, ref: ref, date: now))
        saveState(state, for: loc.key)
        devices = resolvedDevices(from: state, includeLocalFallback: true)
    }

    /// Best-effort cleanup when signing out locally: deletes this device's heartbeat object so it leaves cleanly.
    func removeCurrentDeviceBeforeLeaving() async {
        guard let loc = AppEnvironment.shared.library.location, AppEnvironment.shared.library.isUnlocked else { return }
        let state = loadState(for: loc.key)
        let mine = state.entries.filter { $0.payload.id == currentDeviceId && $0.payload.op == .seen }.map(\.ref)
        guard !mine.isEmpty else { return }
        _ = try? await withDeadline(seconds: 5) {
            await self.deleteRefs(mine, location: loc)
        }
    }

    // MARK: - Private transport (respects provider pacing & leaves at most 1 note per device)

    private nonisolated func publishHeartbeat(location: LibraryLocation) async {
        guard let library = AppEnvironment.shared.library,
              library.location?.key == location.key, library.isUnlocked else { return }
        let now = Foundation.Date()
        let payload = DeviceLog.Payload(
            op: .seen,
            id: currentDeviceId,
            name: currentDeviceName,
            os: currentPlatform,
            app: currentAppVersion,
            ts: Int64(now.timeIntervalSince1970)
        )
        do {
            let oldState = Self.loadStateNonisolated(for: location.key)
            let previousRefs = oldState.entries
                .filter { $0.payload.id == currentDeviceId && $0.payload.op == .seen }
                .map(\.ref)

            let newRef = try await uploadNote(payload: payload, location: location)

            // Delete our previous heartbeat object so each device leaves at most 1 tiny note in the library.
            let stale = previousRefs.filter { $0 != newRef }
            if !stale.isEmpty {
                await deleteRefs(stale, location: location)
            }

            var updated = Self.loadStateNonisolated(for: location.key)
            updated.entries.removeAll { $0.payload.id == currentDeviceId && $0.payload.op == .seen }
            updated.entries.append(DeviceLog.Entry(payload: payload, ref: newRef, date: now))
            updated.lastPublishedAt = now
            Self.saveStateNonisolated(updated, for: location.key)

            await MainActor.run {
                if AppEnvironment.shared.library.location?.key == location.key {
                    self.devices = self.resolvedDevices(from: updated, includeLocalFallback: true)
                }
            }
        } catch {
            // Respect FLOOD_WAIT and offline states silently; never nag or spin in a retry loop.
            if let tdErr = error.asTD as? TDServiceError, case .floodWait(let s) = tdErr.kind {
                AppEnvironment.shared.engine.holdForFlood(s)
            }
            AppLog.shared.warn("Skipped device heartbeat: \(error.localizedDescription)")
        }
    }

    private nonisolated func uploadNote(payload: DeviceLog.Payload, location: LibraryLocation) async throws -> ObjectRef {
        guard let library = AppEnvironment.shared.library,
              library.location?.key == location.key, library.isUnlocked else { throw LibraryError.locked }
        let captionKey = library.keys?.captionKey
        let caption = try DeviceLog.caption(payload, captionKey: captionKey)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("devnote-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let plain = Data("{\"v\":1}".utf8)
        let bytes: Data
        if library.isEncrypted {
            guard let master = library.keys?.master else { throw LibraryError.locked }
            bytes = try FileCrypto.encrypt(data: plain, masterKey: master)
        } else {
            bytes = plain
        }
        let fileName = location.isCloudFolder ? DriveFormat.newObjectName() : (library.isEncrypted ? "device.cge" : "device.json")
        let url = dir.appendingPathComponent(fileName)
        try bytes.write(to: url)
        let size = Int64(bytes.count)

        switch location {
        case .telegram(let chatId):
            let message = try await AppEnvironment.shared.td.sendDocument(chatId: chatId, fileURL: url, caption: caption, thumbnail: nil)
            guard case .messageDocument(let doc) = message.content, doc.document.document.size == size else {
                try? await AppEnvironment.shared.td.deleteMessages(chatId: chatId, ids: [message.id])
                throw TDServiceError.notReady
            }
            await AppEnvironment.shared.td.deleteLocalCopy(fileId: doc.document.document.id)
            return .telegram(message.id)

        case .drive, .dropbox, .onedrive, .s3, .webdav:
            guard let provider = AppEnvironment.shared.storage(for: location) else { throw LibraryError.noLibrary }
            let outgoing = OutgoingObject(
                name: fileName,
                file: url,
                size: size,
                meta: .caption(caption),
                sha256: IndexCodec.sha256Hex(bytes)
            )
            let stored = try await provider.put(outgoing) { _ in }
            guard StorageConfirmation.confirms(stored, sent: outgoing, requireChecksum: provider.limits.requiresChecksum) else {
                try? await provider.delete([stored.ref])
                throw StorageError.integrityMismatch
            }
            return stored.ref
        }
    }

    private nonisolated func deleteRefs(_ refs: [ObjectRef], location: LibraryLocation) async {
        switch location {
        case .telegram(let chatId):
            let ids = refs.compactMap { Int64($0.id) }
            guard !ids.isEmpty else { return }
            try? await AppEnvironment.shared.td.deleteMessages(chatId: chatId, ids: ids)
        case .drive, .dropbox, .onedrive, .s3, .webdav:
            guard let provider = AppEnvironment.shared.storage(for: location) else { return }
            try? await provider.delete(refs)
        }
    }

    private func resolvedDevices(from state: PersistedState, includeLocalFallback: Bool) -> [DeviceLog.Device] {
        var list = DeviceLog.reduce(state.entries, currentDeviceId: currentDeviceId, localUnlockedAt: state.unlockedAt).devices
        if includeLocalFallback, !list.contains(where: { $0.id == currentDeviceId }) {
            let now = Foundation.Date()
            list.insert(DeviceLog.Device(
                id: currentDeviceId,
                name: currentDeviceName,
                platform: currentPlatform,
                appVersion: currentAppVersion,
                firstSeen: state.unlockedAt ?? now,
                lastActive: now,
                refs: []
            ), at: 0)
        }
        return list
    }

    private func loadState(for locationKey: String) -> PersistedState {
        Self.loadStateNonisolated(for: locationKey)
    }

    private func saveState(_ state: PersistedState, for locationKey: String) {
        Self.saveStateNonisolated(state, for: locationKey)
    }

    private nonisolated static func storageKey(for locationKey: String) -> String {
        let digest = SHA256.hash(data: Data(locationKey.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return statePrefix + digest
    }

    private nonisolated static func loadStateNonisolated(for locationKey: String) -> PersistedState {
        guard let data = UserDefaults.standard.data(forKey: storageKey(for: locationKey)),
              let decoded = try? JSONDecoder().decode(PersistedState.self, from: data) else {
            return PersistedState()
        }
        return decoded
    }

    private nonisolated static func saveStateNonisolated(_ state: PersistedState, for locationKey: String) {
        if let data = try? JSONEncoder().encode(state) {
            UserDefaults.standard.set(data, forKey: storageKey(for: locationKey))
        }
    }
}
