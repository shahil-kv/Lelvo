import SwiftUI
import LelvoCore

/// The top of an album, like Ente's redesigned albums: its newest photo large, reaching up behind the bars, with the
/// name and dates on it, then Play and Map. Small albums get the name and dates as plain text. Lives in the grid's
/// scroll view (`NativePhotoGrid.header`), outside SwiftUI's environment, so it sets its own tint.
struct AlbumHeaderView: View {
    let title: String
    let facts: AlbumHeaderFacts
    let play: () -> Void
    let map: () -> Void
    @Environment(\.gridHeaderTopInset) private var topInset
    private static let coverHeight: CGFloat = 300

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if facts.showsCover { cover } else { plainTitle }
            buttons
        }
        .tint(Color.brandAccent)
    }

    private var cover: some View {
        SuggestionCover(entry: facts.cover, symbol: "photo.on.rectangle", points: 440)
            .frame(maxWidth: .infinity)
            .frame(height: Self.coverHeight + topInset)
            .overlay(alignment: .top) {
                // Keeps the back button and the bar's buttons readable over a bright sky.
                LinearGradient(colors: [.black.opacity(0.32), .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: topInset + 44)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.largeTitle.bold())
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                    if !facts.detail.isEmpty {
                        Text(facts.detail)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white.opacity(0.88))
                            .lineLimit(2)
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.top, 56)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LinearGradient(colors: [.black.opacity(0), .black.opacity(0.6)], startPoint: .top, endPoint: .bottom))
            }
            .clipped()
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
    }

    private var plainTitle: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.largeTitle.bold()).lineLimit(2)
            if !facts.detail.isEmpty {
                Text(facts.detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, topInset + 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var buttons: some View {
        let canPlay = facts.story != nil
        if canPlay || facts.hasPlaces {
            HStack(spacing: 12) {
                if canPlay {
                    Button(action: play) {
                        Label("Play", systemImage: "play.fill").padding(.horizontal, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityHint("Plays the album's best photos as a story")
                }
                if facts.hasPlaces {
                    Button(action: map) {
                        Label("Map", systemImage: "map").padding(.horizontal, 6)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityHint("Shows where these photos were taken")
                }
            }
            .font(.body.weight(.semibold))
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)
        } else {
            Color.clear.frame(height: 10)
        }
    }
}
