import SwiftUI
import LelvoCore

/// WhatsApp-style per-library Linked Devices screen: pair another phone or Mac via our Lelvo-themed QR code, see
/// every device active on this specific library, and soft-sign-out remote devices (100% zero-server, E2E encrypted).
struct LinkedDevicesView: View {
    @ObservedObject private var service = LinkedDevicesService.shared
    @State private var qrPayload: String?
    @State private var showLinkUnavailableAlert = false
    @State private var pendingRemoval: DeviceLog.Device?
    @State private var removingId: String?
    @State private var showNewRecoveryKey = false
    private var library: LibraryService { AppEnvironment.shared.library }

    private var libraryLabel: String {
        if let shortId = library.location?.shortId {
            return "\(library.currentTitle) · #\(shortId)"
        }
        return library.currentTitle
    }

    private var refreshNote: String {
        if library.location?.kind == .telegram {
            return "Each device checks in at most once a week in your Telegram library so your channel stays quiet. Names are end-to-end encrypted."
        }
        return "Each device checks in at most once a day inside this library. Device names are end-to-end encrypted."
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 14) {
                    Image(systemName: "laptopcomputer.and.iphone")
                        .font(.system(size: 36, weight: .medium))
                        .foregroundStyle(DS.ColorToken.brand)
                        .padding(.top, 6)

                    VStack(spacing: 5) {
                        Text(libraryLabel)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.screenBackground, in: Capsule())

                        Text("Use this library on other devices")
                            .font(.headline)
                            .padding(.top, 2)

                        Text("Show a QR code to unlock this library on your iPhone, Mac, or Android phone in one second.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    PrimaryCapsuleButton(title: "Link a device") {
                        openLinkQR()
                    }
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }

            Section {
                ForEach(service.devices) { device in
                    deviceRow(device)
                }
            } header: {
                HStack(spacing: 8) {
                    Text("Devices (\(service.devices.count))")
                    if service.refreshing {
                        ProgressView()
                            .controlSize(.mini)
                    }
                }
            } footer: {
                Text(refreshNote)
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle("Linked devices")
        .inlineNavigationTitle()
        .refreshable {
            await service.refresh()
        }
        .task {
            service.reloadForCurrentLibrary()
            await service.refresh()
        }
        .sheet(item: Binding(
            get: { qrPayload.map { IdentifiedPayload(payload: $0) } },
            set: { if $0 == nil { qrPayload = nil } }
        )) { item in
            LinkDeviceQRSheet(
                payload: item.payload,
                libraryTitle: library.currentTitle,
                shortId: library.location?.shortId,
                providerName: StorageWords.current.name
            )
        }
        .alert("Unlock required", isPresented: $showLinkUnavailableAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Unlock this library on this \(Device.name) first to show a linking QR code.")
        }
        .confirmationDialog(
            pendingRemoval.map { "Sign out “\($0.name)”?" } ?? "Sign out device?",
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
            titleVisibility: .visible
        ) {
            if let target = pendingRemoval {
                Button("Sign out device", role: .destructive) {
                    remove(target)
                }
            }
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
        } message: {
            Text("That device will lock itself the next time it syncs this library. If it was lost or stolen, also remove it in your \(StorageWords.current.name) account security settings.")
        }
    }

    @ViewBuilder
    private func deviceRow(_ device: DeviceLog.Device) -> some View {
        let isCurrent = device.id == service.currentDeviceId
        let isRemoving = removingId == device.id
        HStack(spacing: 12) {
            Image(systemName: symbol(for: device.platform))
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(isCurrent ? DS.ColorToken.verified : .secondary)
                .frame(width: 34, height: 34)
                .background(
                    (isCurrent ? DS.ColorToken.verified.opacity(0.14) : Color.secondary.opacity(0.12)),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                    .font(.body.weight(isCurrent ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if isCurrent {
                    Text("This device · Active now")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(DS.ColorToken.verified)
                } else {
                    Text("Last active \(relativeDate(device.lastActive))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            if isRemoving {
                ProgressView().controlSize(.small)
            } else if !isCurrent {
                Button("Sign out") {
                    pendingRemoval = device
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(DS.ColorToken.destructive)
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture {
            if !isCurrent && !isRemoving {
                pendingRemoval = device
            }
        }
    }

    private func symbol(for platform: DeviceLog.Platform) -> String {
        switch platform {
        case .ios: return "iphone"
        case .macos: return "laptopcomputer"
        case .android: return "candybarphone"
        }
    }

    private func relativeDate(_ date: Foundation.Date) -> String {
        let now = Foundation.Date()
        if now.timeIntervalSince(date) < 120 { return "just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: now)
    }

    private func openLinkQR() {
        guard library.canShowPairingQR else {
            showLinkUnavailableAlert = true
            return
        }
        Task {
            guard BiometricGate.canEvaluate else {
                ToastCenter.shared.show(.failure, "Passcode required", detail: "Set a device passcode or biometric lock in Settings to show your linking QR.")
                return
            }
            do {
                try await BiometricGate.unlock(reason: "Show a QR code to link another device")
            } catch BiometricGate.Failure.cancelled {
                return
            } catch {
                ToastCenter.shared.show(.failure, "Couldn't verify", detail: error.localizedDescription)
                return
            }
            if let payload = library.pairingQRPayload() {
                qrPayload = payload
            } else {
                showLinkUnavailableAlert = true
            }
        }
    }

    private func remove(_ device: DeviceLog.Device) {
        pendingRemoval = nil
        removingId = device.id
        Task {
            defer { removingId = nil }
            do {
                try await service.removeDevice(device)
                Haptics.success()
                ToastCenter.shared.show(.success, "Signed out \(device.name)")
            } catch {
                Haptics.error()
                ToastCenter.shared.show(.failure, "Couldn't sign out device", detail: error.localizedDescription)
            }
        }
    }
}

private struct IdentifiedPayload: Identifiable {
    let id = UUID()
    let payload: String
}
