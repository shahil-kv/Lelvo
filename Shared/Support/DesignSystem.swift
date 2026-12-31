import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Shared design tokens and lightweight visual primitives for iOS and macOS.
/// Built around Lelvo's Electric Violet brand identity (`design/tokens.json`, `docs/DESIGN.md`)
/// and native platform surfaces. No heavy effects, no main-thread work.
enum DS {
    enum Spacing {
        static let xxs: CGFloat = 4
        static let xs: CGFloat = 8
        static let sm: CGFloat = 12
        static let md: CGFloat = 16
        static let lg: CGFloat = 20
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    enum Radius {
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
    }

    enum ColorToken {
        /// Lelvo's Electric Violet (`AccentColor` asset: #4E01F1 light / #9B7BFF dark) for icons, links, and borders.
        static var brand: Color { Color.brandAccent }
        /// High-contrast filled violet for primary buttons with white text (#4E01F1 light / #6E3DFF dark, WCAG AA).
        static var brandFill: Color {
            #if os(macOS)
            Color(nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(srgbRed: 0.43, green: 0.24, blue: 1.0, alpha: 1)
                    : NSColor(srgbRed: 0.306, green: 0.004, blue: 0.945, alpha: 1)
            })
            #else
            Color(uiColor: UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor(red: 0.43, green: 0.24, blue: 1.0, alpha: 1)
                    : UIColor(red: 0.306, green: 0.004, blue: 0.945, alpha: 1)
            })
            #endif
        }
        /// Soft brand wash for subtle icon badges and active highlights.
        static var brandSoft: Color { Color.brandAccent.opacity(0.12) }

        /// Neutral grouped surface that adapts natively to iOS and macOS light/dark appearances.
        static var surface: Color {
            #if os(macOS)
            Color(nsColor: .controlBackgroundColor)
            #else
            Color(.secondarySystemGroupedBackground)
            #endif
        }

        /// Subtle secondary surface for nested pills, metric tiles, and code cells.
        static var surfaceSubtle: Color {
            #if os(macOS)
            Color(nsColor: .quaternarySystemFill)
            #else
            Color(.tertiarySystemFill)
            #endif
        }

        /// Hairline separator for quiet visual boundaries on desktop and cards.
        static var hairline: Color {
            #if os(macOS)
            Color(nsColor: .separatorColor).opacity(0.55)
            #else
            Color(.separator).opacity(0.45)
            #endif
        }

        static var verified: Color { .green }
        static var attention: Color { .orange }
        static var destructive: Color { .red }
    }
}

/// Compact semantic status pill used in headers, inspectors, and backup summaries.
struct StatusPill: View {
    let text: String
    let symbol: String
    let tint: Color

    var body: some View {
        // Explicit HStack instead of Label: SwiftUI Form injects a LabelStyle that collapses the title text on iOS.
        HStack(spacing: 5) {
            Image(systemName: symbol)
            Text(text)
        }
        .font(.caption.weight(.semibold))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(tint.opacity(0.12), in: Capsule())
    }
}

/// Quiet desktop/mobile surface card: native grouped surface on iOS, hairline border on macOS only.
struct SurfaceCard<Content: View>: View {
    var padding: CGFloat = DS.Spacing.md
    var radius: CGFloat = DS.Radius.lg
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .background(DS.ColorToken.surface, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            #if os(macOS)
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(DS.ColorToken.hairline, lineWidth: 0.75)
            )
            #endif
    }
}

/// Optically centered primary/secondary action button that never shifts off-center inside SwiftUI List rows.
/// Replaces raw `Label` inside `.buttonStyle(.borderedProminent)` (which clips/offsets icons in iOS inset Lists).
struct PrimaryActionButton: View {
    enum Style { case prominent, secondary, destructive }

    let title: String
    var symbol: String? = nil
    var style: Style = .prominent
    var busy: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(foreground)
                } else if let symbol {
                    Image(systemName: symbol)
                        .font(.body.weight(.semibold))
                }
                Text(title)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 48)
            .padding(.horizontal, 16)
            .background(background, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }

    private var foreground: Color {
        switch style {
        case .prominent: .white
        case .secondary: .primary
        case .destructive: DS.ColorToken.destructive
        }
    }

    private var background: Color {
        switch style {
        case .prominent: DS.ColorToken.brandFill
        case .secondary: DS.ColorToken.surfaceSubtle
        case .destructive: DS.ColorToken.destructive.opacity(0.14)
        }
    }
}

/// Clickable compact metric tile for Backup dashboards (macOS 4-up strip, iOS 2x2 grid).
struct MetricTile: View {
    let title: String
    let value: Int
    let symbol: String
    let tint: Color
    var action: (() -> Void)? = nil

    @State private var hovering = false

    var body: some View {
        Group {
            if let action {
                Button(action: action) { tileBody }
                    .buttonStyle(.plain)
            } else {
                tileBody
            }
        }
        #if os(macOS)
        .onHover { hovering = $0 }
        #endif
    }

    private var tileBody: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
                Spacer(minLength: 0)
                if action != nil {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            Text(value.formatted())
                .font(.title2.weight(.semibold).monospacedDigit())
                .foregroundStyle(.primary)
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DS.Spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                .fill(hovering ? DS.ColorToken.surfaceSubtle : DS.ColorToken.surface)
        )
        #if os(macOS)
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                .strokeBorder(DS.ColorToken.hairline, lineWidth: 0.75)
        )
        #endif
        .contentShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Clean section heading for custom scrollable desktop canvases (Backup, Settings).
struct SectionHeading: View {
    let title: String
    var detail: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            if let detail {
                Spacer()
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .accessibilityAddTraits(.isHeader)
    }
}
