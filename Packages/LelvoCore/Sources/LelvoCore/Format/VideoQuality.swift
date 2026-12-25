import Foundation

/// Which stored version of a cloud video plays.
public enum VideoQuality: String, Sendable {
    /// The original (or its edit, role `e`): full resolution, full bitrate.
    case original
    /// The fast version (role `sp`): at most 720p 30 fps, ~1.1 Mbit/s.
    case streamingCopy
}

/// The user's setting for cloud video playback.
public enum VideoQualityPreference: String, CaseIterable, Sendable {
    /// Fast version on mobile data or a slow connection, original otherwise.
    case automatic
    /// Always the original, even if it buffers.
    case original
}

/// When to make a fast version (role `sp`) of a video. Telegram sends free accounts ~300–900 KB/s (and mobile 4G can
/// dip lower), while phone originals are 15–60 Mbit/s. At 720p30 HEVC ~1.1 Mbit/s (~140 KB/s), playback starts at once
/// on 4G/5G and Wi-Fi alike, 512 KB of preload buffers ~3.5 s, and Drive storage overhead stays ~2.5% of a 4K original.
public enum StreamingCopyPolicy {
    /// Max long side in pixels (720p for 16:9 / 9:16).
    public static let maxLongSide: Int = 1280
    /// Max frame rate for the fast version (30 fps keeps decode effortless on low-end phones and halves bitrate).
    public static let maxFrameRate: Double = 30
    /// Target video bitrate (~140 KB/s): smooth even on congested 4G and throttled Telegram free accounts.
    public static let targetBitsPerSecond: Double = 1_100_000
    /// Bitrate for a fast version at `fps` (capped at `maxFrameRate`).
    public static func targetBitsPerSecond(fps: Double) -> Double { targetBitsPerSecond }
    /// Below this the original streams about as easily as a fast version would.
    public static let minimumBitsPerSecond: Double = 2_500_000
    /// Smaller videos load in a moment anyway.
    public static let minimumBytes: Int64 = 4 << 20
    /// Videos at or above this size always qualify for a fast version, even at 1080p or when duration is missing
    /// (e.g. multi-GB NLE exports or multi-part cloud files that are slow to seek/stream raw).
    public static let largeVideoBytes: Int64 = 200 << 20
    /// A copy at least this much smaller than the original is worth storing.
    public static let maximumSizeRatio = 0.7

    public static func shouldMake(_ item: MediaItem) -> Bool {
        guard item.kind == .video, item.fileSize >= minimumBytes else { return false }
        let longSide = max(item.pixelWidth, item.pixelHeight), shortSide = min(item.pixelWidth, item.pixelHeight)
        if item.fileSize >= largeVideoBytes || longSide > 1920 || shortSide > 1080 { return true }
        guard let bits = item.originalBitsPerSecond else { return false }
        return bits > minimumBitsPerSecond
    }

    public static func isWorthKeeping(copyBytes: Int64, originalBytes: Int64) -> Bool {
        copyBytes > 0 && Double(copyBytes) < Double(originalBytes) * maximumSizeRatio
    }
}

/// Picks the version to play when a cloud video opens, and when to fall back to the copy while playing.
public enum VideoQualityPolicy {
    /// The original paused to load for this long while playing: switch to the copy (Automatic only).
    public static let stallSecondsBeforeFallback: TimeInterval = 3

    /// A fast version shows the same picture as the original, only smaller: the same shape (width : height). A copy
    /// built on a wrong frame size (turned, stretched, with black bars) fails this, and plays the original instead.
    /// Unknown original size: nothing to compare, so it passes. Unknown copy size: it can't be shown, so it fails.
    public static func fastVersionMatches(originalWidth: Int, originalHeight: Int, copyWidth: Int, copyHeight: Int) -> Bool {
        guard originalWidth > 0, originalHeight > 0 else { return true }
        guard copyWidth > 0, copyHeight > 0 else { return false }
        let original = Double(originalWidth) / Double(originalHeight)
        let copy = Double(copyWidth) / Double(copyHeight)
        return abs(original - copy) / original <= 0.03
    }

    /// Automatic always starts on the fast version when there is one: it plays at once on any connection, and the
    /// viewer's quality button switches to the original whenever the user wants it.
    public static func initial(preference: VideoQualityPreference, hasCopy: Bool, isExpensiveNetwork: Bool,
                               bytesPerSecond: Double?, originalBitsPerSecond: Double?) -> VideoQuality {
        guard hasCopy, preference == .automatic else { return .original }
        return .streamingCopy
    }

    /// Whether a stall while playing the original should switch to the copy. Never overrides the user's own
    /// choice in the viewer or the Original setting.
    public static func fallsBackOnStall(playing: VideoQuality, preference: VideoQualityPreference,
                                        hasCopy: Bool, userChose: Bool) -> Bool {
        playing == .original && preference == .automatic && hasCopy && !userChose
    }
}

/// Download speed from the bytes playback already fetches (no test traffic): an exponentially weighted average
/// of reads that actually waited for the network.
public struct ThroughputEstimator: Sendable {
    /// Reads served from what's already downloaded return instantly and say nothing about the connection.
    public static let minimumSeconds = 0.15
    public static let minimumBytes = 256 << 10
    private static let weight = 0.3
    public private(set) var bytesPerSecond: Double?

    public init() {}

    public mutating func add(bytes: Int, seconds: TimeInterval) {
        guard bytes >= Self.minimumBytes, seconds >= Self.minimumSeconds else { return }
        let sample = Double(bytes) / seconds
        bytesPerSecond = bytesPerSecond.map { $0 + Self.weight * (sample - $0) } ?? sample
    }
}

extension MediaItem {
    /// A fast version is stored with all of its parts.
    public var hasStreamingCopy: Bool {
        let have = parts("sp").count
        return have > 0 && have == (expectedParts?["sp"] ?? 1)
    }

    /// Resolution label of a version, from the original's pixel size: "4K", "1080p", "720p"… The fast version is
    /// at most `StreamingCopyPolicy.maxLongSide` (1280) pixels on its long side.
    public func resolutionLabel(_ quality: VideoQuality) -> String? {
        let long = max(pixelWidth, pixelHeight), short = min(pixelWidth, pixelHeight)
        guard long > 0, short > 0 else { return nil }
        let maxLong = Double(StreamingCopyPolicy.maxLongSide)
        let shown = quality == .original ? short : Int((Double(short) * min(1, maxLong / Double(long))).rounded())
        switch shown {
        case 2160...: return "4K"
        case 1440..<2160: return "1440p"
        case 1080..<1440: return "1080p"
        case 720..<1080: return "720p"
        default: return "\(shown)p"
        }
    }

    /// Average bitrate of the original, from its size and duration.
    public var originalBitsPerSecond: Double? {
        guard let duration, duration > 0, fileSize > 0 else { return nil }
        return Double(fileSize) * 8 / duration
    }
}
