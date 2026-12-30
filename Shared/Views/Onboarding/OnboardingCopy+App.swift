import Foundation
import LelvoCore

extension OnboardingCopy {
    /// The copy for this build. Release offers Telegram and Google Drive (Drive is hidden at runtime if the build has
    /// no Google OAuth client). Debug can override the list with `-storageKinds telegram,drive`.
    @MainActor static let current: OnboardingCopy = {
        #if DEBUG
        let spec = UserDefaults.standard.string(forKey: "storageKinds")
        let kinds: [StorageKind]
        if let spec, !spec.isEmpty {
            kinds = StorageKind.parseList(spec)
        } else {
            kinds = PlusStore.offered ? [.telegram, .drive, .dropbox, .onedrive] : OnboardingCopy.releaseKinds
        }
        #else
        let kinds: [StorageKind] = PlusStore.offered ? [.telegram, .drive, .dropbox, .onedrive] : OnboardingCopy.releaseKinds
        #endif
        // Searching for things in a photo ("beach") needs Plus, so the line about it shows only once Plus can be bought
        // (store-policy finding F3). Lelvo Cloud (Pro) is not on sale yet.
        return OnboardingCopy(kinds: kinds, deviceName: Device.name, isMac: Device.isMac,
                              thingsSearch: PlusStore.offered && PlusReleaseFlags.smartSearch, plusOnSale: PlusStore.offered, proOnSale: false)
    }()
}
