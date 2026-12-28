import SwiftUI
import LelvoCore

/// Search tab, like Photos: places, months and kinds as photos under an empty field; while typing, matching suggestions
/// above the matching photos.
struct SearchView: View {
    @EnvironmentObject private var search: SearchModel
    @EnvironmentObject private var gallery: GalleryModel
    @ObservedObject private var plus = PlusStore.shared
    @State private var showPlusPaywall = false
    @State private var seeAll: SearchSuggestions.Category?
    @State private var oldestFirst = false
    @State private var statusChip: StatusChip = .all
    @State private var chipFilteredIds: Set<String> = []
    @State private var chipFiltering = false
    /// Lowers the keyboard after a suggestion is chosen so its photos show, without clearing the field.
    @FocusState private var fieldFocused: Bool

    private enum StatusChip: String, CaseIterable, Identifiable {
        case all = "All"
        case cloudOnly = "Cloud only"
        case notBackedUp = "Not backed up"
        case favorites = "Favorites"
        var id: String { rawValue }
    }

    private struct ChipFilterKey: Equatable {
        let chip: StatusChip
        let results: Set<String>
        let revision: Int
    }

    private var filteredResultIds: Set<String> {
        statusChip == .all ? search.results : chipFilteredIds
    }

    var body: some View {
        NavigationStack {
            Group {
                if search.isSearching {
                    VStack(spacing: 0) {
                        if !search.matches.isEmpty { matchList }
                        results.frame(maxHeight: .infinity)
                    }
                } else {
                    SearchHomeView(search: search, seeAll: $seeAll)
                }
            }
            .navigationTitle("Search")
            .settingsButton()
            // Lives on the root Group (not SearchHomeView) so choosing a Place/Month pops See All immediately
            // even as `search.isSearching` switches the root from SearchHomeView to results.
            .navigationDestination(item: $seeAll) { category in
                AllSuggestionsView(search: search, category: category) { title in
                    seeAll = nil
                    search.choose(title)
                }
            }
            .modifier(SearchField(text: $search.query, focused: $fieldFocused,
                                  prompt: plus.isPlus ? "Places, dates, things, text" : "Places, dates, media types",
                                  submit: { search.submit() }))
            .onChange(of: search.query) { _, newValue in
                if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && statusChip != .all {
                    statusChip = .all
                }
                search.run()
            }
            .onChange(of: plus.isPlus) { _, _ in search.run() }
            .onChange(of: search.choices) { _, _ in fieldFocused = false }
            .onAppear { search.load() }
            .task(id: ChipFilterKey(chip: statusChip, results: search.results, revision: gallery.revision)) {
                let chip = statusChip
                let results = search.results
                guard chip != .all, !results.isEmpty else {
                    chipFilteredIds = results
                    chipFiltering = false
                    return
                }
                chipFiltering = true
                let entries = gallery.entries
                let matched = await Task.detached(priority: .userInitiated) { () -> Set<String> in
                    var out = Set<String>()
                    for e in entries where results.contains(e.id) {
                        switch chip {
                        case .all: out.insert(e.id)
                        case .cloudOnly: if e.isCloudOnly { out.insert(e.id) }
                        case .notBackedUp: if [.phoneOnly, .waiting, .failed].contains(e.badge) { out.insert(e.id) }
                        case .favorites: if e.asset?.isFavorite == true || e.item?.favorite == true { out.insert(e.id) }
                        }
                    }
                    return out
                }.value
                guard !Task.isCancelled else { return }
                chipFilteredIds = matched
                chipFiltering = false
            }
            .sheet(isPresented: $showPlusPaywall) { PlusPaywallView(context: .smartSearch) }
        }
    }

    private var matchList: some View {
        VStack(spacing: 0) {
            ForEach(search.matches) { item in
                SuggestionMatchRow(item: item, cover: search.covers[item.coverId]) { search.choose(item.title) }
                .padding(.horizontal, 16)
            }
            Divider()
        }
        .transition(.opacity)
        .motion(Motion.tap, value: search.matches.map(\.id))
    }

    @ViewBuilder private var results: some View {
        if search.needsPlusForQuery {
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
                Text("“\(search.query)” matches text or scenes in your photos. Places, dates and albums stay free.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
                Button {
                    showPlusPaywall = true
                } label: {
                    Text("Unlock Smart Search")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(DS.Spacing.xl)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if search.results.isEmpty && search.isPending {
            // Results arrive a moment after the last letter; a spinner for that long would only flicker.
            Color.clear
        } else if search.results.isEmpty {
            EmptyStateView(systemImage: "magnifyingglass", title: "No Results",
                           message: (PlusStore.offered && PlusReleaseFlags.smartSearch)
                               ? "Try a place, a month or year, or something in the photo."
                               : "Try a place, a month or year, or a kind of photo.")
        } else {
            let ids = filteredResultIds
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Button {
                            Haptics.selection()
                            withAnimation(.easeInOut(duration: 0.15)) { oldestFirst.toggle() }
                        } label: {
                            Label(oldestFirst ? "Oldest" : "Newest", systemImage: oldestFirst ? "arrow.up" : "arrow.down")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(DS.ColorToken.brandSoft, in: Capsule())
                                .foregroundStyle(DS.ColorToken.brand)
                        }
                        .buttonStyle(.plain)

                        ForEach(StatusChip.allCases) { chip in
                            let on = statusChip == chip
                            Button {
                                Haptics.selection()
                                withAnimation(.easeInOut(duration: 0.15)) { statusChip = chip }
                            } label: {
                                Text(chip.rawValue)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(on ? DS.ColorToken.brand : Color.secondary.opacity(0.12), in: Capsule())
                                    .foregroundStyle(on ? .white : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
                if ids.isEmpty && chipFiltering {
                    Color.clear.frame(maxHeight: .infinity)
                } else if ids.isEmpty {
                    EmptyStateView(systemImage: "line.3.horizontal.decrease.circle", title: "No Matching Photos",
                                   message: "No results match “\(statusChip.rawValue)”. Tap All to see every match.")
                        .frame(maxHeight: .infinity)
                } else {
                    GalleryView(filter: .matching(title: search.query, ids: ids), embedInNavigation: false, oldestFirst: oldestFirst)
                }
            }
        }
    }
}

/// The search field under the title, always showing, like Photos before iOS 26. iOS 26's place for it, at the bottom
/// in a search tab, didn't show any field on iOS 27 (the tab was an ordinary tab and the field never appeared, also
/// reported on Apple's forums, thread 834952), so it stays here until that works. Focus control needs iOS 18.
private struct SearchField: ViewModifier {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let prompt: String
    let submit: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: prompt)
                .searchFocused(focused)
                .onSubmit(of: .search, submit)
        } else {
            content
                .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: prompt)
                .onSubmit(of: .search, submit)
        }
    }
}
