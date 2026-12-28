import SwiftUI
import LelvoCore

/// Search in the sidebar, like Photos for Mac: suggestions under an empty field, matching photos as a grid while typing.
struct MacSearchView: View {
    @EnvironmentObject private var search: SearchModel
    @ObservedObject private var plus = PlusStore.shared
    @State private var showPlusPaywall = false

    var body: some View {
        Group {
            if !search.isSearching {
                MacSearchSuggestions(search: search)
            } else if search.needsPlusForQuery {
                VStack(spacing: DS.Spacing.md) {
                    Image(systemName: "sparkle.magnifyingglass")
                        .font(.title.weight(.semibold))
                        .foregroundStyle(DS.ColorToken.brand)
                        .frame(width: 56, height: 56)
                        .background(DS.ColorToken.brandSoft, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    HStack(spacing: 6) {
                        Text("Smart Search")
                            .font(.title3.weight(.bold))
                        PlusBadge()
                    }
                    Text("“\(search.query)” matches text or scenes in your photos. Places, dates, and albums stay free.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 340)
                    Button("Unlock Smart Search") { showPlusPaywall = true }
                        .buttonStyle(.borderedProminent)
                }
                .padding(DS.Spacing.xl)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !search.results.isEmpty {
                VStack(spacing: 0) {
                    if !search.matches.isEmpty {
                        HStack(spacing: 8) {
                            ForEach(search.matches) { item in
                                SuggestionMatchRow(item: item, cover: search.covers[item.coverId]) { search.choose(item.title) }
                                    .frame(maxWidth: 280)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)
                        Divider()
                    }
                    MacGalleryView(item: .search, filter: .matching(title: search.query, ids: search.results))
                }
            } else if search.isPending {
                Color.clear
            } else {
                EmptyStateView(systemImage: "magnifyingglass", title: "No Results",
                               message: (PlusStore.offered && PlusReleaseFlags.smartSearch)
                                   ? "Try a place, a month or year, or something in the photo."
                                   : "Try a place, a month or year, or a media type.")
            }
        }
        .navigationTitle("Search")
        .searchable(text: $search.query, placement: .toolbar,
                    prompt: plus.isPlus ? "Places, dates, things, text" : "Places, dates, media types")
        .onChange(of: search.query) { _, _ in search.run() }
        .onChange(of: plus.isPlus) { _, _ in search.run() }
        .onSubmit(of: .search) { search.submit() }
        .onAppear { search.load() }
        .sheet(isPresented: $showPlusPaywall) { PlusPaywallView(context: .smartSearch) }
    }
}
