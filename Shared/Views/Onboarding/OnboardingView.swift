import SwiftUI
import Photos
import LelvoCore

@MainActor
final class OnboardingModel: ObservableObject {
    enum Step: Equatable { case welcome, credentials, phone, code, password, otherDevice, noAccount, google, library, unlock, recoveryKey, scanning, photos }

    @Published var step: Step = .welcome
    /// Started from "Turn on backup" (or a session that ended): sign-in only, no welcome pages.
    var signInOnly = false
    /// Where the library goes, picked in the storage chooser. Telegram signs in with a phone number; Drive with Google.
    var storageKind: StorageKind = .telegram
    /// Closes sign-in from its first step; nil where there's nothing to go back to.
    var leaveSignIn: (() -> Void)?
    /// When set, stops right after Telegram/Google authentication succeeds instead of opening/switching the primary library
    /// (used when signing into a second cloud for Multi-Copy Backup).
    var onAuthenticated: (() -> Void)?
    /// Page of the intro, kept so Back from sign-in returns to where the user left it.
    @Published var introPage = 0
    /// Items found when an existing library was restored, for the welcome-back ending.
    @Published var restoredItems: Int?
    /// True when the initial restore returned the first batch and older pages are still loading in the background.
    @Published var restoringMore = false
    @Published var apiId = ""
    @Published var apiHash = ""
    @Published var phone = ""
    /// Phone entry is split like Telegram/WhatsApp: country code + national number.
    @Published var dialCode = Countries.defaultDialCode
    @Published var nationalNumber = ""
    @Published var code = ""
    @Published var password = ""
    @Published var codeInfo = ""
    /// Digits Telegram sent (5 or 6), or 0 when the code is a word or phrase.
    @Published var codeLength = 5
    @Published var codeDelivery = TDService.CodeDelivery.other
    @Published var codeResend: TDService.CodeResend?
    /// When "Didn't get it?" becomes tappable, from Telegram's own timeout.
    @Published var codeResendAt = Date()
    @Published var passwordHint = ""
    @Published var otherDeviceLink = ""
    @Published var channels: [LibraryService.ChannelChoice] = [] {
        didSet {
            // "Lelvo Library 2" when "Lelvo Library" exists, unless the name was already changed by hand.
            if newLibraryName.hasPrefix(LibraryService.titleDefault) {
                newLibraryName = LibraryNames.unused(LibraryService.titleDefault, taken: channels.map(\.title))
            }
        }
    }
    @Published var loadingChannels = false
    @Published var passphrase = ""
    @Published var newLibraryName = LibraryService.titleDefault
    @Published var passphraseConfirm = ""
    /// A new encrypted library's recovery key, shown once on its own step.
    @Published var recoveryKey: RecoveryKey?
    /// Automatic Apple-encrypted recovery key backup during first setup (default ON where supported).
    @Published var saveRecoveryToCloud = KeychainStore.isCloudBackupAvailable
    @Published var recoveryKeySavedToCloud = false
    @Published var acknowledgedRisk = false
    @Published var scanned = 0
    @Published var busy = false
    /// Live stage label shown in the primary button during multi-step work (e.g. creating a library).
    @Published var busyStatus: String?
    @Published var error: String?
    @Published var info: String?
    @Published var photoStatus = PhotoLibraryService.authorizationStatus

    private let env = AppEnvironment.shared
    private var observer: UUID?
    private var initFailObserver: NSObjectProtocol?
    private var connected = false
    private var runGeneration = 0
    private var channelsTask: Task<Void, Never>?

    #if DEBUG
    /// Screenshot preview (`-replay N`): the real screens, but nothing is sent to Telegram and no library is created.
    /// 0 plays a new user; more plays a returning user whose library has that many items.
    var replayRestored: Int?
    /// The code screen with sample data (`-replayStep code-telegram|code-sms`). Nothing reaches Telegram: Continue,
    /// resend and Back stay on this screen.
    var codePreview = false

    func showSampleCode(sms: Bool) {
        codePreview = true
        phone = "+1 555 010 0199"
        code = ""
        codeLength = 5
        codeDelivery = sms ? .sms : .telegram
        codeInfo = sms ? "Enter the code sent by SMS to +1 555 010 0199." : ""
        codeResend = .init(label: sms ? "Call me instead" : "Send by SMS instead", after: 30)
        codeResendAt = Date().addingTimeInterval(30)
        step = .code
    }
    #endif

    init(deferConnect: Bool = false) {
        #if DEBUG
        // For screenshots: `-introPage N` opens the intro on page N; `-replay N` with `-replayStep library|photos|recovery`
        // opens that step of a preview.
        introPage = UserDefaults.standard.integer(forKey: "introPage")
        if let n = UserDefaults.standard.string(forKey: "replay").flatMap(Int.init) {
            self.replayRestored = n
            switch UserDefaults.standard.string(forKey: "replayStep") {
            case "library": step = .library
            case "photos": restoredItems = n; step = .photos
            case "recovery": recoveryKey = .random(); step = .recoveryKey
            case "code-telegram": showSampleCode(sms: false)
            case "code-sms": showSampleCode(sms: true)
            default: break
            }
        }
        #endif
        if !deferConnect {
            // After "Sign out and reset" this screen is up before the wipe ends. The old session still reads as signed
            // in until then, and would jump straight to the library.
            Task { [weak self] in
                await AppModel.shared.waitForReset()
                self?.connect()
            }
        }
    }

    private func connect() {
        guard !connected else { return }
        connected = true
        if let creds = TDCredentials.load() {
            apiId = String(creds.apiId)
            apiHash = creds.apiHash
        }
        observer = env.td.observeAuth { [weak self] _ in
            // Re-read the latest auth state on MainActor so rapid transitions never apply out of order.
            Task { @MainActor in
                guard let self else { return }
                self.apply(self.env.td.auth)
            }
        }
        initFailObserver = NotificationCenter.default.addObserver(forName: TDService.initDidFail, object: nil, queue: .main) { [weak self] note in
            let err = note.object as? Error
            Task { @MainActor in
                guard let self, self.storageKind == .telegram, self.step == .credentials || self.step == .phone else { return }
                self.credentialsTimeout?.cancel()
                self.busy = false
                if let err { self.error = err.localizedDescription }
            }
        }
    }

    deinit {
        if let observer { TDService.shared.removeObserver(observer) }
        if let initFailObserver { NotificationCenter.default.removeObserver(initFailObserver) }
        channelsTask?.cancel()
    }

    private func apply(_ auth: TDService.AuthStep) {
        #if DEBUG
        if replayRestored != nil { return }
        #endif
        // Telegram's sign-in states mean nothing while setting up a library in Drive.
        guard storageKind == .telegram else { return }
        guard step != .welcome || auth == .ready else { return }
        // Only clear the spinner on interactive/terminal states, never on transient `.loggingOut`/`.closed` while a retry runs.
        switch auth {
        case .starting, .loggingOut, .closed: break
        default: busy = false; credentialsTimeout?.cancel()
        }
        lastAuth = auth
        if editingNumber && step == .phone {
            switch auth {
            case .waitCode, .waitPassword, .waitRegistration: return
            default: break
            }
        }
        let previousStep = step
        switch auth {
        case .needsCredentials:
            if TDCredentials.load() == nil || step == .credentials {
                if step != .credentials { step = .credentials }
            }
        case .starting, .loggingOut, .closed: break
        case .waitPhone: editingNumber = false; step = .phone
        case .waitCode(let info, let length, let delivery, let resend):
            if step != .code { code = "" }
            codeInfo = info; codeLength = length; codeDelivery = delivery; codeResend = resend
            codeResendAt = Date().addingTimeInterval(TimeInterval(resend?.after ?? 0))
            step = .code
        case .waitPassword(let hint): passwordHint = hint; step = .password
        case .waitOtherDevice(let link): otherDeviceLink = link; step = .otherDevice
        case .waitEmail: error = "Telegram asks for an email login on this account. Sign in once in the official Telegram app, then try again."
        case .waitRegistration: step = .noAccount
        case .ready:
            busy = false
            if [.welcome, .credentials, .phone, .code, .password, .otherDevice].contains(step) { goToLibrary() }
        }
        if step != previousStep { error = nil }
    }

    func run(_ label: String = #function, allowReentry: Bool = false, _ work: @escaping () async throws -> Void) {
        guard allowReentry || !busy else { return }
        error = nil
        info = nil
        busyStatus = nil
        busy = true
        runGeneration += 1
        let gen = runGeneration
        let started = Date()
        appLog("Onboarding: \(label) started (step \(step))")
        Task {
            do {
                try await work()
                appLog(String(format: "Onboarding: %@ finished in %.1f s", label, Date().timeIntervalSince(started)))
            } catch let error as TDServiceError where error.keysRejected && TDCredentials.usingBundled {
                // Telegram revoked the built-in keys: carry on with the user's own (free, one minute at my.telegram.org).
                AppLog.shared.error("Onboarding: built-in api_id refused (\(error.localizedDescription)); asking for own keys")
                apiId = ""
                apiHash = ""
                step = .credentials
                self.error = "This version of Lelvo can't connect to Telegram with its built-in key. Add your own free key below to continue. Your photos are safe in your channel."
            } catch {
                AppLog.shared.error(String(format: "Onboarding: %@ failed after %.1f s: %@", label, Date().timeIntervalSince(started), error.localizedDescription))
                self.error = error.localizedDescription
                Haptics.error()
            }
            if self.runGeneration == gen {
                busy = false
                busyStatus = nil
            }
        }
    }

    /// The phone step comes first even without app keys, so the App Review demo number always works;
    /// a real number then asks for keys if the build has none.
    func start() {
        #if DEBUG
        if let n = replayRestored {
            if n > 0 { restoredItems = n; step = .photos } else { step = .library }
            return
        }
        #endif
        busy = true
        Task {
            await AppModel.shared.waitForReset()
            busy = false
            switch storageKind {
            case .drive:
                if GoogleSignIn.isSignedIn { goToLibrary() } else { step = .google }
                return
            case .dropbox:
                if DropboxSignIn.isSignedIn { goToLibrary() } else { step = .google }
                return
            case .onedrive:
                if OneDriveSignIn.isSignedIn { goToLibrary() } else { step = .google }
                return
            case .s3, .webdav:
                goToLibrary()
                return
            case .telegram, .lelvoCloud:
                break
            }
            connect()
            if env.td.isReady { goToLibrary(); return }
            step = .phone
            if TDCredentials.load() != nil { env.td.start() }
        }
    }

    func saveCredentials() {
        guard let id = Int(apiId.trimmingCharacters(in: .whitespaces)), id > 0,
              apiHash.trimmingCharacters(in: .whitespaces).count == 32 else {
            error = "api_id is a number and api_hash is 32 characters. Copy both from my.telegram.org → API development tools."
            return
        }
        TDCredentials.save(apiId: id, apiHash: apiHash.trimmingCharacters(in: .whitespaces))
        error = nil
        busy = true
        // Restart rather than start: TDLib may already be running on built-in keys that Telegram refused.
        Task { await env.td.restart() }
        // If Telegram doesn't answer (wrong keys, no network), show a message instead of spinning forever.
        credentialsTimeout?.cancel()
        credentialsTimeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 25_000_000_000)
            guard let self, !Task.isCancelled, self.busy, self.step == .credentials else { return }
            self.busy = false
            self.error = "Telegram didn't respond. Check your internet connection and that api_id / api_hash are copied exactly from my.telegram.org, then try again."
        }
    }

    private var credentialsTimeout: Task<Void, Never>?

    var fullPhone: String { "+" + dialCode.filter(\.isNumber) + nationalNumber.filter(\.isNumber) }
    /// Valid when the number has the right length for the country (India: 10 digits).
    var phoneIsValid: Bool {
        !dialCode.filter(\.isNumber).isEmpty && Countries.lengths(forDialCode: dialCode).contains(nationalNumber.filter(\.isNumber).count)
    }

    /// The App Review number was entered: the code step checks the demo code instead of Telegram's.
    private var demoSignIn = false

    func submitPhone() {
        phone = fullPhone
        if DemoMode.matches(phone: fullPhone) {
            demoSignIn = true
            error = nil
            codeLength = DemoMode.code.count
            codeDelivery = .other
            codeResend = nil
            codeInfo = "Demo account: enter the code from the App Review notes."
            step = .code
            return
        }
        guard TDCredentials.load() != nil else { step = .credentials; return }
        let number = fullPhone
        let reset = pendingReset
        run {
            // Back from the other-device step restarts TDLib; the number goes once that is done.
            if let reset { await reset.value; self.pendingReset = nil }
            self.editingNumber = false
            do {
                try await self.env.td.submitPhone(number)
            } catch let error as TDServiceError where error.isUnexpectedAuthCall && !self.env.td.isReady {
                // Never when signed in: starting over logs out, and that session must only end when the user asks.
                // A previous sign-in attempt (or a code check still in flight) left TDLib past waitPhone: start sign-in over, then send it.
                AppLog.shared.warn("Onboarding: new number refused in the current sign-in state; starting sign-in again")
                await self.env.td.startSignInAgain()
                try await self.env.td.submitPhone(number)
            }
        }
    }

    /// Steps with a back button, like every sign-in flow people know.
    var canGoBack: Bool {
        if step == .library { return leaveSignIn != nil }
        if signInOnly, leaveSignIn == nil, [.credentials, .phone, .google].contains(step) { return false }
        return [.credentials, .phone, .code, .password, .otherDevice, .noAccount, .google, .unlock].contains(step)
    }

    /// Forgets this device's cloud sign-in (never revokes: other devices stay signed in, Q13) and asks again.
    func useDifferentGoogleAccount() {
        channelsTask?.cancel()
        channelsTask = nil
        loadingChannels = false
        switch storageKind {
        case .dropbox: DropboxSignIn.forget()
        case .onedrive: OneDriveSignIn.forget()
        default: GoogleSignIn.forget()
        }
        channels = []
        error = nil
        step = .google
    }

    /// Opens the selected cloud provider's system OAuth PKCE sheet (Google Drive, Dropbox, or OneDrive).
    func signInWithGoogle() {
        let kind = storageKind
        run {
            switch kind {
            case .dropbox:
                do { _ = try await DropboxSignIn.shared.signIn() } catch DropboxOAuth.SignInError.cancelled { return }
            case .onedrive:
                do { _ = try await OneDriveSignIn.shared.signIn() } catch OneDriveOAuth.SignInError.cancelled { return }
            default:
                do { _ = try await GoogleSignIn.shared.signIn() } catch GoogleOAuth.SignInError.cancelled { return }
            }
            self.goToLibrary()
        }
    }

    func back() {
        channelsTask?.cancel()
        channelsTask = nil
        loadingChannels = false
        error = nil
        info = nil
        #if DEBUG
        if codePreview { return }
        #endif
        switch step {
        // Back from the phone step always leaves sign-in. It used to return to the code step TDLib still held after
        // "Wrong number?", so Back alternated phone and code forever. editingNumber stays set: TDLib is still waiting
        // for a code, and submitPhone needs to know to restart sign-in for the next number.
        case .credentials, .phone, .google:
            if signInOnly { leaveSignIn?() } else { step = .welcome }
        case .code where demoSignIn:
            demoSignIn = false
            code = ""
            step = .phone
        case .code, .password: editNumber(keepNumber: true)
        case .noAccount: editNumber(keepNumber: false)
        case .otherDevice: useDifferentAccount(keepNumber: true, inBackground: true)
        case .unlock:
            env.library.forget()
            clearPassphraseDraft()
            goToLibrary()
        case .library:
            leaveSignIn?()
        default: break
        }
    }

    func submitCode() {
        let code = codeLength > 0 ? self.code.filter(\.isNumber) : self.code.trimmingCharacters(in: .whitespacesAndNewlines)
        if demoSignIn {
            guard code == DemoMode.code else {
                error = "That code isn't right. Check the code in the App Review notes."
                Haptics.error()
                return
            }
            DemoMode.enter(store: env.store)
            info = "Demo library: sample photos and videos, nothing is uploaded."
            step = .photos
            return
        }
        #if DEBUG
        if codePreview {
            self.code = ""
            info = "Preview only. Nothing was sent to Telegram."
            return
        }
        #endif
        run { try await self.env.td.submitCode(code) }
    }
    func resendCode() {
        code = ""
        #if DEBUG
        // Plays what Telegram does: the Telegram code falls back to SMS, SMS falls back to a call.
        if codePreview { showSampleCode(sms: true); return }
        #endif
        run { try await self.env.td.resendCode() }
    }
    func submitPassword() { run { try await self.env.td.submitPassword(self.password) } }

    func clearPassphraseDraft() {
        passphrase = ""
        passphraseConfirm = ""
        acknowledgedRisk = false
    }

    func goToLibrary() {
        clearPassphraseDraft()
        if let onAuthenticated {
            onAuthenticated()
            return
        }
        if env.library.isConfigured {
            step = env.library.isUnlocked ? .scanning : .unlock
            if step == .scanning { scan() }
            return
        }
        step = .library
        loadChannels()
    }

    /// Set when the channel search failed or found nothing, so the screen offers a retry before "Create".
    @Published var channelSearchDone = false

    func loadChannels() {
        channelsTask?.cancel()
        loadingChannels = true
        channelSearchDone = false
        busy = false
        let kind = storageKind
        channelsTask = Task {
            // Right after sign-in Telegram may still be syncing the chat list: retry before concluding there's no library.
            // Cloud storage providers (Drive, Dropbox, OneDrive, S3, WebDAV) return the authoritative list on the first call.
            let maxAttempts = (kind == .telegram) ? 3 : 1
            for attempt in 0..<maxAttempts {
                if Task.isCancelled { return }
                do {
                    let found: [LibraryService.ChannelChoice] = try await withDeadline(seconds: 20) {
                        switch kind {
                        case .drive: try await self.env.library.driveChoices()
                        case .dropbox, .onedrive, .s3, .webdav: try await self.env.library.cloudChoices(for: kind)
                        default: try await self.env.library.candidateChannels()
                        }
                    }
                    if Task.isCancelled { return }
                    channels = found
                    error = nil
                    if channels.contains(where: \.isLibrary) || attempt + 1 >= maxAttempts { break }
                } catch is DeadlineExceeded {
                    if Task.isCancelled { return }
                    self.error = "Checking your library took too long. Check your connection and try again."
                } catch {
                    if Task.isCancelled { return }
                    self.error = error.localizedDescription
                }
                if attempt + 1 < maxAttempts {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
            if Task.isCancelled { return }
            loadingChannels = false
            channelSearchDone = true
        }
    }

    var newPassphraseProblem: String? {
        PassphraseSetup.problem(passphrase: passphrase, confirm: passphraseConfirm, acknowledged: acknowledgedRisk)
    }

    func renameLibrary(_ channel: LibraryService.ChannelChoice, to title: String) {
        run {
            if let drive = channel.drive {
                try await self.env.library.rename(drive: drive, to: title)
                self.channels = try await self.env.library.driveChoices()
                return
            }
            if let cloud = channel.cloud {
                if cloud.kind == .dropbox, let p = AppEnvironment.shared.dropboxProvider(folderId: cloud.folderId) {
                    try await p.rename(to: LibraryNames.plain(title))
                } else if cloud.kind == .onedrive, let p = AppEnvironment.shared.onedriveProvider(folderId: cloud.folderId) {
                    try await p.rename(to: LibraryNames.plain(title))
                }
                self.channels = try await self.env.library.cloudChoices(for: cloud.kind)
                return
            }
            try await self.env.library.rename(chatId: channel.id, to: title)
            self.channels = try await self.env.library.candidateChannels()
        }
    }

    func createLibrary() {
        #if DEBUG
        if replayRestored != nil { step = .photos; return }
        #endif
        run {
            let name = self.newLibraryName.trimmingCharacters(in: .whitespacesAndNewlines)
            if self.storageKind == .drive {
                let made = try await self.env.library.createDriveLibrary(
                    title: name.isEmpty ? LibraryService.titleDefault : String(name.prefix(128)),
                    passphrase: self.passphrase
                ) { [weak self] stage in
                    self?.busyStatus = stage
                }
                Haptics.success()
                if let key = made.1 {
                    self.recoveryKeySavedToCloud = self.saveRecoveryToCloud && self.env.library.saveCloudRecoveryKey(key)
                    self.recoveryKey = key
                    self.step = .recoveryKey
                } else {
                    self.step = .photos
                }
                return
            }
            if self.storageKind == .dropbox || self.storageKind == .onedrive || self.storageKind == .s3 || self.storageKind == .webdav {
                let made = try await self.env.library.createCloudLibrary(
                    kind: self.storageKind,
                    title: name.isEmpty ? LibraryService.titleDefault : String(name.prefix(128)),
                    passphrase: self.passphrase
                ) { [weak self] stage in
                    self?.busyStatus = stage
                }
                Haptics.success()
                if let key = made.1 {
                    self.recoveryKeySavedToCloud = self.saveRecoveryToCloud && self.env.library.saveCloudRecoveryKey(key)
                    self.recoveryKey = key
                    self.step = .recoveryKey
                } else {
                    self.step = .photos
                }
                return
            }
            self.busyStatus = "Creating library…"
            let created = try await self.env.library.createLibrary(title: name.isEmpty ? LibraryService.titleDefault : String(name.prefix(128)),
                                                                   passphrase: self.passphrase)
            Haptics.success()
            if let key = created.recoveryKey {
                self.recoveryKeySavedToCloud = self.saveRecoveryToCloud && self.env.library.saveCloudRecoveryKey(key)
                self.recoveryKey = key
                self.step = .recoveryKey
            } else {
                self.step = .photos
            }
        }
    }

    func choose(_ channel: LibraryService.ChannelChoice) {
        clearPassphraseDraft()
        run {
            if let drive = channel.drive {
                // Drive libraries are always end-to-end encrypted: reuse discovery's verified header for instant open.
                _ = try await self.env.library.useExisting(drive: drive, cachedHeader: channel.cachedHeader)
                let env = self.env
                let key = LibraryLocation.drive(folderId: drive.folderId, libraryId: drive.libraryId).key
                let waiting = await Task.detached(priority: .userInitiated) { LibrarySnapshots.restoreChoices(libraryKey: key, store: env.store) }.value
                if waiting { TrashSync.shared.schedule(); MetaSync.shared.schedule() }
                self.step = .unlock
                return
            }
            if let cloud = channel.cloud {
                _ = try await self.env.library.useExisting(cloud: cloud)
                let env = self.env
                let key = cloud.location.key
                let waiting = await Task.detached(priority: .userInitiated) { LibrarySnapshots.restoreChoices(libraryKey: key, store: env.store) }.value
                if waiting { TrashSync.shared.schedule(); MetaSync.shared.schedule() }
                self.step = .unlock
                return
            }
            let header = try await self.env.library.useExisting(chatId: channel.id)
            // Signed in again after the session ended elsewhere: this library's choices were kept for this moment.
            let env = self.env
            let waiting = await Task.detached(priority: .userInitiated) { LibrarySnapshots.restoreChoices(chatId: channel.id, store: env.store) }.value
            if waiting { TrashSync.shared.schedule() }
            if header.encrypted { self.step = .unlock } else { self.step = .scanning; self.scan() }
        }
    }

    func unlock() {
        run {
            try await self.env.library.unlock(secret: self.passphrase)
            self.passphrase = ""
            self.step = .scanning
            self.scan()
        }
    }

    /// Selects a library and unlocks it immediately with a scanned pairing/recovery QR (one-step pairing from Welcome
    /// back or auto-switch on Unlock when the user tapped a sibling library in the same account).
    func chooseAndUnlock(_ channel: LibraryService.ChannelChoice, payload: RecoveryKey.QRPayload) {
        clearPassphraseDraft()
        error = nil
        run {
            if let drive = channel.drive {
                _ = try await self.env.library.useExisting(drive: drive, cachedHeader: channel.cachedHeader)
                let env = self.env
                let key = LibraryLocation.drive(folderId: drive.folderId, libraryId: drive.libraryId).key
                let waiting = await Task.detached(priority: .userInitiated) { LibrarySnapshots.restoreChoices(libraryKey: key, store: env.store) }.value
                if waiting { TrashSync.shared.schedule(); MetaSync.shared.schedule() }
            } else if let cloud = channel.cloud {
                _ = try await self.env.library.useExisting(cloud: cloud)
                let env = self.env
                let key = cloud.location.key
                let waiting = await Task.detached(priority: .userInitiated) { LibrarySnapshots.restoreChoices(libraryKey: key, store: env.store) }.value
                if waiting { TrashSync.shared.schedule(); MetaSync.shared.schedule() }
            } else {
                let header = try await self.env.library.useExisting(chatId: channel.id)
                let env = self.env
                let waiting = await Task.detached(priority: .userInitiated) { LibrarySnapshots.restoreChoices(chatId: channel.id, store: env.store) }.value
                if waiting { TrashSync.shared.schedule() }
                if !header.encrypted {
                    self.step = .scanning
                    self.scan()
                    return
                }
            }
            try await self.env.library.unlock(secret: payload.unlockSecret)
            if let recoveryKey = payload.recoveryKey, KeychainStore.isCloudBackupAvailable && !self.env.library.hasCloudRecoveryKey {
                _ = self.env.library.saveCloudRecoveryKey(recoveryKey)
            }
            Haptics.success()
            self.passphrase = ""
            self.step = .scanning
            self.scan()
        }
    }

    /// Finds the library in `channels` matching a scanned QR payload's `#shortId`, falling back to `fallback` when the
    /// QR carries no `#shortId`. Returns `nil` if the QR specifies a `#shortId` not present in this account.
    func matchingLibrary(for payload: RecoveryKey.QRPayload, fallback: LibraryService.ChannelChoice? = nil) -> LibraryService.ChannelChoice? {
        let libs = channels.filter(\.isLibrary)
        if let wanted = payload.shortId?.lowercased(), !wanted.isEmpty {
            return libs.first { $0.shortId.lowercased() == wanted }
        }
        return fallback ?? libs.first
    }

    /// Unlocks with a scanned pairing/recovery QR code and mirrors a recovery key to iCloud Keychain when available.
    func unlock(payload: RecoveryKey.QRPayload) {
        error = nil
        run {
            try await self.env.library.unlock(secret: payload.unlockSecret)
            if let recoveryKey = payload.recoveryKey, KeychainStore.isCloudBackupAvailable && !self.env.library.hasCloudRecoveryKey {
                _ = self.env.library.saveCloudRecoveryKey(recoveryKey)
            }
            Haptics.success()
            self.passphrase = ""
            self.step = .scanning
            self.scan()
        }
    }

    /// One-tap unlock using the opt-in iCloud Keychain recovery key, behind Face ID / Touch ID.
    func unlockWithCloudKeychain() {
        error = nil
        run {
            guard BiometricGate.canEvaluate else {
                throw CloudUnlockError.noPasscode
            }
            do {
                try await BiometricGate.unlock(reason: "Unlock your library with iCloud Keychain")
            } catch BiometricGate.Failure.cancelled {
                return
            }
            guard let key = self.env.library.cloudRecoveryKey() else {
                throw CloudUnlockError.missingKey
            }
            try await self.env.library.unlock(secret: key.text)
            Haptics.success()
            self.passphrase = ""
            self.step = .scanning
            self.scan()
        }
    }

    private enum CloudUnlockError: LocalizedError {
        case noPasscode, missingKey
        var errorDescription: String? {
            switch self {
            case .noPasscode: "Set a device passcode or biometric lock in Settings before using your iCloud Keychain recovery key."
            case .missingKey: "Couldn't read the recovery key from iCloud Keychain. Enter your passphrase or recovery key below."
            }
        }
    }

    func finishPassphraseReset() {
        passphrase = ""
        error = nil
        step = .scanning
        scan()
    }

    func scan() {
        scanned = env.library.pendingRestoreCount
        run(allowReentry: true) {
            let result = try await self.env.library.scanInitial { n in
                Task { @MainActor in self.scanned = n }
            }
            // Link the restored items to the photos already on this device before the grid shows, so those
            // photos never appear as "not backed up" (it otherwise waited for the next app activation).
            let env = self.env
            _ = await Task.detached(priority: .userInitiated) { env.engine.relinkRestoredItems() }.value
            self.restoringMore = result.continuingInBackground
            if result.continuingInBackground {
                self.info = "Found \(result.summary.messages.formatted())+ files so far. The rest of your library will finish restoring while you browse."
                self.restoredItems = max(result.summary.items, result.summary.messages)
            } else {
                self.info = result.summary.items == 0 ? "Your library is empty: a fresh start." : "Found \(result.summary.items.formatted()) \(result.summary.items == 1 ? "item" : "items") in your library."
                self.restoredItems = result.summary.items
            }
            self.step = .photos
        }
    }

    /// Sign out and log in with another phone number (keeps the API keys).
    /// [inBackground]: show the phone step at once and let TDLib restart behind it; [submitPhone] waits for it.
    func useDifferentAccount(keepNumber: Bool = false, inBackground: Bool = false) {
        channelsTask?.cancel()
        channelsTask = nil
        loadingChannels = false
        error = nil
        info = nil
        if !keepNumber { nationalNumber = "" }
        phone = ""
        code = ""
        password = ""
        channels = []
        env.library.forget()
        if inBackground { step = .phone } else { busy = true }
        let reset = Task {
            await env.td.switchAccount()
            if !inBackground { step = .phone; busy = false }
        }
        pendingReset = reset
    }

    /// Back from the code, password or new-account step: straight to the phone step, with no sign-out. TDLib takes a
    /// new number in those states (`setAuthenticationPhoneNumber`), the way Telegram's own apps go back. Signing out
    /// and restarting TDLib here took several seconds on the code screen.
    private func editNumber(keepNumber: Bool) {
        busy = false
        if !keepNumber { nationalNumber = "" }
        phone = ""
        code = ""
        password = ""
        editingNumber = true
        step = .phone
    }

    /// Set while the phone step is shown over a code or password state TDLib still holds, so that state doesn't pull
    /// the screen back before the new number is sent.
    private var editingNumber = false
    /// The newest sign-in state from TDLib, so Back from "Wrong number?" can return to it.
    private var lastAuth: TDService.AuthStep?
    private var pendingReset: Task<Void, Never>?

    func requestPhotos() {
        Task { photoStatus = await PhotoLibraryService.requestAuthorization() }
    }
}

struct OnboardingView: View {
    @StateObject private var m: OnboardingModel
    @EnvironmentObject private var app: AppModel
    @State private var showingForgotPassphrase = false
    @State private var showingQRScanner = false
    /// Opens on storage sign-in instead of the welcome pages ("Turn on backup", or a session that ended).
    var signInOnly = false
    /// Overrides `app.chosenStorage` when a specific provider must sign in (e.g. expired Telegram session).
    var forcedStorageKind: StorageKind?
    /// Back from the first sign-in step; nil hides that Back.
    var onLeave: (() -> Void)?
    /// When set, returns immediately after authentication succeeds without touching the primary library.
    var onAuthenticated: (() -> Void)?

    init(
        signInOnly: Bool = false,
        forcedStorageKind: StorageKind? = nil,
        onLeave: (() -> Void)? = nil,
        onAuthenticated: (() -> Void)? = nil
    ) {
        self.signInOnly = signInOnly
        self.forcedStorageKind = forcedStorageKind
        self.onLeave = onLeave
        self.onAuthenticated = onAuthenticated
        _m = StateObject(wrappedValue: OnboardingModel(deferConnect: signInOnly))
    }

    var body: some View {
        ZStack {
            Color.screenBackground.ignoresSafeArea()
            Group {
                switch m.step {
                case .welcome:
                    if signInOnly {
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .task {
                                m.storageKind = forcedStorageKind ?? app.chosenStorage
                                m.signInOnly = true
                                m.leaveSignIn = onLeave
                                m.onAuthenticated = onAuthenticated
                                m.start()
                            }
                    } else {
                        // No sign-in here (D-008): the app opens on this device's photos; storage comes later.
                        IntroView(page: $m.introPage, photoStatus: $m.photoStatus) { app.finishIntro() }
                    }
                case .credentials: credentials
                case .phone: PhoneScreen(m: m)
                case .code: CodeScreen(m: m)
                case .password: password
                case .otherDevice: otherDevice
                case .noAccount: noAccount
                case .google: GoogleSetupScreen(m: m)
                case .library: library
                case .unlock: unlock
                case .recoveryKey:
                    if let key = m.recoveryKey {
                        RecoveryKeyView(key: key, initiallySavedToCloud: m.recoveryKeySavedToCloud, doneTitle: "Continue") {
                            m.recoveryKey = nil
                            m.recoveryKeySavedToCloud = false
                            m.step = .photos
                        }
                    }
                case .scanning: scanning
                case .photos:
                    if !DemoMode.isActive, m.photoStatus == .authorized || m.photoStatus == .limited {
                        FirstBackupView(restored: m.restoredItems, restoringMore: m.restoringMore) { app.finishOnboarding() }
                    } else {
                        photos
                    }
                }
            }
            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                    removal: .move(edge: .leading).combined(with: .opacity)))
            // The intro sizes its own Mac window; sign-in steps need room for their fields.
            .macMinWindowSize(width: m.step == .welcome ? 0 : 820, height: m.step == .welcome ? 0 : 640)
        }
        .motion(.spring(duration: 0.45, bounce: 0.1), value: m.step)
        // The brand violet on the Mac too, not the system accent: first impressions look the same on both.
        .tint(Color.brandAccent)
        // Our fields draw their own rounded background and focus ring; no system bezel inside them.
        .textFieldStyle(.plain)
        .focusEffectDisabled()
        .macBorderlessButtons()
        .interactiveDismissDisabled(m.busy)
    }

    // MARK: - Steps

    private var credentials: some View {
        OnboardingPage(icon: "key.fill", title: "Connect to Telegram",
                       subtitle: "Telegram needs a free API key for apps like this one. It takes a minute and stays on this \(Device.name).",
                       m: m, button: .init(title: "Continue", enabled: !m.apiId.isEmpty && !m.apiHash.isEmpty) { m.saveCredentials() }) {
            VStack(alignment: .leading, spacing: 14) {
                numbered(1, "Open **my.telegram.org** and log in.")
                numbered(2, "Tap **API development tools** and create an app (any name, platform iOS).")
                numbered(3, "Paste **api_id** and **api_hash** below.")
                Link(destination: .literal("https://my.telegram.org/apps")) {
                    Label("Open my.telegram.org", systemImage: "safari").font(.subheadline.weight(.semibold))
                }
                OnboardingField(placeholder: "api_id", text: $m.apiId, keyboard: .numberPad)
                OnboardingField(placeholder: "api_hash", text: $m.apiHash, secure: true)
            }
        }
    }

    private var password: some View {
        OnboardingPage(icon: "lock.fill", title: "Two-step verification",
                       subtitle: "Your account is protected with an extra password.",
                       m: m, button: .init(title: "Continue", enabled: !m.password.isEmpty) { m.submitPassword() }) {
            VStack(alignment: .leading, spacing: 10) {
                OnboardingField(placeholder: "Password", text: $m.password, secure: true, content: .password, autofocus: true) {
                    if !m.password.isEmpty { m.submitPassword() }
                }
                if !m.passwordHint.isEmpty {
                    Text("Hint: \(m.passwordHint)").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var otherDevice: some View {
        OnboardingPage(icon: "iphone.and.arrow.forward", title: "Confirm on another device",
                       subtitle: "Open Telegram on a device where you're signed in and approve this login.", m: m) {
            Text(m.otherDeviceLink).font(.footnote.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    private var noAccount: some View {
        OnboardingPage(icon: "person.crop.circle.badge.questionmark", title: "No Telegram account",
                       subtitle: "\(m.phone) isn't registered on Telegram yet. Create an account in the Telegram app (it's free), then come back and sign in.",
                       m: m, button: .init(title: "Get Telegram", enabled: true) {
                           if let url = URL(string: "https://apps.apple.com/app/telegram-messenger/id686449807") { PlatformActions.open(url) }
                       }) {
            Button { m.back() } label: {
                Label("Use a different number", systemImage: "arrow.uturn.backward").font(.subheadline.weight(.semibold))
            }
        }
    }

    private var library: some View { LibraryScreen(m: m) }

    private var unlock: some View {
        let hasCloudKey = AppEnvironment.shared.library.hasCloudRecoveryKey
        let useCloudButton = hasCloudKey && m.passphrase.isEmpty
        return OnboardingPage(icon: "lock.shield.fill", title: "Unlock your library",
                       subtitle: hasCloudKey
                         ? "Your recovery key is saved in iCloud Keychain. Unlock with \(BiometricGate.biometryTitle), or enter your passphrase."
                         : "This library is end-to-end encrypted. Enter its passphrase, or reset it with your recovery key.",
                       m: m,
                       button: .init(
                           title: useCloudButton ? "Unlock with \(BiometricGate.biometryTitle)" : "Unlock",
                           enabled: useCloudButton || !m.passphrase.isEmpty,
                           busyTitle: "Unlocking your library…"
                       ) {
                           if useCloudButton { m.unlockWithCloudKeychain() } else { m.unlock() }
                       },
                       art: AnyView(LelvoLockMark(height: 48, tint: hasCloudKey ? DS.ColorToken.verified : DS.ColorToken.brand, badgeSymbol: hasCloudKey ? "checkmark" : "lock.fill"))) {
            VStack(alignment: .leading, spacing: 14) {
                if hasCloudKey {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.icloud.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DS.ColorToken.verified)
                        Text("Recovery key saved in iCloud Keychain")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(DS.ColorToken.verified.opacity(0.12), in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                            .strokeBorder(DS.ColorToken.verified.opacity(0.28), lineWidth: 0.75)
                    )
                }
                OnboardingField(placeholder: hasCloudKey ? "Or enter passphrase" : "Passphrase or recovery key", text: $m.passphrase, secure: true, content: .password, autofocus: !hasCloudKey) {
                    if !m.passphrase.isEmpty { m.unlock() }
                }
                HStack(spacing: 12) {
                    Button {
                        showingQRScanner = true
                    } label: {
                        Label("Scan recovery QR", systemImage: "qrcode.viewfinder")
                            .font(.footnote.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .disabled(m.busy)
                    Spacer(minLength: 8)
                    Button {
                        showingForgotPassphrase = true
                    } label: {
                        Label("Forgot passphrase?", systemImage: "key.horizontal")
                            .font(.footnote.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .disabled(m.busy)
                }
            }
        }
        .sheet(isPresented: $showingForgotPassphrase) {
            ResetPassphraseSheet {
                m.finishPassphraseReset()
            }
        }
        .sheet(isPresented: $showingQRScanner) {
            let currentShortId = AppEnvironment.shared.library.location?.shortId
            let libs = m.channels.filter(\.isLibrary)
            let allowedIds = Set(libs.map(\.shortId) + (currentShortId.map { [$0] } ?? []))
            ScanRecoveryQRSheet(
                expectedShortId: currentShortId,
                allowedShortIds: allowedIds,
                providerName: StorageWords(kind: m.storageKind).name
            ) { payload in
                if !payload.matchesLibrary(shortId: currentShortId),
                   let sibling = m.matchingLibrary(for: payload) {
                    ToastCenter.shared.show(.success, "Matched “\(sibling.title)”", detail: "Unlocking with your QR code.")
                    m.chooseAndUnlock(sibling, payload: payload)
                } else {
                    m.unlock(payload: payload)
                }
            }
        }
    }

    private var scanning: some View {
        VStack(spacing: 22) {
            Spacer()
            RestoringMark()
            Text("Restoring your library").font(.title2.bold())
            Text("\(m.scanned.formatted()) \(m.scanned == 1 ? "file" : "files") found").font(.title3.monospacedDigit()).foregroundStyle(.secondary)
                .contentTransition(.numericText(value: Double(m.scanned))).motion(Motion.standard, value: m.scanned)
            if let error = m.error { ErrorBanner(message: error).padding(.horizontal, 24) }
            Spacer()
            // A failed scan otherwise left this screen with no way on; the scan is read-only, so retrying is safe.
            if m.error != nil {
                PrimaryCapsuleButton(title: "Try again", enabled: true, busy: m.busy, busyTitle: nil) { m.scan() }
                    .padding(.horizontal, 24).padding(.vertical, 12)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var photos: some View {
        let status = m.photoStatus
        let decided = status != .notDetermined
        // App Review 5.1.1(iv): before the system Photos prompt the button says "Continue" and always leads to it.
        return OnboardingPage(icon: "photo.on.rectangle.angled", title: "Back up your photos",
                              subtitle: DemoMode.isActive
                                ? "\(m.info ?? "") Allowing access shows this \(Device.name)'s photos next to the samples; they stay on the \(Device.name)."
                                : m.info.map { "\($0) Allow Full Access so everything on this \(Device.name) is backed up too." }
                                    ?? "Allow Full Access so everything on this \(Device.name) is backed up.",
                              m: m, showsInfo: false,
                              button: decided ? .init(title: "Start using Lelvo", enabled: true) { app.finishOnboarding() }
                                              : .init(title: "Continue", enabled: true) { m.requestPhotos() }) {
            VStack(alignment: .leading, spacing: 12) {
                switch status {
                case .authorized: Label("Full access granted", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case .limited: Label("Limited access: only the photos you picked are backed up.", systemImage: "exclamationmark.circle.fill").foregroundStyle(.orange)
                case .denied, .restricted:
                    Label("No access. You can still browse your cloud library.", systemImage: "xmark.circle.fill").foregroundStyle(.red)
                    Button("Open Settings") { PlatformActions.openPhotoSettings() }
                default:
                    feature("checkmark.icloud.fill", "Originals, bit for bit", "Full-quality photos and videos, any size.")
                    feature("play.circle.fill", "Stream from the cloud", "Watch backed-up videos without downloading them.")
                    feature("arrow.triangle.2.circlepath", "Comes back anywhere", "Reinstall or switch phones and it's all still there.")
                }
            }
            .font(.subheadline)
        }
    }

    // MARK: - Pieces

    private func numbered(_ n: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(n)").font(.subheadline.bold()).frame(width: 26, height: 26).background(Color.accentColor.opacity(0.2), in: Circle())
            Text(text).font(.subheadline)
        }
    }

    private func feature(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title3).foregroundStyle(.tint).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

}

// MARK: - Google Drive (phase-3-drive.md, flow step 2)

/// Says what Lelvo will do in the chosen cloud before the provider's sign-in sheet opens.
private struct GoogleSetupScreen: View {
    @ObservedObject var m: OnboardingModel

    private var copy: OnboardingCopy.DriveSetup { OnboardingCopy.current.cloudSetup(for: m.storageKind) }
    private var providerReady: Bool {
        switch m.storageKind {
        case .dropbox: DropboxSignIn.oauth != nil
        case .onedrive: OneDriveSignIn.oauth != nil
        default: GoogleSignIn.oauth != nil
        }
    }
    private var iconName: String {
        switch m.storageKind {
        case .dropbox: "shippingbox.fill"
        case .onedrive: "icloud.fill"
        default: "folder.fill.badge.person.crop"
        }
    }
    private var busyLabel: String {
        switch m.storageKind {
        case .dropbox: "Waiting for Dropbox…"
        case .onedrive: "Waiting for Microsoft…"
        default: "Waiting for Google…"
        }
    }

    var body: some View {
        OnboardingPage(icon: iconName, title: copy.title, subtitle: copy.body, m: m,
                       button: .init(title: copy.button, enabled: providerReady, busyTitle: busyLabel) {
                           m.signInWithGoogle()
                       },
                       art: AnyView(StorageProviderIcon(kind: m.storageKind, size: 52))) {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(copy.points.enumerated()), id: \.offset) { i, point in
                    Label {
                        Text(point).font(.subheadline)
                    } icon: {
                        Image(systemName: ["lock.fill", "folder.fill", "externaldrive.fill.badge.icloud"][i % 3])
                            .foregroundStyle(Color.brandAccent)
                    }
                }
                Text(copy.footnote).font(.footnote).foregroundStyle(.secondary).padding(.top, 4)
            }
        }
    }
}

// MARK: - Library

/// One clear decision: restore the library we found, or create one. Everything else is a secondary link.
private struct LibraryScreen: View {
    @ObservedObject var m: OnboardingModel
    @ObservedObject private var plus = PlusStore.shared
    @State private var creating = false
    @State private var showPlusPaywall = false
    @State private var selectedId: Int64?
    @State private var renaming: LibraryService.ChannelChoice?
    @State private var renameText = ""
    @State private var editingName = false
    @State private var showCreateValidation = false
    @State private var showNewSheetValidation = false
    @State private var showingWelcomeQR = false

    private var libraries: [LibraryService.ChannelChoice] { m.channels.filter(\.isLibrary) }
    private var words: StorageWords { StorageWords(kind: m.storageKind) }
    private var place: String { words.yourPlace }

    var body: some View {
        Group {
            if m.loadingChannels && libraries.isEmpty {
                searching
            } else if m.error != nil && libraries.isEmpty {
                OnboardingPage(icon: "wifi.exclamationmark", title: "Couldn't check \(place)",
                               subtitle: "We need to look for an existing library before creating a new one.",
                               m: m, button: .init(title: "Try again", enabled: true) { m.loadChannels() }) {
                    secondaryLinks(showCreate: false)
                }
            } else if !libraries.isEmpty {
                let chosen = libraries.first { $0.id == selectedId } ?? libraries[0]
                OnboardingPage(icon: "checkmark.icloud.fill", title: "Welcome back",
                               subtitle: libraries.count == 1
                                 ? "We found your library in \(place). Restore it to see everything you've backed up."
                                 : "We found \(libraries.count) libraries in \(place). Choose the one to use on this \(Device.name).",
                               m: m, button: .init(title: "Restore “\(chosen.title)”", enabled: true, busyTitle: "Opening library…") { m.choose(chosen) },
                               art: AnyView(LelvoLockMark(height: 48))) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(libraries) { c in
                            LibraryCard(title: c.title, encrypted: c.encrypted, selected: c.id == chosen.id,
                                        shortId: libraries.count > 1 ? c.shortId : nil,
                                        createdAt: c.createdAt,
                                        modifiedAt: c.modifiedAt,
                                        hasSavedKey: c.hasCloudRecoveryKey,
                                        onRename: { renameText = c.title; renaming = c })
                                .onTapGesture { Haptics.selection(); selectedId = c.id }
                        }
                        secondaryLinks(showCreate: true, showScanQR: libraries.contains(where: \.encrypted))
                    }
                }
                .sheet(isPresented: $showingWelcomeQR) {
                    ScanRecoveryQRSheet(
                        allowedShortIds: Set(libraries.map(\.shortId)),
                        providerName: words.name
                    ) { payload in
                        if let matched = m.matchingLibrary(for: payload, fallback: chosen) {
                            m.chooseAndUnlock(matched, payload: payload)
                        } else if let scannedId = payload.shortId {
                            m.error = "No library #\(scannedId) was found in this \(words.name) account. Check that you signed into the same account."
                        }
                    }
                }
            } else {
                // First time: one library is made for you. Every new library is end-to-end encrypted.
                OnboardingPage(icon: "lock.shield.fill", title: "Your library",
                               subtitle: words.createLibraryDescription,
                               m: m, button: .init(title: "Create my library",
                                                   enabled: true,
                                                   busyTitle: "Creating encrypted library…") {
                                   let valid = m.newPassphraseProblem == nil && !m.newLibraryName.trimmingCharacters(in: .whitespaces).isEmpty
                                   guard valid else {
                                       withAnimation(Motion.tap) { showCreateValidation = true }
                                       Haptics.error()
                                       return
                                   }
                                   showCreateValidation = false
                                   m.createLibrary()
                               },
                               art: AnyView(LelvoLockMark(height: 44))) {
                    VStack(alignment: .leading, spacing: 14) {
                        nameRow
                        PassphraseSetup(account: "\(m.newLibraryName) (\(words.name))", passphrase: $m.passphrase, confirm: $m.passphraseConfirm, acknowledged: $m.acknowledgedRisk, showValidation: showCreateValidation, saveToCloud: $m.saveRecoveryToCloud)
                        secondaryLinks(showCreate: false, emphasizeWrongAccount: true)
                    }
                }
            }
        }
        .alert("Rename library", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Save") { if let c = renaming { m.renameLibrary(c, to: renameText) }; renaming = nil }
        } message: { Text("Only the name changes. Your photos stay where they are.") }
        .sheet(isPresented: $creating, onDismiss: {
            showNewSheetValidation = false
            if !m.busy && m.step == .library { m.clearPassphraseDraft() }
        }) {
            let nameMissing = showNewSheetValidation && m.newLibraryName.trimmingCharacters(in: .whitespaces).isEmpty
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Most people only need one library. Create a new, empty library only if you want a separate photo collection next to your current one.").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 6) {
                            OnboardingField(
                                placeholder: "Library name",
                                text: $m.newLibraryName,
                                validation: nameMissing ? .invalid : .neutral
                            )
                            if nameMissing {
                                Text("Enter a library name")
                                    .font(.footnote)
                                    .foregroundStyle(DS.ColorToken.destructive)
                                    .padding(.horizontal, 4)
                            }
                        }
                        PassphraseSetup(account: "\(m.newLibraryName) (\(words.name))", passphrase: $m.passphrase, confirm: $m.passphraseConfirm, acknowledged: $m.acknowledgedRisk, showValidation: showNewSheetValidation, saveToCloud: $m.saveRecoveryToCloud)
                    }
                    .padding(20)
                }
                .scrollDismissesKeyboard(.interactively)
                .safeAreaInset(edge: .bottom) {
                    PrimaryCapsuleButton(title: "Create library",
                                         enabled: true,
                                         busy: m.busy,
                                         busyTitle: "Locking your library…") {
                        let valid = m.newPassphraseProblem == nil && !m.newLibraryName.trimmingCharacters(in: .whitespaces).isEmpty
                        guard valid else {
                            withAnimation(Motion.tap) { showNewSheetValidation = true }
                            Haptics.error()
                            return
                        }
                        showNewSheetValidation = false
                        creating = false
                        m.createLibrary()
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background {
                        Color.screenBackground
                            .overlay(alignment: .top) {
                                LinearGradient(colors: [.clear, .screenBackground], startPoint: .top, endPoint: .bottom)
                                    .frame(height: 24).offset(y: -24)
                            }
                            .ignoresSafeArea(edges: .bottom)
                    }
                }
                #if os(iOS)
                .presentationBackground(Color.screenBackground)
                #endif
                .navigationTitle("New library")
                .inlineNavigationTitle()
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { creating = false } } }
            }
            #if os(iOS)
            .presentationDetents([.large])
            #else
            .macSheetSize(width: 480, height: 560)
            #endif
        }
        .sheet(isPresented: $showPlusPaywall) { PlusPaywallView(context: .multipleLibraries) }
    }

    /// The name is filled in for you; renaming is one tap away and can be done later too.
    @ViewBuilder private var nameRow: some View {
        if editingName {
            OnboardingField(placeholder: "Library name", text: $m.newLibraryName, autofocus: true) { editingName = false }
        } else {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Name").font(.caption).foregroundStyle(.secondary)
                    Text(m.newLibraryName).font(.body.weight(.semibold))
                }
                Spacer()
                Button("Rename") { editingName = true }.font(.subheadline.weight(.semibold))
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text("You can rename it any time in Settings.").font(.footnote).foregroundStyle(.secondary).padding(.top, -10)
        }
    }

    private var searching: some View {
        VStack(spacing: 18) {
            Spacer()
            ProgressView().controlSize(.large)
            Text("Looking for your library…").font(.title3.weight(.semibold))
            Text(words.checkingPlace).foregroundStyle(.secondary)
            Spacer()
            VStack(spacing: 12) {
                secondaryLinks(showCreate: false)
                if let leave = m.leaveSignIn {
                    Button("Cancel", action: leave)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func secondaryLinks(showCreate: Bool, showScanQR: Bool = false, emphasizeWrongAccount: Bool = false) -> some View {
        let needsPlusToCreate = PlusStore.offered && PlusReleaseFlags.multipleLibraries &&
            !MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount: libraries.count, isPlus: plus.isPlus)
        let allHaveCloudKey = !libraries.isEmpty && libraries.allSatisfy(\.hasCloudRecoveryKey)
        VStack(alignment: .leading, spacing: 14) {
            if showScanQR {
                Button {
                    showingWelcomeQR = true
                } label: {
                    Label("Scan QR from another device", systemImage: "qrcode.viewfinder")
                }
                .foregroundStyle(allHaveCloudKey ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
            }
            if showCreate {
                Button {
                    if needsPlusToCreate {
                        showPlusPaywall = true
                    } else {
                        creating = true
                    }
                } label: {
                    HStack(spacing: 8) {
                        Label("Start a new library instead", systemImage: "plus.circle")
                        if needsPlusToCreate { PlusBadge() }
                    }
                }
                .foregroundStyle(.secondary)
            }
            // Straight to the phone step; sign-out runs behind it and submitPhone waits for it. Waiting here kept the
            // library screen and its busy button up for the whole sign-out.
            if m.storageKind == .drive || m.storageKind == .dropbox || m.storageKind == .onedrive {
                let accountName: String = switch m.storageKind {
                case .dropbox: "Dropbox"
                case .onedrive: "Microsoft"
                default: "Google"
                }
                let accountLabel = emphasizeWrongAccount
                    ? "Already have a library? Try another \(accountName) account"
                    : "Use a different \(accountName) account"
                Button { m.useDifferentGoogleAccount() } label: { Label(accountLabel, systemImage: "person.crop.circle") }
                    .foregroundStyle(emphasizeWrongAccount ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            } else if m.storageKind == .telegram {
                let accountLabel = emphasizeWrongAccount
                    ? "Already have a library? Try another Telegram account"
                    : "Use a different Telegram account"
                Button { m.useDifferentAccount(inBackground: true) } label: { Label(accountLabel, systemImage: "person.crop.circle") }
                    .foregroundStyle(emphasizeWrongAccount ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            }
        }
        .font(.subheadline.weight(.medium))
        .disabled(m.busy)
        .padding(.top, 4)
    }
}

/// A library as a selectable card: crisp Apple-native surface, single-line metadata that never wraps awkwardly,
/// subtle hairline, clean rename action and checkmark.
struct LibraryCard: View {
    let title: String
    let encrypted: Bool
    var selected = false
    var badge: String? = nil
    var shortId: String? = nil
    var createdAt: Date? = nil
    var modifiedAt: Date? = nil
    var hasSavedKey = false
    /// When true, renders as a native `Form` row so the surrounding grouped section provides the container and corners
    /// without double-card clipping.
    var embeddedInForm = false
    var onRename: (() -> Void)? = nil

    private var subtitleText: String {
        var parts: [String] = []
        if let badge {
            parts.append(badge.capitalized)
        }
        if !encrypted {
            parts.append("Standard · private channel")
        } else {
            let createdLabel = createdAt.map { $0.formatted(.dateTime.month(.abbreviated).year()) }
            let updatedLabel = modifiedAt.map { $0.formatted(.dateTime.month(.abbreviated).year()) }
            let datePart: String? = if let updatedLabel, updatedLabel != createdLabel {
                "Updated \(updatedLabel)"
            } else if let createdLabel {
                createdLabel
            } else {
                nil
            }
            if badge == nil && shortId == nil { parts.append("Encrypted") }
            if let datePart { parts.append(datePart) }
            if let shortId { parts.append("#\(shortId)") }
        }
        return parts.isEmpty ? "End-to-end encrypted" : parts.joined(separator: " · ")
    }

    var body: some View {
        let row = HStack(spacing: 14) {
            Image(systemName: encrypted ? "lock.shield.fill" : "photo.stack.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(selected ? DS.ColorToken.brand : (encrypted ? .primary : .secondary))
                .frame(width: 42, height: 42)
                .background(selected ? DS.ColorToken.brandSoft : Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(subtitleText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if hasSavedKey {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.icloud.fill")
                            .font(.caption2.weight(.semibold))
                        Text("Key in iCloud")
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(DS.ColorToken.verified)
                    .padding(.top, 1)
                }
            }
            Spacer(minLength: 4)
            if selected, let onRename {
                Button(action: onRename) {
                    Image(systemName: "pencil").font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .background(Color.primary.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Rename \(title)")
            }
            if selected {
                Image(systemName: "checkmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DS.ColorToken.brand)
                    .padding(.leading, 2)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(selected ? .isSelected : [])

        if embeddedInForm {
            row.padding(.vertical, 4)
        } else {
            row
                .padding(.horizontal, 14)
                .padding(.vertical, 13)
                .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                        .strokeBorder(selected ? Color.primary.opacity(0.32) : DS.ColorToken.hairline, lineWidth: selected ? 1 : 0.75)
                )
        }
    }
}

/// The passphrase for a new library (onboarding and Settings). Every new library is end-to-end encrypted. Standard
/// libraries made before that still open and back up as they always did, but can't be created any more.
struct PassphraseSetup: View {
    /// The library's name, given to the Passwords app as the account the passphrase belongs to.
    let account: String
    @Binding var passphrase: String
    @Binding var confirm: String
    @Binding var acknowledged: Bool
    var showValidation = false
    /// When provided on platforms that support iCloud Keychain sync, keeps automatic recovery backup ON by default.
    var saveToCloud: Binding<Bool>? = nil

    /// Why the passphrase isn't ready yet (nil = ready).
    static func problem(passphrase: String, confirm: String, acknowledged: Bool) -> String? {
        PassphraseValidation.evaluate(passphrase: passphrase, confirm: confirm).problem(acknowledged: acknowledged)
    }

    private var cloudBackupEnabled: Bool {
        KeychainStore.isCloudBackupAvailable && (saveToCloud?.wrappedValue == true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PassphraseFields(account: account, passphrase: $passphrase, confirm: $confirm, showValidation: showValidation)
            warning
        }
    }

    private var cloudBackupOptedOut: Bool {
        KeychainStore.isCloudBackupAvailable && (saveToCloud?.wrappedValue == false)
    }

    private var ackMissing: Bool { showValidation && !acknowledged }

    /// Single unified Apple grouped card: iCloud Keychain recovery toggle (when available), red opt-out warning when
    /// turned off, safety note, and confirmation.
    private var warning: some View {
        let cardBorder: Color = if ackMissing {
            DS.ColorToken.destructive.opacity(0.85)
        } else if cloudBackupOptedOut {
            DS.ColorToken.destructive.opacity(0.45)
        } else {
            DS.ColorToken.hairline
        }
        return VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                if let saveToCloud, KeychainStore.isCloudBackupAvailable {
                    let on = saveToCloud.wrappedValue
                    Toggle(isOn: saveToCloud.animation(Motion.tap)) {
                        HStack(spacing: 10) {
                            Image(systemName: on ? "checkmark.icloud.fill" : "exclamationmark.icloud.fill")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(on ? DS.ColorToken.verified : DS.ColorToken.destructive)
                                .contentTransition(.symbolEffect(.replace))
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Back up key to iCloud Keychain")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(on ? "Encrypted by Apple · one-tap recovery" : "Off · manual recovery key only")
                                    .font(.caption)
                                    .foregroundStyle(on ? AnyShapeStyle(.secondary) : AnyShapeStyle(DS.ColorToken.destructive))
                            }
                            Spacer(minLength: 8)
                        }
                    }
                    .toggleStyle(.switch)
                    .tint(DS.ColorToken.verified)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)

                    if !on {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(DS.ColorToken.destructive)
                                .padding(.top, 2)
                            Text("Without automatic backup, if you forget your passphrase and lose your recovery key, your photos are gone permanently. Lelvo never sees your photos — this only keeps a locked copy of your key in Apple's iCloud Keychain.")
                                .font(.caption)
                                .foregroundStyle(DS.ColorToken.destructive)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(DS.ColorToken.destructive.opacity(0.09))
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    Divider().padding(.leading, 14)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Only you can unlock your photos")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(cloudBackupEnabled
                         ? "Your passphrase opens your library on every device, and your recovery key backs up to iCloud Keychain. **Lose both, and your photos are gone for good** — neither Lelvo nor \(StorageWords.current.name) can reset them."
                         : "Your passphrase opens your library on every device, and next you'll get a recovery key if you ever forget it. **Lose both, and your photos are gone for good** — neither Lelvo nor \(StorageWords.current.name) can reset them.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)

                Divider().padding(.leading, 14)

                Button {
                    Haptics.selection()
                    withAnimation(.easeOut(duration: 0.16)) { acknowledged.toggle() }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: acknowledged ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 21))
                            .foregroundStyle(acknowledged ? DS.ColorToken.brand : (ackMissing ? DS.ColorToken.destructive : Color.secondary.opacity(0.5)))
                            .contentTransition(.symbolEffect(.replace))
                        Text("I understand. I'll keep both safe.")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 13)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(acknowledged ? .isSelected : [])
            }
            .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                    .strokeBorder(cardBorder, lineWidth: ackMissing ? 1.25 : 0.75)
            )
            .animation(Motion.tap, value: cloudBackupOptedOut)

            if ackMissing {
                Text("Confirm you've read this before continuing")
                    .font(.footnote)
                    .foregroundStyle(DS.ColorToken.destructive)
                    .padding(.horizontal, 4)
            }
        }
    }
}

/// An icon with a primary-colour title, for the warnings people must read.
struct WarningTitleStyle: LabelStyle {
    var tint: Color = .orange
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.foregroundStyle(tint)
            configuration.title.foregroundStyle(.primary)
        }
    }
}

// MARK: - Shared page layout

/// Every step: back button, icon, big title, subtitle, content, and one primary button above the keyboard.
private struct OnboardingPage<Content: View>: View {
    struct PrimaryButton {
        let title: String
        let enabled: Bool
        var busyTitle: String? = nil
        let run: () -> Void
    }

    let icon: String
    let title: String
    let subtitle: String
    @ObservedObject var m: OnboardingModel
    var showsInfo = true
    var button: PrimaryButton? = nil
    /// Shown instead of the icon tile, for a step that needs a picture (the code screen's chat card).
    var art: AnyView? = nil
    /// Replaces `subtitle` when a few words need to stand out in white.
    var richSubtitle: AttributedString? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if m.canGoBack {
                    Button { m.back() } label: {
                        Image(systemName: "chevron.left").font(.body.weight(.semibold))
                            .frame(width: 40, height: 40).background(Color.primary.opacity(0.1), in: Circle())
                    }
                    .foregroundStyle(.primary)
                    .disabled(m.busy)
                    .opacity(m.busy ? 0.35 : 1)
                    .accessibilityLabel("Back")
                }
                Spacer()
            }
            .frame(height: 44)
            .padding(.horizontal, 20)
            .background(Color.screenBackground)
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [.screenBackground, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 18)
                    .offset(y: 18)
                    .allowsHitTesting(false)
            }
            .zIndex(1)

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 10) {
                        if let art {
                            art.padding(.bottom, 4)
                        } else {
                            Image(systemName: icon)
                                .font(.system(size: 36, weight: .medium))
                                .foregroundStyle(.tint)
                                .symbolRenderingMode(.hierarchical)
                                .padding(.bottom, 2)
                                .accessibilityHidden(true)
                        }
                        Text(title)
                            .font(.system(size: 28, weight: .bold))
                            .tracking(-0.3)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(richSubtitle ?? AttributedString(subtitle))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    content
                    if let error = m.error { ErrorBanner(message: error) }
                    if showsInfo, let info = m.info { Label(info, systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary) }
                }
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 40)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .safeAreaInset(edge: .bottom) {
            if let button {
                VStack(spacing: 8) {
                    PrimaryCapsuleButton(title: button.title, enabled: button.enabled, busy: m.busy, busyTitle: m.busyStatus ?? button.busyTitle, action: button.run)
                    if m.busy, m.busyStatus != nil {
                        Text("Keep Lelvo open — this only takes a few seconds.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: m.busyStatus)
                .padding(.horizontal, 24).padding(.vertical, 12)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
                // Solid behind the button so fields scrolling under it never show through.
                .background {
                    Color.screenBackground
                        .overlay(alignment: .top) {
                            LinearGradient(colors: [.clear, .screenBackground], startPoint: .top, endPoint: .bottom)
                                .frame(height: 28).offset(y: -28)
                        }
                        .ignoresSafeArea(edges: .bottom)
                }
            }
        }
    }
}

/// Primary action button in Lelvo's brand violet (matching the Plus paywall), with crisp white text.
struct PrimaryCapsuleButton: View {
    let title: String
    var enabled = true
    var busy = false
    /// Said next to the spinner, for waits of a few seconds, so they don't look stuck.
    var busyTitle: String? = nil
    let action: () -> Void

    var body: some View {
        Button {
            action()
        } label: {
            ZStack {
                Text(title).opacity(busy ? 0 : 1)
                if busy {
                    HStack(spacing: 10) {
                        ProgressView().tint(.white)
                        if let busyTitle {
                            Text(busyTitle)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                    }
                    .foregroundStyle(.white)
                }
            }
            .font(.headline.weight(.semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(enabled || busy ? Color.white : Color.primary.opacity(0.4))
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: 520)
            .frame(minHeight: 50)
            // Solid when disabled too: a see-through button shows whatever scrolls under it.
            .background(
                enabled || busy ? DS.ColorToken.brandFill : Color.primary.opacity(0.12),
                in: Capsule()
            )
            .contentShape(Capsule())
        }
        .buttonStyle(PressScaleStyle())
        .disabled(!enabled || busy)
        .frame(maxWidth: .infinity)
    }
}

struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(duration: 0.2), value: configuration.isPressed)
    }
}

enum FieldValidation: Equatable {
    case neutral
    case valid
    case invalid
}

/// Passphrase + confirmation fields with live strength, red/green inline validation, and clipped iOS Passwords AutoFill.
struct PassphraseFields: View {
    let account: String
    var passphrasePlaceholder = "Passphrase"
    var confirmPlaceholder = "Confirm passphrase"
    var customError: String? = nil
    @Binding var passphrase: String
    @Binding var confirm: String
    var showValidation = false

    @State private var passphraseEdited = false
    @State private var confirmEdited = false

    private var state: PassphraseValidation {
        PassphraseValidation.evaluate(passphrase: passphrase, confirm: confirm)
    }

    private var showPassphraseError: Bool {
        if customError != nil { return true }
        if state.hasEdgeWhitespace { return true }
        if showValidation && !state.meetsLength { return true }
        return !state.isEmpty && !state.meetsLength && (passphraseEdited || !state.isConfirmEmpty)
    }

    private var passphraseValidation: FieldValidation {
        if showPassphraseError { return .invalid }
        if state.isPassphraseValid { return .valid }
        return .neutral
    }

    private var showConfirmError: Bool {
        if state.matches { return false }
        if showValidation { return true }
        guard !state.isConfirmEmpty else { return false }
        return state.confirmDiverges || confirmEdited
    }

    private var confirmValidation: FieldValidation {
        if state.matches && customError == nil { return .valid }
        if showConfirmError { return .invalid }
        return .neutral
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            OnboardingField(
                placeholder: passphrasePlaceholder,
                text: $passphrase,
                secure: true,
                content: .newPassword,
                validation: passphraseValidation,
                onFocusChange: { isFocused in
                    if !isFocused && !passphrase.isEmpty { passphraseEdited = true }
                }
            )
            .background {
                // iOS offers to save a password in the Passwords app only with a user name next to it. Clipped so the
                // account text never bleeds into the passphrase field on dark backgrounds.
                TextField("Library", text: .constant(account))
                    .textContentType(.username)
                    .frame(width: 1, height: 1)
                    .clipped()
                    .opacity(0.001)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            if !state.isEmpty {
                strengthBar
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            VStack(alignment: .leading, spacing: 5) {
                requirementRow(
                    text: "At least \(PassphraseValidation.minimumLength) characters",
                    met: state.meetsLength,
                    failed: showPassphraseError && !state.meetsLength
                )
                if state.hasEdgeWhitespace {
                    requirementRow(text: "Remove spaces at the start or end", met: false, failed: true)
                }
                if let customError {
                    requirementRow(text: customError, met: false, failed: true)
                }
            }
            .padding(.horizontal, 4)

            OnboardingField(
                placeholder: confirmPlaceholder,
                text: $confirm,
                secure: true,
                content: .newPassword,
                validation: confirmValidation,
                onFocusChange: { isFocused in
                    if !isFocused && !confirm.isEmpty { confirmEdited = true }
                }
            )

            if state.matches && customError == nil {
                requirementRow(text: "Passphrases match", met: true, failed: false)
                    .padding(.horizontal, 4)
            } else if showConfirmError {
                requirementRow(text: state.isConfirmEmpty ? "Confirm your passphrase" : "Passphrases don't match", met: false, failed: true)
                    .padding(.horizontal, 4)
            }
        }
        .animation(Motion.tap, value: passphraseValidation)
        .animation(Motion.tap, value: confirmValidation)
        .animation(Motion.tap, value: state.strength)
        .animation(Motion.tap, value: state.hasEdgeWhitespace)
    }

    private var strengthColor: Color {
        switch state.strength {
        case .tooShort: .red
        case .fair: .orange
        case .good: .yellow
        case .strong: DS.ColorToken.verified
        }
    }

    private var filledSegments: Int {
        switch state.strength {
        case .tooShort: 1
        case .fair: 1
        case .good: 2
        case .strong: 3
        }
    }

    private var strengthBar: some View {
        HStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { index in
                Capsule()
                    .fill(index < filledSegments ? strengthColor : Color.primary.opacity(0.12))
                    .frame(height: 4)
            }
            Text(state.strength.label)
                .font(.caption.weight(.medium))
                .foregroundStyle(strengthColor)
                .frame(minWidth: 56, alignment: .trailing)
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Passphrase strength: \(state.strength.label)")
    }

    private func requirementRow(text: String, met: Bool, failed: Bool) -> some View {
        let icon = met ? "checkmark.circle.fill" : (failed ? "xmark.circle.fill" : "circle")
        let color: Color = met ? DS.ColorToken.verified : (failed ? .red : .secondary)
        return HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(color)
            Text(text)
                .font(.footnote)
                .foregroundStyle(met || failed ? color : .secondary)
        }
    }
}

struct OnboardingField: View {
    let placeholder: String
    @Binding var text: String
    var keyboard: PlatformKeyboard = .default
    var secure = false
    var content: UITextContentType? = nil
    var autofocus = false
    var validation: FieldValidation = .neutral
    var onSubmit: () -> Void = {}
    var onFocusChange: ((Bool) -> Void)? = nil
    @State private var revealed = false
    @FocusState private var focused: Bool

    /// UI tests can't type into a field the system offers to fill with a strong password, so `-QAPlainFields` turns
    /// the content type off (test plan 1.4, OPEN_ISSUES I7).
    private var contentType: UITextContentType? {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-QAPlainFields") { return nil }
        #endif
        return content
    }

    private var borderColor: Color {
        switch validation {
        case .invalid: .red.opacity(0.85)
        case .valid, .neutral: focused ? Color.primary.opacity(0.35) : Color.primary.opacity(0.12)
        }
    }

    private var borderWidth: CGFloat {
        (validation == .invalid || focused) ? 1.25 : 0.75
    }

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if secure && !revealed {
                    SecureField("", text: $text, prompt: Text(placeholder).foregroundStyle(Color.primary.opacity(0.45)))
                } else {
                    TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Color.primary.opacity(0.45)))
                        .platformKeyboard(keyboard)
                }
            }
            .foregroundStyle(.primary)
            .textContentType(contentType)
            .textFieldStyle(.plain)
            .focusEffectDisabled()
            .autocorrectionDisabled()
            .noAutocapitalization()
            .focused($focused)
            .onSubmit(onSubmit)
            .accessibilityLabel(placeholder)
            if !text.isEmpty && !secure {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear")
            }
            if validation == .invalid {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
            }
            if secure {
                Button { revealed.toggle() } label: { Image(systemName: revealed ? "eye.slash" : "eye").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(revealed ? "Hide" : "Show")
            }
        }
        .font(.body)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(minHeight: 50)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(borderColor, lineWidth: borderWidth))
        .onChange(of: focused) { _, newValue in onFocusChange?(newValue) }
        .task {
            guard autofocus else { return }
            try? await Task.sleep(nanoseconds: 150_000_000)
            if !Task.isCancelled { focused = true }
        }
    }
}

// MARK: - Phone

private struct PhoneScreen: View {
    @ObservedObject var m: OnboardingModel
    @FocusState private var numberFocused: Bool
    @State private var pickingCountry = false
    /// Scales with Dynamic Type so "+91" never truncates to "+…" at Accessibility sizes (I16).
    @ScaledMetric(relativeTo: .title3) private var dialCodeWidth: CGFloat = 52

    private var country: Countries.Country? { Countries.byDialCode(m.dialCode) }

    var body: some View {
        OnboardingPage(icon: "phone.fill", title: "Your phone number",
                       subtitle: "Use the number of your Telegram account. It goes only to Telegram, which sends a code to your Telegram app.",
                       m: m, button: .init(title: "Continue", enabled: m.phoneIsValid) { m.submitPhone() }) {
            VStack(spacing: 0) {
                Button { pickingCountry = true } label: {
                    HStack {
                        Text(country.map { "\($0.flag)  \($0.name)" } ?? "Choose a country").foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down").font(.footnote).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12).frame(minHeight: 54)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Divider().overlay(Color.primary.opacity(0.1))
                HStack(spacing: 0) {
                    HStack(spacing: 2) {
                        Text("+").foregroundStyle(.secondary)
                        TextField("", text: $m.dialCode)
                            .platformKeyboard(.numberPad)
                            .frame(width: min(dialCodeWidth, 110))
                            .accessibilityLabel("Country code")
                            .onChange(of: m.dialCode) { _, v in
                                let digits = String(v.filter(\.isNumber).prefix(4))
                                if digits != v { m.dialCode = digits }
                            }
                    }
                    .padding(.horizontal, 16)
                    Divider().frame(height: 30).overlay(Color.primary.opacity(0.15))
                    TextField("Phone number", text: $m.nationalNumber)
                        .platformKeyboard(.numberPad)
                        .textContentType(.telephoneNumber)
                        .focused($numberFocused)
                        .padding(.horizontal, 16)
                        .onChange(of: m.nationalNumber) { _, v in
                            // Autofill and keyboard chips give the number in many shapes: split it.
                            let s = PhoneInput.split(v, dialCode: m.dialCode,
                                                     match: { Countries.match(prefixOf: $0)?.dialCode },
                                                     lengths: Countries.lengths(forDialCode:))
                            if s.dialCode != m.dialCode { m.dialCode = s.dialCode }
                            if s.national != v { m.nationalNumber = s.national }
                        }
                }
                .font(.title3.monospacedDigit())
                .padding(.vertical, 10)
                .frame(minHeight: 58)
            }
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .onAppear { numberFocused = true }
        .sheet(isPresented: $pickingCountry) {
            CountryPicker { c in m.dialCode = c.dialCode; numberFocused = true }
        }
    }
}

private struct CountryPicker: View {
    let pick: (Countries.Country) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List(Countries.all.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.dialCode.hasPrefix(query.filter(\.isNumber)) && !query.filter(\.isNumber).isEmpty }) { c in
                Button {
                    pick(c)
                    dismiss()
                } label: {
                    HStack {
                        Text(c.flag)
                        Text(c.name).foregroundStyle(.primary)
                        Spacer()
                        Text("+\(c.dialCode)").foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
            .platformSearchable(text: $query, prompt: "Country or code")
            .navigationTitle("Country")
            .inlineNavigationTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

// MARK: - Code

private struct CodeScreen: View {
    @ObservedObject var m: OnboardingModel
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focused: Bool
    @State private var shake = 0
    @State private var showTelegramSheet = false
    @State private var sheetShownForTelegram = false
    @State private var openedTelegram = false
    @State private var telegramSheetHeight: CGFloat = 376
    /// Digits Telegram sent; 0 when the code is a word or phrase (typed into a plain field instead of boxes).
    private var length: Int { m.codeLength }

    @State private var telegramMissing = false

    private var title: String {
        switch m.codeDelivery {
        case .telegram: "Check Telegram"
        case .sms: "Check your messages"
        case .other: "Enter the code"
        }
    }

    private var subtitle: String { m.codeInfo.isEmpty ? "We sent a code to your Telegram app." : m.codeInfo }

    /// The words people scan for (where to look) in white, the rest secondary.
    private var richSubtitle: AttributedString? {
        func bold(_ s: String) -> AttributedString { var a = AttributedString(s); a.foregroundColor = .primary; return a }
        switch m.codeDelivery {
        case .telegram:
            return AttributedString("It's in a chat from ") + bold("Telegram") + AttributedString(" in the Telegram app, ")
                + bold("not in your SMS") + AttributedString(".")
        case .sms:
            #if os(iOS)
            let tail = " Tap it above the keyboard to fill it in."
            #else
            let tail = ""
            #endif
            return AttributedString("We sent it by SMS to ") + bold(m.phone) + AttributedString("." + tail)
        case .other: return nil
        }
    }

    var body: some View {
        OnboardingPage(icon: "message.fill", title: title, subtitle: subtitle,
                       m: m, button: .init(title: "Continue", enabled: length > 0 ? m.code.count >= length : !m.code.trimmingCharacters(in: .whitespaces).isEmpty) { m.submitCode() },
                       art: m.codeDelivery == .sms
                           ? AnyView(CodeSentCard(delivery: .sms).id(m.codeDelivery))
                           : (m.codeDelivery == .telegram ? AnyView(TelegramCodeBadge(baseSize: 48).frame(maxWidth: .infinity, alignment: .leading)) : nil),
                       richSubtitle: richSubtitle) {
            VStack(alignment: .leading, spacing: 18) {
                if length > 0 { digitBoxes } else {
                    OnboardingField(placeholder: "Code", text: $m.code, autofocus: m.codeDelivery != .telegram) {
                        if !m.code.isEmpty { m.submitCode() }
                    }
                }
                if m.codeDelivery == .telegram {
                    Button {
                        openedTelegram = true
                        openTelegram()
                    } label: {
                        Label("Open Telegram", systemImage: "paperplane.fill")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(DS.ColorToken.brand)
                    }
                    .buttonStyle(.plain)
                }
                if m.codeDelivery == .telegram && telegramMissing {
                    Text("Telegram isn't on this \(Device.name). Open it on the phone or computer where you use it.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let resend = m.codeResend { resendButton(resend) }
                Button {
                    m.back()
                } label: {
                    Text("Wrong number? ").foregroundStyle(.secondary) + Text(m.phone).foregroundStyle(.tint)
                }
                .font(.subheadline)
            }
        }
        // For Telegram codes, present the opening sheet first so the code box stays unfocused while the notification
        // arrives (found on device: an already-focused field ignores iOS's "From Telegram 12345" autofill tap).
        // Dismissing the sheet or returning from Telegram focuses the box cleanly.
        .onAppear {
            if m.codeDelivery == .telegram {
                if !sheetShownForTelegram && m.code.isEmpty {
                    sheetShownForTelegram = true
                    showTelegramSheet = true
                }
            } else {
                focused = true
            }
        }
        .onChange(of: m.codeDelivery) { _, delivery in
            if delivery == .telegram {
                if !sheetShownForTelegram && m.code.isEmpty {
                    sheetShownForTelegram = true
                    showTelegramSheet = true
                }
            } else {
                showTelegramSheet = false
                focused = true
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && openedTelegram && m.code.isEmpty {
                openedTelegram = false
                focused = true
            }
        }
        .sheet(isPresented: $showTelegramSheet, onDismiss: {
            if !openedTelegram && m.code.isEmpty {
                focused = true
            }
        }) {
            TelegramCodeSheet(
                phone: m.phone,
                onOpenTelegram: {
                    openedTelegram = true
                    showTelegramSheet = false
                    openTelegram()
                },
                onTypeCode: {
                    openedTelegram = false
                    showTelegramSheet = false
                }
            )
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { h in
                if h > 200 { telegramSheetHeight = h }
            }
            #if os(iOS)
            .presentationDetents([.height(telegramSheetHeight), .large])
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(32)
            #else
            .frame(minWidth: 380, idealWidth: 420)
            #endif
        }
        .onChange(of: focused) { _, f in AppLog.shared.log("Code screen: field \(f ? "focused" : "unfocused")") }
        .onChange(of: m.error) { _, e in
            if e != nil { withAnimation(.default) { shake += 1 }; m.code = "" }
        }
    }

    private func openTelegram() {
        // A Telegram version that doesn't know this link still opens at its chat list. Nothing opens it: Telegram is
        // on another device.
        PlatformActions.open(AppLinks.telegramCodeChat) { opened in
            if opened { return }
            PlatformActions.open(URL.literal("tg://")) { ok in
                if !ok {
                    telegramMissing = true
                    openedTelegram = false
                    focused = true
                }
            }
        }
    }

    /// Greyed with a countdown until Telegram allows it, so a stuck person always sees a way forward.
    private func resendButton(_ resend: TDService.CodeResend) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = max(0, Int(m.codeResendAt.timeIntervalSince(context.date).rounded(.up)))
            Button { m.resendCode() } label: {
                HStack(spacing: 4) {
                    Text("Didn't get it?").foregroundStyle(.secondary)
                    Text(resend.label).foregroundStyle(left > 0 ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.tint))
                    if left > 0 {
                        Text("\(left / 60):\(String(format: "%02d", left % 60))")
                            .foregroundStyle(.tertiary)
                            .contentTransition(.numericText(countsDown: true))
                    }
                }
                .motion(Motion.tap, value: left)
            }
            .font(.subheadline.monospacedDigit())
            .disabled(left > 0 || m.busy)
        }
    }

    /// One visible field, not boxes over a hidden field: iOS shows a code suggestion above the keyboard for a hidden
    /// field but inserts nothing when it's tapped (found on device: an invisible field got an empty insert, a plain
    /// visible field got the code). Big spaced digits keep the look of separate boxes.
    private var digitBoxes: some View {
        TextField("", text: $m.code, prompt: Text(String(repeating: "–", count: length)).foregroundStyle(.tertiary))
            .textContentType(.oneTimeCode)
            #if os(iOS)
            .keyboardType(.numberPad)
            #endif
            .focused($focused)
            .multilineTextAlignment(.center)
            .font(.system(size: 30, weight: .semibold).monospacedDigit())
            .kerning(length > 6 ? 10 : 16)
            .textFieldStyle(.plain)
            .frame(maxWidth: .infinity).frame(height: 64)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(m.error != nil ? Color.red.opacity(0.7) : (focused ? Color.accentColor : .clear), lineWidth: 1.5))
            .accessibilityLabel("Login code")
            .onChange(of: m.code) { _, v in
                let digits = String(v.filter(\.isNumber).prefix(length))
                AppLog.shared.log("Code screen: code now \(v.count) chars, \(digits.count) digits of \(length)")
                if digits != v { m.code = digits }
                if digits.count == length && !m.busy { m.submitCode() }
            }
            .modifier(Shake(trigger: shake))
    }
}

/// Opening sheet for Telegram login codes: plays the animated service-notification preview so people immediately
/// see where the code landed, then lets them jump straight to Telegram or dismiss to type the code.
private struct TelegramCodeSheet: View {
    let phone: String
    let onOpenTelegram: () -> Void
    let onTypeCode: () -> Void

    private var phoneLine: AttributedString {
        var num = AttributedString(phone)
        num.foregroundColor = .primary
        return AttributedString("Sent to ") + num + AttributedString(" in the Telegram app.")
    }

    var body: some View {
        VStack(spacing: 20) {
            CodeSentCard(delivery: .telegram, open: nil, startDelay: .milliseconds(340), loopGlow: true)
                .padding(.top, 14)

            VStack(spacing: 6) {
                Text("Code sent to Telegram")
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                Text(phoneLine)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Text("Check Telegram, not your SMS.")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary.opacity(0.85))
                    .multilineTextAlignment(.center)
            }
            .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 8) {
                Button(action: onOpenTelegram) {
                    HStack(spacing: 8) {
                        Image(systemName: "paperplane.fill")
                            .font(.subheadline.weight(.semibold))
                        Text("Open Telegram")
                            .font(.headline)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(DS.ColorToken.brandFill, in: Capsule())
                }
                .buttonStyle(.plain)

                Button(action: onTypeCode) {
                    Text("Type in the code")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 22)
        .padding(.top, 12)
        .padding(.bottom, 16)
    }
}

private struct Shake: GeometryEffect {
    var trigger: Int
    var animatableData: CGFloat {
        get { CGFloat(trigger) }
        set { progress = newValue }
    }
    private var progress: CGFloat = 0
    init(trigger: Int) { self.trigger = trigger; self.progress = CGFloat(trigger) }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 10 * sin(progress * .pi * 6), y: 0))
    }
}

// MARK: - Countries

enum Countries {
    struct Country: Identifiable, Hashable {
        let region: String
        let dialCode: String
        var id: String { region }
        var name: String { Locale.current.localizedString(forRegionCode: region) ?? region }
        var flag: String {
            region.unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) }.map(String.init).joined()
        }
    }

    // Region → calling code (shared codes like +1 and +7 resolve to the first listed region).
    private static let codes: [(String, String)] = [
        ("IN", "91"), ("US", "1"), ("GB", "44"), ("AE", "971"), ("SA", "966"), ("QA", "974"), ("KW", "965"), ("OM", "968"), ("BH", "973"),
        ("PK", "92"), ("BD", "880"), ("LK", "94"), ("NP", "977"), ("MV", "960"), ("AF", "93"), ("CA", "1"), ("AU", "61"), ("NZ", "64"),
        ("DE", "49"), ("FR", "33"), ("IT", "39"), ("ES", "34"), ("PT", "351"), ("NL", "31"), ("BE", "32"), ("CH", "41"), ("AT", "43"),
        ("IE", "353"), ("SE", "46"), ("NO", "47"), ("DK", "45"), ("FI", "358"), ("PL", "48"), ("CZ", "420"), ("SK", "421"), ("HU", "36"),
        ("RO", "40"), ("BG", "359"), ("GR", "30"), ("TR", "90"), ("UA", "380"), ("RU", "7"), ("KZ", "7"), ("BY", "375"), ("RS", "381"),
        ("HR", "385"), ("SI", "386"), ("LT", "370"), ("LV", "371"), ("EE", "372"), ("IL", "972"), ("JO", "962"), ("LB", "961"), ("IQ", "964"),
        ("IR", "98"), ("EG", "20"), ("MA", "212"), ("DZ", "213"), ("TN", "216"), ("NG", "234"), ("GH", "233"), ("KE", "254"), ("ET", "251"),
        ("TZ", "255"), ("UG", "256"), ("ZA", "27"), ("CN", "86"), ("HK", "852"), ("TW", "886"), ("JP", "81"), ("KR", "82"), ("SG", "65"),
        ("MY", "60"), ("ID", "62"), ("TH", "66"), ("VN", "84"), ("PH", "63"), ("MM", "95"), ("KH", "855"), ("UZ", "998"), ("AZ", "994"),
        ("GE", "995"), ("AM", "374"), ("BR", "55"), ("AR", "54"), ("MX", "52"), ("CO", "57"), ("CL", "56"), ("PE", "51"), ("VE", "58"),
        ("EC", "593"), ("UY", "598"), ("PY", "595"), ("BO", "591"), ("CU", "53"), ("DO", "1"), ("JM", "1"), ("PR", "1")
    ]

    static let all: [Country] = codes.map { Country(region: $0.0, dialCode: $0.1) }.sorted { $0.name < $1.name }

    static func byDialCode(_ code: String) -> Country? {
        guard let r = codes.first(where: { $0.1 == code }) else { return nil }
        return Country(region: r.0, dialCode: r.1)
    }

    /// Longest calling code that prefixes `digits` (for autofilled "+91…" numbers).
    static func match(prefixOf digits: String) -> Country? {
        codes.filter { digits.hasPrefix($0.1) }.max { $0.1.count < $1.1.count }.map { Country(region: $0.0, dialCode: $0.1) }
    }

    /// National number lengths (without the country code) for common countries; others accept 6–15 digits.
    private static let nationalLengths: [String: ClosedRange<Int>] = [
        "91": 10...10, "1": 10...10, "44": 10...10, "971": 9...9, "966": 9...9, "974": 8...8, "965": 8...8, "968": 8...8,
        "973": 8...8, "92": 10...10, "880": 10...10, "94": 9...9, "977": 10...10, "960": 7...7, "61": 9...9, "64": 8...10,
        "49": 10...11, "33": 9...9, "39": 9...10, "34": 9...9, "351": 9...9, "31": 9...9, "32": 9...9, "41": 9...9,
        "353": 9...9, "46": 9...9, "47": 8...8, "45": 8...8, "48": 9...9, "90": 10...10, "380": 9...9, "7": 10...10,
        "972": 9...9, "20": 10...10, "234": 10...10, "254": 9...9, "27": 9...9, "86": 11...11, "81": 10...10,
        "82": 9...10, "65": 8...8, "60": 9...10, "62": 9...12, "66": 9...9, "84": 9...10, "63": 10...10, "55": 10...11,
        "52": 10...10, "54": 10...10, "57": 10...10
    ]

    static func lengths(forDialCode code: String) -> ClosedRange<Int> { nationalLengths[code] ?? 6...15 }

    static var defaultDialCode: String {
        let region = Locale.current.region?.identifier ?? "IN"
        return codes.first { $0.0 == region }?.1 ?? "91"
    }
}

/// The mark on a slow brand glow while the library is read. The glow is the only motion: with Reduce Motion it stays
/// still, and the rolling count shows progress either way.
private struct RestoringMark: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [Brand.violet.opacity(0.55), .clear], center: .center, startRadius: 0, endRadius: 110))
                .frame(width: 220, height: 220)
                .phaseAnimator(reduceMotion ? [true] : [false, true]) { glow, on in
                    glow.scaleEffect(on ? 1.06 : 0.9).opacity(on ? 1 : 0.6)
                } animation: { _ in .easeInOut(duration: 1.6) }
            LelvoMark().fill(.white)
                .frame(width: 120, height: 120 / LelvoMark.aspectRatio)
        }
        .frame(height: 170)
        .accessibilityHidden(true)
    }
}
