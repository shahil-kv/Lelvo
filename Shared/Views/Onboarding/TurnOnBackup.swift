import SwiftUI
import LelvoCore

/// Top of the photos while no storage is connected: what's missing and the one button that fixes it. Nothing is
/// uploaded or signed in until the person picks a storage kind (D-008). Pass `onDismiss` on the Photos tab so people
/// who only want a local viewer can close the banner (Backup tab and Settings always remain available).
struct TurnOnBackupCard: View {
    var onDismiss: (() -> Void)? = nil
    let action: () -> Void
    private let copy = OnboardingCopy.current

    var body: some View {
        #if os(macOS)
        HStack(spacing: DS.Spacing.md) {
            Image(systemName: "icloud.and.arrow.up")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(DS.ColorToken.brand)
                .frame(width: 36, height: 36)
                .background(DS.ColorToken.brandSoft, in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(copy.backupCardTitle)
                    .font(.headline)
                Text(copy.backupCardBody)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: DS.Spacing.sm)
            Button(action: action) {
                Text(copy.backupCardButton)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, DS.Spacing.md)
                    .padding(.vertical, 7)
                    .background(DS.ColorToken.brandFill, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("turnOnBackup")
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
                .accessibilityIdentifier("dismissTurnOnBackup")
            }
        }
        .padding(.horizontal, DS.Spacing.md)
        .padding(.vertical, DS.Spacing.sm)
        .background(DS.ColorToken.surface, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                .strokeBorder(DS.ColorToken.hairline, lineWidth: 0.75)
        )
        .accessibilityElement(children: .contain)
        #else
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            HStack(alignment: .top, spacing: DS.Spacing.sm) {
                Image(systemName: "icloud.and.arrow.up")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(DS.ColorToken.brand)
                    .frame(width: 40, height: 40)
                    .background(DS.ColorToken.brandSoft, in: RoundedRectangle(cornerRadius: DS.Radius.sm + 2, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(copy.backupCardTitle).font(.headline)
                    Text(copy.backupCardBody).font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let onDismiss {
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                            .background(.quaternary.opacity(0.6), in: Circle())
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss")
                    .accessibilityIdentifier("dismissTurnOnBackup")
                }
            }
            Button(action: action) {
                Text(copy.backupCardButton)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .background(DS.ColorToken.brandFill, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("turnOnBackup")
        }
        .padding(DS.Spacing.md)
        .background(DS.ColorToken.surface, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .accessibilityElement(children: .contain)
        #endif
    }
}

/// "Choose where to back up": one clean Apple-native grouped list showing every working storage provider at a glance
/// (Google Drive first, then Telegram, then Plus clouds with a crisp PLUS badge; D-009: never show non-working rows).
struct StorageChooserSheet: View {
    let choose: (StorageKind) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: StorageKind?
    @State private var showOtherStorage = false
    @State private var showPlusPaywall = false
    @ObservedObject private var plus = PlusStore.shared
    /// Measured heights so the sheet opens tall enough for the whole card + button on compact screens and large fonts.
    @State private var contentHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    @State private var sheetDetent: PresentationDetent = .height(610)
    private let copy = OnboardingCopy.current

    private var sheetHeight: CGFloat {
        guard contentHeight > 0 else { return 610 }
        // 68pt covers the sheet drag indicator and navigation bar above the ScrollView.
        return ceil(contentHeight + footerHeight + 68)
    }

    /// Preferred display order: Google Drive first, then Telegram, then Plus clouds (Dropbox, OneDrive).
    private static let displayOrder: [StorageKind] = [.drive, .telegram, .dropbox, .onedrive]

    /// Kinds with a working sign-in in this build (D-009: never show an unconfigured or non-working provider).
    private static var signInReady: Set<StorageKind> {
        var ready: Set<StorageKind> = [.telegram]
        if GoogleSignIn.oauth != nil { ready.insert(.drive) }
        if PlusStore.offered {
            if DropboxSignIn.oauth != nil { ready.insert(.dropbox) }
            if OneDriveSignIn.oauth != nil { ready.insert(.onedrive) }
        }
        return ready
    }

    private static func shortSubtitle(for kind: StorageKind) -> String {
        switch kind {
        case .drive: "Uses your Google storage"
        case .telegram: "Private channel in your account"
        case .dropbox: "Uses your Dropbox storage"
        case .onedrive: "Uses your OneDrive storage"
        case .s3: "Cloudflare R2, B2, S3, or MinIO"
        case .webdav: "Nextcloud, NAS, or WebDAV"
        case .lelvoCloud: "Managed encrypted storage"
        }
    }

    private var legalNotice: AttributedString {
        var text = AttributedString("Independent app. By continuing, you agree to the ")
        var terms = AttributedString("Terms")
        terms.link = AppLinks.termsOfUse
        terms.foregroundColor = Color.primary.opacity(0.72)
        terms.font = .caption.weight(.medium)
        var privacy = AttributedString("Privacy\u{00A0}Policy")
        privacy.link = AppLinks.privacyPolicy
        privacy.foregroundColor = Color.primary.opacity(0.72)
        privacy.font = .caption.weight(.medium)
        text.append(terms)
        text.append(AttributedString(" and "))
        text.append(privacy)
        text.append(AttributedString("."))
        return text
    }

    var body: some View {
        let rowByKind = Dictionary(uniqueKeysWithValues: copy.storageRows.map { ($0.kind, $0) })
        let orderedRows = Self.displayOrder.compactMap { kind -> OnboardingCopy.StorageRow? in
            guard Self.signInReady.contains(kind) else { return nil }
            return rowByKind[kind]
        }
        let activeKind = (selected.flatMap { sel in orderedRows.contains { $0.kind == sel } ? sel : nil }) ?? orderedRows.first?.kind
        let activeRow = orderedRows.first { $0.kind == activeKind } ?? orderedRows.first
        let needsPlusUnlock = (activeRow?.kind.requiresPlus == true) && !plus.isPlus

        NavigationStack {
            ScrollView {
                VStack(spacing: DS.Spacing.lg) {
                    VStack(spacing: DS.Spacing.xs) {
                        LelvoLockMark(height: 50)
                        Text(copy.chooserTitle)
                            .font(.title2.bold())
                            .multilineTextAlignment(.center)
                            .padding(.top, 2)
                        Text("End-to-end encrypted on your \(Device.name) before upload.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, DS.Spacing.sm)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)

                    VStack(spacing: 0) {
                        ForEach(Array(orderedRows.enumerated()), id: \.element.kind) { index, row in
                            let isSelected = row.kind == activeKind
                            Button {
                                Haptics.selection()
                                selected = row.kind
                            } label: {
                                HStack(spacing: DS.Spacing.sm) {
                                    StorageProviderIcon(kind: row.kind, size: 36)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(row.chooserTitle)
                                                .font(.body.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            if row.kind.requiresPlus && !plus.isPlus {
                                                PlusBadge()
                                            }
                                        }
                                        Text(Self.shortSubtitle(for: row.kind))
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 8)
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(DS.ColorToken.brand)
                                            .transition(.opacity.combined(with: .scale(scale: 0.85)))
                                    }
                                }
                                .padding(.horizontal, DS.Spacing.md)
                                .padding(.vertical, 13)
                                .background(isSelected ? DS.ColorToken.brandSoft.opacity(0.65) : Color.clear, in: Rectangle())
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .animation(.easeOut(duration: 0.14), value: isSelected)
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                            .accessibilityIdentifier("storage-\(row.kind.rawValue)")

                            if index + 1 < orderedRows.count || (PlusStore.offered && PlusReleaseFlags.s3Storage) {
                                Divider().padding(.leading, 64)
                            }
                        }

                        if PlusStore.offered && (PlusReleaseFlags.s3Storage || PlusReleaseFlags.webdavStorage) {
                            Button {
                                Haptics.selection()
                                if plus.isPlus { showOtherStorage = true } else { showPlusPaywall = true }
                            } label: {
                                HStack(spacing: DS.Spacing.sm) {
                                    Image(systemName: "server.rack")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 36, height: 36)
                                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text("Other cloud or server")
                                                .font(.body.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            if !plus.isPlus { PlusBadge() }
                                        }
                                        Text("Cloudflare R2, S3, NAS, or WebDAV")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, DS.Spacing.md)
                                .padding(.vertical, 13)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("storage-other-plus")
                        }
                    }
                    .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                            .strokeBorder(DS.ColorToken.hairline, lineWidth: 0.75)
                    )
                }
                .padding(.horizontal, DS.Spacing.lg)
                .padding(.bottom, DS.Spacing.md)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { contentHeight = $0 }
            }
            .safeAreaInset(edge: .bottom) {
                if let activeRow {
                    VStack(spacing: DS.Spacing.sm) {
                        Button {
                            Haptics.start()
                            if needsPlusUnlock {
                                showPlusPaywall = true
                            } else {
                                choose(activeRow.kind)
                            }
                        } label: {
                            Text(needsPlusUnlock
                                 ? "Unlock Plus for \(activeRow.chooserTitle)"
                                 : "Continue with \(activeRow.chooserTitle)")
                                .font(.headline.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 50)
                                .background(DS.ColorToken.brandFill, in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("storage-continue")

                        Text(legalNotice)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, DS.Spacing.lg)
                    .padding(.top, DS.Spacing.sm)
                    .padding(.bottom, DS.Spacing.md)
                    #if os(iOS)
                    .background(Color(.systemGroupedBackground))
                    #endif
                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { footerHeight = $0 }
                }
            }
            #if os(iOS)
            .background(Color(.systemGroupedBackground))
            .toolbarBackground(.hidden, for: .navigationBar)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
            .navigationDestination(isPresented: $showOtherStorage) {
                OtherStoragePickerView { kind in
                    choose(kind)
                }
            }
            .sheet(isPresented: $showPlusPaywall) {
                PlusPaywallView(context: .extraClouds)
            }
        }
        #if os(iOS)
        .presentationDetents([.height(sheetHeight), .large], selection: $sheetDetent)
        .presentationBackground(Color(.systemGroupedBackground))
        .onChange(of: sheetHeight) { _, newHeight in
            if !showOtherStorage && sheetDetent != .large {
                sheetDetent = .height(newHeight)
            }
        }
        .onChange(of: showOtherStorage) { _, pushed in
            withAnimation(.easeInOut(duration: 0.22)) {
                sheetDetent = pushed ? .large : .height(sheetHeight)
            }
        }
        #endif
        .macSheetSize(width: 460, height: 500)
    }
}

extension Color {
    /// High-contrast Apple-native primary CTA surface: pure white in Dark Mode, near-black in Light Mode.
    static var monochromeCTABackground: Color {
        #if canImport(UIKit)
        Color(UIColor { $0.userInterfaceStyle == .dark ? .white : .label })
        #else
        Color(NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .white : .labelColor })
        #endif
    }

    static var monochromeCTAText: Color {
        #if canImport(UIKit)
        Color(UIColor { $0.userInterfaceStyle == .dark ? .black : .systemBackground })
        #else
        Color(NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .black : .windowBackgroundColor })
        #endif
    }
}

extension StorageKind: @retroactive Identifiable {
    public var id: String { rawValue }
}
