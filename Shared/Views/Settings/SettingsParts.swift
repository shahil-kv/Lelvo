import SwiftUI
import LelvoCore

/// The top of Settings: who is signed in and which library is open, modeled on Apple Settings' account header.
struct AccountCard: View {
    let name: String
    let storage: String
    let library: String
    let storageKind: StorageKind

    @ScaledMetric(relativeTo: .title2) private var avatar: CGFloat = 48

    var body: some View {
        HStack(spacing: 13) {
            StorageProviderIcon(kind: storageKind, size: avatar)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if name != "Not connected" && name != "…" {
                        Circle()
                            .fill(DS.ColorToken.verified)
                            .frame(width: 7, height: 7)
                    }
                    Text("\(storage) · \(library)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

/// The end of Settings: monochrome community/social row and a quiet colophon with version.
struct SettingsFooter: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 6) {
                socialLink(AppLinks.discord, label: "Discord") { DiscordGlyph() }
                socialLink(AppLinks.community, label: "Telegram") { TelegramGlyph() }
                socialLink(AppLinks.whatsappCommunity, label: "WhatsApp") { WhatsAppGlyph() }
                socialLink(AppLinks.instagram, label: "Instagram") { InstagramGlyph() }
                socialLink(AppLinks.xProfile, label: "X") { XGlyph() }
                socialLink(AppLinks.repository, label: "GitHub") { GitHubGlyph() }
            }

            VStack(spacing: 4) {
                LelvoMark().fill(Brand.gradient(for: scheme))
                    .frame(width: 34, height: 34 / LelvoMark.aspectRatio)
                    .accessibilityHidden(true)
                Text("Version \(Bundle.main.displayVersion) · Free and open source")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 12)
        .padding(.bottom, 12)
    }

    private func socialLink<S: Shape>(_ url: URL, label: String, @ViewBuilder glyph: () -> S) -> some View {
        Link(destination: url) {
            glyph()
                .fill(Color.primary.opacity(0.75), style: FillStyle(eoFill: true))
                .frame(width: 20, height: 20)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

// MARK: - Monochrome 24×24 social glyphs (even-odd filled, zero external assets)

struct TelegramGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24, sy = rect.height / 24
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy) }
        var p = Path()
        p.move(to: pt(21.6, 3.8))
        p.addLine(to: pt(2.4, 11.2))
        p.addCurve(to: pt(2.5, 13.0), control1: pt(1.4, 11.6), control2: pt(1.5, 12.7))
        p.addLine(to: pt(7.4, 14.5))
        p.addLine(to: pt(18.6, 7.5))
        p.addCurve(to: pt(19.1, 7.9), control1: pt(19.1, 7.2), control2: pt(19.5, 7.5))
        p.addLine(to: pt(10.1, 16.0))
        p.addLine(to: pt(9.8, 20.3))
        p.addCurve(to: pt(10.9, 20.1), control1: pt(9.8, 20.9), control2: pt(10.5, 20.6))
        p.addLine(to: pt(13.4, 17.7))
        p.addLine(to: pt(18.1, 21.1))
        p.addCurve(to: pt(19.7, 20.1), control1: pt(18.9, 21.7), control2: pt(19.5, 21.3))
        p.addLine(to: pt(22.5, 5.2))
        p.addCurve(to: pt(21.6, 3.8), control1: pt(22.8, 4.0), control2: pt(22.2, 3.5))
        p.closeSubpath()
        return p
    }
}

struct WhatsAppGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24, sy = rect.height / 24
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy) }
        var p = Path()
        // Outer speech bubble ring
        p.move(to: pt(12.0, 2.0))
        p.addCurve(to: pt(2.0, 12.0), control1: pt(6.5, 2.0), control2: pt(2.0, 6.5))
        p.addCurve(to: pt(3.5, 17.3), control1: pt(2.0, 14.0), control2: pt(2.6, 15.8))
        p.addLine(to: pt(2.1, 22.0))
        p.addLine(to: pt(7.0, 20.6))
        p.addCurve(to: pt(12.0, 22.0), control1: pt(8.5, 21.5), control2: pt(10.2, 22.0))
        p.addCurve(to: pt(22.0, 12.0), control1: pt(17.5, 22.0), control2: pt(22.0, 17.5))
        p.addCurve(to: pt(12.0, 2.0), control1: pt(22.0, 6.5), control2: pt(17.5, 2.0))
        p.closeSubpath()
        // Inner cutout
        p.move(to: pt(12.0, 3.9))
        p.addCurve(to: pt(20.1, 12.0), control1: pt(16.5, 3.9), control2: pt(20.1, 7.5))
        p.addCurve(to: pt(12.0, 20.1), control1: pt(20.1, 16.5), control2: pt(16.5, 20.1))
        p.addCurve(to: pt(7.4, 18.7), control1: pt(10.3, 20.1), control2: pt(8.7, 19.6))
        p.addLine(to: pt(4.7, 19.4))
        p.addLine(to: pt(5.5, 16.8))
        p.addCurve(to: pt(3.9, 12.0), control1: pt(4.5, 15.4), control2: pt(3.9, 13.8))
        p.addCurve(to: pt(12.0, 3.9), control1: pt(3.9, 7.5), control2: pt(7.5, 3.9))
        p.closeSubpath()
        // Phone handset inside
        p.move(to: pt(9.5, 7.8))
        p.addCurve(to: pt(8.2, 8.2), control1: pt(9.1, 7.4), control2: pt(8.5, 7.7))
        p.addCurve(to: pt(7.7, 10.6), control1: pt(7.6, 8.9), control2: pt(7.4, 9.8))
        p.addCurve(to: pt(13.4, 16.3), control1: pt(8.5, 12.9), control2: pt(11.1, 15.5))
        p.addCurve(to: pt(15.8, 15.8), control1: pt(14.2, 16.6), control2: pt(15.1, 16.4))
        p.addCurve(to: pt(16.2, 14.5), control1: pt(16.3, 15.5), control2: pt(16.6, 14.9))
        p.addLine(to: pt(14.6, 13.5))
        p.addCurve(to: pt(13.6, 13.7), control1: pt(14.2, 13.3), control2: pt(13.8, 13.4))
        p.addLine(to: pt(13.0, 14.3))
        p.addCurve(to: pt(9.7, 11.0), control1: pt(11.6, 13.6), control2: pt(10.4, 12.4))
        p.addLine(to: pt(10.3, 10.4))
        p.addCurve(to: pt(10.5, 9.4), control1: pt(10.6, 10.2), control2: pt(10.7, 9.8))
        p.addLine(to: pt(9.5, 7.8))
        p.closeSubpath()
        return p
    }
}

private struct InstagramGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24, sy = rect.height / 24
        var p = Path()
        // Outer rounded square
        p.addRoundedRect(in: CGRect(x: rect.minX + 2.5 * sx, y: rect.minY + 2.5 * sy, width: 19 * sx, height: 19 * sy),
                         cornerSize: CGSize(width: 5.5 * sx, height: 5.5 * sy))
        // Inner cutout
        p.addRoundedRect(in: CGRect(x: rect.minX + 4.4 * sx, y: rect.minY + 4.4 * sy, width: 15.2 * sx, height: 15.2 * sy),
                         cornerSize: CGSize(width: 3.8 * sx, height: 3.8 * sy))
        // Camera lens outer & inner
        p.addEllipse(in: CGRect(x: rect.minX + 7.2 * sx, y: rect.minY + 7.2 * sy, width: 9.6 * sx, height: 9.6 * sy))
        p.addEllipse(in: CGRect(x: rect.minX + 9.0 * sx, y: rect.minY + 9.0 * sy, width: 6.0 * sx, height: 6.0 * sy))
        // Flash dot
        p.addEllipse(in: CGRect(x: rect.minX + 16.0 * sx, y: rect.minY + 5.8 * sy, width: 2.2 * sx, height: 2.2 * sy))
        return p
    }
}

private struct XGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24, sy = rect.height / 24
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy) }
        var p = Path()
        // Outer X mark
        p.move(to: pt(18.244, 2.25))
        p.addLine(to: pt(21.552, 2.25))
        p.addLine(to: pt(14.325, 10.51))
        p.addLine(to: pt(22.827, 21.75))
        p.addLine(to: pt(16.17, 21.75))
        p.addLine(to: pt(10.956, 14.933))
        p.addLine(to: pt(4.99, 21.75))
        p.addLine(to: pt(1.68, 21.75))
        p.addLine(to: pt(9.41, 12.915))
        p.addLine(to: pt(1.254, 2.25))
        p.addLine(to: pt(8.08, 2.25))
        p.addLine(to: pt(12.793, 8.481))
        p.addLine(to: pt(18.244, 2.25))
        p.closeSubpath()
        // Inner diagonal cutout
        p.move(to: pt(17.083, 19.77))
        p.addLine(to: pt(18.916, 19.77))
        p.addLine(to: pt(7.084, 4.126))
        p.addLine(to: pt(5.117, 4.126))
        p.closeSubpath()
        return p
    }
}

private struct GitHubGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24, sy = rect.height / 24
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy) }
        var p = Path()
        p.move(to: pt(12.0, 2.0))
        p.addCurve(to: pt(2.0, 12.2), control1: pt(6.48, 2.0), control2: pt(2.0, 6.58))
        p.addCurve(to: pt(8.84, 21.88), control1: pt(2.0, 16.7), control2: pt(4.87, 20.52))
        p.addCurve(to: pt(9.5, 21.4), control1: pt(9.34, 21.97), control2: pt(9.5, 21.66))
        p.addLine(to: pt(9.5, 19.65))
        p.addCurve(to: pt(6.14, 18.28), control1: pt(6.73, 20.26), control2: pt(6.14, 18.28))
        p.addCurve(to: pt(5.04, 16.84), control1: pt(5.68, 17.1), control2: pt(5.04, 16.84))
        p.addCurve(to: pt(5.12, 16.58), control1: pt(4.12, 16.2), control2: pt(5.12, 16.58))
        p.addCurve(to: pt(6.65, 17.63), control1: pt(6.12, 16.65), control2: pt(6.65, 17.63))
        p.addCurve(to: pt(9.58, 18.3), control1: pt(7.54, 19.2), control2: pt(8.98, 18.74))
        p.addCurve(to: pt(10.22, 17.08), control1: pt(9.67, 17.64), control2: pt(9.92, 17.2))
        p.addCurve(to: pt(5.68, 12.1), control1: pt(7.98, 16.82), control2: pt(5.68, 15.95))
        p.addCurve(to: pt(6.7, 9.35), control1: pt(5.68, 11.0), control2: pt(6.06, 10.1))
        p.addCurve(to: pt(6.8, 6.62), control1: pt(6.6, 9.1), control2: pt(6.26, 8.05))
        p.addCurve(to: pt(9.55, 7.66), control1: pt(6.8, 6.62), control2: pt(7.64, 6.35))
        p.addCurve(to: pt(14.45, 7.66), control1: pt(11.15, 7.21), control2: pt(12.85, 7.21))
        p.addCurve(to: pt(17.2, 6.62), control1: pt(16.36, 6.35), control2: pt(17.2, 6.62))
        p.addCurve(to: pt(17.3, 9.35), control1: pt(17.74, 8.05), control2: pt(17.4, 9.1))
        p.addCurve(to: pt(18.32, 12.1), control1: pt(17.94, 10.1), control2: pt(18.32, 11.0))
        p.addCurve(to: pt(13.78, 17.08), control1: pt(18.32, 15.96), control2: pt(16.02, 16.82))
        p.addCurve(to: pt(14.5, 19.0), control1: pt(14.18, 17.42), control2: pt(14.5, 18.08))
        p.addLine(to: pt(14.5, 21.4))
        p.addCurve(to: pt(15.16, 21.88), control1: pt(14.5, 21.66), control2: pt(14.66, 21.97))
        p.addCurve(to: pt(22.0, 12.2), control1: pt(19.13, 20.52), control2: pt(22.0, 16.7))
        p.addCurve(to: pt(12.0, 2.0), control1: pt(22.0, 6.58), control2: pt(17.52, 2.0))
        p.closeSubpath()
        return p
    }
}

struct DiscordGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24, sy = rect.height / 24
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy) }
        var p = Path()
        // Outer Clyde silhouette (24×24 viewBox)
        p.move(to: pt(20.32, 4.37))
        p.addCurve(to: pt(15.43, 2.85), control1: pt(18.79, 3.67), control2: pt(17.15, 3.16))
        p.addCurve(to: pt(14.77, 4.19), control1: pt(15.22, 3.23), control2: pt(14.97, 3.74))
        p.addCurve(to: pt(9.24, 4.19), control1: pt(12.93, 3.92), control2: pt(11.08, 3.92))
        p.addCurve(to: pt(8.57, 2.85), control1: pt(9.03, 3.74), control2: pt(8.78, 3.23))
        p.addCurve(to: pt(3.68, 4.37), control1: pt(6.85, 3.16), control2: pt(5.21, 3.67))
        p.addCurve(to: pt(1.5, 17.64), control1: pt(0.56, 9.04), control2: pt(-0.28, 13.59))
        p.addCurve(to: pt(7.49, 20.66), control1: pt(3.56, 19.16), control2: pt(5.56, 20.08))
        p.addCurve(to: pt(8.77, 18.59), control1: pt(7.95, 20.03), control2: pt(8.36, 19.36))
        p.addCurve(to: pt(6.75, 17.63), control1: pt(8.06, 18.32), control2: pt(7.39, 17.99))
        p.addCurve(to: pt(7.25, 17.24), control1: pt(6.92, 17.51), control2: pt(7.09, 17.38))
        p.addCurve(to: pt(16.75, 17.24), control1: pt(10.39, 18.69), control2: pt(13.62, 18.69))
        p.addCurve(to: pt(17.25, 17.63), control1: pt(16.92, 17.38), control2: pt(17.08, 17.51))
        p.addCurve(to: pt(15.23, 18.59), control1: pt(16.61, 17.99), control2: pt(15.94, 18.32))
        p.addCurve(to: pt(16.51, 20.66), control1: pt(15.64, 19.36), control2: pt(16.05, 20.03))
        p.addCurve(to: pt(22.5, 17.64), control1: pt(18.44, 20.08), control2: pt(20.44, 19.16))
        p.addCurve(to: pt(20.32, 4.37), control1: pt(24.08, 12.95), control2: pt(23.16, 8.44))
        p.closeSubpath()
        // Left & right eye cutouts (even-odd filled)
        p.addEllipse(in: CGRect(x: rect.minX + 6.9 * sx, y: rect.minY + 11.4 * sy, width: 3.1 * sx, height: 3.4 * sy))
        p.addEllipse(in: CGRect(x: rect.minX + 14.0 * sx, y: rect.minY + 11.4 * sy, width: 3.1 * sx, height: 3.4 * sy))
        return p
    }
}
