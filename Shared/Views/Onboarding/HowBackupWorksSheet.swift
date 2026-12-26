import SwiftUI
import Photos
import LelvoCore

/// Interactive 4-step visual guide ("How Lelvo Works") designed for non-technical users.
/// Page 1: Real photos + exact corner badges with curved arrows (tap to inspect).
/// Page 2: Interactive "Try Free up space" simulation on a real photo.
/// Page 3: Clean visual "Always yours" restore preview.
/// Page 4: Focused Automatic Backup toggle + honest first-backup tip.
struct HowBackupWorksSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Prefs.Key.autoBackup) private var autoBackup = false
    @State private var page = 0
    @State private var selectedTile = 0
    @State private var simulatedFreed = false
    @State private var realPhotos: [PlatformImage] = []

    private let totalPages = 4

    private struct SampleTile {
        let fallbackColors: [Color]
        let fallbackSymbol: String
        let badge: BackupBadge
        let pillTitle: String
        let pillTint: Color
        let detailTitle: String
        let detailText: String
    }

    private var sampleTiles: [SampleTile] {
        [
            SampleTile(
                fallbackColors: [Color(red: 0.96, green: 0.56, blue: 0.34), Color(red: 0.32, green: 0.38, blue: 0.62)],
                fallbackSymbol: "sun.horizon.fill",
                badge: .backedUp,
                pillTitle: "Phone + Cloud",
                pillTint: DS.ColorToken.verified,
                detailTitle: "Green check = Safe in both places",
                detailText: "On this \(Device.name) and verified in \(StorageWords.current.yourLibrary). You can safely free up \(Device.name) space anytime."
            ),
            SampleTile(
                fallbackColors: [Color(red: 0.24, green: 0.62, blue: 0.88), Color(red: 0.14, green: 0.28, blue: 0.48)],
                fallbackSymbol: "mountain.2.fill",
                badge: .cloudOnly,
                pillTitle: "Cloud only",
                pillTint: .cyan,
                detailTitle: "Blue cloud = Saved in cloud only",
                detailText: "Removed from this \(Device.name) to save storage, but still visible right here in your timeline. Tap to view or save back."
            ),
            SampleTile(
                fallbackColors: [Color(red: 0.34, green: 0.68, blue: 0.42), Color(red: 0.16, green: 0.38, blue: 0.24)],
                fallbackSymbol: "leaf.fill",
                badge: .waiting,
                pillTitle: "Waiting",
                pillTint: DS.ColorToken.attention,
                detailTitle: "Clock = Waiting to back up",
                detailText: "Still only on this \(Device.name). It will upload automatically on your next backup."
            ),
        ]
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TabView(selection: $page) {
                    timelineIconsPage.tag(0)
                    deleteSafetyPage.tag(1)
                    restorePage.tag(2)
                    autoBackupPage.tag(3)
                }
                #if os(iOS)
                .tabViewStyle(.page(indexDisplayMode: .never))
                #endif

                VStack(spacing: DS.Spacing.md) {
                    HStack(spacing: 7) {
                        ForEach(0..<totalPages, id: \.self) { idx in
                            Capsule()
                                .fill(idx == page ? DS.ColorToken.brand : Color.secondary.opacity(0.3))
                                .frame(width: idx == page ? 22 : 7, height: 7)
                                .animation(.easeInOut(duration: 0.2), value: page)
                        }
                    }
                    .accessibilityElement()
                    .accessibilityLabel("Step \(page + 1) of \(totalPages)")

                    Button {
                        if page < totalPages - 1 {
                            withAnimation(.easeInOut(duration: 0.22)) { page += 1 }
                        } else {
                            dismiss()
                        }
                    } label: {
                        Text(page < totalPages - 1 ? "Next" : "Done")
                            .font(.headline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 50)
                            .foregroundStyle(.white)
                            .background(DS.ColorToken.brand, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, DS.Spacing.lg)
                .padding(.top, DS.Spacing.sm)
                .padding(.bottom, DS.Spacing.lg)
            }
            .navigationTitle("How Lelvo Works")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            #endif
            .toolbar {
                if page > 0 {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Back") {
                            withAnimation(.easeInOut(duration: 0.22)) { page -= 1 }
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close") { dismiss() }
                        .foregroundStyle(.secondary)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 580)
        #endif
        .task {
            guard realPhotos.isEmpty, PhotoLibraryService.hasAccess else { return }
            let pendingLockedIds = LockedFolderStore.shared.pendingLocalIds
            let syncedLockedIds = LockedFolderStore.shared.syncedLockedIds
            let fetched = await Task.detached(priority: .userInitiated) { () -> [PlatformImage] in
                var excludedLocalIds = pendingLockedIds
                if let allBackedUp = try? AppEnvironment.shared.store.items(status: .backedUp) {
                    for item in allBackedUp where item.locked == true || syncedLockedIds.contains(item.id) {
                        if let localId = item.localIdentifier { excludedLocalIds.insert(localId) }
                    }
                }
                if let allTrashed = try? AppEnvironment.shared.store.items(status: .trashed) {
                    for item in allTrashed where item.locked == true || syncedLockedIds.contains(item.id) {
                        if let localId = item.localIdentifier { excludedLocalIds.insert(localId) }
                    }
                }
                let service = AppEnvironment.shared.photos
                let assets = service.fetchAllAssets()
                var out: [PlatformImage] = []
                for idx in 0..<assets.count {
                    let asset = assets.object(at: idx)
                    if asset.mediaSubtypes.contains(.photoScreenshot) { continue }
                    if excludedLocalIds.contains(asset.localIdentifier) { continue }
                    if let img = await service.image(for: asset, targetSize: CGSize(width: 440, height: 440), mode: .highQualityFormat) {
                        out.append(img)
                        if out.count >= 3 { break }
                    }
                }
                return out
            }.value
            realPhotos = fetched
        }
    }

    // MARK: - Page 1: Real photos + exact corner badges + curved callout arrows

    private var timelineIconsPage: some View {
        ScrollView {
            VStack(spacing: DS.Spacing.md) {
                VStack(spacing: 6) {
                    Text("Phone & cloud, together")
                        .font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)
                    Text("You see both phone and cloud photos in one timeline. The small corner icon tells you where each photo lives.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, DS.Spacing.xs)

                SurfaceCard(padding: DS.Spacing.md, radius: DS.Radius.lg) {
                    VStack(spacing: 12) {
                        HStack {
                            Text("Your Timeline")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("Tap a photo to inspect")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(DS.ColorToken.brand)
                        }

                        HStack(spacing: 8) {
                            ForEach(Array(sampleTiles.enumerated()), id: \.offset) { idx, tile in
                                let isSelected = selectedTile == idx
                                Button {
                                    withAnimation(.easeInOut(duration: 0.18)) { selectedTile = idx }
                                } label: {
                                    VStack(spacing: 6) {
                                        photoSquare(index: idx, fallbackColors: tile.fallbackColors, fallbackSymbol: tile.fallbackSymbol, badge: tile.badge, selected: isSelected)

                                        CurvedUpArrow()
                                            .stroke(tile.pillTint, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                                            .frame(width: 22, height: 15)

                                        Text(tile.pillTitle)
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(tile.pillTint)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.8)
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 5)
                                            .padding(.horizontal, 4)
                                            .background(tile.pillTint.opacity(0.13), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(tile.pillTitle). \(tile.detailText)")
                            }
                        }

                        let active = sampleTiles[selectedTile]
                        HStack(alignment: .top, spacing: 10) {
                            BadgeView(badge: active.badge)
                                .scaleEffect(1.25)
                                .frame(width: 28, height: 28)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(active.detailTitle)
                                    .font(.subheadline.weight(.semibold))
                                Text(active.detailText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
            }
            .padding(DS.Spacing.lg)
        }
    }

    // MARK: - Page 2: Interactive "Try Freeing Space" Simulation

    private var deleteSafetyPage: some View {
        ScrollView {
            VStack(spacing: DS.Spacing.md) {
                VStack(spacing: 6) {
                    Text("Free up space safely")
                        .font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)
                    Text("Unlike iCloud sync, clearing your \(Device.name) never deletes your cloud backup.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, DS.Spacing.xs)

                SurfaceCard(padding: DS.Spacing.md, radius: DS.Radius.lg) {
                    VStack(spacing: 14) {
                        // Hero real photo whose corner badge flips live from Green ✓ -> Blue ☁️
                        photoSquare(
                            index: 0,
                            fallbackColors: sampleTiles[0].fallbackColors,
                            fallbackSymbol: sampleTiles[0].fallbackSymbol,
                            badge: simulatedFreed ? .cloudOnly : .backedUp,
                            selected: false
                        )
                        .frame(width: 156, height: 156)
                        .animation(.snappy(duration: 0.25), value: simulatedFreed)

                        // Live Phone + Cloud status pills
                        HStack(spacing: 10) {
                            statusPill(
                                symbol: simulatedFreed ? "checkmark.circle.fill" : "iphone",
                                title: "On this \(Device.name)",
                                state: simulatedFreed ? "Freed 4.2 MB" : "Stored locally",
                                tint: simulatedFreed ? .secondary : DS.ColorToken.brand,
                                muted: simulatedFreed
                            )
                            statusPill(
                                symbol: "checkmark.shield.fill",
                                title: "In your cloud",
                                state: simulatedFreed ? "Still safe & visible" : "Encrypted backup",
                                tint: DS.ColorToken.verified,
                                muted: false
                            )
                        }
                        .animation(.snappy(duration: 0.25), value: simulatedFreed)

                        Button {
                            Haptics.selection()
                            withAnimation(.snappy(duration: 0.25)) { simulatedFreed.toggle() }
                        } label: {
                            Label(
                                simulatedFreed ? "Reset demo" : "Tap to simulate Free up space",
                                systemImage: simulatedFreed ? "arrow.counterclockwise" : "internaldrive"
                            )
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(simulatedFreed ? .primary : DS.ColorToken.brand)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(
                                (simulatedFreed ? Color.secondary.opacity(0.12) : DS.ColorToken.brandSoft),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                Text("Free up your whole library in one tap anytime from Backup → Free up space. Only verified items are ever removed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, DS.Spacing.sm)
            }
            .padding(DS.Spacing.lg)
        }
    }

    // MARK: - Page 3: Visual "Always Yours" Restore Preview

    private var restorePage: some View {
        ScrollView {
            VStack(spacing: DS.Spacing.md) {
                VStack(spacing: 6) {
                    Text("Bring everything back anytime")
                        .font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)
                    Text("You are never locked in. Restore one photo—or your entire library—back to Apple Photos or a drive.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, DS.Spacing.xs)

                SurfaceCard(padding: DS.Spacing.md, radius: DS.Radius.lg) {
                    VStack(spacing: 16) {
                        ZStack {
                            // Subtle stacked album-card feel
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color.secondary.opacity(0.12))
                                .frame(width: 150, height: 150)
                                .rotationEffect(.degrees(-6))
                                .offset(x: -10, y: 4)
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color.secondary.opacity(0.16))
                                .frame(width: 150, height: 150)
                                .rotationEffect(.degrees(5))
                                .offset(x: 10, y: 2)

                            photoSquare(
                                index: 1,
                                fallbackColors: sampleTiles[1].fallbackColors,
                                fallbackSymbol: sampleTiles[1].fallbackSymbol,
                                badge: .backedUp,
                                selected: false
                            )
                            .frame(width: 156, height: 156)
                            .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                        }
                        .padding(.top, 6)

                        HStack(spacing: 6) {
                            Image(systemName: "arrow.down.circle.fill")
                                .foregroundStyle(DS.ColorToken.brand)
                            Text("Save back to Apple Photos")
                                .font(.subheadline.weight(.semibold))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(DS.ColorToken.brandSoft, in: Capsule())

                        HStack(spacing: 14) {
                            guaranteeChip("Original quality")
                            guaranteeChip("Same date")
                            guaranteeChip("Same albums")
                        }
                    }
                }

                Text("Find one-tap bulk restore in Backup → Save all to Photos, or export files anytime in Settings → Download a copy.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, DS.Spacing.sm)
            }
            .padding(DS.Spacing.lg)
        }
    }

    // MARK: - Page 4: Clean Focal Automatic Backup Screen

    private var autoBackupPage: some View {
        ScrollView {
            VStack(spacing: DS.Spacing.lg) {
                VStack(spacing: 6) {
                    Text("Back up on your terms")
                        .font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)
                    Text("Every photo is encrypted on this \(Device.name) before upload. Turn on automatic backup whenever you’re ready.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, DS.Spacing.sm)

                SurfaceCard(padding: DS.Spacing.lg, radius: DS.Radius.lg) {
                    VStack(spacing: 16) {
                        Image(systemName: autoBackup ? "moon.stars.fill" : "moon.stars")
                            .font(.system(size: 32, weight: .semibold))
                            .foregroundStyle(autoBackup ? .teal : .secondary)
                            .frame(width: 64, height: 64)
                            .background((autoBackup ? Color.teal : Color.secondary).opacity(0.13), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .animation(.snappy(duration: 0.2), value: autoBackup)

                        Toggle(isOn: $autoBackup) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Automatic backup")
                                    .font(.headline)
                                Text("Backs up new photos while charging on Wi-Fi.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .tint(DS.ColorToken.brand)
                    }
                }

                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(DS.ColorToken.attention)
                        .padding(.top, 1)
                    Text(speedExpectationText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(14)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .padding(DS.Spacing.lg)
        }
    }

    private var speedExpectationText: String {
        if StorageWords.current.kind == .telegram {
            return "Tip: Keep Lelvo open on the Backup tab for a big first backup. Telegram’s free tier uploads at about 1 MB/s, so large videos take a little longer."
        }
        return "Tip: Keep Lelvo open on the Backup tab for a big first backup — it finishes much faster than background runs."
    }

    // MARK: - Helpers

    private func photoSquare(index: Int, fallbackColors: [Color], fallbackSymbol: String, badge: BackupBadge, selected: Bool) -> some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if index < realPhotos.count {
                    Image(platformImage: realPhotos[index])
                        .resizable()
                        .scaledToFill()
                } else {
                    LinearGradient(colors: fallbackColors, startPoint: .topLeading, endPoint: .bottomTrailing)
                        .overlay {
                            Image(systemName: fallbackSymbol)
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.85))
                        }
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                BadgeView(badge: badge)
                    .scaleEffect(1.15)
                    .padding(6)
                    .overlay(
                        Circle()
                            .stroke(selected ? DS.ColorToken.brand : Color.clear, lineWidth: 2)
                            .padding(2)
                    )
            }
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? DS.ColorToken.brand : Color.clear, lineWidth: 2.5)
            )
    }

    private func statusPill(symbol: String, title: String, state: String, tint: Color, muted: Bool) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(state)
                .font(.caption.weight(.semibold))
                .foregroundStyle(muted ? .secondary : tint)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
        .background((muted ? Color.secondary.opacity(0.08) : tint.opacity(0.11)), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func guaranteeChip(_ label: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark")
                .font(.caption2.weight(.bold))
                .foregroundStyle(DS.ColorToken.verified)
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }
}

/// Crisp upward-right curved arrow pointing from a legend pill directly toward a tile's bottom-right corner badge.
private struct CurvedUpArrow: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let start = CGPoint(x: rect.midX - 2, y: rect.maxY)
        let tip = CGPoint(x: rect.maxX - 3, y: rect.minY + 1)
        let control = CGPoint(x: rect.midX - 1, y: rect.midY)
        p.move(to: start)
        p.addQuadCurve(to: tip, control: control)
        p.move(to: CGPoint(x: tip.x - 5.5, y: tip.y + 1.5))
        p.addLine(to: tip)
        p.addLine(to: CGPoint(x: tip.x + 1.5, y: tip.y + 6))
        return p
    }
}
