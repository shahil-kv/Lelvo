import Foundation
import Photos
import AVFoundation
import Network
import ImageIO
import LelvoCore

/// Live state for the UI (Backup tab, progress bars).
@MainActor
final class BackupActivity: ObservableObject {
    static let shared = BackupActivity()
    @Published var isRunning = false {
        didSet { if !isRunning { resetEstimate() } }
    }
    /// A backup was asked for and `isRunning` isn't true yet. iOS can take seconds to start the system task, and with nothing
    /// changing on screen people tapped again.
    @Published var isStarting = false
    @Published var done = 0
    @Published var total = 0
    /// Per upload lane: the file being uploaded and its byte progress (two uploads run in parallel).
    @Published var lanes: [String: LaneProgress] = [:] {
        didSet { updateTimeLeft() }
    }
    /// Per upload lane: about how many seconds its file still needs at the recent speed.
    @Published private(set) var secondsLeft: [String: Int] = [:]
    /// Estimated seconds remaining for the whole active backup run (nil while warming up or idle).
    @Published private(set) var overallSecondsLeft: Int?
    private var rates: [String: (name: String, rate: TransferRate)] = [:]
    private var estimator: BackupTimeEstimator?

    /// Coarse human-readable estimate for the whole run (e.g. "About 15 min left"), nil while warming up, paused, or
    /// when a long initial backup would take over 90 minutes (avoids scary multi-hour countdowns).
    var overallTimeLeft: String? {
        guard isRunning, total > 0, notice == nil, let seconds = overallSecondsLeft,
              seconds <= BackupTimeEstimator.maxDisplaySeconds else { return nil }
        return BackupTimeEstimator.format(seconds)
    }

    /// Compact estimate for tight rows and Dynamic Island (e.g. "~15m left"), nil above 90 minutes.
    var shortOverallTimeLeft: String? {
        guard isRunning, total > 0, notice == nil, let seconds = overallSecondsLeft,
              seconds <= BackupTimeEstimator.maxDisplaySeconds else { return nil }
        return BackupTimeEstimator.formatShort(seconds)
    }

    /// True when the estimated time remaining exceeds 90 minutes (a large initial backup).
    var isLongRun: Bool {
        isRunning && total > 0 && notice == nil && (overallSecondsLeft ?? 0) > BackupTimeEstimator.maxDisplaySeconds
    }

    /// Calm status shown instead of a multi-hour countdown on large runs.
    var longRunLabel: String {
        #if os(macOS)
        return "Keep Lelvo open"
        #else
        return Prefs.autoBackup ? "Continues while charging" : "Keep Lelvo open"
        #endif
    }

    /// True while a backup run is active and still gathering enough throughput data to show an overall ETA.
    var isEstimatingTime: Bool {
        isRunning && total > 0 && remaining > 0 && notice == nil && overallSecondsLeft == nil
    }

    func beginEstimate(photos: Int, videos: Int, videoSeconds: Double) {
        estimator = (photos + videos > 0)
            ? BackupTimeEstimator(photos: photos, videos: videos, videoSeconds: videoSeconds)
            : nil
        overallSecondsLeft = nil
    }

    func recordEstimateCompletion(isVideo: Bool, videoDuration: Double?, uploaded: Bool) {
        estimator?.recordCompletion(isVideo: isVideo, videoDuration: videoDuration, uploaded: uploaded)
        refreshOverallTimeLeft()
    }

    func resetEstimate() {
        estimator = nil
        overallSecondsLeft = nil
    }

    private func updateTimeLeft() {
        let now = Date()
        var left: [String: Int] = [:]
        for (key, lane) in lanes where lane.total > 0 {
            var entry = rates[key].flatMap { $0.name == lane.name ? $0 : nil } ?? (name: lane.name, rate: TransferRate())
            entry.rate.record(lane.sent, at: now)
            rates[key] = entry
            left[key] = entry.rate.secondsLeft(total: lane.total)
        }
        rates = rates.filter { lanes[$0.key]?.total ?? 0 > 0 }
        if left != secondsLeft { secondsLeft = left }
        refreshOverallTimeLeft(at: now)
    }

    private func refreshOverallTimeLeft(at now: Date = Date()) {
        guard isRunning, remaining > 0 else {
            if overallSecondsLeft != nil { overallSecondsLeft = nil }
            return
        }
        let inFlight = secondsLeft.values.max() ?? 0
        let next = estimator?.estimatedSecondsLeft(at: now, inFlightSecondsLeft: inFlight)
        if next != overallSecondsLeft { overallSecondsLeft = next }
    }
    @Published var uploaded = 0
    @Published var failed = 0
    /// The last item Telegram confirmed in full, for the Backup screen's photo flying into the cloud. Set only after
    /// the item is `.backedUp`, never before.
    @Published var landed: Landed?

    struct Landed: Equatable {
        let localIdentifier: String
        let sequence: Int
    }
    @Published var message: String?
    /// Temporary notice while Telegram's requested pause is in effect; cleared when it ends.
    @Published var notice: String?

    struct LaneProgress: Equatable {
        var name: String
        var sent: Int64
        var total: Int64
        /// Current step and file size for PII-free memory/crash diagnostics (`export`, `hash`, `upload`, `encode-sp`, `encode-d`).
        /// Kept separate from `total` so the UI still shows "Preparing…" until upload bytes start flowing.
        var stage: String = "preparing"
        var itemBytes: Int64 = 0
        /// Last time this lane published progress, so the UI shows an actively moving upload instead of a stalled/encoding one.
        var updatedAt: Date = Date()
    }

    /// Compact PII-free summary of active lanes for memory/thermal diagnostics, e.g. `hash(2400MB)+upload(20MB)`.
    var diagnosticLanes: String {
        let parts = lanes.values.map { lane -> String in
            let step = lane.sent > 0 && lane.stage == "preparing" ? "upload" : lane.stage
            let bytes = max(lane.total, lane.itemBytes)
            guard bytes > 0 else { return step }
            let mb = max(1, Int((bytes + 524_288) / 1_048_576))
            return "\(step)(\(mb)MB)"
        }.sorted()
        return parts.isEmpty ? "none" : parts.joined(separator: "+")
    }

    /// Items not yet handled in the current run.
    var remaining: Int { max(0, total - done) }
    /// Videos held back from this run because we're on mobile data with "Videos on Wi-Fi only".
    @Published var videosWaitingForWiFi = 0
    @Published var lastSummary: BackupEngine.Summary?

    /// Clears all published state on sign-out / reset so a new account or provider never inherits old errors.
    func reset() {
        isRunning = false
        isStarting = false
        done = 0
        total = 0
        lanes = [:]
        message = nil
        notice = nil
        videosWaitingForWiFi = 0
        lastSummary = nil
    }
}

/// Current network path (for Wi-Fi only, video quality, and telling TDLib when the network changes).
final class NetworkStatus: @unchecked Sendable {
    static let shared = NetworkStatus()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var path: NWPath?
    private var lastKind: Kind?
    private var lastExpensive: Bool?
    /// True once the current Wi-Fi connection has been seen as unmetered. iOS Wi-Fi Assist briefly sets
    /// `NWPath.isExpensive` during heavy uploads on normal Wi-Fi, while a real Personal Hotspot is expensive from the
    /// start and never clears. Reset as soon as Wi-Fi drops.
    private var wifiSeenUnmetered = false

    enum Kind: String { case wifi = "Wi-Fi", mobile = "mobile data", other = "other network", none = "no network" }

    private init() {
        monitor.pathUpdateHandler = { [weak self] p in
            guard let self else { return }
            let kind = Self.kind(of: p)
            let (isFirst, kindChanged, expenseChanged, effectiveExpensive): (Bool, Bool, Bool, Bool) = self.lock.withLock {
                self.path = p
                if kind != .wifi {
                    self.wifiSeenUnmetered = false
                } else if !p.isExpensive && !p.isConstrained {
                    self.wifiSeenUnmetered = true
                }
                let expensive = Self.effectiveExpensive(p, kind: kind, wifiSeenUnmetered: self.wifiSeenUnmetered)
                let first = self.lastKind == nil
                defer { self.lastKind = kind; self.lastExpensive = expensive }
                return (first,
                        !first && self.lastKind != kind,
                        self.lastExpensive != nil && self.lastExpensive != expensive,
                        expensive)
            }
            if isFirst {
                TDService.shared.networkChanged(to: kind)
            } else if kindChanged {
                appLog("Network changed to \(kind.rawValue)\(effectiveExpensive ? " (\(self.expenseDetail))" : "")")
                TDService.shared.networkChanged(to: kind)
            } else if expenseChanged {
                appLog("Network allowance changed: \(self.expenseDetail)")
            }
        }
        monitor.start(queue: DispatchQueue(label: "lelvo.network"))
    }

    private static func effectiveExpensive(_ p: NWPath, kind: Kind, wifiSeenUnmetered: Bool) -> Bool {
        if p.isConstrained { return true }
        if kind == .wifi && wifiSeenUnmetered { return false }
        return p.isExpensive
    }

    var kind: Kind { lock.withLock { path.map(Self.kind(of:)) ?? .other } }

    private static func kind(of p: NWPath) -> Kind {
        guard p.status == .satisfied else { return .none }
        if p.usesInterfaceType(.wifi) || p.usesInterfaceType(.wiredEthernet) { return .wifi }
        if p.usesInterfaceType(.cellular) { return .mobile }
        return .other
    }

    /// Unknown counts as online so the first run isn't blocked before the monitor reports.
    var isOnline: Bool { lock.withLock { path.map { $0.status == .satisfied } ?? true } }
    /// Cellular, personal hotspot or Low Data Mode (ignoring transient Wi-Fi Assist flickers on an already-unmetered Wi-Fi).
    var isExpensive: Bool {
        lock.withLock {
            guard let p = path else { return false }
            return Self.effectiveExpensive(p, kind: Self.kind(of: p), wifiSeenUnmetered: wifiSeenUnmetered)
        }
    }
    /// Low Data Mode only: the person asked iPhone to save data.
    var isLowDataMode: Bool { lock.withLock { path?.isConstrained ?? false } }

    /// Why the network counts as expensive, for the log ("Wi-Fi only" waits while on Wi-Fi need explaining).
    var expenseDetail: String {
        lock.withLock {
            guard let p = path else { return "network unknown" }
            var parts = [Self.kind(of: p).rawValue]
            if p.isExpensive { parts.append("expensive (cellular or hotspot)") }
            if p.isConstrained { parts.append("Low Data Mode") }
            return parts.joined(separator: ", ")
        }
    }
}

/// Runs the persistent upload queue: pending → uploading → verified | failed(reason).
/// An item is verified only after Telegram confirms every part and the stored sizes match.
final class BackupEngine: @unchecked Sendable {
    struct Summary: Equatable {
        var uploaded = 0
        var uploadedVideos = 0
        var alreadyBackedUp = 0
        var failed = 0
        var remaining = 0
        var videosWaitingForWiFi = 0
        var error: String?
        var stopCause: RunStopCause?

        var text: String {
            if let error { return error }
            if uploaded == 0, alreadyBackedUp == 0, failed == 0, videosWaitingForWiFi > 0, videosWaitingForWiFi == remaining {
                return "\(videosWaitingForWiFi) video\(videosWaitingForWiFi == 1 ? "" : "s") waiting for Wi-Fi."
            }
            var parts = ["Backed up \(uploaded) item\(uploaded == 1 ? "" : "s")"]
            if alreadyBackedUp > 0 { parts.append("\(alreadyBackedUp) already in the cloud") }
            if failed > 0 { parts.append("\(failed) failed") }
            if remaining > 0 {
                if videosWaitingForWiFi > 0, videosWaitingForWiFi == remaining {
                    parts.append("\(remaining) video\(remaining == 1 ? "" : "s") waiting for Wi-Fi")
                } else {
                    parts.append("\(remaining) still waiting")
                }
            }
            return parts.joined(separator: ", ") + "."
        }
    }

    enum StopReason: LocalizedError {
        case notConfigured, noPhotoAccess, waitingForWiFi, waitingForPower, offline, alreadyRunning
        var errorDescription: String? {
            switch self {
            case .notConfigured: return "Lelvo isn't set up yet. Open the app to turn on backup."
            case .noPhotoAccess: return "Lelvo has no access to your photos."
            case .waitingForWiFi: return "Waiting for Wi-Fi (Wi-Fi only is on)."
            case .waitingForPower: return "Waiting for the charger (Charging only is on)."
            case .offline: return "No internet connection."
            case .alreadyRunning: return "A backup is already running."
            }
        }
    }

    enum Outcome { case uploaded, duplicate, failed, skipped, retryLater }

    /// Minimum gap between starting uploads (across both lanes), so Telegram rarely has to say "slow down".
    static let uploadSpacing: TimeInterval = 1.5
    private var nextUploadStart = Date.distantPast

    private var uploadSlots = UploadSlots(limit: BackupEngine.maxDriveUploads)
    private var uploadPacing = UploadPacing()
    /// Serializes enqueue operations so concurrent manual "Back up" taps and auto-scans can't insert duplicate queued rows.
    private let enqueueLock = NSLock()

    /// True when the device is noticeably hot (.serious or .critical): skip optional video/DNG transcoding and scale
    /// back parallel upload lanes so the phone cools down while originals still back up safely.
    private static var isDeviceHot: Bool {
        let s = ProcessInfo.processInfo.thermalState
        return s == .serious || s == .critical
    }

    /// False if the run was paused or cancelled first. A cancelled task's sleep returns at once, so without the check this
    /// would spin for as long as a note holds the slot.
    /// Provider-aware upload parallelism (Telegram 2, Dropbox 2, OneDrive 3, Google Drive 4).
    private var activeParallelUploads: Int {
        switch env.library.location?.kind {
        case .telegram: Self.maxConcurrentUploads
        case .dropbox: DropboxProvider.parallelUploads
        case .onedrive: OneDriveProvider.parallelUploads
        case .webdav: WebDAVProvider.parallelUploads
        default: Self.maxDriveUploads
        }
    }

    private func acquireLaneSlot(isCancelled: () -> Bool) async -> Bool {
        while !gate.withLock({
            let thermal = ProcessInfo.processInfo.thermalState
            let baseCap = env.usesTelegram
                ? uploadPacing.maxConcurrent(freshSession: env.td.isFreshLoginSession, normalLimit: BackupEngine.maxConcurrentUploads)
                : activeParallelUploads
            let thermalCap: Int = switch thermal {
            case .critical: 1
            case .serious: min(baseCap, 2)
            default: baseCap
            }
            return uploadSlots.acquireForLane(activeLimit: min(baseCap, thermalCap))
        }) {
            if isCancelled() || Task.isCancelled { return false }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        if isCancelled() || Task.isCancelled {
            gate.withLock { uploadSlots.release() }
            return false
        }
        return true
    }

    /// Sends a Recently Deleted note as one of the two uploads, keeping the pacing and any `FLOOD_WAIT` Telegram asked for.
    /// A `FLOOD_WAIT` from the note holds the backup too, and the note is tried again once it's over.
    func withNoteSlot(_ send: () async throws -> Void) async throws {
        while true {
            let noteCap = activeParallelUploads
            while !gate.withLock({ uploadSlots.acquireForNote(activeLimit: noteCap) }) {
                do { try await Task.sleep(nanoseconds: 200_000_000) } catch {
                    gate.withLock { uploadSlots.stopWaitingForNote() }
                    throw error
                }
            }
            defer { gate.withLock { uploadSlots.release() } }
            let wait = gate.withLock { pausedUntil }.timeIntervalSinceNow
            if wait > 0 {
                try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                continue
            }
            await paceUploadStart()
            do {
                try await UploadSlotLease.$held.withValue(true) { try await send() }
                return
            } catch {
                guard case .floodWait(let s)? = error.backupKind else { throw error }
                holdForFlood(s)
            }
        }
    }

    /// True when either a backup run or an external uploader (Takeout / folder import) is actively staging or uploading.
    var hasActiveUploadWork: Bool { isRunning || gate.withLock { activeExternalUploads > 0 } }
    private var activeExternalUploads = 0

    /// An upload from outside the backup (the Takeout importer) still takes one of the two lane slots, with the same
    /// start spacing. A `FLOOD_WAIT` pauses the backup as well, then goes back to the caller to retry its own file.
    func withUploadSlot<T>(isCancelled: @escaping () -> Bool, _ body: () async throws -> T) async throws -> T {
        guard await acquireLaneSlot(isCancelled: isCancelled) else { throw CancellationError() }
        gate.withLock { activeExternalUploads += 1 }
        defer { gate.withLock { activeExternalUploads -= 1; uploadSlots.release() } }
        while true {
            if isCancelled() || Task.isCancelled { throw CancellationError() }
            let wait = gate.withLock { pausedUntil }.timeIntervalSinceNow
            if wait <= 0 { break }
            try await Task.sleep(nanoseconds: UInt64(min(wait, 1) * 1_000_000_000))
        }
        do {
            return try await UploadSlotLease.$held.withValue(true) { try await body() }
        } catch {
            guard case .floodWait(let s)? = error.backupKind else { throw error }
            holdForFlood(s)
            throw error
        }
    }

    /// One of the two upload slots for a storage provider's `put` from outside the backup, with the same start spacing:
    /// the engine's slots are the only counter, so lanes and other senders never add up to more than two.
    /// The storage of the library this run started in, nil once that is no longer the library. Outside a run (a fast
    /// version made from the viewer), the current library's.
    private func runStorage() -> (any StorageProvider)? {
        guard let location = BackupRun.location ?? env.library.location else { return nil }
        return env.storage(for: location)
    }

    func acquireProviderSlot() async throws {
        guard await acquireLaneSlot(isCancelled: { Task.isCancelled }) else { throw CancellationError() }
    }

    func releaseProviderSlot() {
        gate.withLock { uploadSlots.release() }
    }

    private func paceUploadStart() async {
        guard env.usesTelegram else { return }
        let wait: TimeInterval = gate.withLock {
            let spacing = uploadPacing.spacing(freshSession: env.td.isFreshLoginSession)
            let slot = max(Date(), nextUploadStart)
            nextUploadStart = slot.addingTimeInterval(spacing)
            return slot.timeIntervalSinceNow
        }
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
    }

    func recordSendSuccess() {
        guard env.usesTelegram else { return }
        gate.withLock { uploadPacing.recordSendSuccess(freshSession: env.td.isFreshLoginSession) }
    }

    /// Telegram strictly stays at 2 parallel uploads (AGENTS.md rule 3); Google Drive uses 4.
    static let maxConcurrentUploads = 2
    static let maxDriveUploads = DriveProvider.parallelUploads

    private unowned let env: AppEnvironment
    private let gate = NSLock()
    private let relinkLock = NSLock()
    private var running = false
    private var healingScreenCopies = Set<String>()

    /// Every lane waits until this; written down so a new process honours a wait an earlier one was given.
    /// Every `FLOOD_WAIT` goes through here so the log shows each pause; Scripts/check-log.sh checks no send starts inside it.
    func holdForFlood(_ s: Int) {
        let until = gate.withLock { () -> Date in
            pausedUntil = max(pausedUntil, Date().addingTimeInterval(TimeInterval(s)))
            uploadPacing.recordFloodWait()
            return pausedUntil
        }
        appLog("FLOOD_WAIT \(s) s: uploads paused until \(ISO8601DateFormatter().string(from: until))")
    }

    /// Scopes rate-limit pauses per storage provider (Telegram vs Drive) so Drive's 24h cap never blocks Telegram.
    private var floodKey: String { "floodUntil_\(env.library.location?.kind.rawValue ?? "telegram")" }

    private var pausedUntil: Date {
        get {
            let t = UserDefaults.standard.double(forKey: floodKey)
            return t > 0 ? Date(timeIntervalSince1970: t) : .distantPast
        }
        set {
            let t = newValue == .distantPast ? 0 : newValue.timeIntervalSince1970
            UserDefaults.standard.set(t, forKey: floodKey)
            Prefs.floodUntil = newValue
        }
    }
    /// Upload lanes currently waiting in `waitForConditions`.
    private var waitingLanes = 0
    private var pauseRequested = false
    private var lastLanePublish: [String: CFAbsoluteTime] = [:]
    /// Cached `(photosChangeToken, unlinkedCloudOnlyIds)` from the last `relinkRestoredItems()` pass that found
    /// 0 matches (guarded by `relinkLock`), preventing repeated full-library PhotoKit enumerations on every backup tap.
    private var lastEmptyRelinkSignature: String?
    private var switchStopRequested = false
    private var laneTask: Task<Void, Never>?
    private var activeQueue: JobQueue?
    /// Set if the user manually queues items while a run is connecting or in post-upload maintenance (no active queue).
    private var rerunNeeded = false
    private var isPauseRequested: Bool { gate.withLock { pauseRequested } }
    private var isSwitchStopRequested: Bool { gate.withLock { switchStopRequested } }

    // MARK: Frozen runs

    private var heartbeat = RunHeartbeat(startedAt: .distantPast)
    private var frozenStopRequested = false
    private var isFrozenStopRequested: Bool { gate.withLock { frozenStopRequested } }
    /// Set by the first file that hits an error every file would hit (signed out, channel gone, disk full). The lanes stop
    /// starting uploads; the queue is not walked into Failed.
    private var runStopCause: RunStopCause?
    private var currentRunStopCause: RunStopCause? { gate.withLock { runStopCause } }

    /// Upload bytes went out, or an item finished.
    private func noteMoved() { gate.withLock { heartbeat.moved(at: Date()) } }

    /// A run iOS suspended mid-upload, still not moving after the app woke (see `RunHeartbeat`).
    var hasFrozenRun: Bool { gate.withLock { running && heartbeat.isFrozen(at: Date()) } }

    /// When a run is going but iOS suspended it since it last moved, waits up to `RunHeartbeat.frozenAfter` for it to
    /// move. If it doesn't, stops it and waits for it to end. True when no run is going any more.
    func stopFrozenRun() async -> Bool {
        let suspended = gate.withLock { () -> Bool in
            heartbeat.beat(at: Date())
            return running && heartbeat.wasSuspended
        }
        guard suspended else { return !isRunning }
        let until = Date().addingTimeInterval(RunHeartbeat.frozenAfter + 1)
        while Date() < until, !hasFrozenRun, isRunning {
            try? await Task.sleep(nanoseconds: 500_000_000)
            gate.withLock { heartbeat.beat(at: Date()) }
        }
        let stop: (Task<Void, Never>?, TimeInterval)? = gate.withLock {
            guard running, heartbeat.isFrozen(at: Date()) else { return nil }
            frozenStopRequested = true
            return (laneTask, Date().timeIntervalSince(heartbeat.movedAt))
        }
        guard let stop else { return !isRunning }
        let (task, idle) = stop
        appLog("A backup iOS suspended mid-upload hadn't moved for \(Int(idle)) s; stopping it to start again")
        task?.cancel()
        let ended = Date().addingTimeInterval(15)
        while isRunning, Date() < ended { try? await Task.sleep(nanoseconds: 200_000_000) }
        if isRunning { AppLog.shared.warn("The suspended backup didn't stop within 15 s") }
        return !isRunning
    }

    /// Stops the running backup immediately (in-flight uploads are cancelled and go back to the queue)
    /// and keeps it paused for automatic runs until the user taps Back up now.
    func pause() {
        Prefs.backupPaused = true
        let task: Task<Void, Never>? = gate.withLock {
            pauseRequested = true
            return laneTask
        }
        task?.cancel()
        appLog("Backup paused by the user")
    }

    /// Stops an in-flight backup before switching or creating a library, without marking automatic backup paused (I12).
    func stopForLibrarySwitch() {
        let task: Task<Void, Never>? = gate.withLock {
            switchStopRequested = true
            return laneTask
        }
        task?.cancel()
        if task != nil { appLog("Stopping backup to switch library") }
    }

    /// Cancels in-flight uploads and PhotoKit exports when iOS expires a background task, without marking
    /// automatic backup paused.
    func cancelCurrentRun() {
        let task: Task<Void, Never>? = gate.withLock { laneTask }
        task?.cancel()
    }

    init(environment: AppEnvironment) {
        self.env = environment
    }

    private var rawDirectory: URL {
        let dir = env.stagingDirectory.appendingPathComponent("raw", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor private func publish(_ change: @MainActor (BackupActivity) -> Void) { change(BackupActivity.shared) }

    /// Fails before the export when the phone can't hold the item's files and one upload part: copying a 10 GB video
    /// out of Photos onto a nearly full phone otherwise fails halfway with a vague Photos error.
    /// A photo locked while it was only on this device gets its lock note once it has a cloud copy, its own or an
    /// identical one already backed up. A duplicate used to leave the lock pending forever.
    private func promoteLock(of localId: String, to cloudItem: MediaItem) async {
        var linked = cloudItem
        linked.localIdentifier = localId
        let item = linked
        await MainActor.run { LockedFolderStore.shared.promotePendingAfterBackup(item: item) }
    }

    private func checkFreeSpace(for asset: PHAsset, name: String) async throws {
        guard let sizes = env.photos.exportSizes(of: asset), let free = CloudUploader.freeSpace(at: rawDirectory) else { return }
        // Telegram's per-file limit depends on the account (Premium); Drive's is fixed (CLOUD_FORMAT §10.6).
        let limit = env.library.location?.kind == .drive ? DriveFormat.partLimit : await env.td.uploadLimit()
        let needed = PartLayout.spaceNeeded(exportSizes: sizes, encrypted: env.library.isEncrypted,
                                            limit: limit) + CloudUploader.spaceMargin
        guard free < needed else { return }
        appLog("Not enough space to back up \(name): needs \(needed >> 20) MB, \(free >> 20) MB free")
        throw NotEnoughSpaceError(needed: needed - free)
    }

    var isRunning: Bool { gate.withLock { running } }

    /// Why the queue can't run right now (nil = OK).
    @MainActor func blocker() -> StopReason? {
        if !env.isConfigured { return .notConfigured }
        if !PhotoLibraryService.hasAccess { return .noPhotoAccess }
        if !NetworkStatus.shared.isOnline { return .offline }
        if networkAllowance() == .nothing { return .waitingForWiFi }
        if Prefs.chargingOnly && !Device.isCharging { return .waitingForPower }
        return nil
    }

    /// What this connection may send: on mobile data with "Photos on mobile data" on, photos go and videos wait.
    func networkAllowance() -> NetworkRule.Allowance {
        let net = NetworkStatus.shared
        return NetworkRule.allowance(wifiOnly: Prefs.wifiOnly, photosOnMobile: Prefs.photosOnMobile,
                                     expensive: net.isExpensive, lowDataMode: net.isLowDataMode)
    }

    // MARK: - Queue

    /// Adds phone assets that match the backup selection and aren't known yet as pending jobs.
    /// `among`: only these assets (Photos' change history), nil for the whole library.
    @discardableResult
    func enqueueNewAssets(force: Bool = false, among ids: Set<String>? = nil) -> Int {
        guard force || Prefs.autoBackup else { return 0 }
        return enqueueLock.withLock {
            // Deleted from the cloud on purpose while still on this device: on the phone only until the user backs it up.
            let known = ((try? env.store.knownLocalIdentifiers()) ?? []).union((try? env.store.offBackupLocalIdentifiers()) ?? [])
            let fresh = env.photos.backupCandidates(among: ids).filter { !known.contains($0.localIdentifier) }
            // Never block "Checking your photos…" with per-asset PHAssetResource XPC round-trips; `process` sets the real
            // `primaryFilename` right before uploading each item.
            let items = fresh.map { makeItem($0, lookupFilename: false) }
            try? env.store.upsert(items)
            return items.count
        }
    }

    /// Removes queued items whose photo was deleted from the phone before it was uploaded (see
    /// `PhotoChangeScan.queuedButDeleted`). Only queue rows go; backed-up items and the cloud copies are untouched.
    @discardableResult
    func dropDeletedQueuedItems() -> Int {
        guard !DemoMode.isActive else { return 0 }
        let queued = (try? env.store.items(status: .queued)) ?? []
        guard !queued.isEmpty else { return 0 }
        // Queued by an earlier Retry with no photo here to upload: back to failed, where the counts and the list agree.
        let stuck = queued.filter(\.isStrandedInCloud)
        if !stuck.isEmpty {
            try? env.store.upsert(stuck.map { var i = $0; i.photoLeftDevice(); return i })
        }
        guard PhotoLibraryService.hasAccess else { return 0 }
        let ids = queued.compactMap(\.localIdentifier)
        guard !ids.isEmpty else { return 0 }
        let present = env.photos.existingIdentifiers(ids)
        // Fast path: every queued local identifier still exists in Photos, so nothing was deleted.
        guard present.count < Set(ids).count else { return 0 }
        let gone = PhotoChangeScan.queuedButDeleted(queued, present: present, libraryIsEmpty: env.photos.fetchAllAssets().count == 0)
        // The list was read before the photo check; an upload may have started since, so only rows still queued go.
        // Part of an upload stays in the channel: `process` shows those as failed, so they can be deleted.
        let dropped = gone.filter { !$0.hasCloudParts && (try? env.store.deleteIfQueued(id: $0.id)) == true }.count
        if dropped > 0 { appLog("Dropped \(dropped) queued items deleted from the phone") }
        return dropped
    }

    // MARK: - Photos' change history (#31)

    private static let changeTokenKey = "photosChangeToken"
    private static let changeSelectionKey = "photosChangeSelection"
    private static let lastFullPhotoScanKey = "photosLastFullScan"

    /// One search for new and edited photos: the token to save once it's done, and the changes since the last search
    /// (nil when the whole library has to be read, see `PhotoChangeScan`).
    struct PhotoSearch {
        let token: Data?
        let changes: (inserted: Set<String>, updated: Set<String>)?
    }

    /// Everything that decides which photos are backed up; a change means photos that didn't change may now belong in.
    private var selectionFingerprint: String {
        var parts = [
            Prefs.mediaFilter.rawValue,
            Prefs.dateFrom.map { String(Int64($0.timeIntervalSince1970)) } ?? "-",
            String(Prefs.includeScreenshots),
            String(Prefs.includeHidden),
            Prefs.albumMode.rawValue,
            Prefs.albumIds.sorted().joined(separator: ",")
        ]
        // Keep the default fingerprint byte-compatible with main so upgrading never invalidates Photos' change token.
        if Prefs.skipScreenRecordings || Prefs.skipMessagingFolders {
            parts.append("sr:\(Prefs.skipScreenRecordings)")
            parts.append("mf:\(Prefs.skipMessagingFolders)")
        }
        return parts.joined(separator: "|")
    }

    /// Queues photos added or edited since the last search, using Photos' change history (a full library read only
    /// when that history can't be used). Cheap when nothing changed, so the Camera action and app opens can call it.
    @discardableResult
    func queueNewPhotos(isCancelled: @Sendable () -> Bool = { false }) -> Int {
        let started = Date()
        let search = beginPhotoSearch()
        if isCancelled() { return 0 }
        let queued = enqueueNewAssets(force: true, among: search.changes.map { $0.inserted.union($0.updated) })
        if isCancelled() { return queued }
        let edited = requeueEditedSinceBackup(among: search.changes?.updated, isCancelled: isCancelled)
        if !isCancelled() {
            finishPhotoSearch(search)
        }
        let how = search.changes.map { "\($0.inserted.count) new and \($0.updated.count) changed photos from Photos' history" } ?? "the whole library"
        appLog(String(format: "Looked for new photos in %@: %d queued, %d edits to check, in %.1f s", how, queued, edited, Date().timeIntervalSince(started)))
        return queued + edited
    }

    /// Drops non-chosen queued items that no longer match tightened backup filters (e.g. Photos only, excluded album,
    /// start date). Runs only when the filter fingerprint changed since the last photo search.
    @discardableResult
    func dropExcludedQueuedItems() -> Int {
        guard PhotoLibraryService.hasAccess, !DemoMode.isActive else { return 0 }
        guard let saved = env.store.meta(Self.changeSelectionKey), saved != selectionFingerprint else { return 0 }
        let queued = ((try? env.store.items(status: .queued)) ?? [])
            .filter { $0.chosen != true && !$0.hasCloudParts && !$0.isImportInFlight && $0.localIdentifier != nil }
        guard !queued.isEmpty else { return 0 }
        let allowed = Set(env.photos.backupCandidates().map(\.localIdentifier))
        var dropped = 0
        for item in queued {
            if let lid = item.localIdentifier, !allowed.contains(lid),
               (try? env.store.deleteIfQueued(id: item.id)) == true {
                dropped += 1
            }
        }
        if dropped > 0 { appLog("Dropped \(dropped) queued items excluded by backup filters") }
        return dropped
    }

    /// Items a run would upload now. Retries waiting for their time don't count, so they don't start empty runs.
    /// Respects `Prefs.autoBackup` so background tasks don't wake for un-chosen items when automatic backup is off.
    func readyCount(shortRun: Bool = false, onlyChosen: Bool = !Prefs.autoBackup) -> Int {
        let ready = runnableItems(now: Date(), onlyChosen: onlyChosen)
        return shortRun ? UploadOrder.forShortRun(ready).count : ready.count
    }

    /// The token is taken before reading anything, so a photo taken during the search is found by the next one.
    private func beginPhotoSearch() -> PhotoSearch {
        let token = env.photos.changeToken()
        let saved = env.store.meta(Self.changeTokenKey).flatMap { Data(base64Encoded: $0) }
        let lastFull = env.store.meta(Self.lastFullPhotoScanKey).flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
        guard let saved, PhotoChangeScan.canUseChanges(hasToken: true, savedSelection: env.store.meta(Self.changeSelectionKey),
                                                       selection: selectionFingerprint, lastFullScan: lastFull, now: Date()) else {
            return PhotoSearch(token: token, changes: nil)
        }
        return PhotoSearch(token: token, changes: env.photos.changedAssets(since: saved))
    }

    private func finishPhotoSearch(_ search: PhotoSearch) {
        guard let token = search.token else { return }
        env.store.setMeta(Self.changeTokenKey, token.base64EncodedString())
        env.store.setMeta(Self.changeSelectionKey, selectionFingerprint)
        if search.changes == nil { env.store.setMeta(Self.lastFullPhotoScanKey, String(Date().timeIntervalSince1970)) }
    }

    /// After a reinstall the restored cloud items aren't linked to this iPhone's photos (the link lived only in
    /// the local database), so every photo looked "not backed up" and would be hashed again. Re-links them with
    /// `RestoreLinker` (caption asset id, else filename + capture second + pixel size) and drops queued
    /// duplicates of the linked photos. Returns the number of items linked.
    @discardableResult
    func relinkRestoredItems() -> Int {
        // Sign-in, app activation and library switches can all ask at once; one pass at a time is enough.
        relinkLock.lock()
        defer { relinkLock.unlock() }
        guard PhotoLibraryService.hasAccess, !DemoMode.isActive else { return 0 }
        // Fast SQL check: skip decoding the library when every backed-up item is already linked to a local photo.
        guard (try? env.store.hasCloudOnlyBackedUpItems()) == true else {
            lastEmptyRelinkSignature = nil
            return 0
        }
        let unlinked = (try? env.store.cloudOnlyBackedUpItems()) ?? []
        guard !unlinked.isEmpty else {
            lastEmptyRelinkSignature = nil
            return 0
        }
        // Skip re-scanning the entire Photos library when neither Photos' change token nor the cloud-only item set
        // changed since the previous pass that found 0 local matches.
        let relinkSignature: String? = env.photos.changeToken().map { token in
            "\(token.base64EncodedString())|\(unlinked.count)|\(unlinked.map(\.id).sorted().joined(separator: ","))"
        }
        if let relinkSignature, relinkSignature == lastEmptyRelinkSignature {
            return 0
        }
        let linked = Set(((try? env.store.localIdentifiers(status: .backedUp)) ?? []).compactMap { $0 })
        let filter = RestoreLinker.Prefilter(unlinked: unlinked)
        var assets: [AssetKey] = []
        var namesLookedUp = 0
        let started = Date()
        env.photos.fetchAllAssets().enumerateObjects { asset, _, _ in
            autoreleasepool {
                guard !linked.contains(asset.localIdentifier) else { return }
                let name: String
                if filter.linksById(asset.localIdentifier) {
                    name = ""
                } else if filter.needsFilename(creationDate: asset.creationDate, pixelWidth: asset.pixelWidth, pixelHeight: asset.pixelHeight),
                          let found = self.env.photos.originalResources(for: asset)?.primary.originalFilename {
                    name = found
                    namesLookedUp += 1
                } else {
                    return
                }
                assets.append(AssetKey(localIdentifier: asset.localIdentifier, filename: name, creationDate: asset.creationDate,
                                       pixelWidth: asset.pixelWidth, pixelHeight: asset.pixelHeight))
            }
        }
        appLog(String(format: "Relink: %d candidate photos, %d file names looked up, in %.1f s", assets.count, namesLookedUp, Date().timeIntervalSince(started)))
        let links = RestoreLinker.match(unlinked: unlinked, assets: assets)
        guard !links.isEmpty else {
            lastEmptyRelinkSignature = relinkSignature
            return 0
        }
        lastEmptyRelinkSignature = nil
        let linkedAssets = Set(links.values)
        let pending = ((try? env.store.items(status: .queued)) ?? []) + ((try? env.store.items(status: .failed)) ?? []) + ((try? env.store.items(status: .tooLarge)) ?? [])
        let duplicates = pending.filter { $0.localIdentifier.map(linkedAssets.contains) == true }
        for d in duplicates { try? env.store.delete(id: d.id) }
        try? env.store.upsert(unlinked.compactMap { item in
            links[item.id].map { var i = item; i.localIdentifier = $0; return i }
        })
        appLog("Relinked \(links.count) of \(unlinked.count) restored items to photos on this iPhone (\(duplicates.count) queued duplicates removed)")
        return links.count
    }

    /// "Back up" on chosen photos: queues them regardless of the backup selection (and retries failed ones).
    /// Trashed items are verified against the cloud before recovery so deleted cloud files are re-uploaded instead
    /// of being falsely marked backed up.
    @discardableResult
    func enqueue(localIdentifiers: [String]) -> Int {
        let (items, trashed) = prepareManualEnqueue(localIdentifiers: localIdentifiers)
        prioritizeIfRunning(items)
        if !trashed.isEmpty {
            Task.detached(priority: .userInitiated) { [weak self] in
                await self?.recoverOrRequeue(trashed)
            }
        }
        return items.count + trashed.count
    }

    /// Async version of `enqueue` that awaits cloud-verified recovery of any trashed items before returning.
    @discardableResult
    func enqueueAndRecover(localIdentifiers: [String]) async -> (queued: Int, recovered: Int) {
        let (items, trashed) = prepareManualEnqueue(localIdentifiers: localIdentifiers)
        prioritizeIfRunning(items)
        let outcome = await recoverOrRequeue(trashed)
        return (items.count + outcome.requeued, outcome.recovered)
    }

    /// Serialized, deduplicated manual enqueue. Uses batch PHAsset fetch and skips slow per-asset `PHAssetResource`
    /// filename lookups on large selections so "Select All → Back up" finishes in milliseconds without racing.
    private func prepareManualEnqueue(localIdentifiers: [String]) -> (items: [MediaItem], trashed: [MediaItem]) {
        var seen = Set<String>()
        let uniqueIds = localIdentifiers.filter { seen.insert($0).inserted }
        guard !uniqueIds.isEmpty else { return ([], []) }

        return enqueueLock.withLock {
            let lookupNames = uniqueIds.count <= 200
            var items: [MediaItem] = []
            var trashed: [MediaItem] = []
            var missingIds: [String] = []
            for id in uniqueIds {
                try? env.store.allowBackup(localIdentifier: id)
                if var existing = try? env.store.item(localIdentifier: id) {
                    // Never overwrite an in-flight upload or already backed-up item with a stale snapshot.
                    guard existing.status != .backedUp, existing.status != .uploading else { continue }
                    if existing.status == .trashed {
                        trashed.append(existing)
                        continue
                    }
                    if existing.status == .failed { existing.job = JobMachine.reduce(existing.job, .retry) }
                    existing.chosen = true
                    items.append(existing)
                } else {
                    missingIds.append(id)
                }
            }
            if !missingIds.isEmpty {
                let assets = env.photos.assets(localIdentifiers: missingIds)
                for id in missingIds {
                    guard let asset = assets[id] else { continue }
                    var item = makeItem(asset, lookupFilename: lookupNames)
                    item.chosen = true
                    items.append(item)
                }
            }
            try? env.store.upsert(items)
            return (items, trashed)
        }
    }

    /// Verifies trashed items still exist in the cloud before recovering them. Any whose cloud objects were
    /// permanently deleted on another device are re-queued as fresh uploads from this device.
    @discardableResult
    private func recoverOrRequeue(_ trashed: [MediaItem]) async -> (recovered: Int, requeued: Int) {
        guard !trashed.isEmpty else { return (0, 0) }
        let recovered = (try? await GalleryActions.recover(trashed)) ?? 0
        // Items whose cloud copies were gone were forgotten by `GalleryActions.recover`; re-queue their local assets.
        var toUpload: [MediaItem] = []
        for old in trashed {
            guard let lid = old.localIdentifier else { continue }
            if (try? env.store.item(localIdentifier: lid)) == nil, let asset = env.photos.asset(localIdentifier: lid) {
                var fresh = makeItem(asset)
                fresh.chosen = true
                toUpload.append(fresh)
            }
        }
        if !toUpload.isEmpty {
            try? env.store.upsert(toUpload)
            prioritizeIfRunning(toUpload)
            await MainActor.run { ContinuedBackup.start(everything: false) }
        }
        return (recovered, toUpload.count)
    }

    /// If a backup is already running, moves manually chosen items to the front of its queue (or schedules a
    /// follow-up run if the current run is connecting or in post-upload maintenance).
    private func prioritizeIfRunning(_ items: [MediaItem]) {
        guard !items.isEmpty else { return }
        let queue: JobQueue? = gate.withLock {
            if let q = activeQueue { return q }
            if running { rerunNeeded = true }
            return nil
        }
        if let queue {
            Task {
                let added = await queue.prioritize(items)
                if added > 0 { await self.publish { $0.total += added } }
            }
        }
    }

    private func makeItem(_ asset: PHAsset, lookupFilename: Bool = true) -> MediaItem {
        let name = (lookupFilename ? env.photos.originalResources(for: asset)?.primary.originalFilename : nil)
            ?? "IMG_\(asset.localIdentifier.prefix(8))"
        var item = MediaItem(localIdentifier: asset.localIdentifier, sha256: "", filename: name,
                             kind: PhotoLibraryService.kind(of: asset), creationDate: asset.creationDate,
                             latitude: asset.location?.coordinate.latitude, longitude: asset.location?.coordinate.longitude,
                             pixelWidth: asset.pixelWidth, pixelHeight: asset.pixelHeight,
                             duration: asset.mediaType == .video ? asset.duration : nil, fileSize: 0,
                             encrypted: env.library.isEncrypted, status: .queued)
        item.favorite = asset.isFavorite ? true : nil
        return item
    }

    /// `onlyChosen`: just the items the user picked (see `MediaItem.chosen`).
    func runnableItems(now: Date, onlyChosen: Bool = false) -> [MediaItem] {
        let pending = ((try? env.store.items(status: .queued)) ?? []) + ((try? env.store.items(status: .uploading)) ?? [])
        return UploadOrder.sorted(pending.filter { $0.localIdentifier != nil && ($0.notBefore.map { $0 <= now } ?? true) && (!onlyChosen || $0.chosen == true) })
    }

    /// Processes the queue with up to two concurrent uploads until it is empty, `deadline` passes,
    /// or `isCancelled` returns true. Safe to call from the UI, App Intents and BGTasks.
    /// `includeNew`: also queue every photo not yet in the cloud ("Back up now"). Otherwise only items already
    /// queued (photos the user chose, retries) are uploaded, unless automatic backup is on.
    func run(deadline: Date? = nil, userStarted: Bool = false, includeNew: Bool = false,
             shortRun: Bool = false,
             isCancelled callerCancelled: @escaping @Sendable () -> Bool = { false },
             progress: (@Sendable (Int, Int) -> Void)? = nil) async -> Summary {
        // The run stays in the library it started in. A library switch waits only so long for the run to stop; a lane
        // still busy after it must not upload into, or delete message ids from, the new channel.
        await BackupRun.$location.withValue(env.library.location) {
            await runBody(deadline: deadline, userStarted: userStarted, includeNew: includeNew, shortRun: shortRun,
                          isCancelled: callerCancelled, progress: progress)
        }
    }

    private func runBody(deadline: Date?, userStarted: Bool, includeNew: Bool, shortRun: Bool,
                         isCancelled callerCancelled: @escaping @Sendable () -> Bool,
                         progress: (@Sendable (Int, Int) -> Void)?) async -> Summary {
        var summary = Summary()
        if userStarted {
            Prefs.backupPaused = false
        } else if Prefs.backupPaused {
            summary.error = "Backup is paused. Open Lelvo and tap Back up now to resume."
            return summary
        } else if Prefs.selectiveBackupRules.isQuietHour(
            hour: Calendar.current.component(.hour, from: Date()),
            isPlus: PlusStore.isPlusSnapshot
        ) {
            appLog("Automatic backup paused for quiet hours")
            summary.error = "Paused for quiet hours."
            return summary
        }
        if DemoMode.isActive {
            guard userStarted else { return summary }
            await publish { $0.isStarting = false }
            let demo = await runDemo(progress: progress)
            await announce(demo)
            return demo
        }
        if let reason = await blocker() {
            // Waiting for Wi-Fi, no access to Photos…: a tap has to say so, or the button looks broken.
            summary.error = reason.localizedDescription
            await publish {
                $0.isStarting = false
                $0.message = reason.localizedDescription
                $0.lastSummary = summary
            }
            if userStarted { await announce(summary) }
            // Launch skipped foreground search indexing expecting this backup to run; resume it when blocked.
            if PhotoLibraryService.hasAccess { env.search.indexInForeground() }
            return summary
        }
        let claim: () -> Bool = { [self] in
            gate.withLock {
                if running { return false }
                running = true
                return true
            }
        }
        // A run iOS froze in the background would otherwise turn this one away for as long as the process lives.
        var claimed = claim()
        if !claimed, await stopFrozenRun() { claimed = claim() }
        if !claimed {
            summary.error = StopReason.alreadyRunning.localizedDescription
            await publish { $0.isStarting = false }
            return summary
        }
        // Pause foreground Vision ML search indexing while uploading so CPU/Neural Engine + radio don't stack heat.
        env.search.stopForeground()
        defer {
            gate.withLock { running = false; laneTask = nil; activeQueue = nil }
            env.search.indexInForeground()
        }
        let isCancelled: @Sendable () -> Bool = { [weak self] in
            callerCancelled() || (self?.isPauseRequested ?? false) || (self?.isSwitchStopRequested ?? false) || (self?.isFrozenStopRequested ?? false)
        }
        gate.withLock { pauseRequested = false; switchStopRequested = false; frozenStopRequested = false; runStopCause = nil; heartbeat = RunHeartbeat(startedAt: Date()) }
        // Beats while the process is awake; a long gap between beats means iOS suspended it.
        // Also tracks peak RAM footprint and logs a warning if memory climbs into the Jetsam danger zone.
        let peakRAM = PeakMemoryTracker()
        let beating = Task.detached { [weak self] in
            var lastMemWarn = Date.distantPast
            var lastWarnedMB = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let self else { return }
                self.gate.withLock { self.heartbeat.beat(at: Date()) }
                let mb = AppMemory.footprintMB()
                let peak = peakRAM.record(mb)
                let now = Date()
                if (mb >= 350 || (lastWarnedMB > 0 && mb >= lastWarnedMB + 100)),
                   now.timeIntervalSince(lastMemWarn) >= 30 {
                    lastMemWarn = now
                    lastWarnedMB = mb
                    let lanes = await MainActor.run { BackupActivity.shared.diagnosticLanes }
                    AppLog.shared.warn("High memory during backup: footprint \(mb) MB (peak \(peak) MB), thermal \(AppMemory.thermalStateName()), lanes=\(lanes)")
                }
            }
        }
        defer { beating.cancel() }

        let onTelegram = env.library.location?.kind != .drive
        let needsConnect = onTelegram && !env.td.isReady
        let libraryWords = await MainActor.run { StorageWords.current.yourLibrary }
        await publish {
            $0.isRunning = true
            $0.isStarting = false
            $0.message = needsConnect ? "Connecting to Telegram…" : "Checking \(libraryWords)…"
        }
        if needsConnect {
            do {
                try await env.waitForStorage(timeout: 25)
            } catch {
                summary.error = error.localizedDescription
                let final = summary
                await publish { $0.isRunning = false; $0.lastSummary = final; $0.message = final.text }
                if userStarted { await announce(final) }
                return summary
            }
        }
        if isCancelled() {
            if isPauseRequested { summary.error = pausedSummaryMessage() }
            let final = summary
            await publish { $0.isRunning = false; $0.lastSummary = final; $0.message = final.text }
            if userStarted { await announce(final) }
            return summary
        }
        // Reconcile anything sent before an interruption so it isn't uploaded twice.
        if env.library.hasPendingRestore {
            env.library.resumeRestoreInBackground()
            let note = "Finishing library restore before backing up."
            await publish { $0.isRunning = false; $0.message = note }
            return summary
        }
        await publish { $0.message = "Checking \(libraryWords)…" }
        _ = try? await env.library.scan(full: false)
        if isCancelled() {
            if isPauseRequested { summary.error = pausedSummaryMessage() }
            let final = summary
            await publish { $0.isRunning = false; $0.lastSummary = final; $0.message = final.text }
            if userStarted { await announce(final) }
            return summary
        }
        await publish { $0.message = "Checking your photos…" }
        relinkRestoredItems()
        if !isCancelled() {
            if let removed = try? env.store.deduplicateQueuedItems(), removed > 0 {
                appLog("Removed \(removed) duplicate queued items")
            }
        }
        if !isCancelled() { dropDeletedQueuedItems() }
        if !isCancelled() { dropExcludedQueuedItems() }
        if !isCancelled(), includeNew || Prefs.autoBackup { queueNewPhotos(isCancelled: isCancelled) }
        if isCancelled() {
            if isPauseRequested { summary.error = pausedSummaryMessage() }
            let final = summary
            await publish { $0.isRunning = false; $0.lastSummary = final; $0.message = final.text }
            if userStarted { await announce(final) }
            return summary
        }

        // Items left "uploading" by a killed process go back to pending. A Takeout import's own uploads aren't ours:
        // resetting one mid-upload made it look failed and offered to delete it.
        if let stale = try? env.store.items(status: .uploading).filter({ !$0.isImportInFlight }) {
            try? env.store.upsert(stale.map { var i = $0; i.job = JobMachine.reduce(i.job, .interrupted); return i })
        }
        // Photos that failed only on passing errors (network, timeout) get one more go, at most once a day (D1).
        if let failed = try? env.store.items(status: .failed) {
            let now = Date()
            let retried: [MediaItem] = failed.compactMap { item in
                guard item.localIdentifier != nil, !item.isStrandedInCloud,
                      let job = JobMachine.autoRetry(item.job, now: now) else { return nil }
                var i = item; i.job = job; return i
            }
            if !retried.isEmpty {
                try? env.store.upsert(retried)
                appLog("Trying \(retried.count) photos again that failed on a network error")
            }
        }

        let onlyChosen = !includeNew && !Prefs.autoBackup
        // Videos wait for Wi-Fi when only photos may use mobile data. Same filter as a short run (photos only).
        let photosOnly = shortRun || networkAllowance() == .photosOnly
        if photosOnly, !shortRun { appLog("On mobile data: photos only, videos wait for Wi-Fi") }
        // Scope `runnable`, `selected`, and `videoItems` tightly so tens of thousands of full `MediaItem` structs
        // are released immediately instead of staying pinned in RAM for the entire backup run.
        let plan: (ids: [String], initialDeferredVideos: Int, photoCount: Int, videoCount: Int, videoSeconds: Double) = {
            let runnable = runnableItems(now: Date(), onlyChosen: onlyChosen)
            let selected = photosOnly ? UploadOrder.forShortRun(runnable) : runnable
            let deferred = photosOnly && !shortRun ? max(0, runnable.count - selected.count) : 0
            var photos = 0, videos = 0
            var seconds = 0.0
            for item in selected {
                if item.kind == .video {
                    videos += 1
                    seconds += max(item.duration ?? BackupTimeEstimator.fallbackVideoDuration, 1)
                } else {
                    photos += 1
                }
            }
            return (selected.map(\.id), deferred, photos, videos, seconds)
        }()
        let initialDeferredVideos = plan.initialDeferredVideos
        let queue = JobQueue(ids: plan.ids, photosOnly: photosOnly)
        gate.withLock { activeQueue = queue }
        let total = await queue.count
        await publish { a in
            a.done = 0
            a.total = total
            a.videosWaitingForWiFi = initialDeferredVideos
            a.message = total == 0
                ? (initialDeferredVideos > 0 ? "\(initialDeferredVideos) video\(initialDeferredVideos == 1 ? "" : "s") waiting for Wi-Fi." : "Everything is backed up.")
                : "Backing up \(total) \(initialDeferredVideos > 0 ? (total == 1 ? "photo" : "photos") : (total == 1 ? "item" : "items"))…"
            a.lanes = [:]
            a.uploaded = 0
            a.failed = 0
            a.beginEstimate(photos: plan.photoCount, videos: plan.videoCount, videoSeconds: plan.videoSeconds)
        }
        let startMB = AppMemory.footprintMB()
        _ = peakRAM.record(startMB)
        appLog("Backup run: \(total) items queued\(initialDeferredVideos > 0 ? " (\(initialDeferredVideos) videos waiting for Wi-Fi)" : "") (footprint \(startMB) MB, thermal \(AppMemory.thermalStateName()))")
        debugLog({
            let net = NetworkStatus.shared
            let freeMB = (CloudUploader.freeSpace(at: FileManager.default.temporaryDirectory) ?? 0) >> 20
            let kind = env.library.location?.kind.rawValue ?? "none"
            let thermal = ProcessInfo.processInfo.thermalState.rawValue
            let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            return "Backup env: storage=\(kind) e2e=\(env.library.isEncrypted) net=\(net.isOnline ? (net.isExpensive ? "cellular" : "wifi") : "offline") lowData=\(net.isLowDataMode) lowPower=\(lowPower) thermal=\(thermal) freeMB=\(freeMB) userStarted=\(userStarted) shortRun=\(shortRun) photosOnly=\(photosOnly)"
        }())

        // A short run stops starting uploads 8 s early: one already sent keeps going until Telegram confirms it, and iOS
        // ends the run soon after the deadline. Seen on the iPhone: a run meant for 25 s lasted 54 s.
        let startBy = shortRun ? deadline?.addingTimeInterval(-8) : deadline
        let counter = Counter()
        let laneCount = activeParallelUploads
        let lanes = Task { await withTaskGroup(of: Void.self) { group in
            for lane in 0..<laneCount {
                group.addTask { [self] in
                    while let item = await queue.next() {
                        if let cause = currentRunStopCause {
                            if await queue.drain() { appLog("Backup stopped: \(cause.message(for: env.library.location?.kind))") }
                            break
                        }
                        if isCancelled() || startBy.map({ Date() > $0 }) == true {
                            if await queue.drain() {
                                appLog("Backup stopped: \(isPauseRequested ? "paused" : isSwitchStopRequested ? "library switched" : isFrozenStopRequested ? "suspended by iOS" : (startBy.map { Date() > $0 } == true ? "out of time for this run" : "ended by iOS"))")
                            }
                            break
                        }
                        // A blip (Wi-Fi roaming, a moment of Low Data Mode) used to end the whole run after a few
                        // items; wait it out, and stop only if it lasts.
                        if let reason = await waitForConditions(isCancelled: isCancelled) {
                            await publish { $0.message = reason.localizedDescription }
                            if await queue.drain() { appLog("Backup stopped: \(reason.localizedDescription) (for over 2 minutes)") }
                            break
                        }
                        // Left Wi-Fi for mobile data during the run: wait out brief Wi-Fi Assist / roaming blips
                        // before deferring videos and continuing with any remaining photos.
                        if item.kind == .video, networkAllowance() == .photosOnly {
                            if await waitForVideoWiFi(isCancelled: isCancelled) {
                                // Still on mobile data after patience expired: keep videos queued for Wi-Fi,
                                // and switch the active queue to photos-only so remaining photos still upload.
                                let leftVideos = runnableItems(now: .distantFuture, onlyChosen: onlyChosen).filter { $0.kind == .video }.count
                                await publish { a in
                                    a.notice = nil
                                    a.videosWaitingForWiFi = leftVideos
                                }
                                await queue.setPhotosOnly(true)
                                appLog("On mobile data: \(leftVideos) videos waiting for Wi-Fi, continuing with photos (\(NetworkStatus.shared.expenseDetail))")
                                continue
                            }
                            if isCancelled() { continue }
                            // Network may have dropped from .photosOnly to .nothing while waiting; re-check before uploading.
                            if let reason = await waitForConditions(isCancelled: isCancelled) {
                                await publish { $0.message = reason.localizedDescription }
                                if await queue.drain() { appLog("Backup stopped: \(reason.localizedDescription) (for over 2 minutes)") }
                                break
                            }
                        }
                        await waitForFloodPause(isCancelled: isCancelled)
                        // A retried item keeps its backoff (5 s, 10 s, 20 s…). Requeued in this run it came back
                        // after one round, so a minute without Telegram used up every attempt and marked it failed.
                        await waitForBackoff(of: item, isCancelled: isCancelled)
                        if isCancelled() { continue }
                        // The check at the top of the loop stops the run and logs why.
                        guard await acquireLaneSlot(isCancelled: isCancelled) else { continue }
                        await paceUploadStart()
                        let outcome = await UploadSlotLease.$held.withValue(true) {
                            await process(item, lane: lane, isCancelled: isCancelled)
                        }
                        gate.withLock { uploadSlots.release() }
                        noteMoved()
                        if outcome == .retryLater, await queue.requeue(item) {
                            // Slowed down or a temporary network error: try again later in this same run.
                            continue
                        }
                        let done = await counter.record(outcome, isVideo: item.kind == .video)
                        let snap = await counter.snapshot()
                        // Keep TDLib's internal file/chat cache bounded during huge 25k-item backups so RAM
                        // never creeps toward iOS jetsam limits on 4–6 GB devices (iPhone 12 Pro / 13 Pro).
                        if env.usesTelegram && done > 0 && done % 40 == 0 && AppMemory.footprintMB() >= 250 {
                            await env.td.optimizeStorage(maxBytes: Prefs.mediaCacheBytes)
                        }
                        progress?(done, total)
                        let landed = outcome == .uploaded ? item.localIdentifier : nil
                        let isVideo = item.kind == .video
                        let videoDuration = item.duration
                        let wasUploaded = outcome == .uploaded
                        await publish { a in
                            // Two lanes publish concurrently; keep counters monotonic if an earlier lane lands on MainActor second.
                            a.done = max(a.done, done)
                            a.uploaded = max(a.uploaded, snap.uploaded + snap.duplicate)
                            a.failed = max(a.failed, snap.failed)
                            a.recordEstimateCompletion(isVideo: isVideo, videoDuration: videoDuration, uploaded: wasUploaded)
                            if let landed { a.landed = BackupActivity.Landed(localIdentifier: landed, sequence: a.done) }
                        }
                        // Pipelined Multi-Copy: feed each confirmed upload straight to Step 2 in parallel
                        // so the second cloud starts copying immediately (with zero Drive re-download via handoff).
                        if wasUploaded && !shortRun && MultiCopyService.isSecondCopyPipelineEnabledSnapshot {
                            let confirmedId = item.id
                            Task { @MainActor in
                                MultiCopyService.shared.enqueueConfirmedPrimaryItem(confirmedId)
                            }
                        }
                    }
                }
            }
        } }
        gate.withLock { laneTask = lanes }
        if isPauseRequested || isSwitchStopRequested { lanes.cancel() }
        await lanes.value
        // Clear activeQueue before post-upload maintenance so manually chosen items added now trigger a follow-up run.
        gate.withLock { activeQueue = nil }
        // Finishing earlier backups and making video/photo fast copies can be large: Wi-Fi (or Wi-Fi only off) only.
        if !shortRun, networkAllowance() == .everything, !isCancelled(), deadline.map({ Date() < $0 }) ?? true {
            await completeEarlierBackups(deadline: deadline, isCancelled: isCancelled)
            await makeEarlierScreenCopies(deadline: deadline, isCancelled: isCancelled)
            await makeEarlierStreamingCopies(deadline: deadline, isCancelled: isCancelled)
            await waitForFloodPause(isCancelled: isCancelled)
            await env.library.writeSnapshotIfDue()
        }

        let counts = await counter.snapshot()
        summary.uploaded = counts.uploaded
        summary.uploadedVideos = counts.videos
        summary.alreadyBackedUp = counts.duplicate
        summary.failed = counts.failed
        summary.remaining = runnableItems(now: .distantFuture, onlyChosen: onlyChosen).count
        summary.videosWaitingForWiFi = await MainActor.run { BackupActivity.shared.videosWaitingForWiFi }
        await env.enforceCacheLimits()
        await GalleryActions.emptyExpiredTrash()
        if summary.uploaded > 0 {
            UserDefaults.standard.set(Date(), forKey: Prefs.Key.lastBackupAt)
            if !shortRun {
                Task { @MainActor in
                    if !ContinuedBackup.handlesSecondCopyInline {
                        MultiCopyService.shared.triggerAutoMirrorIfNeeded()
                    }
                }
            }
        }
        if isPauseRequested {
            summary.error = summary.uploaded > 0
                ? "Paused after \(summary.uploaded) \(summary.uploaded == 1 ? "item" : "items"). Tap Resume backup to continue."
                : pausedSummaryMessage()
        }
        if let cause = currentRunStopCause {
            summary.stopCause = cause
            summary.error = cause.message(for: env.library.location?.kind)
        }
        let final = summary
        await publish { a in a.isRunning = false; a.lastSummary = final; a.message = final.text; a.lanes = [:]; a.notice = nil; a.videosWaitingForWiFi = 0 }
        let endMB = AppMemory.footprintMB()
        let peakMB = peakRAM.record(endMB)
        appLog("Backup run finished: \(summary.text) (footprint \(endMB) MB, peak \(peakMB) MB, thermal \(AppMemory.thermalStateName()))")
        if userStarted { await announce(final) }
        let shouldRerun = gate.withLock { () -> Bool in
            defer { rerunNeeded = false }
            return rerunNeeded && !isCancelled()
        }
        if shouldRerun {
            Task { @MainActor in ContinuedBackup.start(everything: false) }
        }
        return summary
    }

    /// Tells the person who tapped Back up how it ended, also when there was nothing to do.
    @MainActor private func announce(_ summary: Summary) {
        if summary.error != nil {
            ToastCenter.shared.show(.info, summary.text, seconds: 5)
        } else if summary.uploaded == 0, summary.alreadyBackedUp == 0, summary.failed == 0, summary.remaining == 0 {
            ToastCenter.shared.show(.success, "Everything is backed up")
        } else {
            ToastCenter.shared.show(summary.failed > 0 ? .failure : .success, summary.text)
        }
    }

    /// App Review demo: "uploads" the demo's waiting items with real progress in the UI, without any network.
    /// The reviewer's own photos are never marked as backed up.
    private func runDemo(progress: (@Sendable (Int, Int) -> Void)?) async -> Summary {
        var summary = Summary()
        let alreadyRunning: Bool = gate.withLock {
            if running { return true }
            running = true
            return false
        }
        if alreadyRunning { summary.error = StopReason.alreadyRunning.localizedDescription; return summary }
        defer { gate.withLock { running = false } }
        let items = DemoMode.pendingItems()
        let total = items.count
        await publish { a in
            a.isRunning = true; a.done = 0; a.total = total; a.uploaded = 0; a.failed = 0; a.lanes = [:]
            a.message = total == 0 ? "Everything is backed up." : "Backing up \(total) \(total == 1 ? "item" : "items")…"
        }
        var stopped = false
        demo: for (i, original) in items.enumerated() {
            let lane = "\(i % Self.maxConcurrentUploads)"
            let size = original.fileSize
            for step in 1...10 {
                // App Review tries Pause too; the items not done yet stay waiting.
                if Prefs.backupPaused { stopped = true; break demo }
                try? await Task.sleep(nanoseconds: 120_000_000)
                await publish { $0.lanes[lane] = BackupActivity.LaneProgress(name: original.filename, sent: size * Int64(step) / 10, total: size) }
            }
            var item = original
            item.uploadedAt = Date()
            item.verifiedAt = Date()
            save(item)
            DemoMode.markUploaded(item)
            summary.uploaded += 1
            progress?(i + 1, total)
            let done = i + 1
            await publish { a in a.done = done; a.uploaded = done; a.lanes[lane] = nil }
        }
        if stopped {
            let final = summary
            await publish { a in a.isRunning = false; a.lastSummary = final; a.message = final.text; a.lanes = [:] }
            appLog("Demo backup paused")
            return summary
        }
        DemoMode.pendingUploaded()
        if total > 0 { UserDefaults.standard.set(Date(), forKey: Prefs.Key.lastBackupAt) }
        let final = summary
        await publish { a in a.isRunning = false; a.lastSummary = final; a.message = final.text; a.lanes = [:] }
        appLog("Demo backup finished: \(final.text)")
        return summary
    }

    /// Moves every failed item back to pending (the "Retry failed" button).
    func retryFailed() {
        // Without a photo on this device backup can't upload it (a failed Takeout import retries from the import
        // screen), and a retried row would sit in the queue for ever.
        guard let all = try? env.store.items(status: .failed).filter({ !$0.isStrandedInCloud && $0.localIdentifier != nil }) else { return }
        // A photo with no original file fails the same way every time: it stays under Failed with its reason and is tried
        // again only when the photo changes.
        let setAside = (try? env.store.ignoredAmong(all)) ?? []
        let failed = all.filter { !($0.localIdentifier.map(setAside.contains) ?? false) }
        // Retrying is an explicit choice: these upload even when the rest of the queue is left alone.
        try? env.store.upsert(failed.map { var i = $0; i.job = JobMachine.reduce(i.job, .retry); i.chosen = true; return i })
    }

    /// Nil when the backup may go on; waits up to `patience` for a condition (offline, Wi-Fi only, charging only) to
    /// clear, telling the user what it's waiting for, and returns the reason if it doesn't.
    private func waitForConditions(isCancelled: () -> Bool, patience: TimeInterval = 120) async -> StopReason? {
        guard var reason = await blocker() else { return nil }
        // Both lanes wait for the same thing; one log line for it.
        let first = gate.withLock { waitingLanes += 1; return waitingLanes == 1 }
        defer { gate.withLock { waitingLanes -= 1 } }
        if first {
            let detail = reason == .waitingForWiFi ? " (\(NetworkStatus.shared.expenseDetail))" : ""
            appLog("Backup waiting: \(reason.localizedDescription)\(detail)")
        }
        let until = Date().addingTimeInterval(patience)
        while Date() < until, !isCancelled() {
            await publish { $0.message = reason.localizedDescription }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let still = await blocker() else {
                if first { appLog("Backup continuing") }
                await publish { $0.message = nil }
                return nil
            }
            reason = still
        }
        return reason
    }

    /// Waits up to `patience` when a video hits `.photosOnly` mid-run (e.g. Wi-Fi Assist or roaming briefly marking
    /// Wi-Fi expensive under heavy upload). Returns `true` if still `.photosOnly` after `patience`, `false` if Wi-Fi
    /// returned (or the run was cancelled).
    private func waitForVideoWiFi(isCancelled: () -> Bool, patience: TimeInterval = 120) async -> Bool {
        guard networkAllowance() == .photosOnly else { return false }
        let first = gate.withLock { waitingLanes += 1; return waitingLanes == 1 }
        defer { gate.withLock { waitingLanes -= 1 } }
        if first {
            appLog("Backup waiting for Wi-Fi for videos (\(NetworkStatus.shared.expenseDetail))")
        }
        let started = Date()
        let until = started.addingTimeInterval(patience)
        while Date() < until, !isCancelled() {
            // Avoid flashing the notice during a 1-2 s Wi-Fi roam.
            if Date().timeIntervalSince(started) >= 4 {
                await publish { $0.notice = "Waiting for Wi-Fi for videos…" }
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if networkAllowance() != .photosOnly {
                if first { appLog("Backup continuing videos on Wi-Fi") }
                await publish { $0.notice = nil }
                return false
            }
        }
        await publish { $0.notice = nil }
        return !isCancelled() && networkAllowance() == .photosOnly
    }

    /// Brief settle check before skipping optional `sp`/`d` copies right after a heavy upload: iOS Wi-Fi Assist can
    /// briefly mark the path expensive while an upload saturates the link, then clear within a couple seconds.
    private func hasUnmeteredNetwork(isCancelled: () -> Bool) async -> Bool {
        if networkAllowance() == .everything { return true }
        guard NetworkStatus.shared.kind == .wifi, !NetworkStatus.shared.isLowDataMode else { return false }
        for _ in 0..<3 {
            if isCancelled() { return false }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if networkAllowance() == .everything { return true }
        }
        return false
    }

    /// Holds a send until any `FLOOD_WAIT` is over, then spaces every Telegram message send (original, thumbnail,
    /// screen copy, fast version) so fast connections never burst past Telegram's pacing limits (#153).
    func waitBeforeSending() async throws {
        await waitForFloodPause(isCancelled: { Task.isCancelled || isPauseRequested })
        if Task.isCancelled || isPauseRequested { throw CancellationError() }
        await paceUploadStart()
        if Task.isCancelled || isPauseRequested { throw CancellationError() }
    }

    private func waitForBackoff(of queued: MediaItem, isCancelled: () -> Bool) async {
        while !isCancelled() {
            guard let until = (try? env.store.item(id: queued.id))?.notBefore else { return }
            let wait = until.timeIntervalSinceNow
            if wait <= 0 { return }
            try? await Task.sleep(nanoseconds: UInt64(min(wait, 1) * 1_000_000_000))
        }
    }

    private func waitForFloodPause(isCancelled: () -> Bool) async {
        var paused = false
        while !isCancelled() {
            let wait = gate.withLock { pausedUntil }.timeIntervalSinceNow
            if wait <= 0 { break }
            paused = true
            let seconds = Int(wait.rounded(.up))
            // Drive's 750 GB a day upload cap pauses for a day (CLOUD_FORMAT §10.7): end the run cleanly instead of
            // sleeping for 24 hours with the screen held awake.
            if seconds >= DriveClient.dailyCapPause - 60 {
                let note = "\(StorageWords.current.name) has reached its upload limit for today. Backup continues in 24 hours."
                await publish { $0.notice = note }
                appLog("Backup paused: hit 24h daily upload cap")
                gate.withLock { pauseRequested = true }
                break
            }
            let note = "\(StorageWords.current.name) asked to pause: resuming \(UploadPacing.formatWait(seconds: seconds)). Your photos are safe and backup continues on its own."
            await publish { $0.notice = note }
            try? await Task.sleep(nanoseconds: UInt64(min(wait, 1) * 1_000_000_000))
        }
        if paused { await publish { $0.notice = nil } }
    }

    // MARK: - One item

    private func save(_ item: MediaItem) {
        // Never write an item from a previous library into a newly switched library's index.
        if let runLocation = BackupRun.location, env.library.location != runLocation { return }
        try? env.store.upsert(item)
    }

    private func process(_ queued: MediaItem, lane: Int, isCancelled: @escaping @Sendable () -> Bool) async -> Outcome {
        guard var item = try? env.store.item(id: queued.id), item.status == .queued || item.status == .uploading else { return .skipped }
        guard let localId = item.localIdentifier, let asset = env.photos.asset(localIdentifier: localId) else {
            // Without access to Photos every photo looks deleted: leave the item alone until access comes back.
            if item.localIdentifier != nil, !PhotoLibraryService.hasAccess { return .skipped }
            if item.hasCloudParts {
                // Part of it is in the channel: dropping the row hid it until the next scan brought it back as failed.
                // The photo left this device: without its id the item can't be retried for ever, and can be deleted.
                item.photoLeftDevice()
                save(item)
                return item.status == .failed ? .failed : .skipped
            }
            // Deleted from the phone before it was uploaded: nothing left to back up.
            try? env.store.delete(id: item.id)
            return .skipped
        }
        if item.editCheck == true, item.cloudParts != nil {
            return await processEditUpdate(item, asset: asset, lane: lane)
        }
        item.job = JobMachine.reduce(item.job, .start)
        save(item)
        let laneKey = "\(lane)"
        let displayName = item.filename
        await publish { $0.lanes[laneKey] = BackupActivity.LaneProgress(name: displayName, sent: 0, total: 0) }

        var exported: ExportedAsset?
        defer {
            exported?.cleanup()
            Task { await self.publish { $0.lanes[laneKey] = nil } }
        }
        do {
            // Tried before and unchanged since: the duplicate check can use the stored hash before anything is exported
            // (a duplicate then never touches the file, which may have to come from iCloud Photos).
            if item.cloudParts == nil, !item.sha256.isEmpty, item.assetModifiedAt != nil, item.assetModifiedAt == asset.modificationDate,
               item.hasEdit != true || item.roleHashes?["e"] != nil,
               let twin = try env.store.items(sha256: item.sha256).first(where: {
                   $0.id != item.id && $0.status == .backedUp && Deduplicator.isSamePhoto(editHash: item.roleHashes?["e"], as: $0)
               }) {
                let missing = twin.localIdentifier.map { env.photos.asset(localIdentifier: $0) == nil } ?? true
                try env.store.delete(id: item.id)
                try Deduplicator(store: env.store).link(localIdentifier: localId, to: twin, existingAssetIsMissing: missing)
                appLog("\(item.filename) is already backed up (stored hash, not exported again)")
                await promoteLock(of: localId, to: twin)
                return .duplicate
            }
            try await checkFreeSpace(for: asset, name: item.filename)
            let estBytes = env.photos.exportSizes(of: asset)?.reduce(0, +) ?? item.fileSize
            await publish { $0.lanes[laneKey] = BackupActivity.LaneProgress(name: displayName, sent: 0, total: 0, stage: "export", itemBytes: estBytes) }
            let exp = try await env.photos.exportOriginal(of: asset, into: rawDirectory, extras: true)
            exported = exp

            // Content hash and de-duplication against everything already in the cloud. A retry of an unchanged photo
            // reuses the hashes from its last try: hashing a 3 GB video again took minutes of battery.
            let sizes = (primary: try CloudUploader.size(of: exp.primaryURL),
                         paired: try exp.pairedVideoURL.map { try CloudUploader.size(of: $0) },
                         edited: try exp.editedURL.map { try CloudUploader.size(of: $0) })
            await publish { $0.lanes[laneKey] = BackupActivity.LaneProgress(name: exp.primaryFilename, sent: 0, total: 0, stage: "hash", itemBytes: sizes.primary) }
            let reuse = Deduplicator.canReuseHashes(of: item, modified: asset.modificationDate, sizes: sizes)
            if reuse { appLog("Reusing the stored hash of \(exp.primaryFilename) (unchanged since the last try)") }
            let primaryHash = reuse ? item.sha256 : try Deduplicator.sha256(of: exp.primaryURL)
            let pairedHash = reuse ? item.roleHashes?["pv"] : try exp.pairedVideoURL.map { try Deduplicator.sha256(of: $0) }
            let editedHash = reuse ? item.roleHashes?["e"] : try exp.editedURL.map { try Deduplicator.sha256(of: $0) }
            let twins = try env.store.items(sha256: primaryHash).filter { $0.id != item.id && $0.status == .backedUp }
            if item.cloudParts == nil, !twins.isEmpty, !twins.contains(where: { Deduplicator.isSamePhoto(editHash: editedHash, as: $0) }) {
                appLog("\(exp.primaryFilename) has the same original as a backed-up photo but a different edit: backing it up as its own photo")
            }
            if item.cloudParts == nil, let twin = twins.first(where: { Deduplicator.isSamePhoto(editHash: editedHash, as: $0) }) {
                let missing = twin.localIdentifier.map { env.photos.asset(localIdentifier: $0) == nil } ?? true
                try env.store.delete(id: item.id)
                try Deduplicator(store: env.store).link(localIdentifier: localId, to: twin, existingAssetIsMissing: missing)
                await promoteLock(of: localId, to: twin)
                return .duplicate
            }
            // Another copy of a photo deleted from the cloud (iCloud Photos puts it on every device): it stays on this device
            // but isn't uploaded again unless the user asks. After the check above: a copy of one still backed up links to it.
            if item.cloudParts == nil, item.chosen != true,
               try env.store.isOffBackup(sha256: primaryHash, editHash: editedHash) || env.store.items(sha256: primaryHash).contains(where: {
                   $0.id != item.id && $0.status == .trashed && Deduplicator.isSamePhoto(editHash: editedHash, as: $0)
               }) {
                try env.store.delete(id: item.id)
                try env.store.keepOffBackup(localIdentifier: localId)
                appLog("\(exp.primaryFilename) was deleted from your backup, so it wasn't uploaded again")
                return .skipped
            }
            item.sha256 = primaryHash
            item.filename = exp.primaryFilename
            item.kind = exp.kind
            item.uti = exp.primaryUTI
            item.fileSize = sizes.primary
            item.pairedVideoFilename = exp.pairedVideoFilename
            item.pairedVideoSize = sizes.paired
            item.hasEdit = exp.editedURL != nil ? true : nil
            item.editedFilename = exp.editedFilename
            item.editedSize = sizes.edited
            // Saved before the upload starts with the date they belong to (`assetModifiedAt` below), for a retry.
            var knownHashes = item.roleHashes ?? [:]
            knownHashes["o"] = primaryHash
            knownHashes["pv"] = pairedHash
            knownHashes["e"] = editedHash
            item.roleHashes = knownHashes
            item.encrypted = env.library.isEncrypted
            item.mimeType = exp.primaryFilename.mimeTypeForFilename
            if let video = await VideoInfo.inspect(asset: asset) {
                item.codec = video.codec
                item.hdr = video.hdr
            }
            // The zone the photo was taken in, from its EXIF, so a photo from abroad lands on its own day on every
            // device (I14). The phone's zone only when the file has none (videos, screenshots, older cameras).
            item.tzOffsetMinutes = (asset.mediaType == .image ? Self.exifOffsetMinutes(of: exp.primaryURL) : nil)
                ?? TimeZone.current.secondsFromGMT(for: asset.creationDate ?? Date()) / 60
            item.assetModifiedAt = asset.modificationDate
            item.albums = env.photos.albumNames(for: asset)
            item.hidden = asset.isHidden ? true : nil
            item.extrasChecked = true
            save(item)

            // Thumbnail: attached to the document (plain) or uploaded encrypted as role "t" (E2E).
            let thumbData = await env.photos.thumbnailJPEG(for: asset)
            let thumbURL = rawDirectory.appendingPathComponent("\(item.id)-thumb.jpg")
            var thumbSize = (320, 320)
            if let thumbData {
                try thumbData.write(to: thumbURL)
                if let px = ImageDimensions.pixelSize(of: thumbData) { thumbSize = (px.width, px.height) }
                _ = try? env.thumbnailCache.store(data: thumbData, for: CloudMediaService.thumbnailKey(item), ext: "jpg")
                // The placeholder other devices show before this thumbnail downloads; nothing happens while the switch is off.
                if ThumbHashRollout.writesToCaptions, let hash = ThumbHashMaker.hash(fromJPEG: thumbData) { item.thumbHash = hash }
            }
            defer { try? FileManager.default.removeItem(at: thumbURL) }

            var originalMeta = captionMeta(item, role: .original, hash: primaryHash, name: item.filename, size: item.fileSize)
            // Albums that don't fit the caption go in a small md file instead of being dropped.
            var metadataFile: (url: URL, data: Data)?
            if try !CaptionCodec.keepsAlbums(originalMeta, captionKey: env.library.keys?.captionKey), let albums = originalMeta.a {
                let data = try ExtraMetadata(a: albums).encoded()
                metadataFile = (rawDirectory.appendingPathComponent("\(item.id)-md.json"), data)
                originalMeta.a = nil
            }
            var resources = [PreparedResource(role: "o", fileURL: exp.primaryURL, meta: originalMeta)]
            if let paired = exp.pairedVideoURL, let pairedHash {
                resources.append(PreparedResource(role: "pv", fileURL: paired,
                                                  meta: captionMeta(item, role: .pairedVideo, hash: pairedHash,
                                                                    name: item.pairedVideoFilename ?? "\(item.id).MOV", size: item.pairedVideoSize ?? 0)))
            }
            if let edited = exp.editedURL, let editedHash {
                resources.append(PreparedResource(role: "e", fileURL: edited,
                                                  meta: captionMeta(item, role: .edited, hash: editedHash,
                                                                    name: item.editedFilename ?? "edited", size: item.editedSize ?? 0)))
            }
            if item.encrypted, let thumbData {
                resources.append(PreparedResource(role: "t", fileURL: thumbURL,
                                                  meta: captionMeta(item, role: .thumbnail, hash: IndexCodec.sha256Hex(thumbData),
                                                                    name: "thumb.jpg", size: Int64(thumbData.count))))
            }
            // The rest of what Photos keeps: edit recipe, RAW of a RAW + JPEG pair, edited Live Photo video.
            for extra in exp.extras {
                resources.append(try extraResource(item, extra))
            }
            if let metadataFile {
                try metadataFile.data.write(to: metadataFile.url)
                resources.append(PreparedResource(role: "md", fileURL: metadataFile.url,
                                                  meta: metadataMeta(item, hash: IndexCodec.sha256Hex(metadataFile.data), size: Int64(metadataFile.data.count))))
            }
            defer { if let metadataFile { try? FileManager.default.removeItem(at: metadataFile.url) } }

            let streamTotal = resources.reduce(Int64(0)) { $0 + ((try? CloudUploader.size(of: $1.fileURL)) ?? 0) }
            await publish { $0.lanes[laneKey] = BackupActivity.LaneProgress(name: item.filename, sent: 0, total: streamTotal, stage: "upload") }
            var sentBefore: Int64 = 0
            let store = env.store
            let itemId = item.id
            for resource in resources {
                try Task.checkCancellation()
                if isCancelled() { throw CancellationError() }
                let base = sentBefore
                let parts = try await env.uploader.upload(
                    itemId: itemId, resource: resource, encrypted: item.encrypted,
                    thumbnail: thumbData != nil ? (thumbURL, thumbSize.0, thumbSize.1) : nil,
                    existing: item.parts(resource.role), resume: item.uploadResume?[resource.role],
                    checkpoint: { parts, expected, resume in
                        try store.update(id: itemId) { $0.setParts(parts, role: resource.role, expected: expected, resume: resume) }
                    },
                    progress: { [weak self] sent, _ in
                        self?.publishLaneProgress(laneKey, name: item.filename, sent: min(base + sent, streamTotal), total: streamTotal, stage: "upload")
                    })
                item = (try store.item(id: itemId)) ?? item
                item.setParts(parts, role: resource.role, expected: parts.count)
                if !["o", "pv", "e", "t"].contains(resource.role) {
                    item.roleNames = (item.roleNames ?? [:]).merging([resource.role: resource.meta.n]) { $1 }
                }
                sentBefore += (try? CloudUploader.size(of: resource.fileURL)) ?? 0
            }

            item.job = JobMachine.reduce(item.job, .sent(sizeMatches: item.isCompleteInCloud))
            item.uploadedAt = Date()
            var hashes = ["o": primaryHash]
            if let pairedHash { hashes["pv"] = pairedHash }
            if let editedHash { hashes["e"] = editedHash }
            for r in resources where !["o", "pv", "e", "t"].contains(r.role) { hashes[r.role] = r.meta.h }
            item.roleHashes = hashes
            save(item)
            guard item.status == .backedUp else { return .failed }
            // Locked Folder pending (phone-only hide): now that we have a cloud id, sync lock to every device (#129).
            await promoteLock(of: localId, to: item)
            // The fast version, from the file that's already here: no extra download, so the video plays at once
            // from the cloud later. Optional: a failure never undoes the backup. Skip under serious/critical thermal
            // pressure or if Wi-Fi dropped to cellular mid-upload (it fills in later once the device cools down).
            var uploadedSP = item.hasStreamingCopy
            if item.kind == .video, Prefs.streamingCopies, StreamingCopyPolicy.shouldMake(item),
               !isCancelled(), !Self.isDeviceHot, await hasUnmeteredNetwork(isCancelled: isCancelled) {
                let source = exp.editedURL ?? exp.primaryURL
                let backedUp = item
                await publish { $0.lanes[laneKey] = BackupActivity.LaneProgress(name: backedUp.filename, sent: 0, total: 0, stage: "encode-sp", itemBytes: backedUp.fileSize) }
                do {
                    // Same document thumbnail as the original, so it doesn't show as a blank file in Telegram.
                    uploadedSP = try await uploadStreamingCopy(backedUp, laneKey: laneKey,
                                                               thumbnail: thumbData != nil ? (thumbURL, thumbSize.0, thumbSize.1) : nil,
                                                               encode: { try await StreamingCopyEncoder.encode(AVURLAsset(url: source), to: $0) })
                } catch {
                    noteStreamingCopyFailure(error, backedUp)
                }
            }
            // A big photo's screen copy, from the file that's already here. Optional, like the fast version.
            var uploadedD = item.hasScreenCopy
            if item.kind != .video, ScreenCopyPolicy.shouldMake(item), !isCancelled(), !Self.isDeviceHot,
               await hasUnmeteredNetwork(isCancelled: isCancelled) {
                let backedUp = item
                await publish { $0.lanes[laneKey] = BackupActivity.LaneProgress(name: backedUp.filename, sent: 0, total: 0, stage: "encode-d", itemBytes: backedUp.fileSize) }
                do {
                    uploadedD = try await uploadScreenCopy(backedUp, source: exp.editedURL ?? exp.primaryURL, laneKey: laneKey,
                                                           thumbnail: thumbData != nil ? (thumbURL, thumbSize.0, thumbSize.1) : nil)
                } catch {
                    noteScreenCopyFailure(error, backedUp)
                }
            }
            debugLog("Backup item done: lane=\(lane) kind=\(item.kind.rawValue) sizeKB=\(item.fileSize >> 10) hasSP=\(uploadedSP) hasD=\(uploadedD)")
            return .uploaded
        } catch {
            return fail(&item, error)
        }
    }

    // MARK: - Duplicates

    /// The same content backed up as more than one item (same SHA-256): `keep` stays, `extras` can go.
    struct CloudDuplicateGroup: Identifiable {
        let keep: MediaItem
        let extras: [MediaItem]
        var id: String { keep.id }
        var wastedBytes: Int64 { extras.reduce(0) { $0 + $1.fileSize + ($1.pairedVideoSize ?? 0) + ($1.editedSize ?? 0) } }
    }

    func cloudDuplicateGroups(excludingLocalIds: Set<String> = []) -> [CloudDuplicateGroup] {
        // Never surface Locked Folder items inside unlocked Smart Cleanup review.
        let items = ((try? env.store.items(status: .backedUp)) ?? []).filter { item in
            !item.sha256.isEmpty &&
                item.locked != true &&
                !(item.localIdentifier.map(excludingLocalIds.contains) ?? false)
        }
        let present = env.photos.existingIdentifiers(items.compactMap(\.localIdentifier))
        struct DupKey: Hashable { let sha256: String; let editHash: String?; let hasEdit: Bool }
        return Dictionary(grouping: items, by: { DupKey(sha256: $0.sha256, editHash: $0.roleHashes?["e"], hasEdit: $0.hasEdit == true) }).values.compactMap { group in
            guard group.count > 1 else { return nil }
            // Keep the one linked to a photo on this iPhone, else the oldest upload.
            let sorted = group.sorted { a, b in
                let la = a.localIdentifier.map(present.contains) ?? false, lb = b.localIdentifier.map(present.contains) ?? false
                if la != lb { return la }
                return (a.uploadedAt ?? .distantFuture) < (b.uploadedAt ?? .distantFuture)
            }
            return CloudDuplicateGroup(keep: sorted[0], extras: Array(sorted.dropFirst()))
        }
        .sorted { ($0.keep.creationDate ?? .distantPast) > ($1.keep.creationDate ?? .distantPast) }
    }

    /// Deletes the extra items' messages from Telegram; their photos stay linked to the kept item.
    func removeCloudDuplicates(_ groups: [CloudDuplicateGroup]) async throws -> Int {
        guard let storage = env.storage else { throw LibraryError.noLibrary }
        var removed = 0
        for g in groups {
            for extra in g.extras {
                let refs = (extra.cloudParts ?? [:]).values.flatMap { $0.map(\.ref) }
                if !refs.isEmpty { try await storage.delete(refs) }
                if let local = extra.localIdentifier {
                    try Deduplicator(store: env.store).link(localIdentifier: local, to: g.keep, existingAssetIsMissing: g.keep.localIdentifier == nil)
                }
                try env.store.delete(id: extra.id)
                removed += 1
            }
        }
        appLog("Removed \(removed) duplicate items from the library")
        return removed
    }

    /// Identical photos on this iPhone (found by content while backing up): the backed-up one plus its copies.
    struct PhoneDuplicateGroup: Identifiable {
        let item: MediaItem
        let original: String?
        let copies: [String]
        var id: String { item.id }
    }

    func phoneDuplicateGroups(excludingLocalIds: Set<String> = []) -> [PhoneDuplicateGroup] {
        let aliases = (try? env.store.aliases()) ?? []
        let present = env.photos.existingIdentifiers(aliases.map(\.localIdentifier))
        let byItem = Dictionary(
            grouping: aliases.filter { present.contains($0.localIdentifier) && !excludingLocalIds.contains($0.localIdentifier) },
            by: \.itemId
        )
        let items = Dictionary(((try? env.store.items(ids: byItem.keys)) ?? [])
            .filter { $0.status == .backedUp }
            .map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let originals = env.photos.existingIdentifiers(items.values.compactMap(\.localIdentifier))
        let aliasAssets = env.photos.assets(localIdentifiers: Array(present))
        return byItem.compactMap { itemId, rows in
            guard let item = items[itemId], item.locked != true else { return nil }
            if let local = item.localIdentifier, excludingLocalIds.contains(local) { return nil }
            let safeCopies = rows.map(\.localIdentifier).filter { id in
                guard let asset = aliasAssets[id] else { return false }
                return !env.freeUpSpace.hasUnbackedChanges(item, asset: asset)
            }
            guard !safeCopies.isEmpty else { return nil }
            let original = item.localIdentifier.flatMap { originals.contains($0) ? $0 : nil }
            return PhoneDuplicateGroup(item: item, original: original, copies: safeCopies)
        }
        .sorted { ($0.item.creationDate ?? .distantPast) > ($1.item.creationDate ?? .distantPast) }
    }

    /// Deletes duplicate copies from the photo library (iOS asks to confirm) and forgets their aliases.
    /// Any alias whose canonical original is no longer on this device is verified against cloud storage first.
    func deletePhoneCopies(_ localIdentifiers: [String]) async throws -> Int {
        guard !localIdentifiers.isEmpty else { return 0 }
        let requested = Set(localIdentifiers)
        let aliases = ((try? env.store.aliases()) ?? []).filter { requested.contains($0.localIdentifier) }
        let itemIdByAlias = Dictionary(aliases.map { ($0.localIdentifier, $0.itemId) }, uniquingKeysWith: { a, _ in a })
        let initialItems = Dictionary(((try? env.store.items(ids: Set(itemIdByAlias.values))) ?? [])
            .map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let existingOriginals = env.photos.existingIdentifiers(initialItems.values.compactMap(\.localIdentifier))
        let aliasAssets = env.photos.assets(localIdentifiers: localIdentifiers)

        var needsCloudCheck: [String] = []
        var safeWithOriginal: [String] = []
        for id in localIdentifiers {
            guard let itemId = itemIdByAlias[id],
                  let item = initialItems[itemId],
                  item.status == .backedUp,
                  let asset = aliasAssets[id],
                  !env.freeUpSpace.hasUnbackedChanges(item, asset: asset) else { continue }
            if let orig = item.localIdentifier, existingOriginals.contains(orig) {
                safeWithOriginal.append(id)
            } else {
                needsCloudCheck.append(id)
            }
        }

        var safeIds = safeWithOriginal
        if !needsCloudCheck.isEmpty {
            // Canonical original left the device: confirm the cloud copy is intact before deleting the last local copy.
            var caughtUp = false
            if env.library.isUnlocked {
                do {
                    try await env.library.catchUp()
                    caughtUp = !env.library.needsRepairScan
                } catch {
                    AppLog.shared.warn("Delete phone copies: couldn't check \(StorageWords.current.yourLibrary); keeping \(needsCloudCheck.count) item(s)")
                }
            }
            if caughtUp {
                let checkItemIds = Set(needsCloudCheck.compactMap { itemIdByAlias[$0] })
                let refreshed = Dictionary(((try? env.store.items(ids: checkItemIds)) ?? [])
                    .map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                let verifiedItems = refreshed.values.filter { $0.status == .backedUp }
                let known = try? await env.freeUpSpace.describeParts(of: Array(verifiedItems), skippingFresh: false)
                var verifiedCache: [String: Bool] = [:]
                for id in needsCloudCheck {
                    guard let itemId = itemIdByAlias[id],
                          let item = refreshed[itemId],
                          item.status == .backedUp,
                          let asset = aliasAssets[id],
                          !env.freeUpSpace.hasUnbackedChanges(item, asset: asset) else { continue }
                    let ok: Bool
                    if let cached = verifiedCache[itemId] {
                        ok = cached
                    } else {
                        let result = await env.freeUpSpace.verify(item, known: known)
                        verifiedCache[itemId] = result
                        ok = result
                    }
                    if ok {
                        safeIds.append(id)
                    } else {
                        AppLog.shared.warn("Delete phone copies: kept \(item.filename), it couldn't be confirmed in \(StorageWords.current.name)")
                    }
                }
            }
        }

        guard !safeIds.isEmpty else { return 0 }
        try await env.photos.deleteAssets(safeIds)
        let still = env.photos.existingIdentifiers(safeIds)
        let gone = safeIds.filter { !still.contains($0) }
        for id in gone { try? env.store.removeAlias(localIdentifier: id) }
        return gone.count
    }

    // MARK: - Edited after backup

    /// Backed-up photos edited (again) in Photos since their backup: queue them so this run uploads the new
    /// edited version. Runs only for "Back up now" (or automatic backup). Returns how many were queued.
    /// `among`: only these photos (changed ones from Photos' history), nil for every backed-up photo.
    @discardableResult
    func requeueEditedSinceBackup(among changed: Set<String>? = nil, isCancelled: @Sendable () -> Bool = { false }) -> Int {
        guard PhotoLibraryService.hasAccess else { return 0 }
        if let changed, changed.isEmpty { return 0 }
        let rawItems: [MediaItem]
        if let changed {
            rawItems = (try? env.store.items(localIdentifiers: changed, status: .backedUp)) ?? []
        } else {
            rawItems = (try? env.store.items(status: .backedUp)) ?? []
        }
        let items = rawItems.filter { $0.cloudParts != nil && $0.localIdentifier != nil }
        let assets = items.isEmpty ? [:] : env.photos.assets(localIdentifiers: items.compactMap(\.localIdentifier))
        var queued: [MediaItem] = []
        var confirmedUnedited: [MediaItem] = []
        var unknownDate = 0
        for var item in items {
            if isCancelled() { break }
            guard let id = item.localIdentifier, let asset = assets[id] else { continue }
            let since = item.assetModifiedAt ?? item.uploadedAt
            // A newer date first: looking up the edit is the slow part, and most photos aren't edited.
            if let since, let modified = asset.modificationDate, modified <= since.addingTimeInterval(1) { continue }
            let phoneHasEdit = autoreleasepool { env.photos.editedResource(for: asset) != nil }
            if !phoneHasEdit {
                // Stamp `assetModifiedAt` once confirmed unedited so future full scans skip `PHAssetResource` XPC in O(1);
                // any later edit advances `asset.modificationDate` and is still detected immediately.
                if let modified = asset.modificationDate, item.assetModifiedAt != modified {
                    item.assetModifiedAt = modified
                    confirmedUnedited.append(item)
                }
                continue
            }
            guard EditCheck.needsUpload(phoneHasEdit: true,
                                        modified: asset.modificationDate, backedUpAt: since) else { continue }
            if since == nil { unknownDate += 1 }
            item.status = .queued
            item.editCheck = true
            queued.append(item)
        }
        if !confirmedUnedited.isEmpty {
            try? env.store.upsert(confirmedUnedited)
        }
        if isCancelled() {
            if !queued.isEmpty { try? env.store.upsert(queued) }
            return queued.count
        }
        // Copies linked to a backed-up photo as duplicates, edited while the cloud has no edit: taken for duplicates
        // before edits counted, they're backed up as their own photos.
        var editedCopies = 0
        let aliases = ((try? env.store.aliases()) ?? []).filter { changed?.contains($0.localIdentifier) ?? true }
        if !aliases.isEmpty {
            let byId = Dictionary(((try? env.store.items(ids: Set(aliases.map(\.itemId)))) ?? []).filter { $0.status == .backedUp }.map { ($0.id, $0) },
                                  uniquingKeysWith: { a, _ in a })
            let aliasAssets = env.photos.assets(localIdentifiers: aliases.map(\.localIdentifier))
            for alias in aliases {
                if isCancelled() { break }
                guard let asset = aliasAssets[alias.localIdentifier], let twin = byId[alias.itemId], twin.hasEdit != true else { continue }
                let hasEdit = autoreleasepool { env.photos.editedResource(for: asset) != nil }
                guard hasEdit else { continue }
                try? env.store.removeAlias(localIdentifier: alias.localIdentifier)
                queued.append(makeItem(asset, lookupFilename: false))
                editedCopies += 1
            }
        }
        try? env.store.upsert(queued)
        if editedCopies > 0 { appLog("\(editedCopies) edited copies of backed-up photos will be backed up as their own photos") }
        if !queued.isEmpty {
            appLog("\(queued.count) backed-up items may have a newer edit on this device (\(unknownDate) without a known backup date); checking their edits")
        }
        return queued.count
    }

    /// Uploads the current edited version of an already backed-up item, replacing the previous one. The original
    /// is never touched. Nothing is uploaded when the edit is unchanged (e.g. only favourited).
    private func processEditUpdate(_ queued: MediaItem, asset: PHAsset, lane: Int) async -> Outcome {
        var item = queued
        let laneKey = "\(lane)"
        func finish(_ outcome: Outcome, handled: Bool = true) -> Outcome {
            item.editCheck = nil
            // Only a handled edit moves the marker; a failed one is re-checked on the next Back up now.
            if handled { item.assetModifiedAt = asset.modificationDate }
            item.status = item.isCompleteInCloud ? .backedUp : .failed
            save(item)
            return outcome
        }
        guard let resource = env.photos.editedResource(for: asset) else { return finish(.skipped) }
        await publish { $0.lanes[laneKey] = BackupActivity.LaneProgress(name: "\(item.filename) (edit)", sent: 0, total: 0) }
        var exported: URL?
        defer {
            if let exported { try? FileManager.default.removeItem(at: exported) }
            Task { await self.publish { $0.lanes[laneKey] = nil } }
        }
        do {
            let url = try await env.photos.exportResource(resource, into: rawDirectory)
            exported = url
            let hash = try Deduplicator.sha256(of: url)
            if hash == item.roleHashes?["e"] { return finish(.duplicate) }

            // Remove the previous edit first, so a scan never picks the stale one; the original stays safe. The fast
            // version shows the edit too, so it goes as well and is made again from the new edit.
            // Only forget them once Telegram confirms: stale messages left without a local record would win a later
            // scan (it keeps the lowest message id). A failure throws, and the edit is checked again next run.
            let old = (item.parts("e") + item.parts("sp") + item.parts("d") + item.parts("ad") + item.parts("ad2") + item.parts("epv")).map(\.ref)
            if !old.isEmpty {
                guard let storage = runStorage() else { throw LibraryError.noLibrary }
                try await storage.delete(old)
            }
            item.cloudParts?["e"] = nil
            item.expectedParts?["e"] = nil
            item.cloudParts?["sp"] = nil
            item.expectedParts?["sp"] = nil
            item.streamingCopySkipped = nil
            item.cloudParts?["d"] = nil
            item.expectedParts?["d"] = nil
            item.screenCopySkipped = nil
            for role in ["ad", "ad2", "epv"] {
                item.cloudParts?[role] = nil
                item.expectedParts?[role] = nil
            }
            item.hasEdit = true
            item.editedFilename = resource.originalFilename
            item.editedSize = try CloudUploader.size(of: url)
            save(item)

            let store = env.store
            let itemId = item.id
            let size = item.editedSize ?? 0
            let name = item.filename
            let parts = try await env.uploader.upload(
                itemId: itemId,
                resource: PreparedResource(role: "e", fileURL: url,
                                           meta: captionMeta(item, role: .edited, hash: hash, name: resource.originalFilename, size: size)),
                encrypted: item.encrypted, thumbnail: nil, existing: [],
                checkpoint: { parts, expected, resume in try store.update(id: itemId) { $0.setParts(parts, role: "e", expected: expected, resume: resume) } },
                progress: { [weak self] sent, total in
                    self?.publishLaneProgress(laneKey, name: "\(name) (edit)", sent: sent, total: total)
                })
            item = (try store.item(id: itemId)) ?? item
            item.setParts(parts, role: "e", expected: parts.count)
            var hashes = item.roleHashes ?? [:]
            hashes["e"] = hash
            item.roleHashes = hashes
            appLog("Uploaded the new edit of \(item.filename)")
            // The new edit's recipe and Live Photo video, so a restore shows this edit, revertible.
            let extras = (try? await env.photos.exportExtras(of: asset, into: rawDirectory, edit: true, skip: [.rawAlternate])) ?? []
            defer { for e in extras { try? FileManager.default.removeItem(at: e.url) } }
            for extra in extras {
                try await uploadExtra(item, extra, laneKey: laneKey)
                item = (try store.item(id: itemId)) ?? item
            }
            if item.kind == .video, Prefs.streamingCopies, StreamingCopyPolicy.shouldMake(item),
               !Self.isDeviceHot, await hasUnmeteredNetwork(isCancelled: { Task.isCancelled }) {
                save(item)
                do {
                    _ = try await uploadStreamingCopy(item, laneKey: laneKey,
                                                      encode: { try await StreamingCopyEncoder.encode(AVURLAsset(url: url), to: $0) })
                } catch { noteStreamingCopyFailure(error, item) }
                item = (try? store.item(id: itemId)) ?? item
            } else if ScreenCopyPolicy.shouldMake(item) {
                save(item)
                do { _ = try await uploadScreenCopy(item, source: url, laneKey: laneKey, thumbnail: nil) } catch { noteScreenCopyFailure(error, item) }
                item = (try? store.item(id: itemId)) ?? item
            }
            return finish(.uploaded)
        } catch {
            if case .floodWait(let s)? = error.backupKind { holdForFlood(s) }
            AppLog.shared.error("Uploading the new edit of \(item.filename) failed: \(Self.describeError(error))")
            item.lastError = "The newer edit couldn't be uploaded: \(error.localizedDescription)"
            // If old edit parts were deleted and the new edit didn't land, never silently leave it marked `.backedUp`.
            if item.hasEdit == true && item.parts("e").isEmpty {
                item.status = .failed
                save(item)
                return .failed
            }
            return finish(.failed, handled: false)
        }
    }

    // MARK: - Fast versions (role `sp`)

    /// "Make Fast Version" in the viewer: the fast version of one video, now. A video that's no longer on this
    /// device is downloaded from Telegram first (the user asked for it; it stays in the viewing cache).
    func makeFastVersion(itemId: String, remake: Bool = false) async throws {
        guard !DemoMode.isActive else { return }
        try await env.waitForStorage(timeout: 20)
        guard let item = try env.store.item(id: itemId), item.status == .backedUp, item.kind == .video else {
            throw StreamingCopyError.unsupported
        }
        guard remake || !item.hasStreamingCopy else { return }
        if let id = item.localIdentifier, let asset = env.photos.asset(localIdentifier: id) {
            _ = try await uploadStreamingCopy(item, laneKey: "copy", force: true,
                                              encode: { try await self.env.photos.exportStreamingCopy(of: asset, to: $0) })
            return
        }
        let role = VideoPlayback.role(.original, for: item)
        let name = role == "e" ? (item.editedFilename ?? item.filename) : item.filename
        let ext = (name as NSString).pathExtension.isEmpty ? "mov" : (name as NSString).pathExtension
        let source = rawDirectory.appendingPathComponent("\(item.id)-source.\(ext)")
        defer { try? FileManager.default.removeItem(at: source) }
        try await env.reader.download(item, role: role, to: source)
        _ = try await uploadStreamingCopy(item, laneKey: "copy", force: true,
                                          encode: { try await StreamingCopyEncoder.encode(AVURLAsset(url: source), to: $0) })
    }

    /// Encodes the fast version with `encode` and uploads it as role `sp`. Returns false (and never tries that video
    /// again) when it wouldn't be much smaller than the original, unless `force` (the user asked for it).
    private func uploadStreamingCopy(_ item: MediaItem, laneKey: String, force: Bool = false, thumbnail: (URL, Int, Int)? = nil,
                                     encode: (URL) async throws -> (url: URL, width: Int, height: Int)) async throws -> Bool {
        let store = env.store
        guard let storage = runStorage() else { throw LibraryError.noLibrary }
        let itemId = item.id
        let name = "\((item.filename as NSString).deletingPathExtension)-fast.mp4"
        let label = "\(item.filename) (fast version)"
        await publish { $0.lanes[laneKey] = BackupActivity.LaneProgress(name: label, sent: 0, total: 0) }
        let url = rawDirectory.appendingPathComponent("\(itemId)-fast.mp4")
        defer {
            try? FileManager.default.removeItem(at: url)
            Task { await self.publish { $0.lanes[laneKey] = nil } }
        }
        // Parts of an earlier, interrupted copy: a new encode isn't byte-identical, so start over.
        let stale = item.parts("sp").map(\.ref)
        if !stale.isEmpty {
            try await storage.delete(stale)
            _ = try store.update(id: itemId) { $0.cloudParts?["sp"] = nil; $0.expectedParts?["sp"] = nil }
        }
        let copy = try await encode(url)
        // Never upload a copy that doesn't show what the original shows. (Edited videos: the original's size isn't the
        // edit's, so there is nothing to compare.)
        if item.hasEdit != true,
           !VideoQualityPolicy.fastVersionMatches(originalWidth: item.pixelWidth, originalHeight: item.pixelHeight,
                                                  copyWidth: copy.width, copyHeight: copy.height) {
            appLog("No fast version for \(item.filename): it came out \(copy.width)x\(copy.height) for a \(item.pixelWidth)x\(item.pixelHeight) video")
            throw StreamingCopyError.wrongShape
        }
        let size = try CloudUploader.size(of: copy.url)
        guard force || StreamingCopyPolicy.isWorthKeeping(copyBytes: size, originalBytes: item.fileSize) else {
            _ = try? store.update(id: itemId) { $0.streamingCopySkipped = true }
            appLog("No fast version for \(item.filename): \(Format.bytes(size)) isn't much smaller than \(Format.bytes(item.fileSize))")
            return false
        }
        let hash = try Deduplicator.sha256(of: copy.url)
        var meta = captionMeta(item, role: .smoothPreview, hash: hash, name: name, size: size)
        meta.wh = [copy.width, copy.height]
        meta.c = "hevc"
        meta.hdr = nil
        meta.m = "video/mp4"
        let parts = try await env.uploader.upload(
            itemId: itemId, resource: PreparedResource(role: "sp", fileURL: copy.url, meta: meta),
            encrypted: item.encrypted, thumbnail: thumbnail, existing: [],
            checkpoint: { parts, expected, _ in try store.update(id: itemId) { $0.setParts(parts, role: "sp", expected: expected) } },
            progress: { [weak self] sent, total in
                self?.noteMoved(); Task { await self?.publish { $0.lanes[laneKey] = BackupActivity.LaneProgress(name: label, sent: sent, total: total) } }
            })
        _ = try store.update(id: itemId) {
            $0.setParts(parts, role: "sp", expected: parts.count)
            $0.streamingCopySkipped = nil
            var hashes = $0.roleHashes ?? [:]
            hashes["sp"] = hash
            $0.roleHashes = hashes
        }
        env.reader.forget(item, role: "sp")
        appLog("Uploaded the fast version of \(item.filename): \(Format.bytes(size)) for a \(Format.bytes(item.fileSize)) original")
        return true
    }

    // MARK: - Everything Photos keeps (roles `ad`, `ad2`, `ra`, `epv`)

    /// Items backed up before the edit recipe, RAW alternates and edited Live Photo videos were stored get them now, a
    /// few at a time at the end of a run, from the photo still on this device (never from iCloud Photos). Each item is
    /// checked once; one whose photo is gone has nothing left to add.
    private func completeEarlierBackups(deadline: Date?, isCancelled: @escaping @Sendable () -> Bool, limit: Int = 50) async {
        guard !DemoMode.isActive, env.library.location != nil else { return }
        let candidates = ((try? env.store.items(status: .backedUp)) ?? [])
            .filter { $0.cloudParts != nil && $0.extrasChecked != true && $0.localIdentifier != nil }
            .prefix(limit)
        guard !candidates.isEmpty else { return }
        let assets = env.photos.assets(localIdentifiers: candidates.compactMap(\.localIdentifier))
        var completed = 0
        for item in candidates {
            if isCancelled() || deadline.map({ Date() > $0 }) == true { break }
            if await blocker() != nil || networkAllowance() != .everything { break }
            guard let id = item.localIdentifier, let asset = assets[id] else {
                _ = try? env.store.update(id: item.id) { $0.extrasChecked = true }
                continue
            }
            var skip: Set<CaptionMeta.Role> = []
            if !item.parts("ra").isEmpty { skip.insert(.rawAlternate) }
            if !item.parts("ad").isEmpty { skip.formUnion([.adjustment, .adjustmentSecondary]) }
            if !item.parts("epv").isEmpty { skip.insert(.editedPairedVideo) }
            let edited = item.hasEdit == true && !item.parts("e").isEmpty
            do {
                let extras = try await env.photos.exportExtras(of: asset, into: rawDirectory, edit: edited, allowNetwork: false, skip: skip)
                defer { for e in extras { try? FileManager.default.removeItem(at: e.url) } }
                for extra in extras {
                    await waitForFloodPause(isCancelled: isCancelled)
                    await paceUploadStart()
                    try await uploadExtra(item, extra, laneKey: "copy")
                }
                _ = try? env.store.update(id: item.id) { $0.extrasChecked = true }
                if !extras.isEmpty { completed += 1 }
            } catch {
                // Not on the device (only in iCloud Photos) or a network error: checked again on a later run.
                AppLog.shared.warn("Couldn't complete the backup of \(item.filename) yet: \(error.localizedDescription)")
                if case .floodWait(let s)? = error.backupKind {
                    holdForFlood(s)
                    break
                }
            }
        }
        if completed > 0 { appLog("Added what Photos keeps (edits, RAW) to \(completed) earlier backup\(completed == 1 ? "" : "s")") }
    }

    /// Uploads one extra file of an already backed-up item under its role.
    private func uploadExtra(_ item: MediaItem, _ extra: ExportedExtra, laneKey: String) async throws {
        let store = env.store
        let itemId = item.id
        let resource = try extraResource(item, extra)
        let label = "\(item.filename) (\(extra.filename))"
        await publish { $0.lanes[laneKey] = BackupActivity.LaneProgress(name: label, sent: 0, total: 0) }
        defer { Task { await self.publish { $0.lanes[laneKey] = nil } } }
        let parts = try await env.uploader.upload(
            itemId: itemId, resource: resource, encrypted: item.encrypted, thumbnail: nil, existing: item.parts(resource.role),
            resume: item.uploadResume?[resource.role],
            checkpoint: { parts, expected, resume in
                try store.update(id: itemId) { $0.setParts(parts, role: resource.role, expected: expected, resume: resume) }
            },
            progress: { [weak self] sent, total in
                self?.noteMoved(); Task { await self?.publish { $0.lanes[laneKey] = BackupActivity.LaneProgress(name: label, sent: sent, total: total) } }
            })
        _ = try store.update(id: itemId) {
            $0.setParts(parts, role: resource.role, expected: parts.count)
            $0.roleHashes = ($0.roleHashes ?? [:]).merging([resource.role: resource.meta.h]) { $1 }
            $0.roleNames = ($0.roleNames ?? [:]).merging([resource.role: resource.meta.n]) { $1 }
        }
    }

    // MARK: - Screen copies (role `d`) & library optimization

    struct LargePhotoScan: Sendable {
        let needCopy: [MediaItem]
        let needVideoCopy: [MediaItem]
        let redundantCopies: [MediaItem]
        var totalWork: Int { needCopy.count + needVideoCopy.count + redundantCopies.count }
    }

    struct LargePhotoOptimizationProgress: Sendable {
        let done: Int
        let total: Int
        let currentName: String
        let phase: String
    }

    struct LargePhotoOptimizationResult: Sendable {
        let created: Int
        let videosCreated: Int
        let removed: Int
        let skipped: Int
        let failed: Int
        let stopped: Bool
        let stopReason: String?
    }

    /// Scans the local index for backed-up large/RAW photos missing `d`, backed-up videos missing `sp`,
    /// and smaller backed-up photos carrying a redundant `d` copy from an earlier threshold.
    func scanLargePhotosForOptimization() -> LargePhotoScan {
        let backedUp = (try? env.store.items(status: .backedUp)) ?? []
        let needCopy = backedUp
            .filter { $0.cloudParts != nil && ScreenCopyPolicy.shouldMake($0) }
            .sorted { ScreenCopyPolicy.shown($0).size > ScreenCopyPolicy.shown($1).size }
        let needVideoCopy = Prefs.streamingCopies
            ? backedUp
                .filter { $0.cloudParts != nil && StreamingCopyPolicy.shouldMake($0) }
                .sorted { $0.fileSize > $1.fileSize }
            : []
        let redundant = backedUp.filter { ScreenCopyPolicy.hasRedundantCopy($0) }
        return LargePhotoScan(needCopy: needCopy, needVideoCopy: needVideoCopy, redundantCopies: redundant)
    }

    /// One-tap maintenance pass on Wi-Fi:
    /// 1. Creates missing `d` screen copies for backed-up large/RAW photos (local file or temp cloud download).
    /// 2. Creates missing `sp` fast versions for backed-up large videos (local file or temp cloud download).
    /// 3. Removes redundant `d` copies on backed-up `< 5 MiB` non-RAW photos whose original (`o`) is intact.
    /// Originals (`o`, `e`, `pv`) are never modified or deleted.
    func optimizeLargePhotos(progress: @escaping @Sendable (LargePhotoOptimizationProgress) -> Void) async -> LargePhotoOptimizationResult {
        guard !DemoMode.isActive, let loc = env.library.location else {
            return LargePhotoOptimizationResult(created: 0, videosCreated: 0, removed: 0, skipped: 0, failed: 0, stopped: false, stopReason: LibraryError.noLibrary.localizedDescription)
        }
        guard env.library.isUnlocked else {
            return LargePhotoOptimizationResult(created: 0, videosCreated: 0, removed: 0, skipped: 0, failed: 0, stopped: false, stopReason: LibraryError.locked.localizedDescription)
        }
        guard networkAllowance() == .everything else {
            return LargePhotoOptimizationResult(created: 0, videosCreated: 0, removed: 0, skipped: 0, failed: 0, stopped: false, stopReason: "Connect to Wi-Fi to optimize your library.")
        }

        let scan = scanLargePhotosForOptimization()
        let total = scan.totalWork
        guard total > 0 else {
            return LargePhotoOptimizationResult(created: 0, videosCreated: 0, removed: 0, skipped: 0, failed: 0, stopped: false, stopReason: nil)
        }

        var done = 0
        var created = 0
        var videosCreated = 0
        var removed = 0
        var skipped = 0
        var failed = 0
        var stopped = false
        var stopReason: String?

        await BackupRun.$location.withValue(loc) {
            guard let storage = runStorage() else {
                stopReason = LibraryError.noLibrary.localizedDescription
                return
            }

            // 1. Create missing `d` copies for >= 5 MiB / RAW photos (largest first).
            let assets = env.photos.assets(localIdentifiers: scan.needCopy.compactMap(\.localIdentifier))
            for item in scan.needCopy {
                if Task.isCancelled { stopped = true; break }
                if networkAllowance() != .everything {
                    stopReason = "Connect to Wi-Fi to continue optimizing."
                    break
                }
                progress(LargePhotoOptimizationProgress(done: done, total: total, currentName: item.filename, phase: "Creating fast preview…"))

                var floodRetries = 0
                itemLoop: while true {
                    if Task.isCancelled { stopped = true; break itemLoop }
                    await waitForFloodPause(isCancelled: { Task.isCancelled })
                    if Task.isCancelled { stopped = true; break itemLoop }

                    var exportedURL: URL?
                    var tempRestoreDir: URL?
                    defer {
                        if let exportedURL { try? FileManager.default.removeItem(at: exportedURL) }
                        if let tempRestoreDir { try? FileManager.default.removeItem(at: tempRestoreDir) }
                    }

                    do {
                        let source: URL
                        if let cached = env.media.cachedDisplayed(item) {
                            source = cached
                        } else if let id = item.localIdentifier, let asset = assets[id],
                                  let resource = env.photos.editedResource(for: asset) ?? env.photos.originalResources(for: asset)?.primary,
                                  let url = try? await env.photos.exportResource(resource, into: rawDirectory, allowNetwork: false) {
                            exportedURL = url
                            source = url
                        } else {
                            let displayedRole = (item.hasEdit == true && !item.parts("e").isEmpty) ? "e" : "o"
                            progress(LargePhotoOptimizationProgress(done: done, total: total, currentName: item.filename, phase: "Downloading original…"))
                            let downloaded = try await env.media.restoreFile(for: item, role: displayedRole, evict: true)
                            tempRestoreDir = downloaded.deletingLastPathComponent()
                            source = downloaded
                        }

                        progress(LargePhotoOptimizationProgress(done: done, total: total, currentName: item.filename, phase: "Uploading fast preview…"))
                        let uploaded = try await withUploadSlot(isCancelled: { Task.isCancelled }) {
                            try await self.uploadScreenCopy(item, source: source, laneKey: "opt-\(item.id)", thumbnail: nil)
                        }
                        if uploaded { created += 1 } else { skipped += 1 }
                        break itemLoop
                    } catch {
                        if Self.isCancellation(error) || Task.isCancelled {
                            stopped = true
                            break itemLoop
                        }
                        if case .floodWait(let s)? = error.backupKind, floodRetries < 2 {
                            floodRetries += 1
                            let wait = max(1, s)
                            holdForFlood(wait)
                            progress(LargePhotoOptimizationProgress(done: done, total: total, currentName: item.filename, phase: "Waiting \(wait) s for \(StorageWords.current.name)…"))
                            try? await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000_000)
                            continue itemLoop
                        }
                        noteScreenCopyFailure(error, item)
                        if error is ScreenCopyError { skipped += 1 } else { failed += 1 }
                        break itemLoop
                    }
                }
                if stopped || stopReason != nil { break }
                done += 1
            }

            // 2. Create missing `sp` fast versions for backed-up large videos (largest first).
            if !stopped && stopReason == nil && !scan.needVideoCopy.isEmpty {
                let videoAssets = env.photos.assets(localIdentifiers: scan.needVideoCopy.compactMap(\.localIdentifier))
                for item in scan.needVideoCopy {
                    if Task.isCancelled { stopped = true; break }
                    if networkAllowance() != .everything {
                        stopReason = "Connect to Wi-Fi to continue optimizing."
                        break
                    }
                    if Self.isDeviceHot {
                        stopReason = "Paused because this \(Device.name) is warm. Try again once it cools down."
                        break
                    }
                    progress(LargePhotoOptimizationProgress(done: done, total: total, currentName: item.filename, phase: "Creating fast video…"))

                    var floodRetries = 0
                    videoLoop: while true {
                        if Task.isCancelled { stopped = true; break videoLoop }
                        await waitForFloodPause(isCancelled: { Task.isCancelled })
                        if Task.isCancelled { stopped = true; break videoLoop }

                        var tempRestoreDir: URL?
                        defer {
                            if let tempRestoreDir { try? FileManager.default.removeItem(at: tempRestoreDir) }
                        }

                        do {
                            let uploaded: Bool
                            if let id = item.localIdentifier, let asset = videoAssets[id] {
                                uploaded = try await withUploadSlot(isCancelled: { Task.isCancelled }) {
                                    try await self.uploadStreamingCopy(item, laneKey: "optv-\(item.id)",
                                                                       encode: { try await self.env.photos.exportStreamingCopy(of: asset, to: $0) })
                                }
                            } else {
                                let role = VideoPlayback.role(.original, for: item)
                                progress(LargePhotoOptimizationProgress(done: done, total: total, currentName: item.filename, phase: "Downloading video…"))
                                let downloaded = try await env.media.restoreFile(for: item, role: role, evict: true)
                                tempRestoreDir = downloaded.deletingLastPathComponent()
                                progress(LargePhotoOptimizationProgress(done: done, total: total, currentName: item.filename, phase: "Encoding fast video…"))
                                uploaded = try await withUploadSlot(isCancelled: { Task.isCancelled }) {
                                    try await self.uploadStreamingCopy(item, laneKey: "optv-\(item.id)",
                                                                       encode: { try await StreamingCopyEncoder.encode(AVURLAsset(url: downloaded), to: $0) })
                                }
                            }
                            if uploaded { videosCreated += 1 } else { skipped += 1 }
                            break videoLoop
                        } catch {
                            if Self.isCancellation(error) || Task.isCancelled {
                                stopped = true
                                break videoLoop
                            }
                            if case .floodWait(let s)? = error.backupKind, floodRetries < 2 {
                                floodRetries += 1
                                let wait = max(1, s)
                                holdForFlood(wait)
                                progress(LargePhotoOptimizationProgress(done: done, total: total, currentName: item.filename, phase: "Waiting \(wait) s for \(StorageWords.current.name)…"))
                                try? await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000_000)
                                continue videoLoop
                            }
                            noteStreamingCopyFailure(error, item)
                            let unconvertible = error is StreamingCopyError || Self.unconvertibleAVErrors.contains((error as? AVError)?.code ?? .unknown)
                            if unconvertible { skipped += 1 } else { failed += 1 }
                            break videoLoop
                        }
                    }
                    if stopped || stopReason != nil { break }
                    done += 1
                }
            }

            // 3. Remove redundant `d` copies on < 5 MiB non-RAW photos (never touching `o`, `e`, or `pv`).
            if !stopped && stopReason == nil {
                for item in scan.redundantCopies {
                    if Task.isCancelled { stopped = true; break }
                    if networkAllowance() != .everything {
                        stopReason = "Connect to Wi-Fi to continue optimizing."
                        break
                    }
                    progress(LargePhotoOptimizationProgress(done: done, total: total, currentName: item.filename, phase: "Removing extra copy…"))

                    var floodRetries = 0
                    cleanLoop: while true {
                        if Task.isCancelled { stopped = true; break cleanLoop }
                        await waitForFloodPause(isCancelled: { Task.isCancelled })
                        if Task.isCancelled { stopped = true; break cleanLoop }
                        await paceUploadStart()

                        guard let latest = try? env.store.item(id: item.id),
                              ScreenCopyPolicy.hasRedundantCopy(latest) else {
                            skipped += 1
                            break cleanLoop
                        }
                        // Only role `d` parts are ever passed to storage.delete.
                        let refs = latest.parts("d").map(\.ref)
                        guard !refs.isEmpty else {
                            skipped += 1
                            break cleanLoop
                        }
                        do {
                            try await storage.delete(refs)
                            _ = try env.store.update(id: latest.id) {
                                $0.cloudParts?["d"] = nil
                                $0.expectedParts?["d"] = nil
                                $0.roleHashes?["d"] = nil
                            }
                            removed += 1
                            break cleanLoop
                        } catch {
                            if Self.isCancellation(error) || Task.isCancelled {
                                stopped = true
                                break cleanLoop
                            }
                            if case .floodWait(let s)? = error.backupKind, floodRetries < 2 {
                                floodRetries += 1
                                let wait = max(1, s)
                                holdForFlood(wait)
                                progress(LargePhotoOptimizationProgress(done: done, total: total, currentName: item.filename, phase: "Waiting \(wait) s for \(StorageWords.current.name)…"))
                                try? await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000_000)
                                continue cleanLoop
                            }
                            AppLog.shared.warn("Couldn't remove extra screen copy for \(item.filename): \(error.localizedDescription)")
                            failed += 1
                            break cleanLoop
                        }
                    }
                    if stopped || stopReason != nil { break }
                    done += 1
                }
            }
        }

        progress(LargePhotoOptimizationProgress(done: done, total: total, currentName: "", phase: ""))
        appLog("Library optimization finished: \(created) photos, \(videosCreated) videos, \(removed) removed, \(skipped) skipped, \(failed) failed\(stopped ? ", stopped" : "")")
        return LargePhotoOptimizationResult(created: created, videosCreated: videosCreated, removed: removed, skipped: skipped, failed: failed, stopped: stopped, stopReason: stopReason)
    }

    struct FastVideoCleanupProgress: Sendable {
        let done: Int
        let total: Int
        let freedBytes: Int64
        let currentName: String
        let phase: String
    }

    struct FastVideoCleanupResult: Sendable {
        let removed: Int
        let freedBytes: Int64
        let skipped: Int
        let failed: Int
        let stopped: Bool
        let stopReason: String?
    }

    /// Safely removes optional `sp` fast video copies from the connected cloud library to reclaim storage space.
    /// Enforces `FastCopyCleanupPlanner.removableRefs(for:)` on a fresh SQLite read right before every delete so
    /// original videos (`o`), edits (`e`), Live Photos (`pv`), thumbnails (`t`), and screen copies (`d`) can never be
    /// touched. Paces deletes per provider (batched on Telegram with FLOOD_WAIT, ~3-4 req/s on Drive).
    func removeFastVideoCopies(progress: @escaping @Sendable (FastVideoCleanupProgress) -> Void) async -> FastVideoCleanupResult {
        guard !DemoMode.isActive, let loc = env.library.location else {
            return FastVideoCleanupResult(removed: 0, freedBytes: 0, skipped: 0, failed: 0, stopped: false, stopReason: LibraryError.noLibrary.localizedDescription)
        }
        guard env.library.isUnlocked else {
            return FastVideoCleanupResult(removed: 0, freedBytes: 0, skipped: 0, failed: 0, stopped: false, stopReason: LibraryError.locked.localizedDescription)
        }
        guard !isRunning else {
            return FastVideoCleanupResult(removed: 0, freedBytes: 0, skipped: 0, failed: 0, stopped: false, stopReason: "Pause the current backup before removing fast video copies.")
        }
        guard NetworkStatus.shared.isOnline else {
            return FastVideoCleanupResult(removed: 0, freedBytes: 0, skipped: 0, failed: 0, stopped: false, stopReason: "Connect to the internet to remove fast video copies.")
        }

        let candidates = ((try? env.store.items(status: .backedUp)) ?? [])
            .filter { !FastCopyCleanupPlanner.removableRefs(for: $0).isEmpty }
        let total = candidates.count
        guard total > 0 else {
            return FastVideoCleanupResult(removed: 0, freedBytes: 0, skipped: 0, failed: 0, stopped: false, stopReason: nil)
        }

        var done = 0
        var removed = 0
        var freedBytes: Int64 = 0
        var skipped = 0
        var failed = 0
        var stopped = false
        var stopReason: String?

        await BackupRun.$location.withValue(loc) {
            guard let storage = runStorage() else {
                stopReason = LibraryError.noLibrary.localizedDescription
                return
            }

            if storage.kind == .telegram {
                // Batch up to 50 `sp` refs per Telegram `deleteMessages` call so 1,000 videos take ~20 gentle calls.
                var idx = 0
                while idx < candidates.count {
                    if Task.isCancelled { stopped = true; break }
                    await waitForFloodPause(isCancelled: { Task.isCancelled })
                    if Task.isCancelled { stopped = true; break }
                    await paceUploadStart()

                    var batchItems: [(item: MediaItem, refs: [ObjectRef], bytes: Int64)] = []
                    var batchRefs: [ObjectRef] = []
                    while idx < candidates.count, batchRefs.count < 50 {
                        let cand = candidates[idx]
                        idx += 1
                        guard let latest = try? env.store.item(id: cand.id) else {
                            skipped += 1; done += 1; continue
                        }
                        let refs = FastCopyCleanupPlanner.removableRefs(for: latest)
                        guard !refs.isEmpty else {
                            skipped += 1; done += 1; continue
                        }
                        if !batchRefs.isEmpty, batchRefs.count + refs.count > 50 {
                            idx -= 1
                            break
                        }
                        batchRefs.append(contentsOf: refs)
                        batchItems.append((latest, refs, FastCopyCleanupPlanner.removableBytes(for: latest)))
                    }
                    guard !batchItems.isEmpty else { continue }
                    progress(FastVideoCleanupProgress(done: done, total: total, freedBytes: freedBytes,
                                                      currentName: batchItems[0].item.filename, phase: "Removing fast copies…"))

                    var floodRetries = 0
                    batchLoop: while true {
                        if Task.isCancelled { stopped = true; break batchLoop }
                        do {
                            try await storage.delete(batchRefs)
                            for entry in batchItems {
                                _ = try? env.store.update(id: entry.item.id) {
                                    $0.cloudParts?["sp"] = nil
                                    $0.expectedParts?["sp"] = nil
                                    $0.roleHashes?["sp"] = nil
                                }
                                env.reader.forget(entry.item, role: "sp")
                                removed += 1
                                freedBytes += entry.bytes
                                done += 1
                            }
                            break batchLoop
                        } catch {
                            if Self.isCancellation(error) || Task.isCancelled { stopped = true; break batchLoop }
                            if case .floodWait(let s)? = error.backupKind, floodRetries < 2 {
                                floodRetries += 1
                                let wait = max(1, s)
                                holdForFlood(wait)
                                progress(FastVideoCleanupProgress(done: done, total: total, freedBytes: freedBytes,
                                                                  currentName: batchItems[0].item.filename,
                                                                  phase: "Waiting \(wait) s for \(StorageWords.current.name)…"))
                                try? await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000_000)
                                continue batchLoop
                            }
                            if let se = error as? StorageError, se == .authExpired || se == .authRevoked {
                                stopReason = error.localizedDescription
                                break batchLoop
                            }
                            failed += batchItems.count
                            done += batchItems.count
                            AppLog.shared.warn("Fast video copy cleanup batch failed: \(error.localizedDescription)")
                            break batchLoop
                        }
                    }
                    if stopped || stopReason != nil { break }
                }
            } else {
                // Google Drive and other HTTP providers: 1 item at a time with gentle ~250 ms pacing (~3-4 req/s max).
                for cand in candidates {
                    if Task.isCancelled { stopped = true; break }
                    progress(FastVideoCleanupProgress(done: done, total: total, freedBytes: freedBytes,
                                                      currentName: cand.filename, phase: "Removing fast copy…"))

                    guard let latest = try? env.store.item(id: cand.id) else {
                        skipped += 1; done += 1; continue
                    }
                    let refs = FastCopyCleanupPlanner.removableRefs(for: latest)
                    let bytes = FastCopyCleanupPlanner.removableBytes(for: latest)
                    guard !refs.isEmpty else {
                        skipped += 1; done += 1; continue
                    }

                    var retries = 0
                    itemLoop: while true {
                        if Task.isCancelled { stopped = true; break itemLoop }
                        do {
                            try await storage.delete(refs)
                            _ = try? env.store.update(id: latest.id) {
                                $0.cloudParts?["sp"] = nil
                                $0.expectedParts?["sp"] = nil
                                $0.roleHashes?["sp"] = nil
                            }
                            env.reader.forget(latest, role: "sp")
                            removed += 1
                            freedBytes += bytes
                            break itemLoop
                        } catch {
                            if Self.isCancellation(error) || Task.isCancelled { stopped = true; break itemLoop }
                            if case .floodWait(let s)? = error.backupKind, retries < 2 {
                                retries += 1
                                let wait = max(1, s)
                                progress(FastVideoCleanupProgress(done: done, total: total, freedBytes: freedBytes,
                                                                  currentName: latest.filename,
                                                                  phase: "Waiting \(wait) s for \(StorageWords.current.name)…"))
                                try? await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000_000)
                                continue itemLoop
                            }
                            if let se = error as? StorageError, se == .authExpired || se == .authRevoked {
                                stopReason = error.localizedDescription
                                break itemLoop
                            }
                            failed += 1
                            AppLog.shared.warn("Fast video copy cleanup failed for \(latest.filename): \(error.localizedDescription)")
                            break itemLoop
                        }
                    }
                    if stopped || stopReason != nil { break }
                    done += 1
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
            }
        }

        progress(FastVideoCleanupProgress(done: done, total: total, freedBytes: freedBytes, currentName: "", phase: ""))
        appLog("Fast video copy cleanup finished: \(removed) removed (\(Format.bytes(freedBytes)) freed), \(skipped) skipped, \(failed) failed\(stopped ? ", stopped" : "")")
        return FastVideoCleanupResult(removed: removed, freedBytes: freedBytes, skipped: skipped, failed: failed, stopped: stopped, stopReason: stopReason)
    }

    /// Self-heals an older cloud-only big photo (e.g. a 31 MB DNG) that had no `d` screen copy yet: once the viewer
    /// downloads the original on Wi-Fi, silently encodes and uploads the ~800 KB screen copy so future opens take < 1 s
    /// on every device.
    func healScreenCopyIfNeeded(for item: MediaItem, source: URL) {
        guard !DemoMode.isActive, env.library.location != nil,
              ScreenCopyPolicy.shouldMake(item), networkAllowance() == .everything else { return }
        let claimed: Bool = gate.withLock { healingScreenCopies.insert(item.id).inserted }
        guard claimed else { return }
        let loc = env.library.location
        Task.detached(priority: .utility) { [self] in
            defer { gate.withLock { _ = healingScreenCopies.remove(item.id) } }
            guard let latest = try? env.store.item(id: item.id),
                  ScreenCopyPolicy.shouldMake(latest), networkAllowance() == .everything else { return }
            await BackupRun.$location.withValue(loc) {
                do {
                    _ = try await withUploadSlot(isCancelled: { Task.isCancelled }) {
                        try await self.uploadScreenCopy(latest, source: source, laneKey: "heal-\(item.id)", thumbnail: nil)
                    }
                } catch {
                    noteScreenCopyFailure(error, latest)
                }
            }
        }
    }

    /// Photos backed up before screen copies existed get one a few at a time at the end of a run, made from a file that
    /// is already on this device: the photo in the library, or the original downloaded for viewing. Nothing is downloaded
    /// just for this, and nothing about the photo changes if it can't be made.
    private func makeEarlierScreenCopies(deadline: Date?, isCancelled: @escaping @Sendable () -> Bool, limit: Int = 20) async {
        guard !DemoMode.isActive, env.library.location != nil else { return }
        let candidates = ((try? env.store.items(status: .backedUp)) ?? []).filter { $0.cloudParts != nil && ScreenCopyPolicy.shouldMake($0) }
        guard !candidates.isEmpty else { return }
        let assets = env.photos.assets(localIdentifiers: candidates.compactMap(\.localIdentifier))
        var made = 0
        for item in candidates where made < limit {
            if isCancelled() || deadline.map({ Date() > $0 }) == true { break }
            if await blocker() != nil || networkAllowance() != .everything { break }
            await waitForFloodPause(isCancelled: isCancelled)
            var exported: URL?
            defer { if let exported { try? FileManager.default.removeItem(at: exported) } }
            let source: URL
            if let cached = env.media.cachedDisplayed(item) {
                source = cached
            } else if let id = item.localIdentifier, let asset = assets[id],
                      let resource = env.photos.editedResource(for: asset) ?? env.photos.originalResources(for: asset)?.primary,
                      // Only what's on the phone already: never download from iCloud Photos just for a screen copy.
                      let url = try? await env.photos.exportResource(resource, into: rawDirectory, allowNetwork: false) {
                exported = url
                source = url
            } else {
                continue
            }
            await paceUploadStart()
            do {
                if try await uploadScreenCopy(item, source: source, laneKey: "copy", thumbnail: nil) { made += 1 }
            } catch {
                noteScreenCopyFailure(error, item)
                if case .floodWait? = error.backupKind { break }
            }
        }
        if made > 0 { appLog("Made screen copies for \(made) earlier photo\(made == 1 ? "" : "s")") }
    }

    /// Videos whose fast version (`sp`) was skipped during an earlier run (thermal pressure, pause, Wi-Fi drop, or
    /// earlier build) catch up automatically a few at a time at the end of a Wi-Fi backup run, using only files
    /// already on this device.
    private func makeEarlierStreamingCopies(deadline: Date?, isCancelled: @escaping @Sendable () -> Bool, limit: Int = 5) async {
        guard !DemoMode.isActive, env.library.location != nil, Prefs.streamingCopies else { return }
        let candidates = ((try? env.store.items(status: .backedUp)) ?? []).filter {
            $0.cloudParts != nil && !$0.hasStreamingCopy && StreamingCopyPolicy.shouldMake($0)
        }
        guard !candidates.isEmpty else { return }
        let assets = env.photos.assets(localIdentifiers: candidates.compactMap(\.localIdentifier))
        var made = 0
        for item in candidates where made < limit {
            if isCancelled() || deadline.map({ Date() > $0 }) == true { break }
            if await blocker() != nil || networkAllowance() != .everything { break }
            if Self.isDeviceHot { break }
            await waitForFloodPause(isCancelled: isCancelled)
            await paceUploadStart()
            do {
                let uploaded: Bool
                if let cached = env.media.cachedDisplayed(item) {
                    uploaded = try await uploadStreamingCopy(item, laneKey: "copy",
                                                             encode: { try await StreamingCopyEncoder.encode(AVURLAsset(url: cached), to: $0) })
                } else if let id = item.localIdentifier, let asset = assets[id] {
                    // Only what's on the device already: never download from iCloud Photos just for a fast version.
                    let resource = env.photos.editedResource(for: asset) ?? env.photos.originalResources(for: asset)?.primary
                    guard let resource,
                          let exported = try? await env.photos.exportResource(resource, into: rawDirectory, allowNetwork: false) else { continue }
                    defer { try? FileManager.default.removeItem(at: exported) }
                    uploaded = try await uploadStreamingCopy(item, laneKey: "copy",
                                                             encode: { try await StreamingCopyEncoder.encode(AVURLAsset(url: exported), to: $0) })
                } else {
                    continue
                }
                if uploaded { made += 1 }
            } catch {
                noteStreamingCopyFailure(error, item)
                if case .floodWait? = error.backupKind { break }
            }
        }
        if made > 0 { appLog("Made fast versions for \(made) earlier video\(made == 1 ? "" : "s")") }
    }

    /// Makes the screen copy of `item` from `source` (what the viewer shows: the edit, else the original) and uploads it
    /// as role `d`. Returns false (and never tries that photo again) when it wouldn't be much smaller.
    private func uploadScreenCopy(_ item: MediaItem, source: URL, laneKey: String, thumbnail: (URL, Int, Int)?) async throws -> Bool {
        let store = env.store
        guard let storage = runStorage() else { throw LibraryError.noLibrary }
        let itemId = item.id
        let shown = ScreenCopyPolicy.shown(item)
        let name = "\((shown.name as NSString).deletingPathExtension)-screen.jpg"
        let label = "\(item.filename) (screen copy)"
        await publish { $0.lanes[laneKey] = BackupActivity.LaneProgress(name: label, sent: 0, total: 0) }
        let url = rawDirectory.appendingPathComponent("\(itemId)-screen.jpg")
        defer {
            try? FileManager.default.removeItem(at: url)
            Task { await self.publish { $0.lanes[laneKey] = nil } }
        }
        // Parts of an earlier, interrupted copy: a new encode isn't byte-identical, so start over.
        let stale = item.parts("d").map(\.ref)
        if !stale.isEmpty {
            try await storage.delete(stale)
            _ = try store.update(id: itemId) { $0.cloudParts?["d"] = nil; $0.expectedParts?["d"] = nil }
        }
        let copy = try ScreenCopyEncoder.encode(source, to: url)
        let size = try CloudUploader.size(of: copy.url)
        guard ScreenCopyPolicy.isWorthKeeping(copyBytes: size, originalBytes: shown.size) else {
            _ = try? store.update(id: itemId) { $0.screenCopySkipped = true }
            appLog("No screen copy for \(item.filename): \(Format.bytes(size)) isn't much smaller than \(Format.bytes(shown.size))")
            return false
        }
        let hash = try Deduplicator.sha256(of: copy.url)
        var meta = captionMeta(item, role: .screenCopy, hash: hash, name: name, size: size)
        meta.wh = [copy.width, copy.height]
        meta.m = "image/jpeg"
        let parts = try await env.uploader.upload(
            itemId: itemId, resource: PreparedResource(role: "d", fileURL: copy.url, meta: meta),
            encrypted: item.encrypted, thumbnail: thumbnail, existing: [],
            checkpoint: { parts, expected, _ in try store.update(id: itemId) { $0.setParts(parts, role: "d", expected: expected) } },
            progress: { [weak self] sent, total in
                self?.noteMoved(); Task { await self?.publish { $0.lanes[laneKey] = BackupActivity.LaneProgress(name: label, sent: sent, total: total) } }
            })
        _ = try store.update(id: itemId) {
            $0.setParts(parts, role: "d", expected: parts.count)
            $0.screenCopySkipped = nil
            var hashes = $0.roleHashes ?? [:]
            hashes["d"] = hash
            $0.roleHashes = hashes
        }
        appLog("Uploaded the screen copy of \(item.filename): \(Format.bytes(size)) for a \(Format.bytes(shown.size)) photo")
        return true
    }

    /// A screen copy is optional: a failure never touches the item. Only a photo that can't be decoded is left alone from
    /// then on; anything else (network, disk full, the app suspended) is tried again later.
    private func noteScreenCopyFailure(_ error: Error, _ item: MediaItem) {
        if Self.isCancellation(error) { return }
        if let kind = error.backupKind {
            if case .floodWait(let s) = kind {
                holdForFlood(s)
            }
            AppLog.shared.warn("Screen copy of \(item.filename) will be retried: \(error.localizedDescription)")
            return
        }
        if error is ScreenCopyError { _ = try? env.store.update(id: item.id) { $0.screenCopySkipped = true } }
        AppLog.shared.warn("No screen copy for \(item.filename)\(error is ScreenCopyError ? "" : " yet"): \(error.localizedDescription)")
    }

    private static let unconvertibleAVErrors: Set<AVError.Code> = [.fileFormatNotRecognized, .decoderNotFound, .encoderNotFound, .decodeFailed]

    /// A fast version is optional: a failure never touches the item. Only a video that can't be converted at all is
    /// left alone from then on; anything else (network, disk full, the app suspended mid-encode) is tried later.
    private func noteStreamingCopyFailure(_ error: Error, _ item: MediaItem) {
        if Self.isCancellation(error) { return }
        if let kind = error.backupKind {
            if case .floodWait(let s) = kind {
                holdForFlood(s)
            }
            AppLog.shared.warn("Fast version of \(item.filename) will be retried: \(error.localizedDescription)")
            return
        }
        let unconvertible = error is StreamingCopyError || Self.unconvertibleAVErrors.contains((error as? AVError)?.code ?? .unknown)
        if unconvertible { _ = try? env.store.update(id: item.id) { $0.streamingCopySkipped = true } }
        AppLog.shared.warn("No fast version for \(item.filename)\(unconvertible ? "" : " yet"): \(error.localizedDescription)")
    }

    /// Publishes byte-progress for `laneKey` at most every 200 ms (or immediately at completion) so fast uploads
    /// don't re-evaluate the Backup tab's SwiftUI List 30–60 times/sec while scrolling.
    private func publishLaneProgress(_ laneKey: String, name: String, sent: Int64, total: Int64, stage: String = "upload") {
        noteMoved()
        let now = CFAbsoluteTimeGetCurrent()
        let shouldSend: Bool = gate.withLock {
            if sent >= total && total > 0 {
                lastLanePublish[laneKey] = now
                return true
            }
            if let prev = lastLanePublish[laneKey], now - prev < 0.2 { return false }
            lastLanePublish[laneKey] = now
            return true
        }
        guard shouldSend else { return }
        Task { await self.publish { $0.lanes[laneKey] = BackupActivity.LaneProgress(name: name, sent: sent, total: total, stage: stage) } }
    }

    /// Honest pause wording: Drive resumes an in-flight part at its byte offset, while Telegram keeps completed
    /// items and split parts and restarts the current in-flight part.
    private func pausedSummaryMessage() -> String {
        env.usesTelegram
            ? "Backup paused. Completed items and parts are saved. Tap Resume backup to continue."
            : "Backup paused. Tap Resume backup to continue where it stopped."
    }

    /// Stopped on purpose (pause, cancel, app going away), from any layer: not a failure.
    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if case TDServiceError.cancelled? = error as? TDServiceError { return true }
        return (error as? StorageError) == .cancelled
    }

    private func fail(_ item: inout MediaItem, _ error: Error) -> Outcome {
        if Self.isCancellation(error) {
            item.job = JobMachine.reduce(item.job, .interrupted)
            save(item)
            return .skipped
        }
        // An error every file would hit: stop the run and keep this file waiting, with no attempt used.
        // Disk full stops the run only when the device is nearly out of room. One huge file that doesn't fit would
        // otherwise block every photo behind it, run after run.
        let stopCause = Self.runStopCause(for: error)
        if let cause = stopCause, cause != .deviceStorageFull || Self.deviceIsNearlyFull() {
            gate.withLock { if runStopCause == nil { runStopCause = cause } }
            item.job = JobMachine.reduce(item.job, .interrupted)
            save(item)
            AppLog.shared.warn("Backup run will stop: \(cause.message(for: env.library.location?.kind))")
            return .skipped
        }
        // Out of space with room left on the device: this file alone doesn't fit. Five retries would fail the same way.
        if stopCause == .deviceStorageFull {
            item.job = JobMachine.reduce(item.job, .error(reason: RunStopClassifier.fileDoesNotFitMessage, transient: false))
            save(item)
            AppLog.shared.error("Upload of \(item.filename) failed: it doesn't fit in the free space")
            return .failed
        }
        let kind: TelegramErrorKind
        if let known = error.backupKind { kind = known }
        // Not enough space: retrying in this run would export the file again and fail the same way.
        else if error is CryptoError || error is PhotoLibraryError || error is LibraryError || error is NotEnoughSpaceError { kind = .permanent }
        else { kind = .transient }
        switch kind {
        case .floodWait(let s):
            holdForFlood(s)
            item.job = JobMachine.reduce(item.job, .floodWait(seconds: s))
        case .transient:
            item.job = JobMachine.reduce(item.job, .error(reason: error.localizedDescription, transient: true))
        case .auth, .permanent:
            item.job = JobMachine.reduce(item.job, .error(reason: error.localizedDescription, transient: false))
        }
        save(item)
        if item.status == .failed {
            if case PhotoLibraryError.noOriginalResource = error, let local = item.localIdentifier {
                try? env.store.ignoreAsset(localIdentifier: local, reason: error.localizedDescription, modifiedAt: item.assetModifiedAt)
            }
            AppLog.shared.error("Upload of \(item.filename) failed: \(error.localizedDescription)")
            return .failed
        }
        appLog("Upload of \(item.filename) will be retried: \(error.localizedDescription)")
        return .retryLater
    }

    /// `OffsetTimeOriginal` (or `OffsetTime`) of an exported image. Reads the properties only, not the pixels.
    private static func exifOffsetMinutes(of url: URL) -> Int? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let offset = (exif[kCGImagePropertyExifOffsetTimeOriginal] ?? exif[kCGImagePropertyExifOffsetTime]) as? String
        else { return nil }
        return ExifDate.offsetMinutes(offset)
    }

    private static func deviceIsNearlyFull() -> Bool {
        #if DEBUG
        if FaultInjection.fakesDeviceFull { return true }
        #endif
        return RunStopClassifier.diskFullStopsRun(freeBytes: CloudUploader.freeSpace(at: FileManager.default.temporaryDirectory),
                                                  margin: CloudUploader.spaceMargin)
    }

    /// Technical error summary (domain, code, message) for logs without leaking secrets.
    private static func describeError(_ error: Error) -> String {
        let ns = error as NSError
        return "\(ns.domain)(\(ns.code)): \(error.localizedDescription)"
    }

    /// Telegram says the session or channel is unusable, or the OS says the disk is full (also as an underlying error).
    static func runStopCause(for error: Error) -> RunStopCause? {
        if let storage = error as? StorageError { return storage.runStopCause }
        if let td = error as? TDServiceError {
            switch td {
            case .telegram(let code, let message): if let c = RunStopClassifier.cause(code: code, message: message) { return c }
            case .sendFailed(let message): if let c = RunStopClassifier.cause(code: 400, message: message) { return c }
            default: break
            }
        }
        var current: NSError? = error as NSError
        var depth = 0
        while let e = current, depth < 4 {
            if RunStopClassifier.isDiskFull(domain: e.domain, code: e.code) { return .deviceStorageFull }
            current = e.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return nil
    }

    /// Caption for an extra file (`ad`, `ad2`, `ra`, `epv`): describes the file itself.
    private func extraResource(_ item: MediaItem, _ extra: ExportedExtra) throws -> PreparedResource {
        var meta = captionMeta(item, role: extra.role, hash: try Deduplicator.sha256(of: extra.url), name: extra.filename,
                               size: try CloudUploader.size(of: extra.url))
        meta.a = nil
        if extra.role != .rawAlternate { meta.wh = nil }
        return PreparedResource(role: extra.role.rawValue, fileURL: extra.url, meta: meta)
    }

    private func metadataMeta(_ item: MediaItem, hash: String, size: Int64) -> CaptionMeta {
        var meta = captionMeta(item, role: .metadata, hash: hash, name: "metadata.json", size: size)
        meta.m = "application/json"
        meta.a = nil
        meta.wh = nil
        return meta
    }

    private func captionMeta(_ item: MediaItem, role: CaptionMeta.Role, hash: String, name: String, size: Int64) -> CaptionMeta {
        CaptionMeta.make(for: item, role: role, hash: hash, name: name, size: size)
    }
}

/// Hands out queue items to the upload lanes, one at a time. Holds ids, and reads the row when a lane takes it.
actor JobQueue {
    private var ids: [String]
    private var photosOnly: Bool
    init(ids: [String], photosOnly: Bool = false) {
        self.ids = ids.reversed()
        self.photosOnly = photosOnly
    }
    var count: Int { ids.count }
    private var requeues: [String: Int] = [:]
    func setPhotosOnly(_ value: Bool) { photosOnly = value }
    func next() -> MediaItem? {
        while let id = ids.popLast() {
            // The list is a moment's view. A row that already moved on is skipped, not uploaded twice.
            guard let item = try? AppEnvironment.shared.store.item(id: id),
                  item.status == .queued, item.localIdentifier != nil else { continue }
            if photosOnly, item.kind == .video { continue }
            return item
        }
        return nil
    }
    /// Empties the queue; true for the lane that actually stopped it (so the reason is logged once).
    @discardableResult
    func drain() -> Bool {
        defer { ids.removeAll() }
        return !ids.isEmpty
    }

    /// Moves manually chosen items to the front of the active queue (and adds any not already queued),
    /// returning how many brand-new items were added to this run.
    func prioritize(_ items: [MediaItem]) -> Int {
        let eligible = photosOnly ? UploadOrder.forShortRun(items) : UploadOrder.sorted(items)
        let chosenIds = eligible.map(\.id)
        guard !chosenIds.isEmpty else { return 0 }
        let chosenSet = Set(chosenIds)
        let before = ids.count
        ids.removeAll { chosenSet.contains($0) }
        let removed = before - ids.count
        // `next()` pops from the end, so appending reversed puts `chosenIds[0]` next in line.
        ids.append(contentsOf: chosenIds.reversed())
        return max(0, chosenIds.count - removed)
    }

    /// Puts an item back at the end of the queue (at most 5 times per run). Returns false when exhausted.
    func requeue(_ item: MediaItem) -> Bool {
        let n = requeues[item.id, default: 0]
        guard n < 5 else { return false }
        requeues[item.id] = n + 1
        ids.insert(item.id, at: 0)
        return true
    }
}

actor Counter {
    private var uploaded = 0, videos = 0, duplicate = 0, failed = 0, done = 0
    func record(_ o: BackupEngine.Outcome, isVideo: Bool = false) -> Int {
        switch o {
        case .uploaded:
            uploaded += 1
            if isVideo { videos += 1 }
        case .duplicate: duplicate += 1
        case .failed: failed += 1
        case .skipped, .retryLater: break
        }
        done += 1
        return done
    }
    func snapshot() -> (uploaded: Int, videos: Int, duplicate: Int, failed: Int) { (uploaded, videos, duplicate, failed) }
}
