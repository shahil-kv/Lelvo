import SwiftUI
import LelvoCore

/// Step 12 (Plus): 30-second guided Recovery Key Drill.
/// Cryptographically verifies off the main thread that the user's passphrase or recovery key actually
/// unlocks their library's `LibraryHeader`, without changing or logging any secret (AGENTS.md Rule 4).
struct RecoveryKeyDrillView: View {
    @State private var input = ""
    @State private var checking = false
    @State private var outcome: Outcome?

    private enum Outcome: Equatable {
        case verifiedPassphrase
        case verifiedRecoveryKey
        case mismatch
        case noHeader
    }

    var body: some View {
        Form {
            Section {
                Text("Prove your backup passphrase or recovery key really unlocks this library before you ever need it on a new device.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Section {
                SecureField("Passphrase or recovery key", text: $input)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .onChange(of: input) { _, _ in
                        if outcome != nil { outcome = nil }
                    }
                    .onSubmit {
                        if !checking && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            runDrill()
                        }
                    }
                Button {
                    runDrill()
                } label: {
                    HStack {
                        Text(checking ? "Verifying…" : "Verify key")
                        Spacer()
                        if checking { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(checking || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } footer: {
                Text("Checked locally on this \(Device.name). Nothing is uploaded, stored, or logged.")
            }

            if let outcome {
                Section {
                    switch outcome {
                    case .verifiedPassphrase:
                        Label("Verified. This passphrase unlocks your library.", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(DS.ColorToken.verified)
                    case .verifiedRecoveryKey:
                        Label("Verified. This recovery key unlocks your library.", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(DS.ColorToken.verified)
                    case .mismatch:
                        Label("Doesn't match this library. Double-check spelling or try your recovery key.", systemImage: "xmark.octagon.fill")
                            .foregroundStyle(DS.ColorToken.destructive)
                    case .noHeader:
                        Label("Open an encrypted library first to test its key.", systemImage: "info.circle")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .platformGroupedForm()
        .navigationTitle("Recovery Key Drill")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onDisappear { input = "" }
    }

    private func runDrill() {
        let candidate = input
        guard let header = AppEnvironment.shared.library.header else {
            outcome = .noHeader
            return
        }
        checking = true
        outcome = nil
        Task {
            let result: Outcome = await Task.detached(priority: .userInitiated) {
                if let rk = RecoveryKey(text: candidate), header.unlock(recoveryKey: rk) != nil {
                    return .verifiedRecoveryKey
                }
                if (try? header.unlock(passphrase: candidate)) != nil {
                    return .verifiedPassphrase
                }
                return .mismatch
            }.value
            checking = false
            outcome = result
            if result == .verifiedPassphrase || result == .verifiedRecoveryKey {
                Haptics.success()
                input = ""
            } else if result == .mismatch {
                Haptics.error()
            }
        }
    }
}
