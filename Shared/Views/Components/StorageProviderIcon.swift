import SwiftUI
import LelvoCore

/// Lelvo's signature rounded-square brand tile (matching the app icon & Plus paywall) paired with a crisp badge.
/// Keeps the brand unmistakable on hero onboarding, library, and recovery screens while staying Apple-native.
struct LelvoLockMark: View {
    var height: CGFloat = 52
    var tint: Color = DS.ColorToken.brand
    var badgeSymbol: String = "lock.fill"
    var badgeBackground: Color? = nil

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let tile = max(44, height)
        let corner = tile * 0.27
        let badgeColor = badgeBackground ?? tint
        ZStack(alignment: .bottomTrailing) {
            ZStack {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(tint == DS.ColorToken.brand ? AnyShapeStyle(Brand.gradient) : AnyShapeStyle(tint.gradient))
                    .frame(width: tile, height: tile)
                LelvoMark()
                    .fill(.white)
                    .aspectRatio(LelvoMark.aspectRatio, contentMode: .fit)
                    .frame(width: tile * 0.62)
            }
            .overlay(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.14 : 0), lineWidth: 0.75)
            )

            Image(systemName: badgeSymbol)
                .font(.system(size: max(9, tile * 0.20), weight: .bold))
                .foregroundStyle(.white)
                .padding(4.5)
                .background(Circle().fill(badgeColor))
                .overlay(Circle().strokeBorder(Color.screenBackground, lineWidth: 2))
                .offset(x: 5, y: 5)
        }
        .padding(.bottom, 4)
        .accessibilityHidden(true)
    }
}

/// Crisp, native vector logos for each storage provider (Google Drive, Telegram, Dropbox, OneDrive, S3/Custom).
/// Rendered purely with SwiftUI `Path` so they stay razor-sharp at any scale in light and dark mode with zero assets.
struct StorageProviderIcon: View {
    let kind: StorageKind
    var size: CGFloat = 36

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(tileBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06), lineWidth: 0.5)
                )

            mark
                .frame(width: size * 0.62, height: size * 0.62)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var tileBackground: Color {
        switch kind {
        case .telegram:
            return Color(red: 0.16, green: 0.67, blue: 0.93)
        case .drive, .dropbox, .onedrive:
            return colorScheme == .dark ? Color.white.opacity(0.11) : Color.white
        case .s3, .webdav:
            return Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.07)
        case .lelvoCloud:
            return DS.ColorToken.brandSoft
        }
    }

    @ViewBuilder
    private var mark: some View {
        switch kind {
        case .drive:
            GoogleDriveMark()
        case .telegram:
            TelegramMark()
        case .dropbox:
            DropboxMark()
        case .onedrive:
            OneDriveMark()
        case .s3:
            Image(systemName: "externaldrive.badge.icloud")
                .font(.system(size: size * 0.45, weight: .semibold))
                .foregroundStyle(.primary)
        case .webdav:
            Image(systemName: "server.rack")
                .font(.system(size: size * 0.45, weight: .semibold))
                .foregroundStyle(.primary)
        case .lelvoCloud:
            Image(systemName: "lock.icloud.fill")
                .font(.system(size: size * 0.45, weight: .semibold))
                .foregroundStyle(DS.ColorToken.brand)
        }
    }
}

/// Google Drive 3-ribbon triangle mark.
private struct GoogleDriveMark: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let px: (CGFloat) -> CGFloat = { $0 / 24.0 * w }
            let py: (CGFloat) -> CGFloat = { $0 / 24.0 * h }

            ZStack {
                // Left green ribbon
                Path { p in
                    p.move(to: CGPoint(x: px(8.2), y: py(3.2)))
                    p.addLine(to: CGPoint(x: px(11.9), y: py(9.6)))
                    p.addLine(to: CGPoint(x: px(5.6), y: py(20.4)))
                    p.addLine(to: CGPoint(x: px(1.9), y: py(14.1)))
                    p.closeSubpath()
                }
                .fill(Color(red: 0.15, green: 0.66, blue: 0.36))

                // Top-right yellow ribbon
                Path { p in
                    p.move(to: CGPoint(x: px(8.2), y: py(3.2)))
                    p.addLine(to: CGPoint(x: px(15.8), y: py(3.2)))
                    p.addLine(to: CGPoint(x: px(22.1), y: py(14.1)))
                    p.addLine(to: CGPoint(x: px(14.5), y: py(14.1)))
                    p.closeSubpath()
                }
                .fill(Color(red: 0.99, green: 0.74, blue: 0.02))

                // Bottom blue ribbon
                Path { p in
                    p.move(to: CGPoint(x: px(9.2), y: py(14.1)))
                    p.addLine(to: CGPoint(x: px(22.1), y: py(14.1)))
                    p.addLine(to: CGPoint(x: px(18.4), y: py(20.4)))
                    p.addLine(to: CGPoint(x: px(5.6), y: py(20.4)))
                    p.closeSubpath()
                }
                .fill(Color(red: 0.26, green: 0.52, blue: 0.96))

                // Corner green-blue fold accent
                Path { p in
                    p.move(to: CGPoint(x: px(5.6), y: py(20.4)))
                    p.addLine(to: CGPoint(x: px(9.2), y: py(14.1)))
                    p.addLine(to: CGPoint(x: px(1.9), y: py(14.1)))
                    p.closeSubpath()
                }
                .fill(Color(red: 0.07, green: 0.53, blue: 0.29))

                // Right red-amber fold accent
                Path { p in
                    p.move(to: CGPoint(x: px(14.5), y: py(14.1)))
                    p.addLine(to: CGPoint(x: px(22.1), y: py(14.1)))
                    p.addLine(to: CGPoint(x: px(18.4), y: py(20.4)))
                    p.closeSubpath()
                }
                .fill(Color(red: 0.16, green: 0.42, blue: 0.87))
            }
        }
    }
}

/// Telegram white paper-plane mark on its sky-blue tile.
private struct TelegramMark: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let px: (CGFloat) -> CGFloat = { $0 / 24.0 * w }
            let py: (CGFloat) -> CGFloat = { $0 / 24.0 * h }

            Path { p in
                p.move(to: CGPoint(x: px(21.4), y: py(3.8)))
                p.addLine(to: CGPoint(x: px(2.3), y: py(11.3)))
                p.addLine(to: CGPoint(x: px(8.2), y: py(13.5)))
                p.addLine(to: CGPoint(x: px(18.2), y: py(7.2)))
                p.addLine(to: CGPoint(x: px(10.5), y: py(14.8)))
                p.addLine(to: CGPoint(x: px(10.5), y: py(19.6)))
                p.addLine(to: CGPoint(x: px(13.9), y: py(16.4)))
                p.addLine(to: CGPoint(x: px(18.4), y: py(19.7)))
                p.closeSubpath()
            }
            .fill(.white)
        }
    }
}

/// Dropbox 5-diamond open-box vector mark.
private struct DropboxMark: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let px: (CGFloat) -> CGFloat = { $0 / 24.0 * w }
            let py: (CGFloat) -> CGFloat = { $0 / 24.0 * h }

            let blue = Color(red: 0.0, green: 0.38, blue: 1.0)
            let diamonds: [[(CGFloat, CGFloat)]] = [
                // Top-left
                [(7.0, 2.6), (12.0, 5.8), (7.0, 9.0), (2.0, 5.8)],
                // Top-right
                [(17.0, 2.6), (22.0, 5.8), (17.0, 9.0), (12.0, 5.8)],
                // Middle-left
                [(7.0, 9.0), (12.0, 12.2), (7.0, 15.4), (2.0, 12.2)],
                // Middle-right
                [(17.0, 9.0), (22.0, 12.2), (17.0, 15.4), (12.0, 12.2)],
                // Bottom-center
                [(12.0, 13.4), (17.0, 16.6), (12.0, 19.8), (7.0, 16.6)],
            ]

            ZStack {
                ForEach(0..<diamonds.count, id: \.self) { idx in
                    let pts = diamonds[idx]
                    Path { p in
                        p.move(to: CGPoint(x: px(pts[0].0), y: py(pts[0].1)))
                        for pt in pts.dropFirst() {
                            p.addLine(to: CGPoint(x: px(pt.0), y: py(pt.1)))
                        }
                        p.closeSubpath()
                    }
                    .fill(blue)
                }
            }
        }
    }
}

/// Microsoft OneDrive layered blue cloud vector mark.
private struct OneDriveMark: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let px: (CGFloat) -> CGFloat = { $0 / 24.0 * w }
            let py: (CGFloat) -> CGFloat = { $0 / 24.0 * h }

            ZStack {
                // Back deep-blue cloud lobe
                Circle()
                    .fill(Color(red: 0.01, green: 0.36, blue: 0.72))
                    .frame(width: px(10.8), height: py(10.8))
                    .position(x: px(10.0), y: py(10.2))

                // Right mid-blue cloud lobe
                Circle()
                    .fill(Color(red: 0.06, green: 0.49, blue: 0.85))
                    .frame(width: px(9.2), height: py(9.2))
                    .position(x: px(16.6), y: py(13.2))

                // Left sky-blue lobe
                Circle()
                    .fill(Color(red: 0.16, green: 0.62, blue: 0.94))
                    .frame(width: px(8.0), height: py(8.0))
                    .position(x: px(6.2), y: py(14.5))

                // Bright foreground base
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.16, green: 0.62, blue: 0.94),
                                Color(red: 0.25, green: 0.74, blue: 0.98),
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: px(18.6), height: py(6.8))
                    .position(x: px(11.9), y: py(15.4))
            }
        }
    }
}
