import SwiftUI
import Photos
import LelvoCore
#if os(iOS)
import UIKit
#endif

/// Everything that's only in the cloud, back into Photos in one go (a new phone, or after Free Up Space). One item at a
/// time through `GalleryActions.saveToPhotos(bulk: true)`; each saved item is linked to its new photo, so running it
/// again continues with the rest.
struct SaveAllToPhotosView: View {
    @State private var items: [MediaItem] = []
    @State private var loading = true
    @State private var authStatus = PhotoLibraryService.authorizationStatus
    @State private var freeBytes: Int64?
    @State private var running = false
    @State private var done = 0
    @State private var saved = 0
    @State private var currentFilename = ""
    @State private var currentItemProgress = 0.0
    @State private var waitMessage: String?
    @State private var failures: [String] = []
    /// Only items Apple Photos itself refused (for example some videos: Ente FAQ). They can still go to Files.
    @State private var photosRejectedIds: Set<String> = []
    @State private var cancelFlag = CancelFlag()
    @State private var loadTask: Task<Void, Never>?
    @State private var runTask: Task<Void, Never>?
    @State private var confirm = false
    @State private var result: GalleryAlert?

    /// Saving downloads each file and Photos keeps its own copy: leave room beyond the files themselves.
    private static let margin: Int64 = 1 << 30
    /// Stop before the device runs completely out of free space mid-run.
    private static let minRuntimeFreeBytes: Int64 = 512 << 20
    private var needed: Int64 { items.reduce(0) { $0 + Self.bytes(of: $1) } }
    private var shortBy: Int64? {
        guard let freeBytes else { return nil }
        let short = needed + Self.margin - freeBytes
        return short > 0 ? short : nil
    }
    private var canAccessPhotos: Bool { authStatus == .authorized || authStatus == .limited }

    var body: some View {
        Form {
            Section {
                Label {
                    Text("Save every photo and video that's only in \(StorageWords.current.yourLibrary) back to Photos on this \(Device.name), with their dates, places, favourites and albums. Nothing is removed from \(StorageWords.current.name).")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "square.and.arrow.down.on.square.fill").foregroundStyle(.tint)
                }
            }

            if authStatus == .notDetermined {
                Section {
                    Button {
                        Task {
                            authStatus = await PhotoLibraryService.requestAuthorization()
                            load()
                        }
                    } label: {
                        Label("Allow Photos access", systemImage: "photo.badge.checkmark")
                    }
                } footer: {
                    Text("Lelvo needs access to Photos to check what's already on this \(Device.name) and save the rest.")
                }
            } else if authStatus == .denied || authStatus == .restricted {
                Section {
                    Button { PlatformActions.openPhotoSettings() } label: {
                        Label("Open Settings", systemImage: "gear")
                    }
                } footer: {
                    Text("Lelvo doesn't have access to Photos. Allow Full Access in Settings, then come back.")
                        .foregroundStyle(.red)
                }
            } else if authStatus == .limited {
                Section {
                    Button { PlatformActions.openPhotoSettings() } label: {
                        Label("Allow Full Access in Settings", systemImage: "photo.on.rectangle.angled")
                    }
                } footer: {
                    Text("Photos access is set to Selected Photos. Items already on this \(Device.name) outside that selection may be saved again.")
                        .foregroundStyle(.orange)
                }
            }

            Section {
                LabeledContent("Only in the cloud", value: loading ? "…" : items.count.formatted())
                LabeledContent("Space needed", value: loading ? "…" : Format.bytes(needed))
                if let freeBytes { LabeledContent("Free on this \(Device.name)", value: Format.bytes(freeBytes)) }
            } footer: {
                if let shortBy {
                    Text("Not enough space: free up \(Format.bytes(shortBy)) more first, or save a few at a time from the grid.")
                        .foregroundStyle(.red)
                }
            }

            Section {
                if running {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: min(Double(done) + currentItemProgress, Double(max(items.count, 1))),
                                     total: Double(max(items.count, 1))) {
                            Text("Saving \(min(done + 1, items.count)) of \(items.count)…")
                        }
                        if let waitMessage {
                            Text(waitMessage).font(.caption).foregroundStyle(.orange)
                        } else if !currentFilename.isEmpty {
                            let pct = Int((currentItemProgress * 100).rounded())
                            Text(pct > 0 && pct < 100 ? "\(currentFilename) · \(pct)%" : currentFilename)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Button("Stop", role: .cancel) {
                        cancelFlag.cancel()
                        runTask?.cancel()
                    }
                } else {
                    Button { confirm = true } label: {
                        Label("Save \(items.count) to Photos", systemImage: "square.and.arrow.down")
                    }
                    .disabled(loading || !canAccessPhotos || items.isEmpty || shortBy != nil)
                }
            } footer: {
                Text("Keep Lelvo open while it saves. If it stops, tap again: what's already saved is skipped.")
            }

            if !failures.isEmpty {
                Section {
                    ForEach(Array(failures.prefix(50).enumerated()), id: \.offset) { Text($0.element).font(.footnote) }
                    if failures.count > 50 {
                        Text("…and \((failures.count - 50).formatted()) more")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if !running, !photosRejectedIds.isEmpty {
                        NavigationLink { ExportLibraryView(onlyIds: photosRejectedIds) } label: {
                            Label("Save \(photosRejectedIds.count == 1 ? "it" : "them") to Files instead", systemImage: "folder")
                        }
                    }
                } header: {
                    Text("\(failures.count) not saved")
                } footer: {
                    if !photosRejectedIds.isEmpty {
                        Text("Photos doesn't take every file, for example some videos. They're still in \(StorageWords.current.yourLibrary).")
                    } else {
                        Text("They're still in \(StorageWords.current.yourLibrary). Tap Save again to retry.")
                    }
                }
            }
        }
        .platformGroupedForm()
        .navigationTitle("Save All to Photos")
        .interactiveDismissDisabled(running)
        .onAppear(perform: load)
        .onDisappear {
            loadTask?.cancel()
            cancelFlag.cancel()
            runTask?.cancel()
        }
        .confirmationDialog("Save \(items.count) \(items.count == 1 ? "item" : "items") (\(Format.bytes(needed))) to Photos?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Save to Photos") {
                runTask?.cancel()
                runTask = Task { await run() }
            }
        }
        .alert(item: $result) { a in Alert(title: Text(a.title), message: Text(a.message)) }
    }

    static func bytes(of item: MediaItem) -> Int64 {
        RestorePlan.estimatedBytes(for: item)
    }

    private static func availableBytes() -> Int64? {
        (try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage)
            .map { Int64($0) }
    }

    private func load() {
        loadTask?.cancel()
        let status = PhotoLibraryService.authorizationStatus
        authStatus = status
        loading = true
        loadTask = Task.detached {
            let env = AppEnvironment.shared
            // Locked Folder items stay inside Lelvo and must not be dumped into the unlocked Photos library.
            let all = ((try? env.store.items(status: .backedUp)) ?? []).filter { $0.isViewableFromCloud && $0.locked != true }
            let cloudOnly: [MediaItem]
            if status == .authorized || status == .limited {
                // On this device already: its own photo, or a copy linked to it.
                let aliases = (try? env.store.aliases()) ?? []
                let presentAliases = env.photos.existingIdentifiers(aliases.map(\.localIdentifier))
                let aliased = Set(aliases.filter { presentAliases.contains($0.localIdentifier) }.map(\.itemId))
                let present = env.photos.existingIdentifiers(all.compactMap(\.localIdentifier))
                cloudOnly = all
                    .filter { item in
                        !aliased.contains(item.id) && !(item.localIdentifier.map(present.contains) ?? false)
                    }
                    .sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
            } else {
                cloudOnly = all.sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
            }
            let free = Self.availableBytes()
            guard !Task.isCancelled else { return }
            await MainActor.run {
                items = cloudOnly
                freeBytes = free
                loading = false
            }
        }
    }

    /// Errors that apply to the whole run (offline, session ended, locked library) rather than one item.
    private static func stopReason(for error: Error) -> String? {
        if let photoErr = error as? PhotoLibraryError, photoErr == .notAuthorized {
            return "Photos access was turned off."
        }
        if let urlErr = error as? URLError,
           [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff].contains(urlErr.code) {
            return "Lost connection to \(StorageWords.current.name)."
        }
        if let storageErr = error as? StorageError {
            switch storageErr {
            case .networkUnavailable: return "Lost connection to \(StorageWords.current.name)."
            case .authExpired, .authRevoked, .noLibrary, .libraryUnavailable: return storageErr.localizedDescription
            default: return nil
            }
        }
        if let tdErr = error as? TDServiceError {
            if case .notReady = tdErr { return "Lost connection to \(StorageWords.current.name)." }
        }
        if let readErr = error as? MediaReader.ReadError, case .locked = readErr {
            return readErr.localizedDescription
        }
        let nsErr = error as NSError
        if nsErr.domain == NSCocoaErrorDomain && nsErr.code == NSFileWriteOutOfSpaceError
            || nsErr.domain == NSPOSIXErrorDomain && nsErr.code == Int(ENOSPC) {
            return "Not enough free space left on this \(Device.name)."
        }
        return nil
    }

    private func run() async {
        cancelFlag = CancelFlag()
        running = true
        done = 0
        saved = 0
        currentFilename = ""
        currentItemProgress = 0
        waitMessage = nil
        failures = []
        photosRejectedIds = []
        let total = items.count
        let started = Date()
        var stopReason: String?
        appLog("Save all to Photos: \(total) items, \(Format.bytes(needed))")
        #if os(iOS)
        // iOS stops long work soon after the app leaves the screen; the screen staying on keeps it going.
        IdleTimerHold.set("saveAll", true)
        defer { IdleTimerHold.set("saveAll", false) }
        #else
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Saving to Photos")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        #endif
        for item in items {
            if cancelFlag.isCancelled || Task.isCancelled { break }
            if let free = Self.availableBytes(), free < Self.bytes(of: item) + Self.minRuntimeFreeBytes {
                stopReason = "Not enough free space left on this \(Device.name)."
                break
            }
            currentFilename = item.filename
            currentItemProgress = 0
            waitMessage = nil
            var floodWaits = 0
            itemLoop: while true {
                if cancelFlag.isCancelled || Task.isCancelled { break itemLoop }
                do {
                    try await GalleryActions.saveToPhotos(item, bulk: true) { frac in
                        Task { @MainActor in currentItemProgress = frac }
                    }
                    saved += 1
                    done += 1
                    break itemLoop
                } catch is CancellationError {
                    break itemLoop
                } catch {
                    if cancelFlag.isCancelled || Task.isCancelled { break itemLoop }
                    if case .floodWait(let seconds)? = error.backupKind, floodWaits < 3 {
                        floodWaits += 1
                        let wait = max(1, seconds)
                        AppEnvironment.shared.engine.holdForFlood(wait)
                        waitMessage = "Waiting \(wait) s for \(StorageWords.current.name)…"
                        do {
                            try await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000_000)
                        } catch {
                            break itemLoop
                        }
                        waitMessage = nil
                        continue itemLoop
                    }
                    if let reason = Self.stopReason(for: error) {
                        stopReason = reason
                        break itemLoop
                    }
                    if case GalleryActions.SaveToPhotosError.photosRejected(let inner) = error {
                        failures.append("\(item.filename): \(inner.localizedDescription)")
                        photosRejectedIds.insert(item.id)
                    } else {
                        failures.append("\(item.filename): \(error.localizedDescription)")
                    }
                    done += 1
                    break itemLoop
                }
            }
            if stopReason != nil || cancelFlag.isCancelled || Task.isCancelled { break }
        }
        let stopped = cancelFlag.isCancelled || Task.isCancelled || stopReason != nil
        running = false
        currentFilename = ""
        currentItemProgress = 0
        waitMessage = nil
        runTask = nil
        appLog(String(format: "Save all to Photos finished: %d saved, %d failed%@ in %.0f s", saved, failures.count,
                      stopped ? ", stopped" : "", Date().timeIntervalSince(started)))
        if !stopped && failures.isEmpty && stopReason == nil { Haptics.success() } else if !stopped { Haptics.error() }
        let summary = RestorePlan.saveAllSummary(saved: saved, failed: failures.count, total: total,
                                                 stopped: stopped, stopReason: stopReason,
                                                 libraryName: StorageWords.current.yourLibrary)
        result = GalleryAlert(title: summary.title, message: summary.message)
        load()
    }
}
