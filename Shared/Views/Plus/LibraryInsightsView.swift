import SwiftUI
import LelvoCore

/// Native Apple Library Insights & Offline Travel Mode screen (Phase 11, Plus).
/// Computes year-by-year photo counts, storage breakdown, and geotagged counts off the main thread.
struct LibraryInsightsView: View {
    @ObservedObject private var plus = PlusStore.shared
    @AppStorage("travel.pinFavorites") private var pinFavorites = false
    @State private var report: LibraryInsightsReport?
    @State private var loading = true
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
            } else if let report {
                Section("Overview") {
                    LabeledContent("Total items", value: report.totalItems.formatted())
                    LabeledContent("Total size", value: Format.bytes(report.totalBytes))
                    LabeledContent("Photos", value: report.photoCount.formatted())
                    if report.livePhotoCount > 0 {
                        LabeledContent("Live Photos", value: report.livePhotoCount.formatted())
                    }
                    LabeledContent("Videos", value: report.videoCount.formatted())
                    LabeledContent("With location", value: report.geotaggedCount.formatted())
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
                        if on && !plus.isPlus {
                            showPaywall = true
                        } else {
                            pinFavorites = on
                        }
                    }
                ))
            } header: {
                HStack(spacing: 6) {
                    Text("Offline Travel Mode")
                    if !plus.isPlus { PlusBadge() }
                }
            } footer: {
                Text("Keeps your favorite cloud photos cached on this \(Device.name) for flights and areas without signal.")
            }
        }
        .platformGroupedForm()
        .navigationTitle("Library Insights")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await compute() }
        .sheet(isPresented: $showPaywall) {
            PlusPaywallView(context: .memoriesThemes)
        }
    }

    private func compute() async {
        loading = true
        let store = AppEnvironment.shared.store
        let computed = await Task.detached(priority: .utility) { () -> LibraryInsightsReport in
            let items = (try? store.items(status: .backedUp)) ?? []
            let samples = items.map { item in
                LibraryInsights.Sample(
                    createdAt: item.creationDate,
                    bytes: item.fileSize + (item.pairedVideoSize ?? 0),
                    isVideo: item.kind == .video,
                    isLivePhoto: item.kind == .livePhoto,
                    hasLocation: item.latitude != nil && item.longitude != nil
                )
            }
            return LibraryInsights.compute(from: samples)
        }.value
        report = computed
        loading = false
    }
}
