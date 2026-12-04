import Foundation
import LelvoCore

extension StorageWords {
    /// Words for this device's current library (Telegram, Google Drive), read when a screen draws.
    static var current: StorageWords { StorageWords(kind: AppEnvironment.shared.library.location?.kind) }
}
