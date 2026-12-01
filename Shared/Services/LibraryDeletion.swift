import Foundation
import LelvoCore

enum LibraryDeletionError: LocalizedError {
    case notOwner, noLibrary, nameMismatch

    var errorDescription: String? {
        switch self {
        case .notOwner: "Only the account that made this library can delete it. Nothing was deleted."
        case .noLibrary: "There's no library connected to delete. Nothing was changed."
        case .nameMismatch: "The name you typed doesn't match the library's name. Nothing was deleted."
        }
    }
}

/// Settings › Delete library. Removes the current library from its storage (Telegram deletes the channel, Drive moves
/// the folder to its trash: `StorageProvider.removeLibrary`), only after the user typed its name and confirmed with
/// the device passcode. Photos on this device are never touched. The caller resets the app afterwards.
enum LibraryDeletion {
    struct Summary: Sendable {
        var title: String
        var total: Int
        var onlyInCloud: Int
        var onDevice: Int
    }

    /// What the confirmation sheet shows, read off the main actor from the local index.
    static func summary() async -> Summary {
        let env = AppEnvironment.shared
        let title = await env.library.title()
        // The same counts as the Backup tab (BackupStatsModel), ids only: no item is decoded.
        let counts = await Task.detached(priority: .userInitiated) { () -> (Int, Int, Int) in
            let stored = (try? env.store.localIdentifiers(status: .backedUp)) ?? []
            guard PhotoLibraryService.hasAccess else { return (stored.count, stored.count, 0) }
            let present = env.photos.existingIdentifiers(stored.compactMap { $0 })
            let onlyInCloud = stored.filter { $0.map { !present.contains($0) } ?? true }.count
            return (stored.count, onlyInCloud, env.photos.fetchAllAssets().count)
        }.value
        return Summary(title: title, total: counts.0, onlyInCloud: counts.1, onDevice: counts.2)
    }

    static func run(typedName: String) async throws {
        let env = AppEnvironment.shared
        let title = await env.library.title()
        guard LibraryDeletionCheck.nameMatches(typed: typedName, title: title) else { throw LibraryDeletionError.nameMismatch }
        guard let provider = env.storage else { throw LibraryDeletionError.noLibrary }
        appLog("Delete library: confirmed by the user, stopping uploads first")
        // No upload may land in a library that is going away.
        env.engine.pause()
        for _ in 0..<20 where env.engine.isRunning { try? await Task.sleep(for: .milliseconds(250)) }
        try await provider.removeLibrary()
        appLog("Delete library: done")
    }
}
