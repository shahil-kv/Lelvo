import Foundation
import os
import Darwin.Mach
import LelvoCore

/// Small on-device log (no analytics, never leaves the phone unless the user shares it).
/// Keeps one redacted file per day (`lelvo-YYYY-MM-DD.log`) for up to 10 days, size-capped per day.
final class AppLog: @unchecked Sendable {
    static let shared = AppLog()

    enum Level: String { case info = "INFO", warn = "WARN", error = "ERROR" }

    struct LogDay: Identifiable, Hashable, Sendable {
        let dateString: String
        let url: URL
        let bytes: Int64
        var id: String { dateString }
    }

    static let retentionDays = 10

    private let queue = DispatchQueue(label: "lelvo.log")
    private let osLog = Logger(subsystem: "app.lelvo", category: "app")
    #if DEBUG
    private let maxBytesPerDay = 4_000_000
    #else
    private let maxBytesPerDay = 2_000_000
    #endif
    private let logsDir: URL
    let fileURL: URL
    // Accessed only on `queue` (DateFormatters are not thread-safe).
    private let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private var lastPrunedDay = ""
    private var cachedSecrets: [String] = []
    private var secretsFetchedAt: Date = .distantPast

    private init() {
        var dir = AppPaths.support.appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        #if os(iOS)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: dir.path)
        #endif
        logsDir = dir
        let today = dayFormatter.string(from: Date())
        fileURL = dir.appendingPathComponent("lelvo-\(today).log")
        // Marks a relaunch, so Scripts/check-log.py drops sends the killed process never ended.
        log("Log opened for a new app process")
    }

    /// Invalidates the cached Keychain secrets so newly stored credentials are redacted immediately.
    static func invalidateSecretCache() {
        shared.queue.async {
            shared.secretsFetchedAt = .distantPast
        }
    }

    /// Reads Keychain secrets on `queue` and caches them briefly so high-volume logging never stalls callers with IPC.
    private func currentSecrets(force: Bool = false) -> [String] {
        let now = Date()
        if !force, now.timeIntervalSince(secretsFetchedAt) < 30 { return cachedSecrets }
        secretsFetchedAt = now
        cachedSecrets = [KeychainStore.string(for: .botToken), KeychainStore.string(for: .passphrase), KeychainStore.string(for: .chatId),
                         KeychainStore.string(for: .tdApiHash), KeychainStore.string(for: .googleRefreshToken),
                         KeychainStore.string(for: .s3AccessKeyId), KeychainStore.string(for: .s3SecretAccessKey),
                         TDCredentials.bundled?.apiHash]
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

    private func dailyURL(for day: String) -> URL {
        logsDir.appendingPathComponent("lelvo-\(day).log")
    }

    private func pruneOldLogsIfNeeded(today: String, now: Date) {
        guard lastPrunedDay != today else { return }
        lastPrunedDay = today
        let fm = FileManager.default
        let cutoff = Calendar.current.date(byAdding: .day, value: -(Self.retentionDays - 1), to: Calendar.current.startOfDay(for: now)) ?? now
        let cutoffString = dayFormatter.string(from: cutoff)
        guard let files = try? fm.contentsOfDirectory(at: logsDir, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles) else { return }
        for url in files {
            let name = url.lastPathComponent
            if name.hasPrefix("lelvo-"), name.hasSuffix(".log"), name.count == 20 {
                let day = String(name.dropFirst(6).dropLast(4))
                if day < cutoffString { try? fm.removeItem(at: url) }
            } else if name == "lelvo.log" || name == "lelvo.old.log" {
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if modified < cutoff { try? fm.removeItem(at: url) }
            }
        }
    }

    private func trimIfOversized(_ url: URL) {
        let fm = FileManager.default
        guard let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue, size > maxBytesPerDay else { return }
        guard let data = try? Data(contentsOf: url) else { return }
        // Keep the newest ~75% of the day's log starting on a clean line boundary.
        let keepTarget = (maxBytesPerDay * 3) / 4
        let start = max(0, data.count - keepTarget)
        let sliceStart = data[start...].firstIndex(of: 0x0A).map { $0 + 1 } ?? start
        let trimmed = sliceStart < data.count ? data.subdata(in: sliceStart..<data.count) : Data()
        try? trimmed.write(to: url, options: .atomic)
    }

    private func writeLine(_ message: String, level: Level, at now: Date) {
        let clean = Redactor.redact(message, extraSecrets: currentSecrets())
        osLog.log("\(level.rawValue, privacy: .public) \(clean, privacy: .private)")
        let line = "\(formatter.string(from: now)) [\(level.rawValue)] \(clean)\n"
        #if DEBUG
        print(line, terminator: "") // visible in a live device console (devicectl --console)
        #endif
        let day = dayFormatter.string(from: now)
        pruneOldLogsIfNeeded(today: day, now: now)
        let target = dailyURL(for: day)
        let fm = FileManager.default
        if !fm.fileExists(atPath: target.path) { fm.createFile(atPath: target.path, contents: nil) }
        if let h = try? FileHandle(forWritingTo: target) {
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: Data(line.utf8))
            try? h.close()
        }
        trimIfOversized(target)
    }

    func error(_ message: String) { log(message, level: .error) }
    func warn(_ message: String) { log(message, level: .warn) }

    /// Retained daily log files, newest first (up to 10 days).
    func availableDays() -> [LogDay] {
        queue.sync {
            listDailyFiles().reversed()
        }
    }

    /// Chronological (oldest first) list of daily log files on disk.
    private func listDailyFiles() -> [LogDay] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: logsDir, includingPropertiesForKeys: [.fileSizeKey], options: .skipsHiddenFiles) else { return [] }
        return urls.compactMap { url -> LogDay? in
            let name = url.lastPathComponent
            guard name.hasPrefix("lelvo-"), name.hasSuffix(".log"), name.count == 20 else { return nil }
            let day = String(name.dropFirst(6).dropLast(4))
            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            return LogDay(dateString: day, url: url, bytes: size)
        }.sorted { $0.dateString < $1.dateString }
    }

    /// Log text for one day (`"YYYY-MM-DD"`) or all retained days (`nil`), redacted again in case secrets changed.
    func contents(day: String? = nil) -> String {
        queue.sync {
            let text: String
            if let day {
                text = (try? String(contentsOf: dailyURL(for: day), encoding: .utf8)) ?? ""
            } else {
                var sections: [String] = []
                let legacyOld = logsDir.appendingPathComponent("lelvo.old.log")
                let legacyCur = logsDir.appendingPathComponent("lelvo.log")
                for url in [legacyOld, legacyCur] {
                    if let t = try? String(contentsOf: url, encoding: .utf8), !t.isEmpty { sections.append(t) }
                }
                let days = listDailyFiles()
                for d in days {
                    if let t = try? String(contentsOf: d.url, encoding: .utf8), !t.isEmpty {
                        sections.append(days.count > 1 ? "=== \(d.dateString) ===\n\(t)" : t)
                    }
                }
                text = sections.joined(separator: "\n")
            }
            return Redactor.redact(text, extraSecrets: currentSecrets(force: true))
        }
    }

    func exportFile(day: String? = nil) -> URL? {
        let filename = day.map { "Lelvo-log-\($0).txt" } ?? "Lelvo-log.txt"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        do {
            try contents(day: day).write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch { return nil }
    }

    func clear() {
        queue.sync {
            let fm = FileManager.default
            if let urls = try? fm.contentsOfDirectory(at: logsDir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
                for url in urls where url.pathExtension == "log" {
                    try? fm.removeItem(at: url)
                }
            }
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
