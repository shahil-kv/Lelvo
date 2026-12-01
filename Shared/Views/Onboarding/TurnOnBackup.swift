import SwiftUI
import LelvoCore

/// Top of the photos while no storage is connected: what's missing and the one button that fixes it. Nothing is
/// uploaded or signed in until the person picks a storage kind (D-008).
struct TurnOnBackupCard: View {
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
            HStack(alignment: .center, spacing: DS.Spacing.sm) {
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
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                .strokeBorder(DS.ColorToken.hairline, lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
        #endif
    }
}

/// "Choose where to back up": one row per storage kind this build can sign in to. Today that's Telegram only; a kind
/// shows here once its sign-in ships (D-009: no disabled rows).
struct StorageChooserSheet: View {
    let choose: (StorageKind) -> Void
    @Environment(\.dismiss) private var dismiss
    private let copy = OnboardingCopy.current
    /// Kinds with a working sign-in in this build. Drive needs this build's Google client id (and shows only where
    /// `OnboardingCopy` lists it: Debug with `-storageKinds telegram,drive` until 3.9).
    private static var signInReady: Set<StorageKind> {
        GoogleSignIn.oauth != nil ? [.telegram, .drive] : [.telegram]
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(copy.chooserSubtitle).font(.subheadline).foregroundStyle(.secondary)
                }
                let rows = copy.storageRows.filter { Self.signInReady.contains($0.kind) }
                Section {
                    ForEach(rows, id: \.kind) { row in
                        Button { choose(row.kind) } label: {
                            HStack(spacing: DS.Spacing.sm) {
                                Image(systemName: row.kind == .drive ? "folder.fill" : "lock.fill")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(DS.ColorToken.brand)
                                    .frame(width: 34, height: 34)
                                    .background(DS.ColorToken.brandSoft, in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.chooserTitle).font(.body.weight(.semibold)).foregroundStyle(.primary)
                                    Text(row.chooserDetail).font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: DS.Spacing.xs)
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .platformHover()
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("storage-\(row.kind.rawValue)")
                    }
                } footer: {
                    if rows.contains(where: { $0.kind == .drive }) {
                        Text(copy.driveSetup.footnote)
                    }
                }
            }
            .platformGroupedForm()
            .navigationTitle(copy.chooserTitle).inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .tint(Color.brandAccent)
        .presentationDetents([.medium, .large])
        .macSheetSize(width: 480, height: 360)
    }
}
