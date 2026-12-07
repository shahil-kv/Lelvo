import SwiftUI
import LelvoCore

/// Settings › Delete library, in three locks like deleting a GitHub repository: read what is lost, type the
/// library's name, then confirm with Face ID, Touch ID or the device passcode. Photos on this device are never touched.
struct DeleteLibraryView: View {
    /// Called once the library is gone; Settings closes and the app resets. `chooseStorage` opens the chooser next.
    let onDeleted: (_ chooseStorage: Bool) -> Void

    private enum Step { case review, confirm, deleting, done }

    @Environment(\.dismiss) private var dismiss
    @State private var step: Step = .review
    @State private var summary: LibraryDeletion.Summary?
    @State private var typed = ""
    @State private var error: String?
    @FocusState private var typing: Bool

    private var words: StorageWords { StorageWords.current }
    private var isDrive: Bool { words.kind == .drive }
    private var title: String { summary?.title ?? "" }
    private var matches: Bool { LibraryDeletionCheck.nameMatches(typed: typed, title: title) }

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .review: review
                case .confirm: confirm
                case .deleting: deleting
                case .done: done
                }
            }
            .animation(Motion.standard, value: step)
            .inlineNavigationTitle()
            .toolbar {
                if step == .review || step == .confirm {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                }
            }
        }
        // Once it starts there is no way back: the sheet stays until the app has reset.
        .interactiveDismissDisabled(step == .deleting || step == .done)
        .task { summary = await LibraryDeletion.summary() }
    }

    // MARK: - Steps

    private var review: some View {
        ScrollView {
            VStack(spacing: 18) {
                hero(symbol: "exclamationmark.triangle.fill", tint: .red,
                     title: "Delete “\(title)”?",
                     detail: isDrive ? "It goes to your Google Drive trash, which Google empties after 30 days." : "This can't be undone.")
                VStack(spacing: 0) {
                    if let s = summary, s.onlyInCloud > 0 {
                        fact("icloud.slash", .red, Text("**\(s.onlyInCloud.formatted()) \(s.onlyInCloud == 1 ? "item exists" : "items exist") only in this library.** \(isDrive ? "After 30 days they're gone." : "They'll be gone for good.")"))
                        Divider().padding(.leading, 44)
                    }
                    fact("trash", .secondary, Text(isDrive
                        ? "All \(summary?.total.formatted() ?? "…") photos and videos in \(words.yourLibrary) move to the trash, with the library itself."
                        : "All \(summary?.total.formatted() ?? "…") photos and videos in \(words.yourLibrary) are deleted, with the library itself."))
                    Divider().padding(.leading, 44)
                    fact(Device.symbol, .green, Text("The \(summary?.onDevice.formatted() ?? "…") photos on this \(Device.name) stay, but they're no longer backed up."))
                }
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                NavigationLink { ExportLibraryView() } label: {
                    Text("Download a copy first").fontWeight(.semibold)
                }
            }
            .padding(20)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            buttons(primary: "I understand, continue", enabled: summary != nil) {
                step = .confirm
                typing = true
            }
        }
    }

    private var confirm: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                hero(symbol: "trash.fill", tint: .red, title: "Confirm the name", detail: "So nothing is deleted by a stray tap.")
                Text("Type **\(title)** to confirm.")
                    .font(.subheadline)
                    .textSelection(.enabled)
                TextField(title, text: $typed)
                    .textContentType(.none)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .focused($typing)
                    .submitLabel(.done)
                    .padding(12)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(matches ? Color.red : .secondary.opacity(0.3), lineWidth: matches ? 2 : 1))
                    .accessibilityLabel("Library name")
                if let error {
                    Label(error, systemImage: "exclamationmark.circle.fill").font(.footnote).foregroundStyle(.red)
                }
            }
            .padding(20)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            buttons(primary: "Delete this library", enabled: matches) { Task { await delete() } }
        }
    }

    private var deleting: some View {
        VStack(spacing: 16) {
            ProgressView().controlSize(.large)
            Text("Deleting “\(title)”").font(.title3.weight(.semibold))
            Text("Keep Lelvo open. It only takes a moment.").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var done: some View {
        VStack(spacing: 18) {
            Spacer()
            hero(symbol: "checkmark.circle.fill", tint: .green, title: "Library deleted",
                 detail: words.deletedConfirmation(title: title, deviceName: Device.name))
            Spacer()
            VStack(spacing: 10) {
                Button { onDeleted(true) } label: {
                    Text("Choose where to back up").fontWeight(.semibold).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                Button { onDeleted(false) } label: {
                    Text("Close").frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(20)
    }

    // MARK: - Parts

    private func hero(symbol: String, tint: Color, title: String, detail: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 64, height: 64)
                .background(tint.opacity(0.14), in: Circle())
                .symbolEffect(.bounce, value: step)
            Text(title).font(.title2.weight(.bold)).multilineTextAlignment(.center)
            Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func fact(_ symbol: String, _ tint: Color, _ text: Text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 20)
            text.font(.subheadline).foregroundStyle(tint == .red ? .red : .primary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
    }

    private func buttons(primary: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        VStack(spacing: 10) {
            Button(role: .destructive, action: action) {
                Text(primary).fontWeight(.semibold).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(!enabled)
            Button { dismiss() } label: {
                Text("Keep my library").frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    // MARK: - Delete

    private func delete() async {
        error = nil
        typing = false
        do {
            try await BiometricGate.unlock(reason: "Delete your library")
        } catch BiometricGate.Failure.cancelled {
            return
        } catch BiometricGate.Failure.unavailable {
            // No passcode set on this device: the typed name is the last lock, as on GitHub.
        } catch {
            self.error = "Couldn't confirm it's you. Nothing was deleted."
            return
        }
        step = .deleting
        do {
            try await LibraryDeletion.run(typedName: typed)
            // Clear local library state immediately so force-quitting on the confirmation screen never reopens a deleted library.
            AppEnvironment.shared.library.forget()
            UserDefaults.standard.set(false, forKey: Prefs.Key.onboardingComplete)
            Haptics.success()
            step = .done
        } catch {
            AppLog.shared.warn("Delete library failed: \(error.localizedDescription)")
            self.error = (error as? LocalizedError)?.errorDescription ?? "Couldn't delete the library. Check your connection and try again. Nothing was deleted."
            step = .confirm
        }
    }
}
