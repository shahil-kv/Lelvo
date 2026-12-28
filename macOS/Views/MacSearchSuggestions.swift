import SwiftUI
import LelvoCore

/// Under an empty search field on the Mac: recent searches, then places and months as photos, then kinds, laid out in
/// wide grids like Photos for Mac. The data is the iPhone's (`SearchModel`); only the layout differs.
struct MacSearchSuggestions: View {
    @ObservedObject var search: SearchModel
    @ObservedObject private var plus = PlusStore.shared
    @State private var expanded: Set<SearchSuggestions.Category> = []
    @State private var showPlusPaywall = false
    private static let place: CGFloat = 132
    private static let month = CGSize(width: 196, height: 130)
    /// Two rows of places and one of months fit most windows before Show More.
    private static let shownPlaces = 14
    private static let shownMonths = 8

    var body: some View {
        let s = search.suggestions
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if !search.recent.isEmpty { recentSection }
                if !s.places.isEmpty {
                    section("Places", category: .place, items: s.places, shown: Self.shownPlaces,
                            size: CGSize(width: Self.place, height: Self.place))
                }
                if !s.months.isEmpty {
                    section("Months", category: .month, items: s.months, shown: Self.shownMonths, size: Self.month)
                }
                if !s.kinds.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        header("Media Types")
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 180, maximum: 260), spacing: 10)], alignment: .leading, spacing: 10) {
                            ForEach(s.kinds) { item in KindTile(item: item) { search.choose(item.title) } }
                        }
                    }
                }
                if PlusStore.offered && PlusReleaseFlags.smartSearch, !plus.isPlus { smartSearchCard }
                Text(search.status).font(.callout).foregroundStyle(.secondary)
            }
            .padding(24)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $showPlusPaywall) { PlusPaywallView(context: .smartSearch) }
    }

    private func header(_ title: String, @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Spacer()
            trailing()
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            header("Recent") {
                Button("Clear") { withAnimation(Motion.standard) { search.clearRecent() } }.buttonStyle(.link)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(search.recent.prefix(12), id: \.self) { text in
                        Button { search.choose(text) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
                                Text(text).lineLimit(1)
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background(Color.cardBackground, in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(TilePressStyle())
                        .contextMenu {
                            Button("Remove from Recent") { withAnimation(Motion.standard) { search.removeRecent(text) } }
                        }
                    }
                }
            }
        }
    }

    private func section(_ title: String, category: SearchSuggestions.Category, items: [SearchSuggestions.Item],
                         shown: Int, size: CGSize) -> some View {
        let open = expanded.contains(category)
        return VStack(alignment: .leading, spacing: 10) {
            header(title) {
                if items.count > shown {
                    Button(open ? "Show Less" : "Show More") {
                        withAnimation(Motion.standard) { if open { expanded.remove(category) } else { expanded.insert(category) } }
                    }
                    .buttonStyle(.link)
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: size.width, maximum: size.width), spacing: 12)], alignment: .leading, spacing: 12) {
                ForEach(open ? items : Array(items.prefix(shown))) { item in
                    SuggestionTile(item: item, cover: search.covers[item.coverId], width: size.width, height: size.height) {
                        search.choose(item.title)
                    }
                }
            }
        }
    }

    private var smartSearchCard: some View {
        Button { showPlusPaywall = true } label: {
            SurfaceCard(padding: DS.Spacing.md, radius: DS.Radius.md) {
                HStack(spacing: DS.Spacing.sm) {
                    Image(systemName: "sparkle.magnifyingglass")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(DS.ColorToken.brand)
                        .frame(width: 34, height: 34)
                        .background(DS.ColorToken.brandSoft, in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Smart Search").font(.headline)
                            PlusBadge()
                        }
                        Text("Find by text and things in a photo").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 520)
    }
}
