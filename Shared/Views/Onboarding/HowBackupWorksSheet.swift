import SwiftUI
import LelvoCore

/// Calm 3-step visual guide for new users ("How backup works") with Skip & Next.
/// Answers the #1 questions new users ask: How do I know it's backed up? Does deleting from iPhone
/// delete from cloud? How does automatic backup work?
struct HowBackupWorksSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0

    private let totalPages = 3

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TabView(selection: $page) {
                    iconsPage.tag(0)
                    deleteSafetyPage.tag(1)
                    autoBackupPage.tag(2)
                }
                #if os(iOS)
                .tabViewStyle(.page(indexDisplayMode: .never))
                #endif

                VStack(spacing: DS.Spacing.md) {
                    // Page dots
                    HStack(spacing: 7) {
                        ForEach(0..<totalPages, id: \.self) { idx in
                            Capsule()
                                .fill(idx == page ? DS.ColorToken.brand : Color.secondary.opacity(0.3))
                                .frame(width: idx == page ? 20 : 7, height: 7)
                                .animation(.easeInOut(duration: 0.2), value: page)
                        }
                    }

                    Button {
                        if page < totalPages - 1 {
                            withAnimation(.easeInOut(duration: 0.22)) { page += 1 }
                        } else {
                            dismiss()
                        }
                    } label: {
                        Text(page < totalPages - 1 ? "Next" : "Got it")
                            .font(.headline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 50)
                            .foregroundStyle(.white)
                            .background(DS.ColorToken.brand, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, DS.Spacing.lg)
                .padding(.bottom, DS.Spacing.lg)
            }
            .navigationTitle("How Backup Works")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(page < totalPages - 1 ? "Skip" : "Close") { dismiss() }
                }
            }
        }
    }

    // MARK: - Pages

    private var iconsPage: some View {
        ScrollView {
            VStack(spacing: DS.Spacing.lg) {
                heroIcon("checkmark.icloud.fill", tint: DS.ColorToken.verified)

                VStack(spacing: 6) {
                    Text("Know what’s backed up")
                        .font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)
                    Text("Every photo shows a small corner icon so you never have to guess.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                SurfaceCard(padding: 0, radius: DS.Radius.lg) {
                    VStack(spacing: 0) {
                        iconLegendRow("checkmark.icloud.fill", tint: DS.ColorToken.verified, title: "Backed up & verified", detail: "Safe on this \(Device.name) and in \(StorageWords.current.yourLibrary).")
                        Divider().padding(.leading, 54)
                        iconLegendRow("clock.fill", tint: DS.ColorToken.attention, title: "Waiting to back up", detail: "Queued — uploads next when you back up.")
                        Divider().padding(.leading, 54)
                        iconLegendRow("icloud.fill", tint: DS.ColorToken.brand, title: "Only in the cloud", detail: "Removed from this \(Device.name), still safe in \(StorageWords.current.yourLibrary).")
                    }
                }
            }
            .padding(DS.Spacing.lg)
        }
    }

    private var deleteSafetyPage: some View {
        ScrollView {
            VStack(spacing: DS.Spacing.lg) {
                heroIcon("internaldrive.fill", tint: DS.ColorToken.brand)

                VStack(spacing: 6) {
                    Text("Free up space safely")
                        .font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)
                    Text("Your cloud library is a real backup, not a mirror that wipes when you clear your \(Device.name).")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                SurfaceCard(padding: 0, radius: DS.Radius.lg) {
                    VStack(spacing: 0) {
                        iconLegendRow("checkmark.shield.fill", tint: DS.ColorToken.verified, title: "Verified before removal", detail: "Free up space checks every part in \(StorageWords.current.yourLibrary) before removing a local copy.")
                        Divider().padding(.leading, 54)
                        iconLegendRow("photo.on.rectangle", tint: DS.ColorToken.brand, title: "Still visible in Lelvo", detail: "Cloud-only photos stay in your timeline and can be saved back to Photos anytime.")
                    }
                }
            }
            .padding(DS.Spacing.lg)
        }
    }

    private var autoBackupPage: some View {
        ScrollView {
            VStack(spacing: DS.Spacing.lg) {
                heroIcon("bolt.fill", tint: DS.ColorToken.attention)

                VStack(spacing: 6) {
                    Text("Back up on your terms")
                        .font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)
                    Text("Nothing uploads until you want it to, and everything is encrypted on your \(Device.name).")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                SurfaceCard(padding: 0, radius: DS.Radius.lg) {
                    VStack(spacing: 0) {
                        iconLegendRow("icloud.and.arrow.up.fill", tint: DS.ColorToken.brand, title: "Back up now", detail: "Open the Backup tab anytime to check status or start a run.")
                        Divider().padding(.leading, 54)
                        iconLegendRow("moon.stars.fill", tint: .teal, title: "Automatic backup", detail: "Turn it on in Settings to back up automatically while charging on Wi-Fi.")
                    }
                }
            }
            .padding(DS.Spacing.lg)
        }
    }

    private func heroIcon(_ symbol: String, tint: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 30, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 68, height: 68)
            .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.top, DS.Spacing.xs)
    }

    private func iconLegendRow(_ symbol: String, tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Spacing.md)
        .padding(.vertical, 12)
    }
}
