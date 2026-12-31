import SwiftUI

/// Once, a moment after the photos first show: Lelvo collects nothing, so it can't see what goes wrong or reach
/// anyone. The founder asks people to tell him in the Lelvo group. Never during setup, never in the demo (App Review).
struct CommunityNoteView: View {
    let onClose: () -> Void
    /// The content's height, so the sheet can be just that tall instead of the whole screen.
    var onHeight: (CGFloat) -> Void = { _ in }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .frame(width: 52, height: 52)
                    .background(Color.accentColor.opacity(0.14), in: Circle())
                    .accessibilityHidden(true)
                Text("Found a bug? Tell me")
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Group {
                    Text("Lelvo collects nothing.").foregroundStyle(.primary).fontWeight(.medium)
                        + Text(" No account with us, no analytics, no tracking. That keeps your photos private, but it also means we never see when something goes wrong, and we have no way to reach you.")
                    Text("So tell us. Join the Lelvo community on WhatsApp, Discord or Telegram to report a bug or ask for a feature. I read every message myself, reply, and fix what you find fast.")
                    Text("No ads or promotions there. Only updates and your questions.")
                }
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                Text("\(AppLinks.developerName), founder")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                VStack(spacing: 12) {
                    HStack(spacing: 10) {
                        channelTile(title: "WhatsApp", url: AppLinks.whatsappCommunity) {
                            WhatsAppGlyph().frame(width: 22, height: 22)
                        }
                        channelTile(title: "Discord", url: AppLinks.discord) {
                            DiscordGlyph().fill(style: FillStyle(eoFill: true)).frame(width: 22, height: 22)
                        }
                        channelTile(title: "Telegram", url: AppLinks.community) {
                            TelegramGlyph().fill(style: FillStyle(eoFill: true)).frame(width: 22, height: 22)
                        }
                    }
                    Button("Not now", action: onClose)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 40)
                }
                .padding(.top, 4)
            }
            // Less at the bottom: the sheet adds the home-indicator space below "Not now" itself.
            .padding([.horizontal, .top], 24)
            .padding(.bottom, 4)
            .background(GeometryReader { g in Color.clear.preference(key: NoteHeight.self, value: g.size.height) })
        }
        .scrollBounceBehavior(.basedOnSize)
        .onPreferenceChange(NoteHeight.self) { onHeight($0) }
        // Sheets don't always pick up the app's accent colour; Lelvo's purple, not the system blue.
        .tint(Color("AccentColor"))
    }

    private func channelTile<Glyph: View>(title: String, url: URL, @ViewBuilder glyph: () -> Glyph) -> some View {
        Button {
            PlatformActions.open(url)
            onClose()
        } label: {
            VStack(spacing: 7) {
                glyph()
                    .foregroundStyle(DS.ColorToken.brand)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                    .strokeBorder(DS.ColorToken.hairline, lineWidth: 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Join on \(title)")
    }
}

private struct NoteHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
