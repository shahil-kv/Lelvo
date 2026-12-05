import Foundation
import os
import LelvoCore

/// Small on-device log (no analytics, never leaves the phone unless the user shares it).
/// Every line is redacted before it is written.
final class AppLog: @unchecked Sendable {
    static let shared = AppLog()

    enum Level: String { case info = "INFO", warn = "WARN", error = "ERROR" }

    private let queue = DispatchQueue(label: "lelvo.log")
    private let osLog = Logger(subsystem: "app.lelvo", category: "app")
    #if DEBUG
    private let maxBytes = 4_000_000
    #else
    private let maxBytes = 1_000_000
    #endif
    let fileURL: URL
    // Accessed only on `queue` (ISO8601DateFormatter is not thread-safe).
    private let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private var cachedSecrets: [String] = []
    private var secretsFetchedAt: Date = .distantPast

    private init() {
        let dir = AppPaths.support.appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("lelvo.log")
        // Marks a relaunch, so Scripts/check-log.py drops sends the killed process never ended.
        log("Log opened for a new app process")
    }

    /// Reads Keychain secrets on `queue` and caches them briefly so high-volume logging never stalls callers with IPC.
    private func currentSecrets(force: Bool = false) -> [String] {
        let now = Date()
        if !force, now.timeIntervalSince(secretsFetchedAt) < 30 { return cachedSecrets }
        secretsFetchedAt = now
        cachedSecrets = [KeychainStore.string(for: .botToken), KeychainStore.string(for: .passphrase), KeychainStore.string(for: .chatId),
                         KeychainStore.string(for: .tdApiHash), KeychainStore.string(for: .googleRefreshToken), TDCredentials.bundled?.apiHash]
            .compactMap { $0 }
        return cachedSecrets
    }

    func log(_ message: String, level: Level = .info) {
        let now = Date()
        queue.async { [self] in
            let clean = Redactor.redact(message, extraSecrets: currentSecrets())
            osLog.log("\(level.rawValue, privacy: .public) \(clean, privacy: .private)")
            let line = "\(formatter.string(from: now)) [\(level.rawValue)] \(clean)\n"
            #if DEBUG
            print(line, terminator: "") // visible in a live device console (devicectl --console)
            #endif
            let fm = FileManager.default
            if let size = (try? fm.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.intValue, size > maxBytes {
                let old = fileURL.deletingPathExtension().appendingPathExtension("old.log")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: fileURL, to: old)
            }
            if !fm.fileExists(atPath: fileURL.path) { fm.createFile(atPath: fileURL.path, contents: nil) }
            if let h = try? FileHandle(forWritingTo: fileURL) {
                _ = try? h.seekToEnd()
                try? h.write(contentsOf: Data(line.utf8))
                try? h.close()
            }
        }
    }

    func error(_ message: String) { log(message, level: .error) }
    func warn(_ message: String) { log(message, level: .warn) }

    /// Full log text, redacted again in case secrets changed since lines were written.
    func contents() -> String {
        queue.sync {
            let old = fileURL.deletingPathExtension().appendingPathExtension("old.log")
            let text = [old, fileURL].compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
            return Redactor.redact(text, extraSecrets: currentSecrets(force: true))
        }
    }

    func exportFile() -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Lelvo-log.txt")
        do {
            try contents().write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch { return nil }
    }

    func clear() {
        queue.sync {
            try? FileManager.default.removeItem(at: fileURL)
            try? FileManager.default.removeItem(at: fileURL.deletingPathExtension().appendingPathExtension("old.log"))
        }
    }
}

func appLog(_ message: String) { AppLog.shared.log(message) }

/// Verbose diagnostic breadcrumb compiled out completely in Release builds (never ships to production).
func debugLog(_ message: @autoclosure () -> String) {
    #if DEBUG
    AppLog.shared.log("[DBG] \(message())")
    #endif
}

extension URL {
    /// A URL from a string literal known to be valid at compile time.
    static func literal(_ string: StaticString) -> URL {
        guard let url = URL(string: "\(string)") else { preconditionFailure("Invalid URL literal \(string)") }
        return url
    }
}

/// Where Lelvo keeps its files. iOS apps are already in their own container; the Mac app isn't sandboxed,
/// so it uses its own folders (~/Library/Application Support/<bundle id>, ~/Library/Caches/<bundle id>).
enum AppPaths {
    static let support = scoped(.applicationSupportDirectory)
    static let caches = scoped(.cachesDirectory)

    private static func scoped(_ directory: FileManager.SearchPathDirectory) -> URL {
        let base = FileManager.default.urls(for: directory, in: .userDomainMask)[0]
        #if os(macOS)
        let dir = base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "app.lelvo.mac", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
        #else
        return base
        #endif
    }
}
