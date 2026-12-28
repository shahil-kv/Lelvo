import SwiftUI
import Photos
import AVKit
import LelvoCore

struct FreeUpSpaceView: View {
    @ObservedObject private var plus = PlusStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var candidates: [MediaItem] = []
    @State private var verified: [MediaItem] = []
    @State private var verifying = false
    @State private var checked = 0
    @State private var cancelFlag = CancelFlag()
    @State private var deleting = false
    @State private var deleteStatus: String?
    @State private var result: GalleryAlert?
    @State private var showPaywall = false
    /// What the last removal freed, shown in place (rolling up) instead of in an alert.
    @State private var freed: (count: Int, bytes: Int64)?
    @State private var shownBytes: Int64 = 0
    @State private var burst: CatchingMark.Burst?
    /// The list takes a while on a big library (each photo is looked up in Photos). The button works during it.
    @State private var loadTask: Task<Void, Never>?
    @State private var verifyTask: Task<Void, Never>?
    @State private var isVisible = false
    @State private var sortOrder: SortOrder = .largest
    @State private var previewItem: MediaItem?

    private enum SortOrder: String, CaseIterable, Identifiable {
        case largest = "Largest"
        case longest = "Longest videos"
        case newest = "Newest"
        var id: String { rawValue }
    }

    private var sortedVerified: [MediaItem] {
        switch sortOrder {
        case .largest:
            return verified.sorted { ($0.fileSize + ($0.pairedVideoSize ?? 0)) > ($1.fileSize + ($1.pairedVideoSize ?? 0)) }
        case .longest:
            return verified
                .filter { ($0.duration ?? 0) > 0 }
                .sorted { ($0.duration ?? 0) > ($1.duration ?? 0) }
        case .newest:
            return verified.sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
        }
    }

    private static func formatDuration(_ seconds: Double) -> String? {
        guard let whole = Int(exactly: seconds.rounded()) else { return nil }
        let total = max(0, whole)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    private var service: FreeUpSpaceService { AppEnvironment.shared.freeUpSpace }

    var body: some View {
        Form {
            Section {
                VStack(spacing: DS.Spacing.sm) {
                    CatchingMark(status: freed == nil ? .idle : .complete, width: 84, burst: burst)
                        .padding(.top, 6)
                    if let freed {
                        StatusPill(text: "Space freed", symbol: "checkmark.circle.fill", tint: DS.ColorToken.verified)
                        Text(Format.bytes(shownBytes))
                            .font(.system(.largeTitle, design: .rounded, weight: .bold).monospacedDigit())
                            .foregroundStyle(DS.ColorToken.brand)
                            .contentTransition(.numericText(value: Double(shownBytes)))
                        Text("Freed from \(freed.count.formatted()) item\(freed.count == 1 ? "" : "s"). They're still safe in \(StorageWords.current.yourLibrary) and in Lelvo. Empty Recently Deleted in Apple Photos to reclaim the space immediately; \(Device.name == "Mac" ? "macOS" : "iOS") may take a few minutes to update storage totals.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    } else {
                        if !verified.isEmpty {
                            StatusPill(
                                text: "\(Format.bytes(FreeUpSpaceService.bytes(of: verified))) ready to free",
                                symbol: "checkmark.shield.fill",
                                tint: DS.ColorToken.verified
                            )
                        }
                        Text("Remove photos and videos from this \(Device.name) that are already safely backed up, to get storage back. They stay in Lelvo, and you can save any of them back anytime.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
            }

            Section {
                LabeledContent("Backed up and on this \(Device.name)") {
                    Text(candidates.count.formatted()).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                }
                LabeledContent("Checked, safe to remove") {
                    Text(verified.count.formatted())
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(verified.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(DS.ColorToken.verified))
                }
                LabeledContent("Space you can free") {
                    Text(Format.bytes(FreeUpSpaceService.bytes(of: verified)))
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .fontWeight(verified.isEmpty ? .regular : .semibold)
                        .foregroundStyle(verified.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                }
            } footer: {
                Text("Before anything is offered, Lelvo checks in \(StorageWords.current.name) that every part of it is really there. Items not fully backed up, or edited after their backup, are never offered. Keep a second copy of anything you can't afford to lose: \(StorageWords.current.name) can suspend or close accounts under its own terms.")
            }

            Section {
                if verifying {
                    ProgressView(value: Double(checked), total: Double(max(candidates.count, 1))) {
                        Text(candidates.isEmpty ? "Finding your backed up photos…" : "Checking \(checked.formatted()) of \(candidates.count.formatted())…")
                            .monospacedDigit()
                    }
                    .tint(DS.ColorToken.brand)
                } else if deleting {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(deleteStatus ?? "Preparing removal…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                actions
            } footer: {
                Text("\(Device.name == "Mac" ? "macOS" : "iOS") asks you to confirm. Removed items move to “Recently Deleted” in Photos for 30 days; empty it to get the space back right away. If iCloud Photos is on, Apple Photos removes them from iCloud and your other Apple devices too. They stay in Lelvo as cloud items.")
            }

            if !verified.isEmpty {
                Section("Safe to remove") {
                    Picker("Sort by", selection: $sortOrder) {
                        ForEach(SortOrder.allCases) { order in
                            Text(order.rawValue).tag(order)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))

                    let list = sortedVerified
                    if list.isEmpty {
                        Text("No videos in this batch.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(list.prefix(200)) { item in
                            let isVideo = (item.duration ?? 0) > 0
                            HStack(spacing: 12) {
                                LargestFileThumb(item: item, durationLabel: isVideo ? Self.formatDuration(item.duration ?? 0) : nil)
                                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .onTapGesture { previewItem = item }
                                    .contextMenu {
                                        Button {
                                            previewItem = item
                                        } label: {
                                            Label(isVideo ? "Play Video" : "Preview Photo",
                                                  systemImage: isVideo ? "play.fill" : "eye")
                                        }
                                    } preview: {
                                        MediaItemPeekView(item: item)
                                    }
                                    .accessibilityLabel(isVideo ? "Preview video" : "Preview photo")
                                    .accessibilityAddTraits(.isButton)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.filename)
                                        .font(.subheadline)
                                        .lineLimit(1)
                                    if let d = item.duration, d > 0, let label = Self.formatDuration(d) {
                                        Text(label)
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .contentShape(Rectangle())
                                .onTapGesture { previewItem = item }
                                Spacer(minLength: 8)
                                Text(Format.bytes(item.fileSize + (item.pairedVideoSize ?? 0)))
                                    .font(.subheadline.monospacedDigit().weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if list.count > 200 { Text("…and \(list.count - 200) more").foregroundStyle(.secondary) }
                    }
                }
            }
        }
        .platformGroupedForm()
        .navigationTitle("Free Up Space")
        .interactiveDismissDisabled(deleting)
        .onAppear { isVisible = true; load() }
        .onDisappear {
            isVisible = false
            cancelFlag.cancel()
            verifyTask?.cancel()
            loadTask?.cancel()
        }
        .alert(item: $result) { a in Alert(title: Text(a.title), message: Text(a.message)) }
        .sheet(item: $previewItem) { item in
            MediaItemPreviewSheet(item: item, onRemove: nil)
        }
        .sheet(isPresented: $showPaywall) {
            PlusPaywallView(context: .freeUpSpace)
        }
    }

    @ViewBuilder private var actions: some View {
        let needsPlus = PlusStore.offered && PlusReleaseFlags.freeUpSpace && !plus.isPlus
        let removeTitle = deleting ? "Removing…" : "Remove \(verified.count) from \(Device.name) (\(Format.bytes(FreeUpSpaceService.bytes(of: verified))))"
        #if os(macOS)
        HStack {
            Spacer()
            if verifying {
                Button("Stop") { cancelFlag.cancel(); verifyTask?.cancel() }
            } else {
                Button("Check What's Safe to Remove") { verifyTask = Task { await verify() } }
                    .disabled(deleting)
            }
            if !verified.isEmpty {
                Button(removeTitle, role: needsPlus ? nil : .destructive) {
                    if needsPlus { showPaywall = true } else { Task { await delete() } }
                }
                .buttonStyle(.borderedProminent)
                .tint(needsPlus ? DS.ColorToken.brand : .red)
                .disabled(verifying || deleting)
            }
        }
        #else
        if verifying {
            Button("Stop", role: .cancel) { cancelFlag.cancel(); verifyTask?.cancel() }
        } else {
            Button {
                verifyTask = Task { await verify() }
            } label: { Label("Check what's safe to remove", systemImage: "checkmark.shield") }
                .disabled(deleting)
        }
        Button(role: needsPlus ? nil : .destructive) {
            if needsPlus { showPaywall = true } else { Task { await delete() } }
        } label: {
            HStack {
                Label(removeTitle, systemImage: needsPlus ? "lock.fill" : "trash")
                if needsPlus {
                    Spacer()
                    PlusBadge()
                }
            }
        }
        .disabled(verified.isEmpty || verifying || deleting)
        #endif
    }

    private func load() {
        loadTask = Task {
            let (c, v) = await Task.detached {
                let service: FreeUpSpaceService = AppEnvironment.shared.freeUpSpace
                let c = service.candidates()
                return (c, c.filter { service.isFreshlyVerified($0) })
            }.value
            // A check already running owns the list of what passed.
            candidates = c
            if !verifying { verified = v }
        }
    }

    private func verify() async {
        guard !deleting else { return }
        guard AppEnvironment.shared.library.isUnlocked else {
            result = GalleryAlert(title: "Library is locked", message: "Unlock your library with your passphrase in Settings before removing photos from this \(Device.name).")
            return
        }
        cancelFlag = CancelFlag()
        let flag = cancelFlag
        freed = nil
        verifying = true
        checked = 0
        defer { verifying = false }
        await loadTask?.value
        if Task.isCancelled || !isVisible { return }
        let toast = ToastCenter.shared
        guard !candidates.isEmpty else {
            verified = []
            toast.show(.info, "Nothing to check yet", detail: "Only photos backed up and still on this \(Device.name) can be removed.")
            return
        }
        // Offline, each photo would wait its own 20 seconds, and the bar would look stuck.
        if !DemoMode.isActive {
            do { try await AppEnvironment.shared.waitForStorage(timeout: 20) } catch {
                guard !Task.isCancelled && isVisible else { return }
                toast.show(.failure, "Couldn't reach \(StorageWords.current.name)", detail: "Check your connection and try again.", seconds: 5)
                Haptics.error()
                return
            }
        }
        if Task.isCancelled || !isVisible { return }
        // Drive answers for the whole library in a few calls; Telegram is asked item by item below.
        let all = candidates
        let known: [ObjectRef: ObjectInfo]?
        do {
            known = try await Task.detached { try await AppEnvironment.shared.freeUpSpace.describeParts(of: all) }.value
        } catch {
            guard !Task.isCancelled && isVisible else { return }
            toast.show(.failure, "Couldn't reach \(StorageWords.current.name)", detail: "Check your connection and try again.", seconds: 5)
            Haptics.error()
            return
        }
        var passed: [MediaItem] = []
        for item in candidates {
            if flag.isCancelled || Task.isCancelled { break }
            let current: MediaItem? = await Task.detached {
                let service: FreeUpSpaceService = AppEnvironment.shared.freeUpSpace
                var ok = service.isFreshlyVerified(item)
                if !ok { ok = await service.verify(item, known: known) }
                return ok ? ((try? AppEnvironment.shared.store.item(id: item.id)) ?? item) : nil
            }.value
            if let current { passed.append(current) }
            checked += 1
        }
        verified = passed
        guard isVisible else { return }
        if flag.isCancelled || Task.isCancelled {
            toast.show(.info, "Check stopped", detail: "\(passed.count.formatted()) of \(checked.formatted()) checked are safe to remove.")
            return
        }
        Haptics.success()
        let unsafe = candidates.count - passed.count
        if passed.isEmpty {
            toast.show(.failure, "Nothing is safe to remove", detail: "\(unsafe.formatted()) couldn't be confirmed in \(StorageWords.current.yourLibrary).", seconds: 5)
        } else {
            toast.show(.success, "\(passed.count.formatted()) safe to remove",
                       detail: unsafe > 0 ? "\(unsafe.formatted()) couldn't be confirmed, so they stay." : "\(StorageWords.current.name) has every part of them.")
        }
    }

    private func delete() async {
        deleting = true
        deleteStatus = "Checking \(StorageWords.current.yourLibrary)…"
        defer {
            deleting = false
            deleteStatus = nil
        }
        let toRemove = verified
        // Thumbnails first: once iOS has deleted the photos, they can't be drawn for the animation any more.
        let preview = await previewImages(toRemove)
        do {
            let deleted = try await Task.detached(priority: .userInitiated) {
                try await AppEnvironment.shared.freeUpSpace.delete(toRemove) { progress in
                    Task { @MainActor in
                        switch progress {
                        case .catchingUp:
                            deleteStatus = "Checking \(StorageWords.current.yourLibrary)…"
                        case .confirming(let done, let total):
                            deleteStatus = "Confirming \(done.formatted()) of \(total.formatted()) in \(StorageWords.current.name)…"
                        case .waitingForSystem:
                            deleteStatus = "Waiting for \(Device.name == "Mac" ? "macOS" : "iOS") confirmation…"
                        }
                    }
                }
            }.value
            guard !deleted.isEmpty else {
                result = GalleryAlert(title: "Nothing was removed", message: "These items changed since the check. Check again and try once more.")
                verified = []
                load()
                return
            }
            let gone = toRemove.filter { $0.localIdentifier.map(deleted.contains) ?? false }
            let kept = toRemove.count - gone.count
            Haptics.success()
            showFreed(count: gone.count, bytes: FreeUpSpaceService.bytes(of: gone),
                      images: preview.filter { deleted.contains($0.id) }.map(\.image))
            if kept > 0 {
                ToastCenter.shared.show(.info, "\(kept.formatted()) item\(kept == 1 ? "" : "s") kept on this \(Device.name)",
                                        detail: "They changed or couldn't be confirmed just now, so Lelvo left them alone.", seconds: 5)
            }
            verified = []
            load()
        } catch let error as NSError where error.domain == PHPhotosErrorDomain && error.code == PHPhotosError.userCancelled.rawValue {
            // Cancelled in iOS's own prompt: nothing happened, nothing to say.
        } catch {
            Haptics.error()
            result = GalleryAlert(title: "Nothing was deleted", message: error.localizedDescription)
        }
    }

    /// Counts the freed space up over about 0.7 s, while the photos fly into the cloud.
    private func showFreed(count: Int, bytes: Int64, images: [PlatformImage]) {
        shownBytes = 0
        withAnimation(Motion.standard) { freed = (count, bytes) }
        if !images.isEmpty { burst = CatchingMark.Burst(images: images) }
        Task {
            let steps = 14
            for step in 1...steps {
                try? await Task.sleep(for: .milliseconds(50))
                let eased = 1 - pow(1 - Double(step) / Double(steps), 3)
                withAnimation(Motion.tap) { shownBytes = Int64(Double(bytes) * eased) }
            }
        }
    }

    /// Small images of the first few items, loaded off the main actor. Skipped when the animation won't play.
    private func previewImages(_ items: [MediaItem]) async -> [(id: String, image: PlatformImage)] {
        guard Motion.decorative(reduceMotion: reduceMotion) else { return [] }
        let ids = items.prefix(8).compactMap(\.localIdentifier)
        return await Task.detached(priority: .userInitiated) {
            let photos = AppEnvironment.shared.photos
            var out: [(id: String, image: PlatformImage)] = []
            for id in ids {
                guard let asset = photos.asset(localIdentifier: id),
                      let image = await photos.image(for: asset, targetSize: CGSize(width: 120, height: 120), mode: .fastFormat) else { continue }
                out.append((id, image))
            }
            return out
        }.value
    }
}

/// Browse backed-up photos and videos sorted by file size or video length so users can spot storage hogs fast.
struct LargestFilesView: View {
    @State private var items: [MediaItem] = []
    @State private var loaded = false
    @State private var mode: Mode = .largest
    @State private var targetItem: MediaItem?
    @State private var targetHasLocal = false
    @State private var previewItem: MediaItem?
    @State private var busy = false
    @State private var alert: GalleryAlert?

    private enum Mode: String, CaseIterable, Identifiable {
        case largest = "Largest first"
        case longest = "Longest videos"
        var id: String { rawValue }
    }

    private var displayed: [MediaItem] {
        switch mode {
        case .largest:
            return items.sorted { ($0.fileSize + ($0.pairedVideoSize ?? 0)) > ($1.fileSize + ($1.pairedVideoSize ?? 0)) }
        case .longest:
            return items.filter { ($0.duration ?? 0) > 0 }.sorted { ($0.duration ?? 0) > ($1.duration ?? 0) }
        }
    }

    var body: some View {
        List {
            Section {
                Picker("Sort by", selection: $mode) {
                    ForEach(Mode.allCases) { m in Text(m.rawValue).tag(m) }
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            }

            if !loaded {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Calculating file sizes…").foregroundStyle(.secondary)
                    }
                }
            } else if displayed.isEmpty {
                Section {
                    ContentUnavailableView(
                        mode == .longest ? "No Backed-Up Videos" : "No Backed-Up Files Yet",
                        systemImage: mode == .longest ? "video.slash" : "internaldrive",
                        description: Text("Backed-up photos and videos appear here sorted by size.")
                    )
                }
            } else {
                Section {
                    ForEach(displayed.prefix(200)) { item in
                        largestRow(item)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) { prepareDelete(item) } label: {
                                    Label("Remove", systemImage: "trash")
                                }
                            }
                    }
                } header: {
                    let total = displayed.reduce(Int64(0)) { $0 + $1.fileSize + ($1.pairedVideoSize ?? 0) }
                    Text("\(displayed.count.formatted()) items · \(Format.bytes(total))")
                } footer: {
                    Text("Swipe left or tap the trash icon on any file to remove it from this \(Device.name), your cloud, or both.")
                }
            }
        }
        .navigationTitle("Largest Files")
        .disabled(busy)
        .confirmationDialog(
            targetItem.map { "Remove \($0.filename)?" } ?? "Remove file?",
            isPresented: Binding(get: { targetItem != nil }, set: { if !$0 { targetItem = nil } }),
            titleVisibility: .visible
        ) {
            if let item = targetItem {
                if targetHasLocal {
                    Button("Remove from This \(Device.name) Only (Keep in Cloud)", role: .destructive) {
                        Task { await removeLocalOnly(item) }
                    }
                }
                Button(targetHasLocal ? "Delete from Cloud Only (Keep on \(Device.name))" : "Delete from Cloud (30-Day Trash)", role: .destructive) {
                    Task { await removeCloudOnly(item) }
                }
                if targetHasLocal {
                    Button("Delete from \(Device.name) & Cloud", role: .destructive) {
                        Task { await removeBoth(item) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
        } message: {
            Text("Removing from this \(Device.name) keeps your encrypted cloud copy safe. Deleting from cloud moves it to Recently Deleted for 30 days.")
        }
        .alert(item: $alert) { a in Alert(title: Text(a.title), message: Text(a.message)) }
        .sheet(item: $previewItem) { item in
            MediaItemPreviewSheet(item: item) {
                previewItem = nil
                prepareDelete(item)
            }
        }
        .task { await reload() }
    }

    private func reload() async {
        let lockedItemIds = LockedFolderStore.shared.syncedLockedIds
        let pendingLockedLocalIds = LockedFolderStore.shared.pendingLocalIds
        let fetched = await Task.detached(priority: .utility) {
            let all = (try? AppEnvironment.shared.store.items(status: .backedUp)) ?? []
            return all.filter { item in
                if item.locked == true || lockedItemIds.contains(item.id) { return false }
                if let localId = item.localIdentifier, pendingLockedLocalIds.contains(localId) { return false }
                return true
            }
        }.value
        items = fetched
        loaded = true
    }

    private func prepareDelete(_ item: MediaItem) {
        let localId = item.localIdentifier
        Task {
            let hasLocal = await Task.detached(priority: .userInitiated) {
                guard let id = localId else { return false }
                return AppEnvironment.shared.photos.asset(localIdentifier: id) != nil
            }.value
            targetHasLocal = hasLocal
            targetItem = item
        }
    }

    private func removeLocalOnly(_ item: MediaItem) async {
        guard let id = item.localIdentifier else { return }
        busy = true
        defer { busy = false; targetItem = nil }
        do {
            let deleted = try await AppEnvironment.shared.freeUpSpace.delete([item])
            if deleted.contains(id) {
                Haptics.success()
                ToastCenter.shared.show(.success, "Removed from this \(Device.name)", detail: "Still safe in \(StorageWords.current.yourLibrary).")
            } else {
                Haptics.error()
                alert = GalleryAlert(
                    title: "Kept on this \(Device.name)",
                    message: "This item couldn't be freshly confirmed in \(StorageWords.current.yourLibrary), or has unbacked edits. Back up first and try again."
                )
            }
        } catch {
            Haptics.error()
            alert = GalleryAlert(title: "Couldn't remove from \(Device.name)", message: error.localizedDescription)
        }
    }

    private func removeCloudOnly(_ item: MediaItem) async {
        busy = true
        defer { busy = false; targetItem = nil }
        do {
            try await GalleryActions.deleteFromCloud([item])
            items.removeAll { $0.id == item.id }
            Haptics.success()
            ToastCenter.shared.show(.success, "Moved to Recently Deleted", detail: "Recoverable for 30 days.")
        } catch {
            Haptics.error()
            alert = GalleryAlert(title: "Couldn't delete from cloud", message: error.localizedDescription)
        }
    }

    private func removeBoth(_ item: MediaItem) async {
        busy = true
        defer { busy = false; targetItem = nil }
        do {
            if let id = item.localIdentifier {
                let deleted = try await AppEnvironment.shared.freeUpSpace.delete([item])
                guard deleted.contains(id) else {
                    Haptics.error()
                    alert = GalleryAlert(
                        title: "Kept on this \(Device.name)",
                        message: "This item couldn't be freshly confirmed in \(StorageWords.current.yourLibrary), or has unbacked edits. Nothing was removed."
                    )
                    return
                }
            }
            try await GalleryActions.deleteFromCloud([item])
            items.removeAll { $0.id == item.id }
            Haptics.success()
            ToastCenter.shared.show(.success, "Removed from \(Device.name) & cloud")
        } catch {
            Haptics.error()
            alert = GalleryAlert(title: "Couldn't delete", message: error.localizedDescription)
        }
    }

    private func largestRow(_ item: MediaItem) -> some View {
        let isVideo = (item.duration ?? 0) > 0
        let totalSize = item.fileSize + (item.pairedVideoSize ?? 0)
        return HStack(spacing: 12) {
            LargestFileThumb(item: item, durationLabel: isVideo ? formatDuration(item.duration ?? 0) : nil)
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .onTapGesture { previewItem = item }
                .contextMenu {
                    Button {
                        previewItem = item
                    } label: {
                        Label(isVideo ? "Play Video" : "Preview Photo",
                              systemImage: isVideo ? "play.fill" : "eye")
                    }
                    Button(role: .destructive) {
                        prepareDelete(item)
                    } label: {
                        Label("Remove…", systemImage: "trash")
                    }
                } preview: {
                    MediaItemPeekView(item: item)
                }
                .accessibilityLabel(isVideo ? "Preview video \(item.filename)" : "Preview photo \(item.filename)")
                .accessibilityHint("Tap to preview or hold for a quick preview")
                .accessibilityAddTraits(.isButton)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.filename)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if let d = item.duration, d > 0, let label = formatDuration(d) {
                        Text(label)
                    }
                    if let date = item.creationDate {
                        Text(Format.date(date, style: .medium, time: .none))
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture { previewItem = item }
            Spacer(minLength: 8)
            Text(Format.bytes(totalSize))
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(DS.ColorToken.brand)
            Button(role: .destructive) { prepareDelete(item) } label: {
                Image(systemName: "trash")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(item.filename)")
        }
    }

    private func formatDuration(_ seconds: Double) -> String? {
        guard let whole = Int(exactly: seconds.rounded()) else { return nil }
        let total = max(0, whole)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

private struct LargestFileThumb: View {
    let item: MediaItem
    let durationLabel: String?
    @State private var image: PlatformImage?

    var body: some View {
        Color.tileBackground
            .frame(width: 52, height: 52)
            .overlay {
                if let image {
                    Image(platformImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: durationLabel != nil ? "video.fill" : "photo.fill")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                if durationLabel != nil {
                    Image(systemName: "play.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(5)
                        .background(.black.opacity(0.55), in: Circle())
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let durationLabel {
                    Text(durationLabel)
                        .font(.system(size: 9, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1.5)
                        .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .padding(3)
                }
            }
            .task(id: item.id) {
                let env = AppEnvironment.shared
                let localId = item.localIdentifier
                let local: PlatformImage? = await Task.detached(priority: .userInitiated) {
                    guard let id = localId, let asset = env.photos.asset(localIdentifier: id) else { return nil }
                    return await env.photos.image(for: asset, targetSize: CGSize(width: 156, height: 156), mode: .fastFormat)
                }.value
                if let local {
                    image = local
                } else {
                    image = try? await env.media.thumbnail(for: item)
                }
            }
    }
}

/// Quick peek preview for Largest Files and Free Up Space rows (plays local or cloud video muted, or shows photo).
private struct MediaItemPeekView: View {
    let item: MediaItem
    @State private var player: AVPlayer?
    @State private var streaming: StreamingAsset?
    @State private var image: PlatformImage?

    private var isVideo: Bool { (item.duration ?? 0) > 0 }

    var body: some View {
        ZStack {
            Color.black
            if let player {
                VideoPlayer(player: player)
                    .disabled(true)
            } else if let image {
                Image(platformImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                ProgressView().tint(.white)
            }
        }
        .frame(width: 320, height: 220)
        .task(id: item.id) {
            let env = AppEnvironment.shared
            let localId = item.localIdentifier
            let localAsset: PHAsset? = await Task.detached(priority: .userInitiated) {
                guard let id = localId else { return nil }
                return env.photos.asset(localIdentifier: id)
            }.value

            if let asset = localAsset {
                image = await Task.detached(priority: .userInitiated) {
                    await env.photos.image(for: asset, targetSize: CGSize(width: 640, height: 440))
                }.value
            } else {
                image = try? await env.media.thumbnail(for: item)
            }

            guard isVideo, !Task.isCancelled else { return }
            if let asset = localAsset, let avItem = await MediaItemVideoLoader.localPlayerItem(for: asset), !Task.isCancelled {
                let p = AVPlayer(playerItem: avItem)
                p.isMuted = true
                player = p
                p.play()
            } else if !Task.isCancelled {
                let role = item.hasStreamingCopy ? "sp" : "o"
                let s = StreamingAsset(item: item, role: role, reader: env.reader)
                streaming = s
                let p = AVPlayer(playerItem: AVPlayerItem(asset: s.asset))
                p.isMuted = true
                player = p
                p.play()
            }
        }
        .onDisappear {
            player?.pause()
            player = nil
            streaming?.cancel()
            streaming = nil
        }
    }
}

/// Full preview sheet for Largest Files and Free Up Space items (supports local and cloud videos & photos).
private struct MediaItemPreviewSheet: View {
    let item: MediaItem
    let onRemove: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var streaming: StreamingAsset?
    @State private var image: PlatformImage?
    @State private var failed = false

    private var isVideo: Bool { (item.duration ?? 0) > 0 }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ZStack {
                    Color.black
                    if let player {
                        VideoPlayer(player: player)
                    } else if let image {
                        Image(platformImage: image)
                            .resizable()
                            .scaledToFit()
                    } else if failed {
                        ContentUnavailableView(
                            isVideo ? "Couldn't load video" : "Couldn't load photo",
                            systemImage: isVideo ? "video.slash" : "photo",
                            description: Text("Check your connection and try again.")
                        )
                        .foregroundStyle(.white)
                    } else {
                        ProgressView().tint(.white)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.filename)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text(Format.bytes(item.fileSize + (item.pairedVideoSize ?? 0)))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let onRemove {
                        Button(role: .destructive) {
                            onRemove()
                        } label: {
                            Label("Remove…", systemImage: "trash")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(DS.ColorToken.destructive)
                    }
                }
                .padding()
                .background(.bar)
            }
            .navigationTitle(isVideo ? "Video Preview" : "Photo Preview")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 540, minHeight: 420)
        #endif
        .task(id: item.id) {
            let env = AppEnvironment.shared
            let localId = item.localIdentifier
            let localAsset: PHAsset? = await Task.detached(priority: .userInitiated) {
                guard let id = localId else { return nil }
                return env.photos.asset(localIdentifier: id)
            }.value

            if isVideo {
                if let asset = localAsset, let avItem = await MediaItemVideoLoader.localPlayerItem(for: asset), !Task.isCancelled {
                    let p = AVPlayer(playerItem: avItem)
                    player = p
                    p.play()
                    return
                }
                guard !Task.isCancelled else { return }
                let role = item.hasStreamingCopy ? "sp" : "o"
                let s = StreamingAsset(item: item, role: role, reader: env.reader)
                streaming = s
                let p = AVPlayer(playerItem: AVPlayerItem(asset: s.asset))
                player = p
                p.play()
            } else {
                if let asset = localAsset {
                    let localImg = await Task.detached(priority: .userInitiated) {
                        await env.photos.image(for: asset, targetSize: CGSize(width: 1400, height: 1400))
                    }.value
                    if let localImg {
                        image = localImg
                        return
                    }
                }
                if let thumb = try? await env.media.thumbnail(for: item) {
                    image = thumb
                }
                if let url = try? await env.media.original(for: item),
                   let full = await Task.detached(priority: .userInitiated, operation: {
                       CloudMediaService.downsampled(url, maxPixel: 1800)
                   }).value {
                    image = full
                } else if image == nil && !Task.isCancelled {
                    failed = true
                }
            }
        }
        .onDisappear {
            player?.pause()
            player = nil
            streaming?.cancel()
            streaming = nil
        }
    }
}

private enum MediaItemVideoLoader {
    static func localPlayerItem(for asset: PHAsset) async -> AVPlayerItem? {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .automatic
        let requestBox = PhotoRequestBox<PHImageRequestID> { PHImageManager.default().cancelImageRequest($0) }
        let resumeLock = NSLock()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                var resumed = false
                let id = PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in
                    let shouldResume = resumeLock.withLock { () -> Bool in
                        guard !resumed else { return false }
                        resumed = true
                        return true
                    }
                    if shouldResume { cont.resume(returning: item) }
                }
                requestBox.set(id)
            }
        } onCancel: {
            requestBox.cancel()
        }
    }
}
