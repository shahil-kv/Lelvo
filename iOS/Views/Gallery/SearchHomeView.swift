import SwiftUI
import LelvoCore

/// Search before anything is typed, like Photos and Google Photos: recent searches, then places and months as photos,
/// then kinds of photo. Everything here was worked out by `SearchModel` off the main thread; this only lays it out.
struct SearchHomeView: View {
    @ObservedObject var search: SearchModel
    @ObservedObject private var pro = ProStore.shared
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showProPaywall = false
    @State private var seeAll: SearchSuggestions.Category?
    @ScaledMetric(relativeTo: .subheadline) private var placeSide: CGFloat = 112
    @ScaledMetric(relativeTo: .subheadline) private var monthWidth: CGFloat = 176
    private static let shownPlaces = 12
    private static let shownMonths = 8

    private var suggestions: SearchSuggestions { search.suggestions }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                if !search.recent.isEmpty { recentSection }
                if !suggestions.places.isEmpty { placesSection }
                if !suggestions.months.isEmpty { monthsSection }
                if !suggestions.kinds.isEmpty { kindsSection }
                if ProStore.offered, !pro.isPro { smartSearchCard }
                Text(search.status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
            }
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.immediately)
        .navigationDestination(item: $seeAll) { category in
            AllSuggestionsView(search: search, category: category) { title in
                seeAll = nil
                search.choose(title)
            }
        }
        .sheet(isPresented: $showProPaywall) { ProPaywallView() }
    }

    // MARK: - Sections

    private func header(_ title: String, seeAll category: SearchSuggestions.Category? = nil,
                        @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Spacer()
            trailing()
            if let category { Button("See All") { seeAll = category } }
        }
        .padding(.horizontal, 16)
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            header("Recent") {
                Button("Clear") { withAnimation(Motion.standard) { search.clearRecent() } }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(search.recent.prefix(10), id: \.self) { text in
                        Button { search.choose(text) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
                                Text(text).foregroundStyle(.primary).lineLimit(1)
                            }
                            .font(.subheadline)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 36)
                            .background(Color.cardBackground, in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(TilePressStyle())
                        .accessibilityLabel(text)
                        .accessibilityHint("Searches again")
                        .contextMenu {
                            Button(role: .destructive) {
                                withAnimation(Motion.standard) { search.removeRecent(text) }
                            } label: {
                                Label("Remove from Recent", systemImage: "xmark")
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    /// Two rows of square photo tiles once there are enough places to fill them, one row before that.
    private var placesSection: some View {
        let places = Array(suggestions.places.prefix(Self.shownPlaces))
        let side = min(placeSide, 160)
        let rows = places.count >= 6 ? 2 : 1
        return VStack(alignment: .leading, spacing: 12) {
            header("Places", seeAll: suggestions.places.count > places.count ? .place : nil)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(rows: Array(repeating: GridItem(.fixed(side), spacing: 8), count: rows), spacing: 8) {
                    ForEach(places) { item in
                        SuggestionTile(item: item, cover: search.covers[item.coverId], width: side, height: side) {
                            search.choose(item.title)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var monthsSection: some View {
        let months = Array(suggestions.months.prefix(Self.shownMonths))
        let width = min(monthWidth, 260)
        return VStack(alignment: .leading, spacing: 12) {
            header("Months", seeAll: suggestions.months.count > months.count ? .month : nil)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(months) { item in
                        SuggestionTile(item: item, cover: search.covers[item.coverId], width: width, height: (width * 0.66).rounded()) {
                            search.choose(item.title)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var kindsSection: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 1 : 2)
        return VStack(alignment: .leading, spacing: 12) {
            header("Media Types")
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(suggestions.kinds) { item in
                    KindTile(item: item) { search.choose(item.title) }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private var smartSearchCard: some View {
        Button { showProPaywall = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "sparkle.magnifyingglass")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 36, height: 36)
                    .background(DS.ColorToken.brandSoft, in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Smart Search").font(.headline).foregroundStyle(.primary)
                        ProBadge()
                    }
                    Text("Find by text and things in a photo").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(14)
            .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
        }
        .buttonStyle(TilePressStyle())
        .padding(.horizontal, 16)
    }
}

/// Every place or month (Search → See All), as a grid of the same tiles.
private struct AllSuggestionsView: View {
    @ObservedObject var search: SearchModel
    let category: SearchSuggestions.Category
    let choose: (String) -> Void

    private var items: [SearchSuggestions.Item] {
        category == .month ? search.suggestions.months : search.suggestions.places
    }

    var body: some View {
        GeometryReader { proxy in
            let spacing: CGFloat = 8
            let usable = proxy.size.width - 32
            // Places: squares about 110 pt wide, at least three across. Months: wider cards, at least two across.
            let target: CGFloat = category == .month ? 170 : 110
            let count = max(category == .month ? 2 : 3, Int((usable + spacing) / (target + spacing)))
            let width = ((usable - spacing * CGFloat(count - 1)) / CGFloat(count)).rounded(.down)
            let height = category == .month ? (width * 0.66).rounded() : width
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: spacing), count: count), spacing: spacing) {
                    ForEach(items) { item in
                        SuggestionTile(item: item, cover: search.covers[item.coverId], width: width, height: height) {
                            choose(item.title)
                        }
                    }
                }
                .padding(16)
            }
        }
        .navigationTitle(category == .month ? "Months" : "Places")
        .navigationBarTitleDisplayMode(.inline)
    }
}
