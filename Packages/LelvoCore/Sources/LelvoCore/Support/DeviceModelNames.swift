import Foundation

/// Maps Apple's internal hardware identifiers (`hw.machine` on iOS/iPadOS, `hw.model` on macOS) to clean, generic
/// device names ("iPhone", "iPad", "Mac") for Telegram's `setTdlibParameters.deviceModel`, so users never see raw
/// identifiers like `iPhone18,1` or mismatched model numbers in Telegram's login alert.
public enum DeviceModelNames {
    public static func displayName(for identifier: String, fallback: String) -> String {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        if trimmed.hasPrefix("iPhone") { return "iPhone" }
        if trimmed.hasPrefix("iPad") { return "iPad" }
        if trimmed.hasPrefix("iPod") { return "iPod touch" }
        if trimmed.hasPrefix("Mac") || trimmed.hasPrefix("iMac") { return "Mac" }
        return fallback
    }
}
