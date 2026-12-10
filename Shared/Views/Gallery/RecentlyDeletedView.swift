import SwiftUI
import LelvoCore

/// Items deleted from the cloud, kept for 30 days like Photos' Recently Deleted (`CloudTrash`).
struct RecentlyDeletedView: View {
    @State private var items: [MediaItem] = []
    @State private var selecting = false
    @State private var selection = Set<String>()
    @State private var confirmDelete: [MediaItem]?
    @State private var busyMessage: String?
    @State private var reloadTask: Task<Void, Never>?
    @State private var alert: GalleryAlert?
    @State private var unlocked = !BiometricGate.canEvaluate
    @State private var unlocking = false
    @State private var authError: String?
    @State private var didAutoPrompt = false

    private var selected: [MediaItem] { items.filter { selection.contains($0.id) } }

    var body: some View {
        Group {
            if !unlocked {
                ContentUnavailableView {
                    Label("Recently Deleted", systemImage: "lock.fill")
                } description: {
                    Text("Unlock with \(BiometricGate.biometryTitle) to view deleted items.")
                } actions: {
                    Button {
                        Task { await unlockTrash() }
                    } label: {
                        if unlocking { ProgressView() } else { Text("Unlock with \(BiometricGate.biometryTitle)") }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(unlocking)
                    if let authError {
                        Text(authError).font(.footnote).foregroundStyle(DS.ColorToken.destructive)
                    }
                }
            } else if items.isEmpty {
                ContentUnavailableView("No Recently Deleted Items", systemImage: "trash",
                                       description: Text("Items you delete from your backup stay here for 30 days before they're removed from \(StorageWords.current.yourLibrary)."))
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: DS.Spacing.xs) {
                        Image(systemName: "clock")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text("Items stay here for 30 days, then they're removed from \(StorageWords.current.yourLibrary). Photos still on this \(Device.name) aren't affected.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, DS.Spacing.md)
                    .padding(.vertical, 10)
                    .background(DS.ColorToken.surfaceSubtle.opacity(0.6))
                    Divider()
                    TrashGrid(items: items, selecting: selecting, selection: $selection) { id in
                        if !selecting { selecting = true }
                        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
                    }
                }
                #if !os(macOS)
                .safeAreaInset(edge: .bottom) { actionBar }
                #endif
            }
        }
        .navigationTitle("Recently Deleted")
        .inlineNavigationTitle()
        .toolbar {
            if unlocked, !items.isEmpty {
                #if os(macOS)
                ToolbarItemGroup(placement: .primaryAction) {
                    let targets = selecting && !selection.isEmpty ? selected : items
                    let all = !(selecting && !selection.isEmpty)
                    Button(all ? "Recover All" : "Recover (\(targets.count))") { Task { await recover(targets) } }
                        .disabled(busyMessage != nil)
                    Button(all ? "Delete All" : "Delete (\(targets.count))", role: .destructive) { confirmDelete = targets }
                        .disabled(busyMessage != nil)
                    Button(selecting ? "Done" : "Select") {
                        selecting.toggle()
                        selection.removeAll()
                    }
                }
                #else
                ToolbarItem(placement: .primaryAction) {
                    Button(selecting ? "Done" : "Select") {
                        selecting.toggle()
                        selection.removeAll()
                    }
                }
                #endif
            }
        }
        .overlay {
            if let busyMessage {
                ZStack {
                    Color.black.opacity(0.2).ignoresSafeArea().contentShape(Rectangle())
                    ProgressView(busyMessage)
                        .padding(20)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete from \(StorageWords.current.name)", role: .destructive) {
                if let doomed = confirmDelete { Task { await delete(doomed) } }
            }
        } message: {
            Text("This can't be undone. Photos still on this \(Device.name) aren't affected.")
        }
        .alert(item: $alert) { a in Alert(title: Text(a.title), message: Text(a.message)) }
        .task {
            if !unlocked && !didAutoPrompt && BiometricGate.canEvaluate {
                didAutoPrompt = true
                await unlockTrash()
            }
            await reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: LibraryStore.didChange)) { _ in
            reloadTask?.cancel()
            reloadTask = Task {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                await reload()
            }
        }
        .onDisappear {
            reloadTask?.cancel()
            if BiometricGate.canEvaluate {
                unlocked = false
                didAutoPrompt = false
            }
        }
    }

    private func unlockTrash() async {
        guard !unlocking else { return }
        unlocking = true
        authError = nil
        defer { unlocking = false }
        do {
            try await BiometricGate.unlock(reason: "View Recently Deleted")
            unlocked = true
            Haptics.success()
        } catch BiometricGate.Failure.cancelled {
            // Quiet — user can tap Unlock again.
        } catch {
            authError = (error as? LocalizedError)?.errorDescription ?? "Couldn't unlock. Try again."
            Haptics.error()
        }
    }

    private var deleteTitle: String {
        let n = confirmDelete?.count ?? 0
        return n == 1 ? "Delete this item from \(StorageWords.current.yourLibrary)?" : "Delete \(n) items from \(StorageWords.current.yourLibrary)?"
    }

    private var actionBar: some View {
        let targets = selecting && !selection.isEmpty ? selected : items
        let all = !(selecting && !selection.isEmpty)
        return HStack {
            Button(all ? "Recover All" : "Recover") { Task { await recover(targets) } }
            Spacer()
            Button(all ? "Delete All" : "Delete", role: .destructive) { confirmDelete = targets }
                .foregroundStyle(.red)
        }
        .disabled(busyMessage != nil)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private func reload() async {
        items = await Task.detached(priority: .userInitiated) { GalleryActions.trashedItems() }.value
        selection.formIntersection(items.map(\.id))
        // Emptied from another device: the button that ends selecting is gone with the items.
        if items.isEmpty { selecting = false }
    }

    private func recover(_ targets: [MediaItem]) async {
        busyMessage = "Recovering…"
        defer { busyMessage = nil }
        do {
            try await Task.detached(priority: .userInitiated) { _ = try await GalleryActions.recover(targets) }.value
            Haptics.success()
            selection.removeAll()
            selecting = false
        } catch let err as TrashError {
            selection.removeAll()
            selecting = false
            if case .alreadyGone(let gone) = err, gone < targets.count {
                alert = GalleryAlert(title: "Some items were already deleted", message: err.localizedDescription)
            } else {
                alert = GalleryAlert(title: "Couldn't recover", message: err.localizedDescription)
            }
        } catch {
            alert = GalleryAlert(title: "Couldn't recover", message: error.localizedDescription)
        }
    }

    private func delete(_ targets: [MediaItem]) async {
        busyMessage = "Deleting…"
        defer { busyMessage = nil }
        do {
            try await Task.detached(priority: .userInitiated) { try await GalleryActions.deletePermanently(targets) }.value
            Haptics.success()
            selection.removeAll()
            selecting = false
        } catch {
            Haptics.error()
            alert = GalleryAlert(title: "Couldn't delete", message: error.localizedDescription)
        }
    }
}

/// One tile of Recently Deleted. Tapping and swiping are the grid's (`TrashGrid`, one for each platform).
struct TrashTile: View {
    let item: MediaItem
    let selecting: Bool
    let isSelected: Bool

    var body: some View {
        let days = CloudTrash.daysLeft(item)
        Color.tileBackground
            .aspectRatio(1, contentMode: .fit)
            .overlay { TrashThumbnail(item: item).id(item.id) }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                Text(days <= 0 ? "< 1 day" : (days == 1 ? "1 day" : "\(days) days"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.6), radius: 2)
                    .padding(5)
            }
            .overlay(alignment: .bottomTrailing) {
                if selecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? Color.accentColor : .white)
                        .background(Circle().fill(isSelected ? .white : .black.opacity(0.2)))
                        .padding(5)
                }
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(item.kind == .video ? "Video" : "Photo"), \(Format.date(item.creationDate, style: .long, time: .short)), \(days <= 0 ? "less than 1 day" : (days == 1 ? "1 day" : "\(days) days")) left")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct TrashThumbnail: View {
    let item: MediaItem
    @State private var image: PlatformImage?

    var body: some View {
        ZStack {
            if let image { Image(platformImage: image).resizable().scaledToFill() }
        }
        .task(id: item.id) { image = try? await AppEnvironment.shared.media.thumbnail(for: item) }
    }
}
