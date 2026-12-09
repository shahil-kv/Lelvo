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
                ContentUnavailableView {
                    Label("Smart Search", systemImage: "sparkle.magnifyingglass")
                } description: {
                    Text("“\(search.query)” matches text or things in your photos. That needs Lelvo Plus. Places and dates stay free.")
                } actions: {
                    Button("Unlock Smart Search") { showPlusPaywall = true }
                        .buttonStyle(.borderedProminent)
                }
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
                               message: PlusStore.offered
                                   ? "Try a place, a month or year, or something in the photo."
                                   : "Try a place, a month or year, or a kind of photo.")
            }
        }
        .navigationTitle("Search")
        .searchable(text: $search.query, placement: .toolbar,
                    prompt: plus.isPlus ? "Places, dates, things, text" : "Places, dates, kinds")
        .onChange(of: search.query) { _, _ in search.run() }
        .onChange(of: plus.isPlus) { _, _ in search.run() }
        .onSubmit(of: .search) { search.submit() }
        .onAppear { search.load() }
        .sheet(isPresented: $showPlusPaywall) { PlusPaywallView(context: .smartSearch) }
    }
}
