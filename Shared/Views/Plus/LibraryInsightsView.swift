import SwiftUI
import LelvoCore

/// Native Apple Library Insights & Offline Travel Mode screen (Phase 11, Plus).
/// Computes year-by-year photo counts, storage breakdown, and geotagged counts off the main thread,
/// strictly excluding Locked Folder items, and caches favorite cloud photos locally when Offline Travel Mode is on.
struct LibraryInsightsView: View {
    @ObservedObject private var plus = PlusStore.shared
    @AppStorage("travel.pinFavorites") private var pinFavorites = false
    @State private var report: LibraryInsightsReport?
    @State private var loading = true
    @State private var favoriteCloudItems: [MediaItem] = []
    @State private var cachedFavorites = 0
    @State private var isCaching = false
    @State private var cacheProgress: (done: Int, total: Int)?
    @State private var cacheError: String?
    @State private var cacheTask: Task<Void, Never>?
    @State private var showPaywall = false

    var body: some View {
        Form {
            if loading {
                Section {
                    HStack(spacing: DS.Spacing.sm) {
                        ProgressView()
                        Text("Calculating library stats…")
                            .foregroundStyle(.secondary)
                    }
                }
            } else if let report, report.totalItems == 0 {
                Section("Overview") {
                    Text("Back up your photos to see your library totals, size by year, and location stats here.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if let report {
                Section("Overview") {
                    LabeledContent("Total items") {
                        Text(report.totalItems.formatted()).monospacedDigit()
                    }
                    LabeledContent("Total size") {
                        Text(Format.bytes(report.totalBytes)).monospacedDigit()
                    }
                    LabeledContent("Photos") {
                        Text(report.photoCount.formatted()).monospacedDigit()
                    }
                    if report.livePhotoCount > 0 {
                        LabeledContent("Live Photos") {
                            Text(report.livePhotoCount.formatted()).monospacedDigit()
                        }
                    }
                    LabeledContent("Videos") {
                        Text(report.videoCount.formatted()).monospacedDigit()
                    }
                    LabeledContent("With location") {
                        Text(report.geotaggedCount.formatted()).monospacedDigit()
                    }
                }

                if !report.byYear.isEmpty {
                    let maxCount = max(report.byYear.map(\.itemCount).max() ?? 1, 1)
                    Section("By year") {
                        ForEach(report.byYear) { row in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(String(row.year))
                                        .font(.subheadline.weight(.semibold).monospacedDigit())
                                    Spacer()
                                    Text("\(row.itemCount.formatted()) · \(Format.bytes(row.totalBytes))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                GeometryReader { geo in
                                    let ratio = CGFloat(row.itemCount) / CGFloat(maxCount)
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(DS.ColorToken.surfaceSubtle)
                                        Capsule()
                                            .fill(DS.ColorToken.brand)
                                            .frame(width: max(6, geo.size.width * ratio))
                                    }
                                }
                                .frame(height: 6)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }

            Section {
                Toggle("Pin Favorites for offline travel", isOn: Binding(
                    get: { pinFavorites },
                    set: { on in
                        Haptics.selection()
                        if on && !plus.isPlus {
                            showPaywall = true
                        } else {
                            pinFavorites = on
                            if on {
                                startCachingFavorites()
                            } else {
                                cacheTask?.cancel()
                                isCaching = false
                                cacheProgress = nil
                                cacheError = nil
                            }
                        }
                    }
                ))

                if pinFavorites && plus.isPlus {
                    if isCaching, let p = cacheProgress {
                        HStack(spacing: DS.Spacing.sm) {
                            ProgressView().controlSize(.small)
                            Text("Caching favorite photos (\(p.done) of \(p.total))…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    } else if favoriteCloudItems.isEmpty {
                        Label("All favorite photos are already on this \(Device.name)", systemImage: "checkmark.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(DS.ColorToken.verified)
                    } else {
                        HStack {
                            Label(
                                cachedFavorites >= favoriteCloudItems.count
                                    ? "All \(favoriteCloudItems.count.formatted()) cloud favorites cached"
                                    : "\(cachedFavorites.formatted()) of \(favoriteCloudItems.count.formatted()) cloud favorites cached",
                                systemImage: cachedFavorites >= favoriteCloudItems.count ? "checkmark.circle.fill" : "icloud.and.arrow.down"
                            )
                            .font(.footnote)
                            .foregroundStyle(cachedFavorites >= favoriteCloudItems.count ? DS.ColorToken.verified : .secondary)
                            .monospacedDigit()
                            Spacer()
                            if cachedFavorites < favoriteCloudItems.count {
                                Button("Cache now") { startCachingFavorites() }
                                    .font(.footnote.weight(.semibold))
                            }
                        }
                    }
                    if let cacheError {
                        Text(cacheError)
                            .font(.caption)
                            .foregroundStyle(DS.ColorToken.destructive)
                    }
                }
            } header: {
                HStack(spacing: 6) {
                    Text("Offline Travel Mode")
                    if !plus.isPlus { PlusBadge() }
                }
            } footer: {
                Text("Downloads your favorite cloud photos into Lelvo's local cache so they stay ready for flights and areas without signal. Locked Folder photos are never cached here.")
            }
        }
        .platformGroupedForm()
        .navigationTitle("Library Insights")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await compute() }
        .onDisappear { cacheTask?.cancel() }
        .sheet(isPresented: $showPaywall) {
            PlusPaywallView(context: .offlineTravel)
        }
    }

    private func compute() async {
        loading = true
        let env = AppEnvironment.shared
        let store = env.store
        let media = env.media
        let pendingLocked = LockedFolderStore.shared.pendingLocalIds
        let localCalendar = Calendar.current
        let (computed, favCloud, cachedCount) = await Task.detached(priority: .utility) { () -> (LibraryInsightsReport, [MediaItem], Int) in
            let all = (try? store.items(status: .backedUp)) ?? []
            // Exclude Locked Folder items from insights and offline travel caching.
            let visible = all.filter { item in
                if item.locked == true { return false }
                if let localId = item.localIdentifier, pendingLocked.contains(localId) { return false }
                return true
            }
            let samples = visible.map { item in
                LibraryInsights.Sample(
                    createdAt: item.creationDate,
                    bytes: item.fileSize + (item.pairedVideoSize ?? 0),
                    isVideo: item.kind == .video,
                    isLivePhoto: item.kind == .livePhoto,
                    hasLocation: item.latitude != nil && item.longitude != nil
                )
            }
            let favs = visible.filter {
                $0.favorite == true && $0.kind != .video && $0.localIdentifier == nil && $0.isViewableFromCloud
            }
            let cached = favs.filter { media?.hasDisplayed($0) == true }.count
            return (LibraryInsights.compute(from: samples, calendar: localCalendar), favs, cached)
        }.value
        report = computed
        favoriteCloudItems = favCloud
        cachedFavorites = cachedCount
        loading = false
        if pinFavorites && plus.isPlus && cachedCount < favCloud.count {
            startCachingFavorites()
        }
    }

    private func startCachingFavorites() {
        guard !isCaching, plus.isPlus, let media = AppEnvironment.shared.media else { return }
        let missing = favoriteCloudItems.filter { !media.hasDisplayed($0) }
        guard !missing.isEmpty else {
            cachedFavorites = favoriteCloudItems.count
            return
        }
        cacheError = nil
        isCaching = true
        cacheProgress = (0, missing.count)
        cacheTask?.cancel()
        cacheTask = Task {
            var failed = 0
            for (idx, item) in missing.enumerated() {
                if Task.isCancelled { break }
                do {
                    _ = try await media.displayed(for: item, priority: 16)
                    cachedFavorites = min(favoriteCloudItems.count, cachedFavorites + 1)
                } catch is CancellationError {
                    break
                } catch {
                    failed += 1
                }
                cacheProgress = (idx + 1, missing.count)
            }
            isCaching = false
            cacheProgress = nil
            if failed > 0 && !Task.isCancelled {
                cacheError = "Couldn't cache \(failed) \(failed == 1 ? "photo" : "photos"). Check your connection and tap Cache now."
            } else if !Task.isCancelled {
                Haptics.success()
            }
        }
    }
}
