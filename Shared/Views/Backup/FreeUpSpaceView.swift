import SwiftUI
import Photos
import LelvoCore

struct FreeUpSpaceView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var candidates: [MediaItem] = []
    @State private var verified: [MediaItem] = []
    @State private var verifying = false
    @State private var checked = 0
    @State private var cancelFlag = CancelFlag()
    @State private var deleting = false
    @State private var deleteStatus: String?
    @State private var result: GalleryAlert?
    /// What the last removal freed, shown in place (rolling up) instead of in an alert.
    @State private var freed: (count: Int, bytes: Int64)?
    @State private var shownBytes: Int64 = 0
    @State private var burst: CatchingMark.Burst?
    /// The list takes a while on a big library (each photo is looked up in Photos). The button works during it.
    @State private var loadTask: Task<Void, Never>?
    @State private var verifyTask: Task<Void, Never>?
    @State private var isVisible = false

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
                        Text("Freed from \(freed.count.formatted()) item\(freed.count == 1 ? "" : "s"). They're still in \(StorageWords.current.yourLibrary) and in Lelvo. Empty Recently Deleted in Photos to get the space back now.")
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
                Text("Before anything is offered, Lelvo checks in \(StorageWords.current.name) that every part of it is really there. Items not fully backed up, or edited after their backup, are never offered.")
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
                    ForEach(verified.prefix(200)) { item in
                        LabeledContent(item.filename, value: Format.bytes(item.fileSize + (item.pairedVideoSize ?? 0)))
                    }
                    if verified.count > 200 { Text("…and \(verified.count - 200) more").foregroundStyle(.secondary) }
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
    }

    @ViewBuilder private var actions: some View {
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
                Button(removeTitle, role: .destructive) { Task { await delete() } }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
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
        Button(role: .destructive) { Task { await delete() } } label: { Label(removeTitle, systemImage: "trash") }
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
