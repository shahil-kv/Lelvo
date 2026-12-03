import SwiftUI
import LelvoCore

/// The pieces Search is built from on iPhone and Mac: photo tiles for places and months, tiles for kinds, and the
/// suggestion rows shown while typing. Covers come from the grid's thumbnail cache, so a cover seen in the grid shows
/// at once.
extension SearchSuggestions.Item {
    var symbol: String {
        switch category {
        case .place: "mappin.and.ellipse"
        case .month: "calendar"
        case .kind:
            switch kind {
            case .videos: "video"
            case .favorites: "heart"
            case .screenshots: "camera.viewfinder"
            case .livePhotos: "livephoto"
            case nil: "photo"
            }
        }
    }

    var categoryLabel: String {
        switch category {
        case .place: "Place"
        case .month: "Month"
        case .kind: "Media type"
        }
    }
}

/// A cover filling its frame, starting from whatever the cache already has so a tile that scrolls back in never flashes.
struct SuggestionCover: View {
    let entry: GalleryEntry?
    let symbol: String
    /// Longest side in points; the thumbnail is asked for at this size times the screen scale.
    let points: CGFloat
    @Environment(\.displayScale) private var scale
    @State private var image: PlatformImage?

    init(entry: GalleryEntry?, symbol: String, points: CGFloat) {
        self.entry = entry
        self.symbol = symbol
        self.points = points
        let initial: PlatformImage? = entry.flatMap { e in
            if let cached = ThumbnailPipeline.shared.cached(e)?.image { return cached }
            if let item = e.item {
                if let mem = AppEnvironment.shared.media.cachedThumbnail(for: item) { return mem }
                if let disk = AppEnvironment.shared.media.diskCachedThumbnail(for: item) { return disk }
            }
            if let hash = e.placeholderHash, let blur = ThumbHashImages.shared.cached(hash) { return blur }
            return nil
        }
        _image = State(initialValue: initial)
    }

    var body: some View {
        Color.cardBackground
            .overlay {
                if let image {
                    Image(platformImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: symbol).font(.title2).foregroundStyle(.secondary)
                }
            }
            .clipped()
            .task(id: entry?.id) {
                guard let entry else { image = nil; return }
                if let asset = entry.asset {
                    for await img in ThumbnailPipeline.shared.images(for: entry, pixels: ThumbnailPipeline.bucket(points * scale)) {
                        image = img
                    }
                    _ = asset
                    return
                }
                guard let item = entry.item else { return }
                let env = AppEnvironment.shared
                if image == nil, let hash = entry.placeholderHash, let blur = await ThumbHashImages.shared.image(for: hash) {
                    image = blur
                }
                // Load cloud covers directly at high priority (never stalled by grid fling deferral), with one retry
                // on transient failure so place/month tiles don't stay stuck on the pin icon.
                for attempt in 0..<2 {
                    if Task.isCancelled { return }
                    if let img = try? await env.media.thumbnail(for: item, urgent: true, priority: 28) {
                        image = img
                        return
                    }
                    if attempt == 0 { try? await Task.sleep(nanoseconds: 1_500_000_000) }
                }
            }
            .accessibilityHidden(true)
    }
}

/// A place or month: its newest photo with the name on it, like the place tiles in Photos and Google Photos.
struct SuggestionTile: View {
    let item: SearchSuggestions.Item
    let cover: GalleryEntry?
    let width: CGFloat
    let height: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            SuggestionCover(entry: cover, symbol: item.symbol, points: max(width, height))
                .frame(width: width, height: height)
                .overlay(alignment: .bottomLeading) {
                    // Scrim only behind the words, so the photo stays bright. Without a photo the words use the normal
                    // text colour on the plain fill.
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(cover == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.white))
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, 9)
                        .padding(.bottom, 8)
                        .padding(.top, 24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background {
                            if cover != nil {
                                LinearGradient(colors: [.black.opacity(0), .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
                            }
                        }
                }
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
        }
        .buttonStyle(TilePressStyle())
        .accessibilityLabel(item.title)
        .accessibilityHint("Searches for \(item.title)")
    }
}

/// A kind of photo: its symbol and name.
struct KindTile: View {
    let item: SearchSuggestions.Item
    let action: () -> Void
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 52

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: item.symbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 26)
                Text(item.title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
        }
        .buttonStyle(TilePressStyle())
        .accessibilityLabel(item.title)
        .accessibilityHint("Searches for \(item.title)")
    }
}

/// A suggestion while typing: cover, name and what it is. Choosing it fills in the field.
struct SuggestionMatchRow: View {
    let item: SearchSuggestions.Item
    let cover: GalleryEntry?
    let action: () -> Void
    @ScaledMetric(relativeTo: .body) private var thumb: CGFloat = 44

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Group {
                    if item.category == .kind {
                        Image(systemName: item.symbol)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.tint)
                            .frame(width: thumb, height: thumb)
                            .background(Color.cardBackground)
                    } else {
                        SuggestionCover(entry: cover, symbol: item.symbol, points: thumb).frame(width: thumb, height: thumb)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(.body).foregroundStyle(.primary).lineLimit(1)
                    Text(item.categoryLabel).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.left")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityLabel("\(item.title), \(item.categoryLabel)")
    }
}

/// Tiles give a little under the finger, like Photos; with Reduce Motion they only dim.
struct TilePressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(Motion.tap, value: configuration.isPressed)
    }
}

/// Rows highlight while held, like a list row.
private struct RowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color.cardBackground : .clear)
            .animation(Motion.tap, value: configuration.isPressed)
    }
}
