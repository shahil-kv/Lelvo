import SwiftUI
import LelvoCore

/// Top of the photos while no storage is connected: what's missing and the one button that fixes it. Nothing is
/// uploaded or signed in until the person picks a storage kind (D-008).
struct TurnOnBackupCard: View {
    let action: () -> Void
    private let copy = OnboardingCopy.current

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "icloud.and.arrow.up")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color.brandAccent)
                    .frame(width: 40, height: 40)
                    .background(Color.brandAccent.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(Color.brandAccent, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("turnOnBackup")
        }
        .padding(14)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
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
                            HStack(spacing: 12) {
                                Image(systemName: "lock.fill").foregroundStyle(Color.brandAccent)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.chooserTitle).font(.body.weight(.semibold)).foregroundStyle(.primary)
                                    Text(row.chooserDetail).font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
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
