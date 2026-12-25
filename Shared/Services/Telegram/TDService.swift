import Foundation
import TDLibKit
import LelvoCore

/// Errors surfaced to the UI from the Telegram layer.
enum TDServiceError: LocalizedError {
    case notReady
    case missingCredentials
    case telegram(code: Int, message: String)
    case sendFailed(String)
    case downloadFailed(String)
    case unexpectedContent
    case sizeMismatch(expected: Int64, actual: Int64)
    case cancelled
    case stalled(sent: Int64, total: Int64)

    var errorDescription: String? {
        switch self {
        case .notReady: return "Not connected to Telegram yet."
        case .missingCredentials: return "Enter your api_id and api_hash from my.telegram.org first."
        case .telegram(let code, let message): return TDServiceError.friendly(code: code, message: message)
        case .sendFailed(let m): return "Upload failed: \(m)"
        case .downloadFailed(let m): return m
        case .unexpectedContent: return "That message isn't a Lelvo file."
        case .sizeMismatch(let e, let a): return "Telegram stored \(a) bytes but \(e) were uploaded."
        case .cancelled: return "Cancelled."
        case .stalled(let sent, let total):
            return "The upload stopped moving at \(ByteCountFormatter.string(fromByteCount: sent, countStyle: .file)) of "
                + "\(ByteCountFormatter.string(fromByteCount: total, countStyle: .file)). It will be tried again."
        }
    }

    static func friendly(code: Int, message: String) -> String {
        switch message {
        case let m where m.contains("PHONE_NUMBER_INVALID"): return "That phone number isn't valid. Use international format, e.g. +91 98765 43210."
        case let m where m.contains("PHONE_NUMBER_FLOOD"): return "Too many sign-in attempts for this number. Wait a while and try again."
        case let m where m.contains("PHONE_NUMBER_UNOCCUPIED"): return "There is no Telegram account for this phone number. Create one in the official Telegram app first."
        case let m where m.contains("PHONE_CODE_EMPTY"): return "Enter the login code Telegram sent you."
        case let m where m.contains("PHONE_CODE_INVALID"): return "Wrong login code. Check the code Telegram sent you."
        case let m where m.contains("PHONE_CODE_EXPIRED"): return "The login code expired. Request a new one."
        case let m where m.contains("SEND_CODE_UNAVAILABLE") || m.contains("SMS_CODE_CREATE_FAILED"):
            return "Telegram couldn't send a login code right now. Try again in a moment."
        case let m where m.contains("PASSWORD_HASH_INVALID"): return "Wrong two-step verification password."
        case let m where m.contains("API_ID_INVALID"): return "api_id / api_hash are invalid. Copy them again from my.telegram.org."
        case let m where m.contains("API_ID_PUBLISHED_FLOOD"): return "Telegram blocked this api_id. Create your own at my.telegram.org."
        case let m where m.contains("AUTH_RESTART"): return "Telegram asked to restart sign-in. Try again."
        case let m where m.contains("SESSION_REVOKED") || m.contains("AUTH_KEY_UNREGISTERED") || m.contains("USER_DEACTIVATED"):
            return "Your Telegram session ended. Sign in again to continue."
        case let m where m.contains("USER_RESTRICTED"):
            return "Telegram has limited this account, so it can't create channels. In Telegram, message @SpamBot to see why and appeal, or use a different Telegram account."
        case let m where m.contains("CHANNELS_TOO_MUCH"):
            return "This account is in too many channels and groups. Leave some in Telegram, or pick an existing channel below."
        case let m where m.contains("CHAT_WRITE_FORBIDDEN") || m.contains("CHANNEL_PRIVATE"):
            return "Lelvo can't access your Telegram library channel. Check that you're still an admin of it."
        case let m where m.contains("PHONE_NUMBER_BANNED"):
            return "Telegram has banned this phone number. Use a different Telegram account."
        case let m where m.contains("FROZEN"):
            return "Telegram has frozen this account: it can still read, but it can't upload. Your library stays where it is. Open the Telegram app to see the notice and appeal."
        case let m where m.contains("FLOOD_WAIT") || code == 429:
            let s = TelegramErrorClassifier.floodWaitSeconds(m) ?? 0
            return s > 0 ? "Telegram asked us to slow down. Waiting \(s) s." : "Telegram asked us to slow down. Wait a moment and try again."
        case let m where m.localizedCaseInsensitiveContains("setTdlibParameters"):
            return "Telegram is still starting up. Wait a moment and try again."
        case let m where m.localizedCaseInsensitiveContains("Can't lock file"):
            return "Telegram is still restarting. Wait a moment and try again."
        case let m where code == 400 && m.localizedCaseInsensitiveContains("unexpected"):
            return "Telegram wasn't ready for that step. Try again."
        case let m where m.localizedCaseInsensitiveContains("timeout") || m.localizedCaseInsensitiveContains("Connection closed") || m.localizedCaseInsensitiveContains("Network"):
            return "Couldn't reach Telegram. Check your internet connection and try again."
        default:
            AppLog.shared.warn("Unmapped Telegram error \(code): \(message)")
            return "Telegram couldn't complete that request. Try again."
        }
    }

    /// Telegram refused the app's api_id (revoked, or blocked for being published).
    var keysRejected: Bool {
        guard case .telegram(_, let message) = self else { return false }
        return message.contains("API_ID_INVALID") || message.contains("API_ID_PUBLISHED_FLOOD")
    }

    /// TDLib refused a sign-in call in its current state ("Call to setAuthenticationPhoneNumber unexpected").
    var isUnexpectedAuthCall: Bool {
        guard case .telegram(let code, let message) = self else { return false }
        return code == 400 && message.localizedCaseInsensitiveContains("unexpected")
    }

    /// TDLib hasn't finished `setTdlibParameters` yet ("Initialization parameters are needed: call setTdlibParameters first").
    var needsTdlibParameters: Bool {
        guard case .telegram(let code, let message) = self else { return false }
        return code == 400 && message.localizedCaseInsensitiveContains("setTdlibParameters")
    }

    /// Classification used by the backup job machine.
    var kind: TelegramErrorKind {
        switch self {
        case .telegram(let code, let message): return TelegramErrorClassifier.classify(code: code, message: message)
        case .sendFailed(let m): return TelegramErrorClassifier.classify(code: 400, message: m)
        case .notReady, .stalled, .downloadFailed: return .transient
        case .missingCredentials: return .auth
        default: return .permanent
        }
    }
}

extension Swift.Error {
    /// Normalises TDLibKit errors into `TDServiceError`.
    var asTD: Swift.Error {
        if let e = self as? TDLibKit.Error { return TDServiceError.telegram(code: e.code, message: e.message) }
        return self
    }
}

/// Owns the single TDLib client: authorization, uploads that wait for server confirmation,
/// ranged downloads and history. UIKit-free so it can be compiled and reasoned about on its own.
final class TDService: @unchecked Sendable {
    static let shared = TDService()

    /// Where the login code went, so the code screen can say where to look.
    enum CodeDelivery: Equatable { case telegram, sms, other }

    /// The other way Telegram offers to send the code, and how many seconds until it may be asked for.
    struct CodeResend: Equatable {
        let label: String
        let after: Int
    }

    enum AuthStep: Equatable {
        case needsCredentials
        case starting
        case waitPhone
        /// `length` is the number of digits Telegram sent, or 0 when the code is a word or phrase.
        case waitCode(info: String, length: Int, delivery: CodeDelivery, resend: CodeResend?)
        case waitPassword(hint: String)
        case waitEmail
        case waitOtherDevice(link: String)
        case waitRegistration
        case ready
        case loggingOut
        case closed
    }

    private let manager = TDLibClientManager()
    private let lock = NSLock()
    private(set) var client: TDLibClient?
    private var _auth: AuthStep = .needsCredentials
    private var authObservers: [UUID: (AuthStep) -> Void] = [:]
    private var sendWaiters: [Int64: CheckedContinuation<Message, Swift.Error>] = [:]
    /// Send results that arrived before anyone awaited them, with when they arrived (see `finishSend`).
    private var finishedSends: [Int64: (result: Result<Message, Swift.Error>, at: Foundation.Date)] = [:]
    private var uploadObservers: [Int: (Int64, Int64) -> Void] = [:]
    private var readyWaiters: [UUID: CheckedContinuation<Void, Swift.Error>] = [:]
    /// Posted when `setTdlibParameters` fails with a user-actionable error (e.g. invalid api_id/api_hash).
    static let initDidFail = Notification.Name("TDService.initDidFail")
    private var channelObserver: ((ChannelEvent) -> Void)?

    /// Changes to a channel's documents made elsewhere (the user's other device), as TDLib pushes them.
    enum ChannelEvent {
        case added(chatId: Int64)
        case deleted(chatId: Int64, messageIds: [Int64])
    }

    let databaseDirectory: URL
    let filesDirectory: URL

    #if DEBUG
    /// Debug QA only (`-telegramTestDC`): Telegram's test servers, as Android's Debug build uses, so a simulator run
    /// never touches a real account. Test numbers are 99966XYYYY (X = server 1–3) and the login code is X five times
    /// (core.telegram.org/api/auth, "Test accounts"). Their own TDLib folders: test and real sessions never mix.
    static let usesTestServers = ProcessInfo.processInfo.arguments.contains("-telegramTestDC")
    #else
    static let usesTestServers = false
    #endif

    private init() {
        let fm = FileManager.default
        let support = AppPaths.support
        let caches = AppPaths.caches
        databaseDirectory = support.appendingPathComponent(Self.usesTestServers ? "tdlib-test" : "tdlib", isDirectory: true)
        filesDirectory = caches.appendingPathComponent(Self.usesTestServers ? "tdlib-files-test" : "tdlib-files", isDirectory: true)
        try? fm.createDirectory(at: databaseDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: filesDirectory, withIntermediateDirectories: true)
        var noBackup = URLResourceValues()
        noBackup.isExcludedFromBackup = true
        var db = databaseDirectory
        try? db.setResourceValues(noBackup)
    }

    // MARK: - Auth state

    var auth: AuthStep {
        lock.lock(); defer { lock.unlock() }
        return _auth
    }

    var isReady: Bool { auth == .ready }

    private var connected = false

    /// Posted when the session ended outside this app: removed in Telegram → Devices, or revoked by Telegram.
    static let sessionEndedElsewhere = Notification.Name("TDService.sessionEndedElsewhere")
    /// Posted when TDLib transitions from offline/connecting to connected, so the library channel can re-open and catch up.
    static let didReconnect = Notification.Name("TDService.didReconnect")
    private var sessionWatch = SessionWatch()
    /// True after an interactive login step in this process, so we know when `ready` is a brand-new session.
    private var interactiveLogin = false
    private var freshLoginAt: Foundation.Date?
    /// True for the first two minutes after an interactive sign-in (false when resuming an existing session).
    var isFreshLoginSession: Bool {
        lock.withLock { freshLoginAt.map { Foundation.Date().timeIntervalSince($0) < 120 } ?? false }
    }

    /// The time according to Telegram, for decisions a wrong device clock must not be able to make. Nil unless connected
    /// within `timeout`: before that, TDLib's own value can still be based on an old clock difference.
    func telegramTime(timeout: TimeInterval = 0) async -> Foundation.Date? {
        let deadline = Foundation.Date().addingTimeInterval(timeout)
        while !lock.withLock({ connected }) {
            guard Foundation.Date() < deadline else { return nil }
            guard (try? await Task.sleep(nanoseconds: 1_000_000_000)) != nil else { return nil }
        }
        guard case .optionValueInteger(let option)? = try? await client?.getOption(name: "unix_time"), option.value.rawValue > 0 else { return nil }
        return Foundation.Date(timeIntervalSince1970: TimeInterval(option.value.rawValue))
    }

    @discardableResult
    func observeAuth(_ handler: @escaping (AuthStep) -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        authObservers[id] = handler
        let current = _auth
        lock.unlock()
        handler(current)
        return id
    }

    func removeObserver(_ id: UUID) {
        lock.lock(); authObservers[id] = nil; lock.unlock()
    }

    private static func readyWaiterOutcome(for step: AuthStep) -> Result<Void, Swift.Error>? {
        switch step {
        case .ready: return .success(())
        case .needsCredentials: return .failure(TDServiceError.missingCredentials)
        case .waitPhone, .waitCode, .waitPassword, .waitEmail, .waitOtherDevice, .waitRegistration, .closed:
            return .failure(TDServiceError.notReady)
        case .starting, .loggingOut:
            return nil
        }
    }

    private func setAuth(_ step: AuthStep) {
        lock.lock()
        _auth = step
        let observers = Array(authObservers.values)
        let outcome = Self.readyWaiterOutcome(for: step)
        let waiters = outcome != nil ? Array(readyWaiters.values) : []
        if outcome != nil { readyWaiters.removeAll() }
        lock.unlock()
        observers.forEach { $0(step) }
        if let outcome {
            waiters.forEach { $0.resume(with: outcome) }
        }
    }

    /// Waits until authorised (or returns immediately if already ready). Fails fast if TDLib is already waiting for
    /// interactive sign-in, or throws after `timeout`.
    func waitUntilReady(timeout: TimeInterval = 30) async throws {
        if isReady { return }
        guard TDCredentials.load() != nil else { throw TDServiceError.missingCredentials }
        start()
        if let outcome = Self.readyWaiterOutcome(for: auth) {
            try outcome.get()
            return
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                let id = UUID()
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Swift.Error>) in
                        self.lock.lock()
                        if Task.isCancelled {
                            self.lock.unlock()
                            c.resume(throwing: CancellationError())
                            return
                        }
                        if let outcome = Self.readyWaiterOutcome(for: self._auth) {
                            self.lock.unlock()
                            c.resume(with: outcome)
                            return
                        }
                        self.readyWaiters[id] = c
                        self.lock.unlock()
                    }
                } onCancel: {
                    let waiter = self.lock.withLock { self.readyWaiters.removeValue(forKey: id) }
                    waiter?.resume(throwing: CancellationError())
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                throw TDServiceError.notReady
            }
            try await group.next()
            group.cancelAll()
        }
    }

    // MARK: - Lifecycle

    /// Creates the TDLib client if credentials exist. Safe to call repeatedly.
    /// Serialises `start()`: launch, scene activation and background backups can call it at the same moment,
    /// and two clients on one database fail with "Can't lock file td.binlog … already in use".
    private let startLock = NSLock()
    /// `startOverAfterLostDatabaseKey` is running (it runs once per failed client).
    private var startingOver = false

    func start() {
        // The App Review demo works without Telegram.
        guard !DemoMode.isActive else { return }
        startLock.lock()
        defer { startLock.unlock() }
        lock.lock()
        if client != nil { lock.unlock(); return }
        guard TDCredentials.load() != nil else {
            lock.unlock()
            setAuth(.needsCredentials)
            return
        }
        lock.unlock()
        // Ensure NWPathMonitor is running before sign-in so Wi-Fi <-> cellular transitions reach TDLib immediately.
        let initialNetwork = NetworkStatus.shared.kind
        let newClient = manager.createClient { [weak self] data, client in
            self?.handle(data, client: client)
        }
        // Assign `client` immediately before any synchronous `execute` calls: TDLib's receive thread can fire
        // `authorizationStateWaitTdlibParameters` right away (especially after a reset when the manager thread is
        // already running), and `guard isCurrent(client)` would drop it if `client` were still nil.
        lock.lock()
        client = newClient
        connected = false
        loadedChats.removeAll()
        let shouldSetStarting = _auth == .needsCredentials || _auth == .closed || _auth == .loggingOut
        lock.unlock()
        if shouldSetStarting { setAuth(.starting) }
        #if DEBUG
        let tdLog = AppPaths.support.appendingPathComponent("Logs/tdlib.log").path
        _ = try? newClient.execute(query: DTO(SetLogStream(logStream: .logStreamFile(.init(maxFileSize: 512_000, path: tdLog, redirectStderr: false)))))
        #endif
        _ = try? newClient.execute(query: DTO(SetLogVerbosityLevel(newVerbosityLevel: 1)))
        networkChanged(to: initialNetwork)
        // Safety net in case `authorizationStateWaitTdlibParameters` arrived during `createClient` before `client = newClient`.
        Task { [weak self] in
            guard let self, self.isCurrent(newClient) else { return }
            if let state = try? await newClient.getAuthorizationState(), self.isCurrent(newClient) {
                self.handleAuth(state, client: newClient)
            }
        }
    }

    private func requireClient() throws -> TDLibClient {
        lock.lock(); defer { lock.unlock() }
        guard let client else { throw TDServiceError.notReady }
        return client
    }

    /// Clients whose TDLib instance has fully closed (its database lock is released).
    private var closedClients = Set<ObjectIdentifier>()
    /// Clients currently running `setTdlibParameters`, so concurrent callers don't send it twice.
    private var initializingClients = Set<ObjectIdentifier>()
    /// Clients whose last `setTdlibParameters` call failed, so the next sign-in action retries immediately.
    private var failedParamsClients = Set<ObjectIdentifier>()

    private func isCurrent(_ c: TDLibClient) -> Bool { lock.withLock { client === c } }

    /// Waits until `old` has fully closed, so a new client never opens the database while the old one still holds it
    /// ("Can't lock file td.binlog … already in use").
    private func waitUntilClosed(_ old: TDLibClient?, timeout: TimeInterval = 15) async {
        guard let old else { return }
        let id = ObjectIdentifier(old)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !lock.withLock({ closedClients.contains(id) }) {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        lock.withLock { _ = closedClients.remove(id) }
    }

    private func handle(_ data: Data, client: TDLibClient) {
        guard let update = try? client.decoder.decode(Update.self, from: data) else { return }
        switch update {
        case .updateAuthorizationState(let u):
            if case .authorizationStateClosed = u.authorizationState {
                let id = ObjectIdentifier(client)
                lock.withLock {
                    _ = closedClients.insert(id)
                    _ = initializingClients.remove(id)
                    _ = failedParamsClients.remove(id)
                }
            }
            // A client being replaced (sign out, other account) must not drive the sign-in screens or clear the new one.
            guard isCurrent(client) else { return }
            handleAuth(u.authorizationState, client: client)
        case .updateConnectionState(let u):
            guard isCurrent(client) else { return }
            // Updating is connected too: it can last a while after a long time offline, and Recover waits for this.
            let online: Bool
            switch u.state {
            case .connectionStateReady, .connectionStateUpdating: online = true
            default: online = false
            }
            let reconnected: Bool = lock.withLock {
                let was = connected
                connected = online
                return !was && online
            }
            if reconnected {
                NotificationCenter.default.post(name: Self.didReconnect, object: nil)
            }
        case .updateMessageSendSucceeded(let u):
            finishSend(oldId: u.oldMessageId, result: .success(u.message))
        case .updateMessageSendFailed(let u):
            finishSend(oldId: u.oldMessageId, result: .failure(TDServiceError.telegram(code: u.error.code, message: u.error.message)))
        case .updateFile(let u):
            lock.lock()
            let observer = uploadObservers[u.file.id]
            // Wake the reads whose bytes are now there, and all of them when the download stopped (they move it).
            let local = u.file.local
            let stopped = !local.isDownloadingActive || local.isDownloadingCompleted
            var waiters: [CheckedContinuation<Void, Never>] = []
            if var all = fileWaiters[u.file.id] {
                for (id, w) in all where stopped || (local.downloadOffset <= w.offset && local.downloadOffset + local.downloadedPrefixSize >= w.offset + w.count) {
                    waiters.append(w.continuation)
                    all[id] = nil
                }
                fileWaiters[u.file.id] = all.isEmpty ? nil : all
            }
            lock.unlock()
            observer?(u.file.remote.uploadedSize, u.file.size)
            waiters.forEach { $0.resume() }
        case .updateNewMessage(let u):
            // Documents this device is still sending have a sending state; the upload path records those itself.
            guard u.message.sendingState == nil, case .messageDocument = u.message.content else { return }
            let observer = lock.withLock { channelObserver }
            observer?(.added(chatId: u.message.chatId))
        case .updateDeleteMessages(let u):
            // Not permanent or from the cache: TDLib only dropped them from memory; they are still in the channel.
            guard u.isPermanent, !u.fromCache else { return }
            let (observer, others): (((ChannelEvent) -> Void)?, [Int64]) = lock.withLock {
                let others = u.messageIds.filter { !ownDeletes.contains($0) }
                ownDeletes.subtract(u.messageIds)
                return (channelObserver, others)
            }
            if !others.isEmpty { observer?(.deleted(chatId: u.chatId, messageIds: others)) }
        case .updateSpeedLimitNotification(let u):
            if u.isUpload { NotificationCenter.default.post(name: Self.uploadSpeedLimited, object: nil) }
            // Telegram slows transfers for accounts without Premium and tells clients so; logged (at most every few
            // minutes) because it explains slow cloud playback that no setting in the app can fix.
            let now = Foundation.Date()
            let log: Bool = lock.withLock {
                guard now.timeIntervalSince(lastSpeedLimitLog) > 300 else { return false }
                lastSpeedLimitLog = now
                return true
            }
            if log { AppLog.shared.warn("Telegram limited the \(u.isUpload ? "upload" : "download") speed of this account (no Premium)") }
        default:
            break
        }
    }

    private func handleAuth(_ state: AuthorizationState, client: TDLibClient) {
        switch state {
        case .authorizationStateWaitTdlibParameters:
            guard TDCredentials.load() != nil else { setAuth(.needsCredentials); return }
            Task { [weak self] in
                _ = await self?.sendTdlibParameters(to: client)
            }
        case .authorizationStateWaitPhoneNumber:
            lock.withLock { interactiveLogin = true }
            setAuth(.waitPhone)
        case .authorizationStateWaitCode(let s):
            lock.withLock { interactiveLogin = true }
            setAuth(.waitCode(info: Self.describe(s.codeInfo), length: Self.codeLength(s.codeInfo.type),
                              delivery: Self.delivery(s.codeInfo.type), resend: Self.resend(s.codeInfo)))
        case .authorizationStateWaitPassword(let s):
            lock.withLock { interactiveLogin = true }
            setAuth(.waitPassword(hint: s.passwordHint))
        case .authorizationStateWaitEmailAddress, .authorizationStateWaitEmailCode:
            lock.withLock { interactiveLogin = true }
            setAuth(.waitEmail)
        case .authorizationStateWaitOtherDeviceConfirmation(let s):
            lock.withLock { interactiveLogin = true }
            setAuth(.waitOtherDevice(link: s.link))
        case .authorizationStateWaitRegistration, .authorizationStateWaitPremiumPurchase:
            #if DEBUG
            // A new test-server number has no account yet. Only there does the app make one; never on the real servers.
            if Self.usesTestServers, case .authorizationStateWaitRegistration = state {
                Task { _ = try? await client.registerUser(disableNotification: true, firstName: "Lelvo QA", lastName: "") }
                return
            }
            #endif
            setAuth(.waitRegistration)
        case .authorizationStateReady:
            lock.withLock {
                sessionWatch.ready()
                if interactiveLogin {
                    freshLoginAt = Foundation.Date()
                    interactiveLogin = false
                }
            }
            setAuth(.ready)
            appLog("Telegram session ready")
            networkChanged(to: NetworkStatus.shared.kind)
            Task.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                _ = try? await client.setOption(
                    name: "enable_storage_optimizer",
                    value: .optionValueBoolean(OptionValueBoolean(value: true))
                )
                await self.optimizeStorage(maxBytes: Prefs.mediaCacheBytes)
            }
        case .authorizationStateLoggingOut:
            lock.withLock { sessionWatch.loggingOut() }
            setAuth(.loggingOut)
        case .authorizationStateClosing: setAuth(.loggingOut)
        case .authorizationStateClosed:
            let (endedElsewhere, pendingSends, pendingFiles): (Bool, [CheckedContinuation<Message, Swift.Error>], [CheckedContinuation<Void, Never>]) = lock.withLock {
                var sends: [CheckedContinuation<Message, Swift.Error>] = []
                var files: [CheckedContinuation<Void, Never>] = []
                if self.client === client {
                    self.client = nil
                    connected = false
                    sends = Array(sendWaiters.values)
                    sendWaiters.removeAll()
                    files = fileWaiters.values.flatMap { $0.values.map(\.continuation) }
                    fileWaiters.removeAll()
                }
                return (sessionWatch.closed(), sends, files)
            }
            pendingSends.forEach { $0.resume(throwing: TDServiceError.notReady) }
            pendingFiles.forEach { $0.resume() }
            setAuth(.closed)
            if endedElsewhere {
                appLog("The Telegram session was ended outside this app")
                NotificationCenter.default.post(name: Self.sessionEndedElsewhere, object: nil)
            }
        }
    }

    /// Shown in Telegram's login alert and Settings → Devices. Reports the clean device family ("iPhone", "iPad",
    /// "Mac") so users never see raw hardware identifiers like `iPhone18,1`.
    private static var deviceModel: String {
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

    private static var systemVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #if os(macOS)
        return "macOS \(v.majorVersion).\(v.minorVersion)"
        #else
        return "iOS \(v.majorVersion).\(v.minorVersion)"
        #endif
    }

    private static func describe(_ info: AuthenticationCodeInfo) -> String {
        switch info.type {
        case .authenticationCodeTypeTelegramMessage: return "Enter the code Telegram sent to your other device or app."
        case .authenticationCodeTypeSms: return "Enter the code sent by SMS to \(info.phoneNumber)."
        case .authenticationCodeTypeSmsWord: return "Enter the word sent by SMS to \(info.phoneNumber)."
        case .authenticationCodeTypeSmsPhrase: return "Enter the phrase sent by SMS to \(info.phoneNumber)."
        case .authenticationCodeTypeCall: return "You'll receive a call with the code."
        case .authenticationCodeTypeMissedCall(let c):
            return "You'll get a missed call from a number starting with \(c.phoneNumberPrefix). Enter its last \(c.length) digits."
        case .authenticationCodeTypeFragment: return "Enter the code shown on fragment.com for your anonymous number."
        default: return "Enter the login code sent to \(info.phoneNumber)."
        }
    }

    private static func delivery(_ type: AuthenticationCodeType) -> CodeDelivery {
        switch type {
        case .authenticationCodeTypeTelegramMessage: return .telegram
        case .authenticationCodeTypeSms, .authenticationCodeTypeSmsWord, .authenticationCodeTypeSmsPhrase: return .sms
        default: return .other
        }
    }

    /// nil when Telegram has no other way to send the code (`nextType` is null), so the screen offers nothing.
    private static func resend(_ info: AuthenticationCodeInfo) -> CodeResend? {
        let label: String
        switch info.nextType {
        case .authenticationCodeTypeSms, .authenticationCodeTypeSmsWord, .authenticationCodeTypeSmsPhrase: label = "Send by SMS instead"
        case .authenticationCodeTypeCall, .authenticationCodeTypeFlashCall, .authenticationCodeTypeMissedCall: label = "Call me instead"
        case .authenticationCodeTypeTelegramMessage: label = "Send to Telegram again"
        default: return nil
        }
        return CodeResend(label: label, after: max(0, info.timeout))
    }

    /// Digits in the login code (Telegram sends 5 or 6, depending on the account and delivery), 0 for words and phrases.
    private static func codeLength(_ type: AuthenticationCodeType) -> Int {
        switch type {
        case .authenticationCodeTypeTelegramMessage(let c): return c.length
        case .authenticationCodeTypeSms(let c): return c.length
        case .authenticationCodeTypeCall(let c): return c.length
        case .authenticationCodeTypeMissedCall(let c): return c.length
        case .authenticationCodeTypeFragment(let c): return c.length
        case .authenticationCodeTypeFirebaseAndroid(let c): return c.length
        case .authenticationCodeTypeFirebaseIos(let c): return c.length
        case .authenticationCodeTypeSmsWord, .authenticationCodeTypeSmsPhrase, .authenticationCodeTypeFlashCall: return 0
        }
    }

    // MARK: - Login

    /// Sends `setTdlibParameters` at most once at a time for `client`.
    @discardableResult
    private func sendTdlibParameters(to client: TDLibClient) async -> Bool {
        guard let creds = TDCredentials.load() else { setAuth(.needsCredentials); return false }
        let id = ObjectIdentifier(client)
        let shouldRun: Bool = lock.withLock {
            guard self.client === client, !initializingClients.contains(id) else { return false }
            initializingClients.insert(id)
            failedParamsClients.remove(id)
            return true
        }
        guard shouldRun else { return false }
        defer { lock.withLock { _ = initializingClients.remove(id) } }

        // A Keychain that doesn't answer usually does a moment later; until then, wait rather than guess.
        var databaseKey = TDCredentials.databaseKey()
        for _ in 0..<40 where databaseKey == nil {
            try? await Task.sleep(nanoseconds: 500_000_000)
            databaseKey = TDCredentials.databaseKey()
        }
        guard let databaseKey else {
            lock.withLock { _ = failedParamsClients.insert(id) }
            AppLog.shared.error("Couldn't read Telegram's database key from the Keychain; not starting Telegram")
            return false
        }
        do {
            try? FileManager.default.createDirectory(at: self.databaseDirectory, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: self.filesDirectory, withIntermediateDirectories: true)
            _ = try await client.setTdlibParameters(
                apiHash: creds.apiHash, apiId: creds.apiId,
                applicationVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0",
                databaseDirectory: self.databaseDirectory.path, databaseEncryptionKey: databaseKey,
                deviceModel: Self.deviceModel, filesDirectory: self.filesDirectory.path,
                systemLanguageCode: Locale.preferredLanguages.first ?? "en", systemVersion: Self.systemVersion,
                useChatInfoDatabase: true, useFileDatabase: true,
                // No message database: interrupted sends are reconciled from history instead of auto-resent.
                useMessageDatabase: false, useSecretChats: false, useTestDc: Self.usesTestServers)
            return true
        } catch {
            let error = error.asTD
            AppLog.shared.error("setTdlibParameters failed: \(error.localizedDescription)")
            if case TDServiceError.telegram(_, let message) = error, message.localizedCaseInsensitiveContains("database encryption key") {
                await self.startOverAfterLostDatabaseKey(client)
            } else {
                lock.withLock { _ = failedParamsClients.insert(id) }
                NotificationCenter.default.post(name: Self.initDidFail, object: error)
            }
            return false
        }
    }

    /// Waits until TDLib has finished `setTdlibParameters` and reached a sign-in state (e.g. `waitPhone`), so
    /// tapping Continue right after opening the phone screen or restarting TDLib never races with initialization.
    private func waitForSignInReady(timeout: TimeInterval = 15) async {
        if lock.withLock({ client == nil }) { start() }
        let deadline = Foundation.Date().addingTimeInterval(timeout)
        while Foundation.Date() < deadline {
            let (step, currentClient, needsRetry): (AuthStep, TDLibClient?, Bool) = lock.withLock {
                let c = client
                let retry = c.map { failedParamsClients.contains(ObjectIdentifier($0)) } ?? false
                return (_auth, c, retry)
            }
            switch step {
            case .starting, .loggingOut, .closed:
                if step == .closed, currentClient == nil { start() }
                if step == .starting, needsRetry, let currentClient {
                    _ = await sendTdlibParameters(to: currentClient)
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            default:
                return
            }
        }
    }

    func submitPhone(_ phone: String) async throws {
        await waitForSignInReady()
        if auth == .needsCredentials { throw TDServiceError.missingCredentials }
        do {
            _ = try await requireClient().setAuthenticationPhoneNumber(phoneNumber: phone, settings: nil)
        } catch {
            let tdError = error.asTD
            if let serviceError = tdError as? TDServiceError, serviceError.needsTdlibParameters {
                AppLog.shared.warn("submitPhone: TDLib still needed parameters; initializing and retrying")
                if let c = lock.withLock({ client }) {
                    _ = await sendTdlibParameters(to: c)
                }
                await waitForSignInReady()
                do {
                    _ = try await requireClient().setAuthenticationPhoneNumber(phoneNumber: phone, settings: nil)
                    return
                } catch {
                    throw error.asTD
                }
            }
            throw tdError
        }
    }

    func submitCode(_ code: String) async throws {
        do { _ = try await requireClient().checkAuthenticationCode(code: code) } catch { throw error.asTD }
    }

    /// Asks Telegram for the code the other way it offered; the new state arrives as a fresh `waitCode`.
    func resendCode() async throws {
        do { _ = try await requireClient().resendAuthenticationCode(reason: .resendCodeReasonUserRequest) } catch { throw error.asTD }
    }

    func submitPassword(_ password: String) async throws {
        do { _ = try await requireClient().checkAuthenticationPassword(password: password) } catch { throw error.asTD }
    }

    func logOut() async {
        lock.withLock { sessionWatch.ownSignOut() }
        _ = try? await requireClient().logOut()
    }

    /// Closes `old` and waits for `authorizationStateClosed`. When `logOutFirst` is requested on an authorised
    /// session, logs out first and falls back to `close()` if `logOut()` fails (e.g. offline or not authorised),
    /// so `waitUntilClosed` never hangs 15 s on an unclosed client holding `td.binlog`.
    private func closeClient(_ old: TDLibClient?, logOutFirst: Bool) async {
        guard let old else { return }
        if logOutFirst && lock.withLock({ _auth == .ready }) {
            lock.withLock { sessionWatch.ownSignOut() }
            do {
                _ = try await old.logOut()
            } catch {
                _ = try? await old.close()
            }
        } else {
            lock.withLock { sessionWatch.ownSignOut() }
            _ = try? await old.close()
        }
        await waitUntilClosed(old)
    }

    /// Closes TDLib and starts it again with the keys saved now (after the built-in ones were refused).
    func restart() async {
        let old = lock.withLock { client }
        await closeClient(old, logOutFirst: false)
        lock.withLock { if client === old { client = nil } }
        start()
    }

    /// Signs out of the current account and starts a fresh login (the api_id/api_hash are kept).
    func switchAccount() async {
        let old = lock.withLock { client }
        await closeClient(old, logOutFirst: true)
        lock.withLock { if client === old { client = nil } }
        start()
    }

    /// [switchAccount], then waits (at most 15 s) until the new TDLib asks for a phone number, so a number sent next
    /// doesn't reach a client still starting.
    func startSignInAgain() async {
        await switchAccount()
        for _ in 0..<150 {
            if lock.withLock({ _auth }) == .waitPhone { return }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    /// Days of inactivity after which Telegram deletes the account (and the library channel with it).
    func accountTtlDays() async -> Int? {
        try? await requireClient().getAccountTtl().days
    }

    /// 730 days is Telegram's maximum.
    func setAccountTtl(days: Int) async throws {
        do { _ = try await requireClient().setAccountTtl(ttl: AccountTtl(days: days)) } catch { throw error.asTD }
        appLog("Account self-destruct set to \(days) days")
    }

    func me() async throws -> User {
        do { return try await requireClient().getMe() } catch { throw error.asTD }
    }

    /// Display name of the signed-in account (never includes the phone number).
    func displayName() async -> String? {
        guard let u = try? await me() else { return nil }
        let name = [u.firstName, u.lastName].filter { !$0.isEmpty }.joined(separator: " ")
        if !name.isEmpty { return name }
        if let username = u.usernames?.editableUsername, !username.isEmpty { return "@\(username)" }
        return nil
    }

    /// Per-file upload limit: 4000 MiB with Premium, otherwise 2000 MiB.
    func uploadLimit() async -> Int64 {
        if let limit = UITestSupport.uploadLimitOverride { return limit }
        return (try? await me())?.isPremium == true ? PartLayout.premiumLimit : PartLayout.standardLimit
    }

    // MARK: - Chats

    func api() throws -> TDLibClient { try requireClient() }

    func observeChannels(_ handler: @escaping (ChannelEvent) -> Void) {
        lock.withLock { channelObserver = handler }
    }

    /// TDLib only receives a channel's new and deleted messages while the chat is open.
    func openChat(_ chatId: Int64) async {
        await ensureChat(chatId)
        _ = try? await requireClient().openChat(chatId: chatId)
    }

    func chat(_ id: Int64) async throws -> Chat {
        do { return try await requireClient().getChat(chatId: id) } catch { throw error.asTD }
    }

    /// Deletes a channel and every message in it for all members. Only for a channel this account can delete for
    /// everyone (it made it); otherwise it refuses rather than just leaving it, which would look deleted but isn't.
    /// A channel that is already gone counts as deleted.
    func deleteChannel(_ id: Int64) async throws {
        let chat: Chat
        do { chat = try await requireClient().getChat(chatId: id) } catch let e as TDLibKit.Error where e.code == 400 && e.message.localizedCaseInsensitiveContains("not found") {
            appLog("Delete library: the channel was already gone")
            return
        } catch { throw error.asTD }
        guard chat.canBeDeletedForAllUsers else { throw LibraryDeletionError.notOwner }
        do { _ = try await requireClient().deleteChat(chatId: id) } catch { throw error.asTD }
        appLog("Delete library: the channel was deleted")
    }

    // MARK: - Sending

    private func setUploadObserver(_ id: Int, _ observer: ((Int64, Int64) -> Void)?) {
        lock.withLock { uploadObservers[id] = observer }
    }

    private func awaitSend(_ id: Int64, _ c: CheckedContinuation<Message, Swift.Error>) {
        let done: Result<Message, Swift.Error>? = lock.withLock {
            if let r = finishedSends.removeValue(forKey: id) { return r.result }
            sendWaiters[id] = c
            return nil
        }
        if let done { c.resume(with: done) }
    }

    private func finishSend(oldId: Int64, result: Result<Message, Swift.Error>) {
        lock.lock()
        if let waiter = sendWaiters.removeValue(forKey: oldId) {
            lock.unlock()
            waiter.resume(with: result)
        } else {
            // Kept for an `awaitSend` that hasn't started yet. A result for a send nobody waits for any more (cancelled,
            // or the app gave up on it) would stay for the life of the process, so old ones are dropped here.
            let now = Foundation.Date()
            finishedSends = finishedSends.filter { now.timeIntervalSince($0.value.at) < 300 }
            finishedSends[oldId] = (result, now)
            lock.unlock()
        }
    }

    /// Sends a local file as a document and returns only after Telegram confirms it.
    /// `progress` reports (uploaded, total) bytes.
    func sendDocument(chatId: Int64, fileURL: URL, caption: String, thumbnail: (URL, Int, Int)?,
                      progress: ((Int64, Int64) -> Void)? = nil) async throws -> Message {
        #if DEBUG
        try await FaultInjection.beforeSend()
        #endif
        await ensureChat(chatId)
        let client = try requireClient()
        let content = InputMessageContent.inputMessageDocument(InputMessageDocument(
            caption: FormattedText(entities: [], text: caption),
            document: InputDocument(
                disableContentTypeDetection: true,
                document: .inputFileLocal(InputFileLocal(path: fileURL.path)),
                thumbnail: thumbnail.map { InputThumbnail(height: $0.2, thumbnail: .inputFileLocal(InputFileLocal(path: $0.0.path)), width: $0.1) })))
        let options = MessageSendOptions(allowPaidBroadcast: false, disableNotification: true, effectId: TdInt64(0),
                                         fromBackground: true, onlyPreview: false, paidMessageStarCount: 0,
                                         protectContent: false, schedulingState: nil, sendingId: 0,
                                         suggestedPostInfo: nil, updateOrderOfInstalledStickerSets: false)
        let pending: Message
        do {
            pending = try await client.sendMessage(chatId: chatId, inputMessageContent: content, options: options,
                                                   replyMarkup: nil, replyTo: nil, topicId: nil)
        } catch { throw error.asTD }
        // Start/end lines let Scripts/check-log.sh prove the two-upload limit and that FLOOD_WAIT pauses were kept.
        appLog("Send started (message \(pending.id))")
        var sendOK = false
        defer { appLog("Send ended (message \(pending.id), \(sendOK ? "ok" : "failed"))") }

        var fileId: Int?
        var watchdog: Task<Void, Never>?
        if case .messageDocument(let doc) = pending.content {
            let id = doc.document.document.id
            fileId = id
            let stall = StallState(UploadStall(startedAt: Foundation.Date()))
            setUploadObserver(id) { sent, total in
                stall.record(sent: sent, total: total)
                progress?(sent, total)
            }
            watchdog = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 10_000_000_000)
                    guard !Task.isCancelled, let self else { return }
                    let (stalled, sent, total) = stall.check()
                    guard stalled else { continue }
                    // Retry only once the stuck send is gone: if it could still finish, its part would sit in the channel
                    // unrecorded next to the retry's, and a scan keeps the lowest message id of each part.
                    do {
                        try await client.deleteMessages(chatId: chatId, messageIds: [pending.id], revoke: true)
                    } catch {
                        AppLog.shared.warn("Upload stopped moving at \(sent >> 20) of \(total >> 20) MB, and cancelling it failed "
                                           + "(\(error.asTD.localizedDescription)); waiting for it")
                        stall.restart()
                        continue
                    }
                    AppLog.shared.warn("Upload stopped moving at \(sent >> 20) of \(total >> 20) MB for \(Int(UploadStall.defaultTimeout)) s; trying again")
                    self.finishSend(oldId: pending.id, result: .failure(TDServiceError.stalled(sent: sent, total: total)))
                    return
                }
            }
        }
        defer {
            watchdog?.cancel()
            if let id = fileId { setUploadObserver(id, nil) }
        }

        let sent = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Message, Swift.Error>) in
                self.awaitSend(pending.id, c)
            }
        } onCancel: {
            Task { _ = try? await client.deleteMessages(chatId: chatId, messageIds: [pending.id], revoke: true) }
            self.finishSend(oldId: pending.id, result: .failure(TDServiceError.cancelled))
        }
        sendOK = true
        return sent
    }

    func sendText(chatId: Int64, text: String) async throws -> Message {
        await ensureChat(chatId)
        let client = try requireClient()
        let content = InputMessageContent.inputMessageText(InputMessageText(
            clearDraft: false, linkPreviewOptions: nil, text: FormattedText(entities: [], text: text)))
        do {
            let pending = try await client.sendMessage(chatId: chatId, inputMessageContent: content, options: nil,
                                                       replyMarkup: nil, replyTo: nil, topicId: nil)
            return try await withDeadline(seconds: 30) { [self] in
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { (c: CheckedContinuation<Message, Swift.Error>) in
                        self.awaitSend(pending.id, c)
                    }
                } onCancel: {
                    Task { _ = try? await client.deleteMessages(chatId: chatId, messageIds: [pending.id], revoke: true) }
                    self.finishSend(oldId: pending.id, result: .failure(TDServiceError.cancelled))
                }
            }
        } catch is DeadlineExceeded {
            throw TDServiceError.sendFailed("Telegram didn't confirm the message in time. Check your connection and try again.")
        } catch { throw error.asTD }
    }

    // MARK: - Messages & files

    func message(chatId: Int64, id: Int64) async throws -> Message {
        do { return try await requireClient().getMessage(chatId: chatId, messageId: id) } catch { throw error.asTD }
    }

    /// The document file of a message, or nil if the message is gone or isn't a document.
    func documentFile(chatId: Int64, messageId: Int64) async throws -> (File, Document)? {
        await ensureChat(chatId)
        let msg: Message
        do { msg = try await requireClient().getMessage(chatId: chatId, messageId: messageId) }
        catch {
            let mapped = error.asTD
            AppLog.shared.warn("Reading message \(messageId) failed: \(mapped.localizedDescription)")
            if case TDServiceError.telegram(let code, _)? = mapped as? TDServiceError, code == 404 || code == 400 { return nil }
            throw mapped
        }
        guard case .messageDocument(let d) = msg.content else { return nil }
        return (d.document.document, d.document)
    }

    /// Reads `count` bytes at `offset`, downloading just that range with high priority.
    /// TDLib keeps one download offset per file, so reads of the same file are serialised;
    /// ranges already on disk are served without touching the network.
    func read(fileId: Int, offset: Int64, count: Int64, priority: Int = 32) async throws -> Data {
        let client = try requireClient()
        let gate = await acquireFileGate(fileId)
        defer { Task { await releaseFileGate(fileId, gate) } }
        var lastError: Swift.Error = TDServiceError.notReady
        for attempt in 0..<3 {
            do {
                let have = (try? await client.getFileDownloadedPrefixSize(fileId: fileId, offset: offset))?.size ?? 0
                if have < count {
                    _ = try await client.downloadFile(fileId: fileId, limit: count, offset: offset, priority: priority, synchronous: true)
                }
                let data = try await readPart(client, fileId: fileId, offset: offset, count: count)
                if Int64(data.count) >= count || attempt == 2 { return data }
            } catch {
                lastError = error.asTD
                if case .floodWait(let s)? = (lastError as? TDServiceError)?.kind {
                    try await Task.sleep(nanoseconds: UInt64(max(1, s)) * 1_000_000_000)
                }
            }
            try Task.checkCancellation()
        }
        if let f = try? await client.getFile(fileId: fileId) {
            let have = (try? await client.getFileDownloadedPrefixSize(fileId: fileId, offset: offset))?.size ?? -1
            AppLog.shared.warn("Read failed: file \(fileId) size \(f.size) offset \(offset) count \(count) prefixAtOffset \(have) "
                + "local downloaded \(f.local.downloadedSize) prefix \(f.local.downloadedPrefixSize) complete \(f.local.isDownloadingCompleted) "
                + "active \(f.local.isDownloadingActive) canDownload \(f.local.canBeDownloaded) path '\(f.local.path)'")
        }
        throw lastError
    }

    /// Where the continuous streaming download of each file started (TDLib keeps one download per file).
    private var streamWindows: [Int: Int64] = [:]

    /// Streaming read for the video player: keeps one continuous TDLib download running ahead of the
    /// playhead, like Telegram's own player, instead of one request per slice (which can't keep up with 4K).
    /// Small reads elsewhere in the file (the player's probes and the `moov` index at the end) are fetched
    /// on their own under the file gate, so they don't fight the main download over TDLib's single slot.
    /// `ahead`: how far past the running download a request may be and still just wait for it. Jumping restarts
    /// the download (~0.4 s to the first bytes) and, after a seek, AVPlayer asks for several nearby ranges at once:
    /// jumping between them left all of them waiting.
    /// `smallReads`: small requests outside the download fetch just their range (originals need this for an index at
    /// the end of the file). Off for fast versions (index first): like Unigram's TDLib player, one download follows
    /// playback, since TDLib runs one download per file and separate small ones kept cancelling it (8 s waits).
    func streamRead(fileId: Int, offset: Int64, count: Int64, ahead: Int64 = 2 << 20, smallReads: Bool = true) async throws -> Data {
        // The loop below gives up after 30 s, but only between its steps: a step that waits for another download of
        // the same file (the file gate) or for a synchronous download never came back to check, and playback hung for
        // minutes ("Stream stuck 116 s").
        do {
            return try await withDeadline(seconds: 30) { [self] in
                try await streamReadSteps(fileId: fileId, offset: offset, count: count, ahead: ahead, smallReads: smallReads)
            }
        } catch is DeadlineExceeded {
            AppLog.shared.warn("Stream gave up after 30 s: file \(fileId) want \(count) at \(offset)")
            throw TDServiceError.downloadFailed("Telegram didn't deliver this video's data in time. Try again.")
        }
    }

    private func streamReadSteps(fileId: Int, offset: Int64, count: Int64, ahead: Int64, smallReads: Bool) async throws -> Data {
        let client = try requireClient()
        let started = Foundation.Date()
        var myWindow: Int64?
        var lastIssue: Foundation.Date?
        var lastReport = started
        var lastProgress = started
        var lastHave: Int64 = -1
        var lastDownloaded: Int64 = -1
        var moves = 0
        var usedSmallRead = false
        while true {
            try Task.checkCancellation()
            let have = (try? await client.getFileDownloadedPrefixSize(fileId: fileId, offset: offset))?.size ?? 0
            if have >= count { break }
            let file = try await client.getFile(fileId: fileId)
            let now = Foundation.Date()
            if have > lastHave || file.local.downloadedSize > lastDownloaded {
                lastHave = have
                lastDownloaded = file.local.downloadedSize
                lastProgress = now
            }
            // TDLib can leave `isDownloadingActive = true` while delivering 0 bytes (e.g. a wedged connection
            // right before the end of a 1 MiB CGFE chunk). Treat 5 s of zero progress as stalled so we cancel
            // and restart the download at `offset` instead of timing out at 30 s.
            let stalled = now.timeIntervalSince(lastProgress) >= 5
            if now.timeIntervalSince(lastReport) > 5 {
                lastReport = now
                let waited = Int(lastReport.timeIntervalSince(started))
                let window = lock.withLock { streamWindows[fileId] }
                AppLog.shared.warn("Stream stuck \(waited) s: file \(fileId) want \(count) at \(offset), have \(have); window \(window.map(String.init) ?? "none"); "
                    + "active \(file.local.isDownloadingActive) downloaded \(file.local.downloadedSize)/\(file.size) canDownload \(file.local.canBeDownloaded) "
                    + "remote \(file.remote.id.isEmpty ? "none" : "known") uploaded \(file.remote.isUploadingCompleted) local copy \(file.local.path.isEmpty ? "none" : "present")")
                if waited >= 30 { throw TDServiceError.downloadFailed("Telegram didn't deliver this video's data in time. Try again.") }
            }
            if file.local.isDownloadingCompleted || (file.size > 0 && offset + have >= Int64(file.size)) { break }
            let window = lock.withLock { streamWindows[fileId] }
            // Where TDLib is really downloading (as Unigram's player checks it), not where we last asked: anything else
            // that calls downloadFile on this file moves it, and a stale note left reads waiting for data that never came.
            let begin = file.local.downloadOffset, end = begin + file.local.downloadedPrefixSize
            let covered = file.local.isDownloadingActive && !stalled && begin <= offset && offset <= end + ahead
            // Allow up to one sealed 1 MiB CGFE chunk (1 MiB + 28 B) so trailing `moov` reads on E2E originals
            // don't cancel and reposition the continuous stream.
            if !covered && !stalled && smallReads && count <= (1 << 20) + 64 {
                // Small read outside the window: fetch just this range; the gate holds the window back meanwhile.
                let gate = await acquireFileGate(fileId)
                defer { Task { await releaseFileGate(fileId, gate) } }
                lock.withLock { streamWindows[fileId] = nil }
                _ = try? await client.downloadFile(fileId: fileId, limit: count, offset: offset, priority: 32, synchronous: true)
                usedSmallRead = true
                break
            }
            // Another request just moved the download (AVPlayer asks for several ranges at once): give that a moment
            // rather than moving it straight back, unless this one has already waited a while.
            let movedRecently = lock.withLock { lastWindowMove[fileId].map { now.timeIntervalSince($0) < 1 } ?? false }
            if !covered && !stalled && !smallReads && movedRecently && myWindow == nil && now.timeIntervalSince(started) < 1.5 {
                await fileUpdate(fileId, offset: offset, count: count, timeout: 0.25)
                continue
            }
            // Move the window when it doesn't cover us: immediately if a small read stopped it or the download
            // stalled with zero progress, otherwise only after a fresh download has had a moment to report as active.
            let movedByOthers = myWindow != nil && window == nil
            if !covered && (lastIssue == nil || movedByOthers || stalled || now.timeIntervalSince(lastIssue ?? .distantPast) > 2) {
                let gate = await acquireFileGate(fileId)
                do {
                    if stalled {
                        _ = try? await client.cancelDownloadFile(fileId: fileId, onlyIfPending: false)
                    }
                    _ = try await client.downloadFile(fileId: fileId, limit: 0, offset: offset, priority: 32, synchronous: false)
                    lock.withLock {
                        streamWindows[fileId] = offset
                        lastWindowMove[fileId] = now
                    }
                } catch {
                    await releaseFileGate(fileId, gate)
                    throw error.asTD
                }
                await releaseFileGate(fileId, gate)
                myWindow = offset
                lastIssue = now
                lastProgress = now
                moves += 1
            }
            // TDLib reports every piece it downloads with `updateFile`, as Telegram's own players wait for it; polling every
            // 40 ms made dozens of TDLib calls a second while a video played. The timeout keeps the time-based steps
            // above (moving the window, the stuck report) running when no update comes.
            await fileUpdate(fileId, offset: offset, count: count, timeout: 0.25)
        }
        let waited = Foundation.Date().timeIntervalSince(started)
        if waited > 1 {
            let how = usedSmallRead ? ", fetched on its own" : (moves > 0 ? ", download restarted \(moves)×" : "")
            AppLog.shared.warn(String(format: "Playback waited %.1f s for %lld bytes at %lld (file %d%@)", waited, count, offset, fileId, how))
        }
        return try await readPart(client, fileId: fileId, offset: offset, count: count)
    }

    /// `readFilePart`, recovering from TDLib's stale local copies. Files this device uploaded keep the
    /// upload's temporary copy as their "downloaded" location; TDLib refuses to read outside its cache
    /// ("File is not inside the cache") and keeps that location after the copy is deleted or the app
    /// container moves on reinstall ("Failed to read the file"), so the video never streams.
    /// `deleteLocalCopy` after an upload doesn't clear that location (TDLib doesn't delete files it didn't create), so
    /// such files are recognised from their path up front instead of by a failed read each time.
    private func readPart(_ client: TDLibClient, fileId: Int, offset: Int64, count: Int64) async throws -> Data {
        if !lock.withLock({ cacheFiles.contains(fileId) }), let f = try? await client.getFile(fileId: fileId) {
            let path = f.local.path
            if !path.isEmpty, !path.hasPrefix(filesDirectory.path), f.local.isDownloadingCompleted {
                if let data = Self.readDirectly(path, offset: offset, count: count) { return data }
                return try await refetch(client, fileId: fileId, offset: offset, count: count, because: nil)
            }
            lock.withLock { _ = cacheFiles.insert(fileId) }
        }
        do {
            return try await client.readFilePart(count: count, fileId: fileId, offset: offset).data
        } catch {
            let first = error.asTD
            guard let f = try? await client.getFile(fileId: fileId) else { throw first }
            if f.local.isDownloadingCompleted, let data = Self.readDirectly(f.local.path, offset: offset, count: count) { return data }
            return try await refetch(client, fileId: fileId, offset: offset, count: count, because: first)
        }
    }

    /// The exact bytes that were uploaded, when the upload's copy is still on disk.
    private static func readDirectly(_ path: String, offset: Int64, count: Int64) -> Data? {
        guard !path.isEmpty, FileManager.default.isReadableFile(atPath: path), let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: UInt64(offset))) != nil else { return nil }
        return try? handle.read(upToCount: Int(count)) ?? Data()
    }

    /// The local copy is gone: a download makes TDLib check the location, drop it and fetch from Telegram.
    /// `because` is the failed read that led here (nil when the stale upload copy was recognised up front).
    private func refetch(_ client: TDLibClient, fileId: Int, offset: Int64, count: Int64, because: Swift.Error?) async throws -> Data {
        if let because { AppLog.shared.warn("Re-downloading file \(fileId): local copy unusable (\(because.localizedDescription))") }
        lock.withLock {
            streamWindows[fileId] = nil
            _ = cacheFiles.remove(fileId)
        }
        var lastError: Swift.Error = because ?? TDServiceError.notReady
        for _ in 0..<5 {
            do {
                _ = try await client.downloadFile(fileId: fileId, limit: count, offset: offset, priority: 32, synchronous: true)
                return try await client.readFilePart(count: count, fileId: fileId, offset: offset).data
            } catch {
                lastError = error.asTD
                // The player's own download for this file replaced ours ("Canceled by another downloadFile
                // request"): it fetches the same bytes, so read them once they're there instead of failing.
                guard "\(error)".contains("Canceled by another") else { break }
                try await Task.sleep(nanoseconds: 200_000_000)
                if let data = try? await client.readFilePart(count: count, fileId: fileId, offset: offset).data, data.count == Int(count) {
                    return data
                }
            }
        }
        throw lastError
    }

    /// Files whose local copy is inside TDLib's own cache (checked once per session; see `readPart`).
    private var cacheFiles = Set<Int>()
    /// One gate per file being read, with how many callers hold it or wait for it; dropped when that reaches zero, so
    /// a long session that browses thousands of files doesn't keep a gate for each.
    private var fileGates: [Int: (gate: AsyncGate, users: Int)] = [:]
    private var lastSpeedLimitLog = Foundation.Date.distantPast
    /// Telegram slowed this account's uploads (no Premium): the backup keeps going, just slower.
    static let uploadSpeedLimited = Notification.Name("TDService.uploadSpeedLimited")
    /// When each file's streaming download last moved (see `streamRead`).
    private var lastWindowMove: [Int: Foundation.Date] = [:]
    private var loadedChats = Set<Int64>()

    /// TDLib only knows chats it has loaded in this session; after a restart the library channel must be
    /// loaded before its messages can be read ("Chat not found" otherwise).
    func ensureChat(_ chatId: Int64) async {
        if lock.withLock({ loadedChats.contains(chatId) }) { return }
        guard let client = try? requireClient() else { return }
        var ok = (try? await client.getChat(chatId: chatId)) != nil
        if !ok {
            // Channel chat ids are -100<supergroup id>.
            let supergroupId = -(chatId + 1_000_000_000_000)
            if supergroupId > 0 { ok = (try? await client.createSupergroupChat(force: true, supergroupId: supergroupId)) != nil }
        }
        if !ok {
            _ = try? await client.loadChats(chatList: .chatListMain, limit: 500)
            ok = (try? await client.getChat(chatId: chatId)) != nil
        }
        if ok { lock.withLock { _ = loadedChats.insert(chatId) } }
        else { AppLog.shared.warn("Couldn't load the library channel") }
    }

    /// The count changes under `lock`, so a gate is only dropped when nobody holds it or is about to wait on it: two
    /// gates for one file would let two downloads run on it, and TDLib cancels one of them.
    private func acquireFileGate(_ id: Int) async -> AsyncGate {
        let gate: AsyncGate = lock.withLock {
            let g = fileGates[id]?.gate ?? AsyncGate()
            fileGates[id] = (g, (fileGates[id]?.users ?? 0) + 1)
            return g
        }
        await gate.acquire()
        return gate
    }

    private func releaseFileGate(_ id: Int, _ gate: AsyncGate) async {
        await gate.release()
        lock.withLock {
            guard let entry = fileGates[id], entry.gate === gate else { return }
            fileGates[id] = entry.users > 1 ? (gate, entry.users - 1) : nil
        }
    }

    /// Streaming reads waiting for TDLib to download their range of a file (see `fileUpdate`).
    private var fileWaiters: [Int: [UUID: (offset: Int64, count: Int64, continuation: CheckedContinuation<Void, Never>)]] = [:]

    /// Returns once an `updateFile` shows `count` bytes at `offset` downloaded or the file's download stopped, after
    /// `timeout`, or when the task is cancelled, whichever is first.
    private func fileUpdate(_ fileId: Int, offset: Int64, count: Int64, timeout: TimeInterval) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                lock.withLock { fileWaiters[fileId, default: [:]][id] = (offset, count, c) }
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    self?.wakeFileWaiter(fileId, id)
                }
            }
        } onCancel: {
            wakeFileWaiter(fileId, id)
        }
    }

    /// Resumes one waiter if it is still there; whoever removes it resumes it, so it is resumed exactly once.
    private func wakeFileWaiter(_ fileId: Int, _ id: UUID) {
        let waiter: CheckedContinuation<Void, Never>? = lock.withLock {
            let w = fileWaiters[fileId]?.removeValue(forKey: id)
            if fileWaiters[fileId]?.isEmpty == true { fileWaiters[fileId] = nil }
            return w?.continuation
        }
        waiter?.resume()
    }

    /// The last player of this file closed: forget where its streaming download was.
    func forgetStream(fileId: Int) {
        lock.withLock {
            streamWindows[fileId] = nil
            lastWindowMove[fileId] = nil
        }
    }

    /// Downloads the whole file and returns its local path.
    /// `progress` (downloaded, total bytes) reports a download the user is waiting for; cancelling the task stops it.
    func download(fileId: Int, priority: Int = 16, progress: (@Sendable (Int64, Int64) -> Void)? = nil) async throws -> URL {
        // Same per-file gate as ranged reads: TDLib runs one download per file and cancels the other
        // ("Canceled by another downloadFile request"), e.g. sharing a video while it streams.
        let gate = await acquireFileGate(fileId)
        defer { Task { await releaseFileGate(fileId, gate) } }
        do {
            let client = try requireClient()
            guard let progress else {
                return try await withTaskCancellationHandler {
                    let file = try await client.downloadFile(fileId: fileId, limit: 0, offset: 0, priority: priority, synchronous: true)
                    guard file.local.isDownloadingCompleted else { throw TDServiceError.downloadFailed("The download didn't finish. Try again.") }
                    return URL(fileURLWithPath: file.local.path)
                } onCancel: {
                    Task { _ = try? await client.cancelDownloadFile(fileId: fileId, onlyIfPending: false) }
                }
            }
            return try await withTaskCancellationHandler {
                var file = try await client.downloadFile(fileId: fileId, limit: 0, offset: 0, priority: priority, synchronous: false)
                var lastDownloaded = file.local.downloadedSize
                var restarts = 0
                while !file.local.isDownloadingCompleted {
                    try Task.checkCancellation()
                    progress(file.local.downloadedSize, file.size)
                    if file.local.downloadedSize > lastDownloaded {
                        lastDownloaded = file.local.downloadedSize
                        restarts = 0
                    }
                    try await Task.sleep(nanoseconds: 250_000_000)
                    file = try await client.getFile(fileId: fileId)
                    // Stopped by something else (another download of this file, a network change): carry on, up to a limit
                    // so an unavailable file fails cleanly instead of spinning forever.
                    if !file.local.isDownloadingActive && !file.local.isDownloadingCompleted {
                        guard file.local.canBeDownloaded, restarts < 5 else {
                            throw TDServiceError.downloadFailed("The download didn't finish. Try again.")
                        }
                        restarts += 1
                        file = try await client.downloadFile(fileId: fileId, limit: 0, offset: 0, priority: priority, synchronous: false)
                    }
                }
                progress(file.size, file.size)
                return URL(fileURLWithPath: file.local.path)
            } onCancel: {
                Task { _ = try? await client.cancelDownloadFile(fileId: fileId, onlyIfPending: false) }
            }
        } catch { throw error.asTD }
    }

    /// Downloads a file by its persistent remote id (no message lookup, so no extra round trip to Telegram).
    func download(remoteId: String, priority: Int = 16) async throws -> URL {
        let file: File
        do { file = try await requireClient().getRemoteFile(fileType: nil, remoteFileId: remoteId) } catch { throw error.asTD }
        if file.local.isDownloadingCompleted, FileManager.default.fileExists(atPath: file.local.path) {
            return URL(fileURLWithPath: file.local.path)
        }
        return try await download(fileId: file.id, priority: priority)
    }

    /// Removes TDLib's downloaded copy of a file from its cache (the file stays in Telegram).
    func deleteLocalCopy(fileId: Int) async {
        _ = try? await requireClient().deleteFile(fileId: fileId)
    }

    /// Tells TDLib which network is in use. It then reopens its connections at once instead of waiting for the old
    /// ones (on the network that just went away) to time out, which left videos stuck for many seconds after
    /// switching between Wi-Fi and mobile data. TDLib asks for this on every change.
    func networkChanged(to kind: NetworkStatus.Kind) {
        guard let client = try? requireClient() else { return }
        let type: NetworkType
        switch kind {
        case .wifi: type = .networkTypeWiFi
        case .mobile: type = .networkTypeMobile
        case .other: type = .networkTypeOther
        case .none: type = .networkTypeNone
        }
        Task { _ = try? await client.setNetworkType(type: type) }
    }

    func cancelDownload(fileId: Int) {
        guard let client = try? requireClient() else { return }
        Task { _ = try? await client.cancelDownloadFile(fileId: fileId, onlyIfPending: false) }
    }

    func history(chatId: Int64, fromMessageId: Int64, limit: Int = 100) async throws -> [Message] {
        await ensureChat(chatId)
        do {
            return try await requireClient().getChatHistory(chatId: chatId, fromMessageId: fromMessageId, limit: limit,
                                                            offset: 0, onlyLocal: false).messages ?? []
        } catch { throw error.asTD }
    }

    /// Messages this device is deleting: their `updateDeleteMessages` isn't a change from another device. Callers update
    /// the index themselves, sometimes minutes later (a replaced edit is forgotten once its new upload is confirmed).
    private var ownDeletes = Set<Int64>()

    func deleteMessages(chatId: Int64, ids: [Int64]) async throws {
        await ensureChat(chatId)
        guard !ids.isEmpty else { return }
        // TDLib quietly skips messages it doesn't have in memory and still answers OK, and without a message database it
        // drops them soon after a scan: the photos stayed in the channel while the app counted them as deleted. Load them
        // first. Missing messages come back as nulls, which TDLibKit can't decode; only Telegram's own errors count here.
        do { _ = try await requireClient().getMessages(chatId: chatId, messageIds: ids) } catch let error as TDLibKit.Error {
            throw error.asTD
        } catch {}
        lock.withLock { ownDeletes.formUnion(ids) }
        do { _ = try await requireClient().deleteMessages(chatId: chatId, messageIds: ids, revoke: true) } catch {
            lock.withLock { ownDeletes.subtract(ids) }
            throw error.asTD
        }
    }

    #if DEBUG
    /// QA only: deletes messages the way another device would, so this device hears it as an outside change.
    func qaDeleteAsIfElsewhere(chatId: Int64, ids: [Int64]) async throws {
        await ensureChat(chatId)
        _ = try? await requireClient().getMessages(chatId: chatId, messageIds: ids)
        _ = try await requireClient().deleteMessages(chatId: chatId, messageIds: ids, revoke: true)
    }
    #endif

    /// Which of these messages are still in the channel. Asks for up to 100 at once, so Recover All on thousands of photos
    /// stays a few requests. `getMessages` answers with nulls for missing messages, which TDLibKit's `[Message]` can't
    /// decode, so a batch with one missing is halved until it's found, paced. Only "not found" means gone; anything else
    /// throws, so a passing error can't make a photo look deleted.
    func existingMessages(chatId: Int64, ids: [Int64]) async throws -> Set<Int64> {
        await ensureChat(chatId)
        var found = Set<Int64>()
        let unique = Array(Set(ids)).sorted()
        for start in stride(from: 0, to: unique.count, by: CloudTrash.maxMessagesPerDelete) {
            let batch = Array(unique[start..<min(start + CloudTrash.maxMessagesPerDelete, unique.count)])
            if start > 0 { try await Task.sleep(nanoseconds: 200_000_000) }
            let there = try await BatchProbe.present(in: batch, allThere: { part in
                if part.count < batch.count { try await Task.sleep(nanoseconds: 100_000_000) }
                return try await self.allMessagesExist(chatId: chatId, ids: part)
            }, isThere: { id in
                try await Task.sleep(nanoseconds: 100_000_000)
                return try await self.messageExists(chatId: chatId, id: id)
            })
            found.formUnion(there)
        }
        return found
    }

    private func allMessagesExist(chatId: Int64, ids: [Int64]) async throws -> Bool {
        while true {
            do {
                _ = try await requireClient().getMessages(chatId: chatId, messageIds: ids)
                return true
            } catch let error as TDLibKit.Error {
                let mapped = error.asTD
                guard case .floodWait(let s)? = (mapped as? TDServiceError)?.kind else { throw mapped }
                try await Task.sleep(nanoseconds: UInt64(s) * 1_000_000_000)
            } catch is TDServiceError {
                throw TDServiceError.notReady
            } catch {
                return false
            }
        }
    }

    private func messageExists(chatId: Int64, id: Int64) async throws -> Bool {
        while true {
            do {
                _ = try await requireClient().getMessage(chatId: chatId, messageId: id)
                return true
            } catch {
                let mapped = error.asTD
                if case TDServiceError.telegram(404, _)? = mapped as? TDServiceError { return false }
                guard case .floodWait(let s)? = (mapped as? TDServiceError)?.kind else { throw mapped }
                try await Task.sleep(nanoseconds: UInt64(s) * 1_000_000_000)
            }
        }
    }

    /// Keeps TDLib's own file cache within `maxBytes`.
    func optimizeStorage(maxBytes: Int64) async {
        _ = try? await requireClient().optimizeStorage(chatIds: nil, chatLimit: 0, count: -1, excludeChatIds: nil,
                                                       fileTypes: nil, immunityDelay: 60, returnDeletedFileStatistics: false,
                                                       size: maxBytes, ttl: 7 * 24 * 3600)
    }

    /// Deletes every downloaded file (Settings → Storage → Clear): TDLib's cache with no age/size/immunity
    /// exceptions, then any leftovers TDLib no longer tracks (stale partial downloads). Anything needed again
    /// is re-downloaded from Telegram on demand (see `readPart` recovery).
    func clearAllFiles() async {
        if let client = try? requireClient() {
            _ = try? await client.optimizeStorage(chatIds: nil, chatLimit: 0, count: 0, excludeChatIds: nil,
                                                 fileTypes: nil, immunityDelay: 0, returnDeletedFileStatistics: false,
                                                 size: 0, ttl: 0)
        }
        let fm = FileManager.default
        for sub in (try? fm.contentsOfDirectory(at: filesDirectory, includingPropertiesForKeys: nil)) ?? [] {
            for file in (try? fm.contentsOfDirectory(at: sub, includingPropertiesForKeys: nil)) ?? [] {
                try? fm.removeItem(at: file)
            }
        }
        lock.withLock { streamWindows.removeAll(); lastWindowMove.removeAll(); cacheFiles.removeAll() }
    }

    func storageUsage() -> Int64 {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: filesDirectory, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in e { total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return total
    }

    /// Replaces the TDLib directories while holding `startLock` so a concurrent `start()` never opens a folder that
    /// is about to be removed. Synchronous helper so Swift 6 doesn't warn about holding an `NSLock` in an `async` body.
    private func resetDirectoriesLocked(replacing old: TDLibClient?) {
        startLock.withLock {
            lock.withLock { if client === old { client = nil } }
            try? FileManager.default.removeItem(at: databaseDirectory)
            try? FileManager.default.removeItem(at: filesDirectory)
            try? FileManager.default.createDirectory(at: databaseDirectory, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: filesDirectory, withIntermediateDirectories: true)
            var noBackup = URLResourceValues()
            noBackup.isExcludedFromBackup = true
            var db = databaseDirectory
            try? db.setResourceValues(noBackup)
        }
    }

    /// TDLib's database doesn't open with the key in the Keychain (an older build replaced the key after a failed read).
    /// The session in it can't be recovered, so start a new database and let the user sign in again, instead of
    /// hanging. Only Telegram's session and cache are removed: the library, its keys, the index and the photos stay.
    private func startOverAfterLostDatabaseKey(_ failed: TDLibClient) async {
        let first: Bool = lock.withLock {
            guard client === failed, !startingOver else { return false }
            startingOver = true
            sessionWatch.ownSignOut()
            return true
        }
        guard first else { return }
        AppLog.shared.warn("Telegram's data on this device doesn't open with its saved key; starting it again, sign-in needed")
        await closeClient(failed, logOutFirst: false)
        resetDirectoriesLocked(replacing: failed)
        lock.withLock { startingOver = false }
        start()
    }

    /// Wipes the TDLib session and files (used by "Sign out & reset").
    /// Captures the active client *before* logging out so `waitUntilClosed` always waits for the real teardown
    /// (even if `authorizationStateClosed` clears `self.client` mid-logout), and holds `startLock` while replacing
    /// the directories so a concurrent `start()` can never open a folder that is about to be removed.
    func destroyLocalData() async {
        let old: TDLibClient? = lock.withLock {
            sessionWatch.ownSignOut()
            return client
        }
        await closeClient(old, logOutFirst: true)
        resetDirectoriesLocked(replacing: old)
        setAuth(TDCredentials.load() == nil ? .needsCredentials : .closed)
    }
}

/// The app's api_id / api_hash (my.telegram.org) and the TDLib database key. The keys are built into the app
/// (Config/Secrets.xcconfig → Info.plist), like Telegram's own apps, so sign-in starts at the phone number;
/// keys entered by hand (builds without them) are kept in the Keychain and take precedence.
struct TDCredentials {
    let apiId: Int
    let apiHash: String

    static func load() -> TDCredentials? {
        if let idString = KeychainStore.string(for: .tdApiId), let id = Int(idString),
           let hash = KeychainStore.string(for: .tdApiHash), !hash.isEmpty {
            return TDCredentials(apiId: id, apiHash: hash)
        }
        return bundled
    }

    /// Whether sign-in is running on the built-in keys (nothing entered by hand).
    static var usingBundled: Bool { KeychainStore.string(for: .tdApiId) == nil && bundled != nil }

    /// Keys built into this copy of the app, if any.
    static var bundled: TDCredentials? {
        let info = Bundle.main.infoDictionary
        guard let idString = (info?["TDAPIId"] as? String)?.trimmingCharacters(in: .whitespaces), let id = Int(idString), id > 0,
              let hash = (info?["TDAPIHash"] as? String)?.trimmingCharacters(in: .whitespaces), hash.count == 32 else { return nil }
        return TDCredentials(apiId: id, apiHash: hash)
    }

    static func save(apiId: Int, apiHash: String) {
        KeychainStore.set(String(apiId), for: .tdApiId)
        KeychainStore.set(apiHash, for: .tdApiHash)
    }

    /// nil when the Keychain didn't answer. A new key is made only when there truly is none: replacing the key after a
    /// failed read locked TDLib out of its own database ("Wrong database encryption key"), so Libraries came up empty
    /// and sign-in hung until Sign out and reset.
    static func databaseKey() -> Data? {
        switch KeychainStore.read(.tdDatabaseKey) {
        case .found(let key) where key.count == 32:
            return key
        case .failed(let status):
            AppLog.shared.warn("Keychain: couldn't read the Telegram database key (status \(status)); trying again")
            return nil
        case .found, .missing:
            let key = KeyDerivation.randomSalt(count: 32)
            KeychainStore.set(key, for: .tdDatabaseKey)
            return key
        }
    }
}

/// A FIFO async mutex.
actor AsyncGate {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
}

/// An upload's `UploadStall`, shared between TDLib's update thread and the send's watchdog.
private final class StallState: @unchecked Sendable {
    private let lock = NSLock()
    private var stall: UploadStall
    private var total: Int64 = 0

    init(_ stall: UploadStall) { self.stall = stall }

    func record(sent: Int64, total: Int64) {
        lock.withLock {
            stall.record(sent: sent, at: Foundation.Date())
            self.total = total
        }
    }

    func restart() {
        lock.withLock { stall.restart(at: Foundation.Date()) }
    }

    func check() -> (stalled: Bool, sent: Int64, total: Int64) {
        lock.withLock { (stall.check(at: Foundation.Date()), max(stall.sent, 0), total) }
    }
}
