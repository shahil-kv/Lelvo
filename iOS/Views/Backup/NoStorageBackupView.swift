import SwiftUI
import LelvoCore

/// The Backup tab while no storage is connected: the same tab, gear and title, with the one step that starts backup.
struct NoStorageBackupView: View {
    @EnvironmentObject private var app: AppModel
    private let copy = OnboardingCopy.current

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TurnOnBackupCard { app.showStorageChooser = true }
                    Text(copy.noStorageBackupBody)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding()
            }
            .navigationTitle("Backup")
            .settingsButton()
        }
    }
}
