import Foundation
import os
import Darwin.Mach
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
            writeLine(message, level: level, at: now)
        }
    }

    /// Writes synchronously to disk before the process terminates (uncaught exceptions, willTerminate).
    func logSync(_ message: String, level: Level = .error) {
        let now = Date()
        queue.sync { [self] in
            writeLine(message, level: level, at: now)
        }
    }

    private func writeLine(_ message: String, level: Level, at now: Date) {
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

/// Process memory & device diagnostics (no personal data) so support logs pinpoint OOM/Jetsam and thermal issues.
enum AppMemory {
    /// Current physical memory footprint in MB (`task_vm_info.phys_footprint`), the exact metric iOS Jetsam enforces.
    static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr: kern_return_t = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Int(info.phys_footprint / 1_048_576)
    }

    /// Total physical RAM of the device in GB.
    static func totalRAMGB() -> Double {
        Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
    }

    static func thermalStateName() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    /// Compact, PII-free startup summary: app version/build, OS version, RAM tier, initial footprint, thermal state.
    static func deviceSummary() -> String {
        let info = Bundle.main.infoDictionary
        let ver = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        #if os(iOS)
        let osName = "iOS"
        #else
        let osName = "macOS"
        #endif
        let osVer = os.patchVersion > 0
            ? "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
            : "\(os.majorVersion).\(os.minorVersion)"
        return String(format: "Device: Lelvo %@ (%@), %@ %@, RAM %.1f GB, footprint %d MB, thermal %@",
                      ver, build, osName, osVer, totalRAMGB(), footprintMB(), thermalStateName())
    }
}

/// Thread-safe peak memory tracker for a backup run.
final class PeakMemoryTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var peak = 0

    @discardableResult
    func record(_ mb: Int) -> Int {
        lock.withLock {
            if mb > peak { peak = mb }
            return peak
        }
    }
}

/// Installs PII-free crash/thermal diagnostics once per process so support logs capture unexpected exits and heat spikes.
enum AppDiagnostics {
    private static let lock = NSLock()
    private static var installed = false
    private static var lastThermal = ProcessInfo.processInfo.thermalState

    static func install() {
        let first = lock.withLock { () -> Bool in
            guard !installed else { return false }
            installed = true
            return true
        }
        guard first else { return }

        NSSetUncaughtExceptionHandler { exception in
            // Log only the bounded exception name (never free-form `reason`, which may contain paths or user strings).
            let name = exception.name.rawValue
            AppLog.shared.logSync("Uncaught exception: \(name) (footprint \(AppMemory.footprintMB()) MB, thermal \(AppMemory.thermalStateName()))", level: .error)
        }

        NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: nil
        ) { _ in
            let next = ProcessInfo.processInfo.thermalState
            let prev = lock.withLock { () -> ProcessInfo.ThermalState in
                let old = lastThermal
                lastThermal = next
                return old
            }
            guard next != prev else { return }
            if next == .serious || next == .critical {
                AppLog.shared.warn("Thermal state rose to \(AppMemory.thermalStateName()) (footprint \(AppMemory.footprintMB()) MB)")
            } else if prev == .serious || prev == .critical {
                appLog("Thermal state cooled to \(AppMemory.thermalStateName()) (footprint \(AppMemory.footprintMB()) MB)")
            }
        }
    }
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
