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
                            personTile(cluster)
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

                Text("Face grouping runs privately on photos stored on this device. Cloud photos are never downloaded for AI.")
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
            ZStack {
                Circle()
                    .fill(Color.secondary.opacity(0.16))
                    .frame(width: 84, height: 84)
                Image(systemName: cluster.isHidden ? "eye.slash" : "person.crop.circle.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(cluster.isHidden ? .secondary : .primary)
            }
            Text(cluster.name ?? "Add name")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(cluster.name == nil ? .secondary : .primary)
                .lineLimit(1)
            Text("\(cluster.photoKeys.count) \(cluster.photoKeys.count == 1 ? "photo" : "photos")")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onTapGesture {
            if !plus.isPlus {
                showPaywall = true
            } else {
                draftName = cluster.name ?? ""
                renamingCluster = cluster
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "person.2.crop.square.stack")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("No people grouped yet")
                .font(.headline)
            Text("People & Pets groups faces privately on your device once on-device face embeddings are enabled.")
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
