import Foundation
import CryptoKit
import Testing
@testable import LelvoCore

@Suite struct DeviceLogTests {
    @Test func captionRoundTripsEncryptedAndPlainAndRejectsWrongKey() throws {
        let keyA = E2EKeys(master: SymmetricKey(size: .bits256)).captionKey
        let keyB = E2EKeys(master: SymmetricKey(size: .bits256)).captionKey
        let payload = DeviceLog.Payload(
            op: .seen,
            id: "dev-abc123",
            name: "iPhone 17",
            os: .ios,
            app: "1.5.8",
            ts: 1_767_168_000
        )

        let encrypted = try DeviceLog.caption(payload, captionKey: keyA)
        #expect(DeviceLog.isNote(encrypted))
        #expect(encrypted.hasPrefix(DeviceLog.encryptedPrefix))
        // Must fit comfortably in Telegram's 1024-char caption limit and never expose plaintext device name.
        #expect(encrypted.count < 320)
        #expect(!encrypted.contains("iPhone"))
        #expect(DeviceLog.parseCaption(encrypted, captionKey: keyA) == payload)
        #expect(DeviceLog.parseCaption(encrypted, captionKey: keyB) == nil)
        #expect(DeviceLog.parseCaption(encrypted, captionKey: nil) == nil)

        let plain = try DeviceLog.caption(payload, captionKey: nil)
        #expect(DeviceLog.isNote(plain))
        #expect(DeviceLog.parseCaption(plain, captionKey: nil) == payload)
        #expect(DeviceLog.parseCaption(plain, captionKey: keyA) == nil)
    }

    @Test func reduceTracksDevicesOrdersCurrentFirstAndHonorsRevoke() {
        let t1: Int64 = 1_700_000_000
        let t2: Int64 = 1_700_010_000
        let t3: Int64 = 1_700_020_000
        let ref1 = ObjectRef(provider: .drive, id: "f1")
        let ref2 = ObjectRef(provider: .drive, id: "f2")
        let ref3 = ObjectRef(provider: .drive, id: "f3")
        let ref4 = ObjectRef(provider: .drive, id: "f4")

        let entries: [DeviceLog.Entry] = [
            .init(payload: .init(op: .seen, id: "mac-1", name: "MacBook Pro", os: .macos, app: "1.5.8", ts: t2), ref: ref1, date: Date(timeIntervalSince1970: Double(t2))),
            .init(payload: .init(op: .seen, id: "ios-1", name: "iPhone 17", os: .ios, app: "1.5.8", ts: t1), ref: ref2, date: Date(timeIntervalSince1970: Double(t1))),
            .init(payload: .init(op: .seen, id: "and-1", name: "Pixel 9", os: .android, app: "1.5.8", ts: t1), ref: ref3, date: Date(timeIntervalSince1970: Double(t1))),
            .init(payload: .init(op: .revoke, id: "and-1", ts: t3), ref: ref4, date: Date(timeIntervalSince1970: Double(t3))),
        ]

        let snap = DeviceLog.reduce(entries, currentDeviceId: "ios-1", localUnlockedAt: Date(timeIntervalSince1970: Double(t1)))
        #expect(!snap.currentDeviceRevoked)
        #expect(snap.devices.map(\.id) == ["ios-1", "mac-1"])
        #expect(snap.devices[0].name == "iPhone 17")
        #expect(snap.devices[1].name == "MacBook Pro")

        // From the revoked Android device's perspective (unlocked before t3), it detects remote sign-out.
        let revokedSnap = DeviceLog.reduce(entries, currentDeviceId: "and-1", localUnlockedAt: Date(timeIntervalSince1970: Double(t2)))
        #expect(revokedSnap.currentDeviceRevoked)

        // If the user re-unlocks that Android device after t3, the older revoke does not kick them out again.
        let reUnlocked = DeviceLog.reduce(entries, currentDeviceId: "and-1", localUnlockedAt: Date(timeIntervalSince1970: Double(t3 + 60)))
        #expect(!reUnlocked.currentDeviceRevoked)
    }

    @Test func heartbeatIntervalsRespectTelegramAndCloudProviders() {
        let now = Date(timeIntervalSince1970: 1_767_168_000)
        #expect(DeviceLog.shouldPublishHeartbeat(lastPublishedAt: nil, now: now, kind: .telegram))
        #expect(!DeviceLog.shouldPublishHeartbeat(lastPublishedAt: now.addingTimeInterval(-3 * 86_400), now: now, kind: .telegram))
        #expect(DeviceLog.shouldPublishHeartbeat(lastPublishedAt: now.addingTimeInterval(-7 * 86_400), now: now, kind: .telegram))

        #expect(!DeviceLog.shouldPublishHeartbeat(lastPublishedAt: now.addingTimeInterval(-12 * 3_600), now: now, kind: .drive))
        #expect(DeviceLog.shouldPublishHeartbeat(lastPublishedAt: now.addingTimeInterval(-24 * 3_600), now: now, kind: .drive))
    }
}
