import Foundation
import LelvoCore

extension OnboardingCopy {
    /// The copy for this build. Release offers Telegram only. Debug can list more kinds with
    /// `-storageKinds telegram,drive` to check how the screens read once another kind ships.
    @MainActor static let current: OnboardingCopy = {
        #if DEBUG
        let spec = UserDefaults.standard.string(forKey: "storageKinds")
        let kinds: [StorageKind]
        if let spec, !spec.isEmpty {
            kinds = StorageKind.parseList(spec)
        } else {
            // Phase 1 ships Telegram only (no Google Drive or Plus/Pro).
            kinds = OnboardingCopy.releaseKinds
        }
        #else
        let kinds = OnboardingCopy.releaseKinds
        #endif
        // Searching for things in a photo ("beach") needs Pro, so the line about it shows only once Pro can be bought
        // (store-policy finding F3). Plus and Lelvo Cloud can't be bought yet.
        return OnboardingCopy(kinds: kinds, deviceName: Device.name, isMac: Device.isMac,
                              thingsSearch: ProStore.offered, plusOnSale: false, proOnSale: false)
    }()
}
