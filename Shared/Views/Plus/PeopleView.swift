import SwiftUI
import LelvoCore

/// Step 10 (Plus): Native People & Pets browser.
/// Powered by `PeopleClustering` + `PeopleOverrides` (name, merge, hide/ignore, cover photo, split "Not this person").
/// Runs strictly on local device photos (never downloads Telegram or Google Drive cloud files for ML).
struct PeopleView: View {
    @ObservedObject private var store = PeopleStore.shared
    @ObservedObject private var plus = PlusStore.shared

    @State private var showHidden = false
    @State private var renamingCluster: PersonCluster?
    @State private var draftName = ""
    @State private var mergingCluster: PersonCluster?
    @State private var showPaywall = false

    private var visibleClusters: [PersonCluster] {
        store.clusters.filter { showHidden || !$0.isHidden }
    }

    private let columns = [GridItem(.adaptive(minimum: 100, maximum: 130), spacing: 16)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !plus.isPlus && !store.clusters.isEmpty {
                    Button { showPaywall = true } label: {
                        HStack(spacing: DS.Spacing.sm) {
                            Image(systemName: "person.2")
                                .foregroundStyle(DS.ColorToken.brand)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Renew Lelvo Plus to scan new photos")
                                    .font(.subheadline.weight(.semibold))
                                Text("Your existing groups stay readable here.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            PlusBadge()
                        }
                        .padding(DS.Spacing.sm)
                        .background(DS.ColorToken.surface, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal)
                }

                if store.isScanning, !visibleClusters.isEmpty, let p = store.scanProgress {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Scanning local photos (\(p.done) of \(p.total))…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .padding(.horizontal)
                }

                if visibleClusters.isEmpty {
                    emptyState
                } else {
                    LazyVGrid(columns: columns, spacing: 20) {
                        ForEach(visibleClusters) { cluster in
                            NavigationLink {
                                PersonDetailView(clusterId: cluster.id)
                            } label: {
                                personTile(cluster)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Name person", systemImage: "pencil") {
                                    draftName = cluster.name ?? ""
                                    renamingCluster = cluster
                                }
                                if visibleClusters.count > 1 {
                                    Button("Merge with…", systemImage: "person.2") {
                                        mergingCluster = cluster
                                    }
                                }
                                Button(cluster.isHidden ? "Unhide" : "Hide", systemImage: cluster.isHidden ? "eye" : "eye.slash") {
                                    Haptics.selection()
                                    store.setHidden(clusterId: cluster.id, hidden: !cluster.isHidden)
                                }
                            }
                        }
                    }
                    .padding(.horizontal)
                }

                Text("People and pet grouping runs privately on photos stored on this \(Device.name). Cloud photos are never downloaded for grouping.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                    .padding(.bottom, 24)
            }
            .padding(.top, 12)
        }
        .navigationTitle("People & Pets")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 12) {
                    if store.isScanning {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Scan") {
                            Haptics.selection()
                            if !plus.isPlus { showPaywall = true }
                            else { Task { await store.scanLocalFaces() } }
                        }
                    }
                    if store.clusters.contains(where: \.isHidden) || showHidden {
                        Button(showHidden ? "Hide Ignored" : "Show Hidden") {
                            Haptics.selection()
                            showHidden.toggle()
                        }
                    }
                }
            }
        }
        .alert("Name person or pet", isPresented: Binding(
            get: { renamingCluster != nil },
            set: { if !$0 { renamingCluster = nil } }
        )) {
            TextField("Name", text: $draftName)
            Button("Save") {
                if let c = renamingCluster {
                    store.rename(clusterId: c.id, name: draftName)
                    Haptics.success()
                }
                renamingCluster = nil
            }
            Button("Cancel", role: .cancel) { renamingCluster = nil }
        }
        .sheet(item: $mergingCluster) { source in
            MergePersonSheet(source: source) { target in
                store.merge(source: source, into: target)
                Haptics.success()
                mergingCluster = nil
            } onCancel: {
                mergingCluster = nil
            }
        }
        .sheet(isPresented: $showPaywall) {
            PlusPaywallView(context: .people)
        }
    }

    private func personTile(_ cluster: PersonCluster) -> some View {
        VStack(spacing: 6) {
            PersonAvatarView(
                photoKey: store.coverPhotoKey(for: cluster),
                isHidden: cluster.isHidden
            )
            Text(cluster.name ?? "Add name")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(cluster.name == nil ? .secondary : .primary)
                .lineLimit(1)
            Text("\(cluster.photoKeys.count) \(cluster.photoKeys.count == 1 ? "photo" : "photos")")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "person.2.crop.square.stack")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("No people or pets grouped yet")
                .font(.headline)
            Text("Scan photos on this \(Device.name) to group people and pets privately. Nothing leaves your \(Device.name).")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            if store.isScanning, let p = store.scanProgress {
                ProgressView("Scanning local photos (\(p.done) of \(p.total))…")
                    .monospacedDigit()
                    .padding(.top, 8)
            } else if !plus.isPlus {
                Button("Unlock with Lelvo Plus") { showPaywall = true }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)
            } else {
                Button("Scan local photos") {
                    Task { await store.scanLocalFaces() }
                }
                .buttonStyle(.borderedProminent)
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }
}

private struct MergePersonSheet: View {
    let source: PersonCluster
    let onMerge: (PersonCluster) -> Void
    let onCancel: () -> Void
    @ObservedObject private var store = PeopleStore.shared

    var body: some View {
        NavigationStack {
            List(store.clusters.filter { $0.id != source.id }) { target in
                Button {
                    onMerge(target)
                } label: {
                    HStack(spacing: 12) {
                        PersonAvatarView(photoKey: store.coverPhotoKey(for: target), isHidden: target.isHidden, size: 40)
                        Text(target.name ?? "Unnamed (\(target.photoKeys.count) \(target.photoKeys.count == 1 ? "photo" : "photos"))")
                            .foregroundStyle(.primary)
                        Spacer()
                        Text("\(target.photoKeys.count)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
            .navigationTitle("Merge into…")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 360)
        #endif
    }
}

private struct PersonAvatarView: View {
    let photoKey: String?
    let isHidden: Bool
    var size: CGFloat = 84
    @State private var image: PlatformImage?

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.secondary.opacity(0.16))
                .frame(width: size, height: size)
            if let image, !isHidden {
                Image(platformImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            } else {
                Image(systemName: isHidden ? "eye.slash" : "person.crop.circle.fill")
                    .font(.system(size: size * 0.45))
                    .foregroundStyle(isHidden ? .secondary : .primary)
            }
        }
        .task(id: photoKey) {
            guard let photoKey, !isHidden else { image = nil; return }
            image = await Task.detached(priority: .userInitiated) {
                guard let asset = AppEnvironment.shared.photos.asset(localIdentifier: photoKey) else { return nil }
                return await AppEnvironment.shared.photos.image(for: asset, targetSize: CGSize(width: 240, height: 240))
            }.value
        }
    }
}

/// Photo grid for a single person/pet cluster, with Rename, Merge, Hide, Cover Photo, and "Not this person" actions.
private struct PersonDetailView: View {
    let clusterId: String
    @ObservedObject private var store = PeopleStore.shared
    @State private var showRename = false
    @State private var showMerge = false
    @State private var draftName = ""
    @State private var previewKey: String?

    private var cluster: PersonCluster? {
        store.clusters.first { $0.id == clusterId }
    }

    private let gridColumns = [
        GridItem(.flexible(), spacing: 2),
        GridItem(.flexible(), spacing: 2),
        GridItem(.flexible(), spacing: 2),
    ]

    var body: some View {
        ScrollView {
            if let cluster {
                LazyVGrid(columns: gridColumns, spacing: 2) {
                    ForEach(cluster.photoKeys, id: \.self) { key in
                        PersonPhotoCell(photoKey: key)
                            .onTapGesture { previewKey = key }
                            .contextMenu {
                                Button("Use as cover photo", systemImage: "person.crop.circle") {
                                    store.setCover(clusterId: cluster.id, photoKey: key)
                                    Haptics.success()
                                }
                                Button("Not this person", systemImage: "person.fill.xmark", role: .destructive) {
                                    store.removePhoto(key, from: cluster.id)
                                    Haptics.selection()
                                }
                            }
                    }
                }
            }
        }
        .navigationTitle(cluster?.name ?? "Person")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if let cluster {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Rename", systemImage: "pencil") {
                            draftName = cluster.name ?? ""
                            showRename = true
                        }
                        if store.clusters.count > 1 {
                            Button("Merge with…", systemImage: "person.2") {
                                showMerge = true
                            }
                        }
                        Button(cluster.isHidden ? "Unhide" : "Hide", systemImage: cluster.isHidden ? "eye" : "eye.slash") {
                            store.setHidden(clusterId: cluster.id, hidden: !cluster.isHidden)
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .alert("Name person or pet", isPresented: $showRename) {
            TextField("Name", text: $draftName)
            Button("Save") {
                store.rename(clusterId: clusterId, name: draftName)
                Haptics.success()
            }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $showMerge) {
            if let cluster {
                MergePersonSheet(source: cluster) { target in
                    store.merge(source: cluster, into: target)
                    Haptics.success()
                    showMerge = false
                } onCancel: {
                    showMerge = false
                }
            }
        }
        .sheet(item: Binding(
            get: { previewKey.map(IdentifiedPhotoKey.init) },
            set: { previewKey = $0?.id }
        )) { item in
            PersonPhotoLightbox(photoKey: item.id)
        }
    }
}

private struct IdentifiedPhotoKey: Identifiable { let id: String }

private struct PersonPhotoCell: View {
    let photoKey: String
    @State private var image: PlatformImage?

    var body: some View {
        Color.tileBackground
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(platformImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
            .task(id: photoKey) {
                image = await Task.detached(priority: .userInitiated) {
                    guard let asset = AppEnvironment.shared.photos.asset(localIdentifier: photoKey) else { return nil }
                    return await AppEnvironment.shared.photos.image(for: asset, targetSize: CGSize(width: 360, height: 360))
                }.value
            }
    }
}

private struct PersonPhotoLightbox: View {
    let photoKey: String
    @Environment(\.dismiss) private var dismiss
    @State private var image: PlatformImage?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let image {
                    Image(platformImage: image).resizable().scaledToFit()
                } else {
                    ProgressView().tint(.white)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task(id: photoKey) {
                image = await Task.detached(priority: .userInitiated) {
                    guard let asset = AppEnvironment.shared.photos.asset(localIdentifier: photoKey) else { return nil }
                    return await AppEnvironment.shared.photos.image(for: asset, targetSize: CGSize(width: 1800, height: 1800))
                }.value
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 460)
        #endif
    }
}
