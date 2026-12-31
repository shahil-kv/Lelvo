import Foundation
import CryptoKit

/// Per-library linked device presence and soft remote sign-out (zero-server, encrypted with `captionKey`).
///
/// Each device writes a tiny `CGD1E:` caption when it unlocks a library and refreshes at most once every 24 hours on
/// cloud folders (Drive, Dropbox, OneDrive, S3, WebDAV) or once every 7 days on Telegram, deleting its previous note
/// so each active device leaves at most one tiny object in the library. Older Lelvo versions ignore `CGD1:`/`CGD1E:`.
public enum DeviceLog {
    public static let plainPrefix = "CGD1:"
    public static let encryptedPrefix = "CGD1E:"
    static let captionAAD = "CGD1E"

    /// Respects Telegram's channel limits while keeping cloud folder libraries fresh daily.
    public static func heartbeatInterval(for kind: StorageKind) -> TimeInterval {
        switch kind {
        case .telegram: return 7 * 86_400
        default: return 86_400
        }
    }

    public static func shouldPublishHeartbeat(lastPublishedAt: Date?, now: Date = Date(), kind: StorageKind) -> Bool {
        guard let lastPublishedAt else { return true }
        return now.timeIntervalSince(lastPublishedAt) >= heartbeatInterval(for: kind)
    }

    public enum Op: String, Codable, Sendable {
        case seen
        case revoke
    }

    public enum Platform: String, Codable, Sendable {
        case ios
        case macos
        case android

        public var label: String {
            switch self {
            case .ios: return "iPhone"
            case .macos: return "Mac"
            case .android: return "Android"
            }
        }
    }

    public struct Payload: Codable, Equatable, Sendable {
        public var v = 1
        public var op: Op
        /// Random per-install identifier (never a hardware serial or personal identifier).
        public var id: String
        /// Generic device model name (e.g. "iPhone 17", "MacBook Pro", "Pixel 9").
        public var name: String?
        public var os: Platform?
        public var app: String?
        /// Unix timestamp in seconds when this note was created.
        public var ts: Int64

        public init(op: Op, id: String, name: String? = nil, os: Platform? = nil, app: String? = nil, ts: Int64) {
            self.op = op
            self.id = id
            self.name = name
            self.os = os
            self.app = app
            self.ts = ts
        }
    }

    /// One raw device note found while listing the library.
    public struct Entry: Codable, Equatable, Sendable {
        public var payload: Payload
        public var ref: ObjectRef
        public var date: Date

        public init(payload: Payload, ref: ObjectRef, date: Date) {
            self.payload = payload
            self.ref = ref
            self.date = date
        }
    }

    /// Active device resolved from all `Entry` records for a single library.
    public struct Device: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String
        public var platform: Platform
        public var appVersion: String?
        public var firstSeen: Date
        public var lastActive: Date
        public var refs: [ObjectRef]

        public init(id: String, name: String, platform: Platform, appVersion: String?,
                    firstSeen: Date, lastActive: Date, refs: [ObjectRef]) {
            self.id = id
            self.name = name
            self.platform = platform
            self.appVersion = appVersion
            self.firstSeen = firstSeen
            self.lastActive = lastActive
            self.refs = refs
        }
    }

    public struct Snapshot: Equatable, Sendable {
        public var devices: [Device]
        /// True when another device posted a `revoke` note for `currentDeviceId` newer than `localUnlockedAt`.
        public var currentDeviceRevoked: Bool

        public init(devices: [Device], currentDeviceRevoked: Bool) {
            self.devices = devices
            self.currentDeviceRevoked = currentDeviceRevoked
        }
    }

    public static func isNote(_ caption: String) -> Bool {
        caption.hasPrefix(plainPrefix) || caption.hasPrefix(encryptedPrefix)
    }

    public static func caption(_ payload: Payload, captionKey: SymmetricKey?) throws -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = try e.encode(payload)
        guard let key = captionKey else { return plainPrefix + String(decoding: json, as: UTF8.self) }
        return encryptedPrefix + (try E2EKeys.sealCaption(json, key: key, aad: captionAAD)).base64EncodedString()
    }

    /// Decrypts and decodes a device note directly from its caption (zero extra file downloads required).
    public static func parseCaption(_ text: String, captionKey: SymmetricKey?) -> Payload? {
        let json: Data
        if text.hasPrefix(plainPrefix) {
            guard captionKey == nil else { return nil }
            json = Data(text.dropFirst(plainPrefix.count).utf8)
        } else if text.hasPrefix(encryptedPrefix), let key = captionKey,
                  let blob = Data(base64Encoded: String(text.dropFirst(encryptedPrefix.count))),
                  let opened = try? E2EKeys.openCaption(blob, key: key, aad: captionAAD) {
            json = opened
        } else {
            return nil
        }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: json),
              payload.v == 1,
              !payload.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return payload
    }

    /// Resolves raw `seen` / `revoke` entries into the active device list (current device first, then most recently active).
    public static func reduce(_ entries: [Entry], currentDeviceId: String?, localUnlockedAt: Date? = nil) -> Snapshot {
        var byId: [String: [Entry]] = [:]
        for entry in entries {
            byId[entry.payload.id, default: []].append(entry)
        }

        var devices: [Device] = []
        var revokedCurrent = false
        let localUnlockTs = localUnlockedAt.map { Int64($0.timeIntervalSince1970) }

        for (deviceId, group) in byId {
            let seenEntries = group.filter { $0.payload.op == .seen }
            let revokeEntries = group.filter { $0.payload.op == .revoke }
            let newestRevokeTs = revokeEntries.map(\.payload.ts).max()
            let newestSeen = seenEntries.max { ($0.payload.ts, $0.date) < ($1.payload.ts, $1.date) }

            if deviceId == currentDeviceId, let revokeTs = newestRevokeTs {
                if let unlockTs = localUnlockTs {
                    if revokeTs > unlockTs { revokedCurrent = true }
                } else if newestSeen == nil || revokeTs >= newestSeen!.payload.ts {
                    revokedCurrent = true
                }
            }

            guard let latest = newestSeen else { continue }
            if let revokeTs = newestRevokeTs, revokeTs >= latest.payload.ts {
                continue
            }

            let firstTs = seenEntries.map(\.payload.ts).min() ?? latest.payload.ts
            let platform = latest.payload.os ?? .ios
            let cleanName = latest.payload.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (cleanName?.isEmpty == false ? cleanName! : platform.label)
            devices.append(Device(
                id: deviceId,
                name: name,
                platform: platform,
                appVersion: latest.payload.app,
                firstSeen: Date(timeIntervalSince1970: TimeInterval(firstTs)),
                lastActive: Date(timeIntervalSince1970: TimeInterval(latest.payload.ts)),
                refs: seenEntries.map(\.ref)
            ))
        }

        devices.sort { a, b in
            let aCurrent = a.id == currentDeviceId
            let bCurrent = b.id == currentDeviceId
            if aCurrent != bCurrent { return aCurrent }
            if a.lastActive != b.lastActive { return a.lastActive > b.lastActive }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }

        return Snapshot(devices: devices, currentDeviceRevoked: revokedCurrent)
    }
}
