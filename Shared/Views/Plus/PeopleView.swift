import SwiftUI
import LelvoCore

/// Step 10 (Plus): Native People & Pets browser.
/// Powered by `PeopleClustering` + `PeopleOverrides` (name, merge, hide/ignore, split "Not this person").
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
                                    store.setHidden(clusterId: cluster.id, hidden: !cluster.isHidden)
                                }
                            }
                        }
                    }
                    .padding(.horizontal)
                }

                Text("Face grouping runs privately on photos stored on this \(Device.name). Cloud photos are never downloaded for grouping.")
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
                        ProgressView()
                    } else {
                        Button("Scan") {
                            if !plus.isPlus { showPaywall = true }
                            else { Task { await store.scanLocalFaces() } }
                        }
                    }
                    Button(showHidden ? "Hide Ignored" : "Show Hidden") {
                        showHidden.toggle()
                    }
                }
            }
        }
        .alert("Name person", isPresented: Binding(
            get: { renamingCluster != nil },
            set: { if !$0 { renamingCluster = nil } }
        )) {
            TextField("Name", text: $draftName)
            Button("Save") {
                if let c = renamingCluster {
                    store.rename(clusterId: c.id, name: draftName)
                }
                renamingCluster = nil
            }
            Button("Cancel", role: .cancel) { renamingCluster = nil }
        }
        .sheet(item: $mergingCluster) { source in
            NavigationStack {
                List(store.clusters.filter { $0.id != source.id }) { target in
                    Button {
                        store.merge(source: source, into: target)
                        mergingCluster = nil
                    } label: {
                        HStack {
                            Text(target.name ?? "Unnamed (\(target.photoKeys.count) photos)")
                            Spacer()
                            Text("\(target.photoKeys.count)")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .navigationTitle("Merge into…")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { mergingCluster = nil }
                    }
                }
            }
        }
        .sheet(isPresented: $showPaywall) {
            PlusPaywallView(context: .people)
        }
    }

    private func personTile(_ cluster: PersonCluster) -> some View {
        VStack(spacing: 6) {
            PersonAvatarView(
                photoKey: cluster.photoKeys.first,
                isHidden: cluster.isHidden
            )
            Text(cluster.name ?? "Add name")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(cluster.name == nil ? .secondary : .primary)
                .lineLimit(1)
            Text("\(cluster.photoKeys.count) \(cluster.photoKeys.count == 1 ? "photo" : "photos")")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "person.2.crop.square.stack")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("No people grouped yet")
                .font(.headline)
            Text("Scan photos on this \(Device.name) to group people privately. Nothing leaves your \(Device.name).")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            if store.isScanning, let p = store.scanProgress {
                ProgressView("Scanning local photos (\(p.done) of \(p.total))…")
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

private struct PersonAvatarView: View {
    let photoKey: String?
    let isHidden: Bool
    @State private var image: PlatformImage?

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.secondary.opacity(0.16))
                .frame(width: 84, height: 84)
            if let image, !isHidden {
                Image(platformImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 84, height: 84)
                    .clipShape(Circle())
            } else {
                Image(systemName: isHidden ? "eye.slash" : "person.crop.circle.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(isHidden ? .secondary : .primary)
            }
        }
        .task(id: photoKey) {
            guard let photoKey, !isHidden else { return }
            image = await Task.detached(priority: .userInitiated) {
                guard let asset = AppEnvironment.shared.photos.asset(localIdentifier: photoKey) else { return nil }
                return await AppEnvironment.shared.photos.image(for: asset, targetSize: CGSize(width: 240, height: 240))
            }.value
        }
    }
}

/// Photo grid for a single person cluster, with Rename / Hide actions in the toolbar.
private struct PersonDetailView: View {
    let clusterId: String
    @ObservedObject private var store = PeopleStore.shared
    @State private var showRename = false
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
                        Button(cluster.isHidden ? "Unhide" : "Hide", systemImage: cluster.isHidden ? "eye" : "eye.slash") {
                            store.setHidden(clusterId: cluster.id, hidden: !cluster.isHidden)
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .alert("Name person", isPresented: $showRename) {
            TextField("Name", text: $draftName)
            Button("Save") { store.rename(clusterId: clusterId, name: draftName) }
            Button("Cancel", role: .cancel) {}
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
