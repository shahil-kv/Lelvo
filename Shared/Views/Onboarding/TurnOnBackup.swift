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
                    .background(DS.ColorToken.brand, in: Capsule())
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
                    .background(DS.ColorToken.brand, in: Capsule())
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

/// "Choose where to back up": one rich card per storage kind this build can sign in to, each with an `(i)` info sheet
/// that explains how it works and its honest trade-offs (D-009: no disabled or "coming soon" rows).
struct StorageChooserSheet: View {
    let choose: (StorageKind) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: StorageKind?
    @State private var infoKind: StorageKind?
    @State private var showS3Setup = false
    @State private var showPlusPaywall = false
    @State private var showWhyPlus = false
    @ObservedObject private var plus = PlusStore.shared
    /// Measured heights so the sheet opens tall enough for the whole card + button on compact screens and large fonts.
    @State private var contentHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    private let copy = OnboardingCopy.current

    private var sheetHeight: CGFloat {
        guard contentHeight > 0 else { return 580 }
        // 68pt covers the sheet drag indicator and navigation bar above the ScrollView.
        return ceil(contentHeight + footerHeight + 68)
    }
    /// Kinds with a working sign-in in this build. Drive needs this build's Google client id (and shows only where
    /// `OnboardingCopy` lists it: Debug with `-storageKinds telegram,drive` until 3.9).
    private static var signInReady: Set<StorageKind> {
        GoogleSignIn.oauth != nil ? [.telegram, .drive] : [.telegram]
    }

    private var legalNotice: AttributedString {
        var text = AttributedString("By continuing, you agree to the ")
        var terms = AttributedString("Terms\u{00A0}of\u{00A0}use")
        terms.link = AppLinks.termsOfUse
        terms.foregroundColor = Color.brandAccent
        terms.font = .caption.weight(.semibold)
        var privacy = AttributedString("Privacy\u{00A0}policy")
        privacy.link = AppLinks.privacyPolicy
        privacy.foregroundColor = Color.brandAccent
        privacy.font = .caption.weight(.semibold)
        text.append(terms)
        text.append(AttributedString(" and "))
        text.append(privacy)
        text.append(AttributedString("."))
        return text
    }

    var body: some View {
        let rows = copy.storageRows.filter { Self.signInReady.contains($0.kind) }
        let hasDrive = rows.contains { $0.kind == .drive }
        let activeKind = selected ?? rows.first?.kind
        let activeRow = rows.first { $0.kind == activeKind } ?? rows.first
        NavigationStack {
            ScrollView {
                VStack(spacing: DS.Spacing.lg) {
                    VStack(spacing: DS.Spacing.xs) {
                        Image(systemName: "lock.icloud.fill")
                            .font(.system(size: 38, weight: .medium))
                            .foregroundStyle(DS.ColorToken.brand)
                            .symbolRenderingMode(.hierarchical)
                            .accessibilityHidden(true)
                        Text(copy.chooserTitle)
                            .font(.title2.bold())
                            .multilineTextAlignment(.center)
                            .padding(.top, 4)
                        Text(copy.chooserSubtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, DS.Spacing.sm)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)

                    VStack(alignment: .leading, spacing: DS.Spacing.md) {
                        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                            Text("INCLUDED FREE")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)

                            VStack(spacing: 0) {
                                ForEach(Array(rows.enumerated()), id: \.element.kind) { index, row in
                                    let isSelected = row.kind == activeKind
                                    HStack(spacing: DS.Spacing.sm) {
                                        Button {
                                            Haptics.selection()
                                            selected = row.kind
                                        } label: {
                                            HStack(spacing: DS.Spacing.sm) {
                                                Image(systemName: row.kind == .drive ? "folder.fill" : "paperplane.fill")
                                                    .font(.system(size: 17, weight: .semibold))
                                                    .foregroundStyle(DS.ColorToken.brand)
                                                    .frame(width: 40, height: 40)
                                                    .background(DS.ColorToken.brandSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                                    .accessibilityHidden(true)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(row.chooserTitle)
                                                        .font(.body.weight(.semibold))
                                                        .foregroundStyle(.primary)
                                                    Text(row.chooserDetail)
                                                        .font(.footnote)
                                                        .foregroundStyle(.secondary)
                                                        .multilineTextAlignment(.leading)
                                                        .fixedSize(horizontal: false, vertical: true)
                                                }
                                                Spacer(minLength: 4)
                                            }
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityElement(children: .combine)
                                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                                        .accessibilityIdentifier("storage-\(row.kind.rawValue)")

                                        Button {
                                            Haptics.selection()
                                            infoKind = row.kind
                                        } label: {
                                            Image(systemName: "info.circle")
                                                .font(.system(size: 17))
                                                .foregroundStyle(.secondary)
                                                .frame(width: 34, height: 34)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("How \(row.chooserTitle) works")
                                        .accessibilityIdentifier("storage-info-\(row.kind.rawValue)")

                                        Button {
                                            Haptics.selection()
                                            selected = row.kind
                                        } label: {
                                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                                .font(.system(size: 22))
                                                .foregroundStyle(isSelected ? DS.ColorToken.brand : Color.secondary.opacity(0.4))
                                                .frame(width: 28, height: 28)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityHidden(true)
                                    }
                                    .padding(.horizontal, DS.Spacing.md)
                                    .padding(.vertical, 14)

                                    if index + 1 < rows.count {
                                        Divider().padding(.leading, 68)
                                    }
                                }
                            }
                            .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                                    .strokeBorder(DS.ColorToken.hairline, lineWidth: 0.75)
                            )
                        }

                        if PlusStore.offered && PlusReleaseFlags.s3Storage {
                            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                                HStack(spacing: 6) {
                                    Text("MORE CLOUDS")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Button {
                                        Haptics.selection()
                                        showWhyPlus = true
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: "info.circle")
                                            Text("Why Plus?")
                                        }
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Why Lelvo Plus is paid")
                                }
                                .padding(.horizontal, 4)

                                Button {
                                    Haptics.selection()
                                    if plus.isPlus { showS3Setup = true } else { showPlusPaywall = true }
                                } label: {
                                    HStack(spacing: DS.Spacing.sm) {
                                        Image(systemName: "externaldrive.badge.icloud")
                                            .font(.system(size: 17, weight: .semibold))
                                            .foregroundStyle(DS.ColorToken.brand)
                                            .frame(width: 40, height: 40)
                                            .background(DS.ColorToken.brandSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                            .accessibilityHidden(true)
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text("Your own S3 cloud")
                                                    .font(.body.weight(.semibold))
                                                    .foregroundStyle(.primary)
                                                if !plus.isPlus { PlusBadge() }
                                            }
                                            Text("Cloudflare R2, Backblaze B2, Amazon S3, or MinIO.")
                                                .font(.footnote)
                                                .foregroundStyle(.secondary)
                                                .multilineTextAlignment(.leading)
                                        }
                                        Spacer(minLength: DS.Spacing.xs)
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.horizontal, DS.Spacing.md)
                                    .padding(.vertical, 14)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                                        .strokeBorder(DS.ColorToken.hairline, lineWidth: 0.75)
                                )
                                .platformHover()
                                .accessibilityIdentifier("storage-s3-plus")
                            }
                        } else if PlusStore.offered {
                            Button {
                                Haptics.selection()
                                showWhyPlus = true
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "info.circle")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                    Text("Telegram & Google Drive are free · About Lelvo Plus")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, DS.Spacing.md)
                                .padding(.vertical, 12)
                                .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("About free storage and Lelvo Plus")
                        }
                    }
                }
                .padding(.horizontal, DS.Spacing.lg)
                .padding(.bottom, DS.Spacing.md)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { contentHeight = $0 }
            }
            .safeAreaInset(edge: .bottom) {
                if let activeRow {
                    VStack(spacing: DS.Spacing.sm) {
                        PrimaryActionButton(title: "Continue with \(activeRow.chooserTitle)") {
                            Haptics.start()
                            choose(activeRow.kind)
                        }
                        .accessibilityIdentifier("storage-continue")

                        VStack(spacing: 4) {
                            Text(legalNotice)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)

                            Text(hasDrive
                                 ? "Not affiliated with or endorsed by Telegram or Google."
                                 : "Not affiliated with or endorsed by Telegram.")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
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
            .sheet(item: $infoKind) { kind in
                StorageProviderInfoSheet(kind: kind, hasDrive: hasDrive)
            }
            .sheet(isPresented: $showS3Setup) {
                S3SetupView()
            }
            .sheet(isPresented: $showPlusPaywall) {
                PlusPaywallView(context: .s3Storage)
            }
            .sheet(isPresented: $showWhyPlus) {
                WhyPlusIsPaidSheet()
            }
        }
        .tint(Color.brandAccent)
        .presentationDetents([.height(sheetHeight), .large])
        .macSheetSize(width: 480, height: 480)
    }
}

extension StorageKind: @retroactive Identifiable {
    public var id: String { rawValue }
}

/// Honest, plain-language overview of how a storage option works and what to keep in mind.
private struct StorageProviderInfoSheet: View {
    let kind: StorageKind
    let hasDrive: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                switch kind {
                case .telegram:
                    Section("How it works") {
                        infoRow("lock.shield", "Encrypted on this device", "Photos and videos are encrypted before upload and stored in a private channel in your own Telegram account.")
                        infoRow("photo.on.rectangle", "Original quality", "Files are stored as documents without Telegram compression.")
                    }
                    Section("Things to keep in mind") {
                        infoRow("exclamationmark.triangle", "Account and channel access", "If you delete the channel or lose access to your Telegram account, Lelvo cannot recover those files.")
                        infoRow("key.fill", "Keep your recovery key", "Without your passphrase or recovery key, an encrypted library cannot be opened.")
                        infoRow("gauge.with.dots.needle.33percent", "Telegram speed limits", "Free Telegram accounts have slower upload and download speeds and occasional rate limits.")
                        if hasDrive {
                            infoRow("square.on.square", "Second copy available", "You can also back up to Google Drive, or keep a second copy across both in Backup settings.")
                        }
                    }
                case .drive:
                    Section("How it works") {
                        infoRow("folder.fill", "Private Lelvo folder", "Files are encrypted on this device and saved in a Lelvo folder in your Google Drive. Lelvo only sees files it created.")
                        infoRow("bolt.fill", "Fast loading", "Google Drive delivers high download speeds for viewing and restoring originals.")
                    }
                    Section("Things to keep in mind") {
                        infoRow("internaldrive", "Uses your Drive quota", "Backups count toward your Google Drive storage plan.")
                        infoRow("key.fill", "Keep your recovery key", "Without your passphrase or recovery key, an encrypted library cannot be opened.")
                        infoRow("square.on.square", "Single-account reliance", "Storing photos in one cloud account still depends on that account. You can keep a second copy across two providers in Backup settings.")
                    }
                default:
                    Section("How it works") {
                        infoRow("lock.shield", "Encrypted on this device", "Photos and videos are encrypted before upload. Only you hold the keys.")
                    }
                }
            }
            .platformGroupedForm()
            .navigationTitle(kind == .drive ? "About Google Drive" : "About Telegram")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .tint(Color.brandAccent)
        .presentationDetents([.medium, .large])
        .macSheetSize(width: 440, height: 420)
    }

    private func infoRow(_ symbol: String, _ title: String, _ body: String) -> some View {
        HStack(alignment: .top, spacing: DS.Spacing.sm) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(DS.ColorToken.brand)
                .frame(width: 24, alignment: .center)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(body).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}
