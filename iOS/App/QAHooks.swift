#if DEBUG
import Foundation
import Photos
import UIKit
import LelvoCore
import CryptoKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// QA launch arguments for real-account tests on a simulator (docs/MANUAL_TEST_PLAN.md 1.20–1.22). Debug only.
///   -QADeleteNewest <n> <delay s>   deletes n photos still queued, after the delay (iOS asks first)
///   -QAEditNewestBackedUp           crops the newest backed-up photo, as an edit in Photos
///   -QADropNewestInTelegram         deletes the newest backed-up photo's messages as if from another device
///   -QAMakeMedia                    adds a Live Photo and a 2 s video dated 2024-07-01 23:30 UTC to Photos (EDGE_CASES P3, P6)
///   -QALocalRoundTrip               the backup's export and the restore's save, with no storage in between, for the
///                                   newest Live Photo and video in Photos: bytes, pairing and date must survive
///   -QARoundTripNewest <n>          saves the n newest backed-up items back to Photos (copies, phone copy or not) and
///                                   compares bytes, the Live Photo's video and pairing, and the date
enum QAHooks {
    static func runIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        func value(_ name: String, _ offset: Int = 1) -> Int? {
            args.firstIndex(of: name).flatMap { args.indices.contains($0 + offset) ? Int(args[$0 + offset]) : nil }
        }
        if let n = value("-QADeleteNewest") {
            let delay = value("-QADeleteNewest", 2) ?? 15
            Task.detached {
                try? await Task.sleep(for: .seconds(delay))
                // Photos still waiting in the queue, so the delete lands mid-run.
                let queued = (try? AppEnvironment.shared.store.items(status: .queued)) ?? []
                let ids = Array(queued.compactMap(\.localIdentifier).suffix(n))
                do { try await AppEnvironment.shared.photos.deleteAssets(ids); appLog("QA: deleted \(ids.count) photos") }
                catch { appLog("QA: delete failed: \(error.localizedDescription)") }
            }
        }
        if args.contains("-QAVerifyAll") {
            Task.detached {
                let env = AppEnvironment.shared
                try? await Task.sleep(for: .seconds(10))
                try? await env.td.waitUntilReady(timeout: 90)
                let items = ((try? env.store.items(status: .backedUp)) ?? []).filter { $0.sizeClass == .normal }
                var ok = 0, bad: [String] = []
                for item in items { if await env.freeUpSpace.verify(item) { ok += 1 } else { bad.append(item.filename) } }
                appLog("QA: verified \(ok) of \(items.count) in Telegram (every part, size equal); not confirmed: \(bad.prefix(10).joined(separator: ", "))")
            }
        }
        if args.contains("-QARoundTrip") {
            Task.detached { await roundTrip() }
        }
        if args.contains("-QAMakeMedia") {
            Task.detached { await makeMedia() }
        }
        if args.contains("-QALocalRoundTrip") {
            Task.detached { await localRoundTrip() }
        }
        if let n = value("-QARoundTripNewest") {
            Task.detached { await roundTripNewest(n) }
        }
        if args.contains("-QAEditNewestBackedUp") {
            Task.detached { await editNewestBackedUp() }
        }
        if args.contains("-QADropNewestInTelegram") {
            Task.detached {
                let env = AppEnvironment.shared
                for _ in 0..<60 where env.library.chatId == nil { try? await Task.sleep(for: .seconds(1)) }
                guard let chat = env.library.chatId, let item = newestBackedUp() else { appLog("QA: nothing to drop"); return }
                do {
                    try await env.td.waitUntilReady(timeout: 90)
                    try await env.td.qaDeleteAsIfElsewhere(chatId: chat, ids: item.allMessageIds)
                    appLog("QA: removed \(item.filename) in Telegram")
                } catch { appLog("QA: drop failed: \(error.localizedDescription)") }
            }
        }
    }

    /// Saves every cloud-only photo and video back to Photos and compares the saved original's SHA-256 and date with
    /// the backup's. Logs one line per item: "QA: round trip <name>: bytes match/DIFFER, date match/DIFFER".
    private static func roundTrip() async {
        let env = AppEnvironment.shared
        try? await Task.sleep(for: .seconds(10))
        try? await env.td.waitUntilReady(timeout: 90)
        let items = ((try? env.store.items(status: .backedUp)) ?? []).filter {
            $0.kind != .livePhoto && ($0.localIdentifier.map { env.photos.asset(localIdentifier: $0) == nil } ?? true)
        }
        appLog("QA: round trip for \(items.count) cloud-only items")
        for item in items.prefix(4) {
            do {
                guard let id = try await GalleryActions.saveToPhotos(item),
                      let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject,
                      let res = PHAssetResource.assetResources(for: asset).first(where: { $0.type == .photo || $0.type == .video }) else {
                    appLog("QA: round trip \(item.filename): not saved"); continue
                }
                let data: Data = try await withCheckedThrowingContinuation { c in
                    let buffer = NSMutableData()
                    PHAssetResourceManager.default().requestData(for: res, options: nil) { buffer.append($0) } completionHandler: { e in
                        if let e { c.resume(throwing: e) } else { c.resume(returning: buffer as Data) }
                    }
                }
                let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                let sameDate = item.creationDate.map { abs(($0.timeIntervalSince(asset.creationDate ?? .distantPast))) < 1 } ?? true
                appLog("QA: round trip \(item.filename) (\(item.kind)): bytes \(sha == item.sha256 ? "match" : "DIFFER"), date \(sameDate ? "match" : "DIFFER"), \(data.count) bytes")
            } catch { appLog("QA: round trip \(item.filename) failed: \(error.localizedDescription)") }
        }
    }

    // MARK: - Live Photo and video date round trip (EDGE_CASES P3, P6)

    /// A fixed instant late in the evening UTC, which is already the next day east of UTC: a date read as local time
    /// instead of UTC shows up as the wrong day.
    static let qaVideoDate = Date(timeIntervalSince1970: 1_719_876_600)

    private static func makeMedia() async {
        try? await Task.sleep(for: .seconds(3))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qa-media-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            let id = UUID().uuidString
            let still = dir.appendingPathComponent("IMG_QA.JPG"), motion = dir.appendingPathComponent("IMG_QA.MOV")
            try writeStill(to: still, contentId: id)
            try await writeMovie(to: motion, contentId: id, seconds: 2, color: 0.2)
            try await PHPhotoLibrary.shared().performChanges {
                let r = PHAssetCreationRequest.forAsset()
                r.addResource(with: .photo, fileURL: still, options: nil)
                r.addResource(with: .pairedVideo, fileURL: motion, options: nil)
                r.creationDate = Date()
            }
            let video = dir.appendingPathComponent("QA_DATED.MOV")
            try await writeMovie(to: video, contentId: nil, seconds: 2, color: 0.7)
            try await PHPhotoLibrary.shared().performChanges {
                let r = PHAssetCreationRequest.forAsset()
                r.addResource(with: .video, fileURL: video, options: nil)
                r.creationDate = qaVideoDate
            }
            appLog("QA: made a Live Photo and a dated video")
        } catch { appLog("QA: making media failed: \(error.localizedDescription)") }
    }

    private static func writeStill(to url: URL, contentId: String) throws {
        let size = 64
        let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.3, green: 0.1, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        // Apple's maker note key 17 is the Live Photo content identifier, the same one the movie carries.
        CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImagePropertyMakerAppleDictionary: ["17": contentId]] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }

    private static func writeMovie(to url: URL, contentId: String?, seconds: Int, color: CGFloat) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let side = 64
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
                                                                         AVVideoWidthKey: side, AVVideoHeightKey: side])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: side,
            kCVPixelBufferHeightKey as String: side])
        writer.add(input)
        var stillTime: AVAssetWriterInputMetadataAdaptor?
        if let contentId {
            let item = AVMutableMetadataItem()
            item.keySpace = .quickTimeMetadata
            item.key = "com.apple.quicktime.content.identifier" as NSString
            item.value = contentId as NSString
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            writer.metadata = [item]
            let spec: NSDictionary = [kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier: "mdta/com.apple.quicktime.still-image-time",
                                      kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType: kCMMetadataBaseDataType_SInt8]
            var desc: CMFormatDescription?
            CMMetadataFormatDescriptionCreateWithMetadataSpecifications(allocator: kCFAllocatorDefault, metadataType: kCMMetadataFormatType_Boxed,
                                                                        metadataSpecifications: [spec] as CFArray, formatDescriptionOut: &desc)
            let metaInput = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: desc)
            writer.add(metaInput)
            stillTime = AVAssetWriterInputMetadataAdaptor(assetWriterInput: metaInput)
        }
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        if let stillTime {
            let item = AVMutableMetadataItem()
            item.key = "com.apple.quicktime.still-image-time" as NSString
            item.keySpace = .quickTimeMetadata
            item.value = 0 as NSNumber
            item.dataType = kCMMetadataBaseDataType_SInt8 as String
            stillTime.append(AVTimedMetadataGroup(items: [item], timeRange: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 100))))
            stillTime.assetWriterInput.markAsFinished()
        }
        let fps = 10
        for frame in 0..<(seconds * fps) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, side, side, kCVPixelFormatType_32BGRA, nil, &buffer)
            guard let buffer else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer), Int32(color * 255) + Int32(frame), CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    /// What a backup reads from Photos (`exportOriginal`, the same bytes the uploader encrypts) and what a restore
    /// writes back (`restore`, the same call Save to Photos makes), joined directly. One line per item:
    /// "QA: local round trip <kind>: original match/DIFFER, video match/DIFFER/none, live yes/no, date match/DIFFER".
    private static func localRoundTrip() async {
        try? await Task.sleep(for: .seconds(5))
        let env = AppEnvironment.shared
        let newest = PHFetchOptions()
        newest.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        var picks: [PHAsset] = []
        let all = PHAsset.fetchAssets(with: newest)
        var gotLive = false, gotVideo = false
        all.enumerateObjects { a, _, stop in
            if !gotLive, a.mediaSubtypes.contains(.photoLive) { picks.append(a); gotLive = true }
            if !gotVideo, a.mediaType == .video { picks.append(a); gotVideo = true }
            if gotLive && gotVideo { stop.pointee = true }
        }
        appLog("QA: local round trip for \(picks.count) items (Live Photo \(gotLive), video \(gotVideo)), time zone \(TimeZone.current.identifier)")
        for asset in picks {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qa-rt-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            do {
                let exported = try await env.photos.exportOriginal(of: asset, into: dir)
                let original = try Data(contentsOf: exported.primaryURL)
                let paired = try exported.pairedVideoURL.map { try Data(contentsOf: $0) }
                var item = MediaItem(id: UUID().uuidString.lowercased(), localIdentifier: nil, sha256: sha(original),
                                     filename: exported.primaryFilename, kind: exported.kind, uti: exported.primaryUTI,
                                     creationDate: asset.creationDate, latitude: nil, longitude: nil,
                                     pixelWidth: asset.pixelWidth, pixelHeight: asset.pixelHeight, duration: nil,
                                     fileSize: Int64(original.count), encrypted: true, status: .backedUp)
                item.setParts([RemoteFile(messageId: 1, fileId: "", fileUniqueId: "", size: Int64(original.count))], role: "o", expected: 1)
                var files = ["o": exported.primaryURL]
                if let paired, let url = exported.pairedVideoURL {
                    item.pairedVideoFilename = exported.pairedVideoFilename
                    item.pairedVideoSize = Int64(paired.count)
                    item.setParts([RemoteFile(messageId: 2, fileId: "", fileUniqueId: "", size: Int64(paired.count))], role: "pv", expected: 1)
                    files["pv"] = url
                }
                guard let id = try await env.photos.restore(item, plan: RestorePlan.make(for: item), files: files, albums: []),
                      let back = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else {
                    appLog("QA: local round trip \(exported.kind): not saved"); continue
                }
                let resources = PHAssetResource.assetResources(for: back)
                guard let main = resources.first(where: { $0.type == .photo || $0.type == .video }) else { continue }
                let same = sha(try await resourceData(main)) == sha(original) ? "match" : "DIFFER"
                var video = "none"
                if let pv = resources.first(where: { $0.type == .pairedVideo }), let paired {
                    video = sha(try await resourceData(pv)) == sha(paired) ? "match" : "DIFFER"
                }
                let live = back.mediaSubtypes.contains(.photoLive) ? "yes" : "no"
                let date = abs((asset.creationDate ?? .distantPast).timeIntervalSince(back.creationDate ?? .distantFuture)) < 1
                appLog("QA: local round trip \(exported.kind): original \(same), video \(video), live \(live), date \(date ? "match" : "DIFFER") (\(Int(back.creationDate?.timeIntervalSince1970 ?? 0)))")
            } catch { appLog("QA: local round trip failed: \(error.localizedDescription)") }
        }
    }

    private static func resourceData(_ res: PHAssetResource) async throws -> Data {
        try await withCheckedThrowingContinuation { c in
            let buffer = NSMutableData()
            PHAssetResourceManager.default().requestData(for: res, options: nil) { buffer.append($0) } completionHandler: { e in
                if let e { c.resume(throwing: e) } else { c.resume(returning: buffer as Data) }
            }
        }
    }

    private static func sha(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    /// One line per item: "QA: round trip newest <kind>: original match/DIFFER, video match/DIFFER/none, live yes/no, date match/DIFFER".
    private static func roundTripNewest(_ n: Int) async {
        let env = AppEnvironment.shared
        try? await Task.sleep(for: .seconds(10))
        if env.usesTelegram { try? await env.td.waitUntilReady(timeout: 90) }
        let items = ((try? env.store.items(status: .backedUp)) ?? [])
            .sorted { ($0.uploadedAt ?? .distantPast) > ($1.uploadedAt ?? .distantPast) }.prefix(n)
        appLog("QA: round trip newest \(items.count)")
        for item in items {
            do {
                guard let id = try await GalleryActions.saveToPhotos(item),
                      let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else {
                    appLog("QA: round trip newest \(item.kind): not saved"); continue
                }
                let resources = PHAssetResource.assetResources(for: asset)
                guard let main = resources.first(where: { $0.type == .photo || $0.type == .video }) else { appLog("QA: round trip newest \(item.kind): no original"); continue }
                let original = sha(try await resourceData(main)) == item.sha256 ? "match" : "DIFFER"
                var video = "none"
                if let pv = resources.first(where: { $0.type == .pairedVideo }) {
                    let want = item.roleHashes?["pv"]
                    video = want == nil ? "no hash" : (sha(try await resourceData(pv)) == want ? "match" : "DIFFER")
                }
                let live = asset.mediaSubtypes.contains(.photoLive) ? "yes" : "no"
                let date = item.creationDate.map { abs($0.timeIntervalSince(asset.creationDate ?? .distantPast)) < 1 } ?? true
                appLog("QA: round trip newest \(item.kind): original \(original), video \(video), live \(live), date \(date ? "match" : "DIFFER")\(item.kind == .video ? " (\(Int(asset.creationDate?.timeIntervalSince1970 ?? 0)))" : "")")
            } catch { appLog("QA: round trip newest \(item.kind) failed: \(error.localizedDescription)") }
        }
    }

    private static func newestBackedUp() -> MediaItem? {
        let items = (try? AppEnvironment.shared.store.items(status: .backedUp)) ?? []
        return items.filter { $0.localIdentifier != nil && $0.kind == .photo }
            .max { ($0.uploadedAt ?? .distantPast) < ($1.uploadedAt ?? .distantPast) }
    }

    private static func editNewestBackedUp() async {
        try? await Task.sleep(for: .seconds(8))
        guard let id = newestBackedUp()?.localIdentifier,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else {
            appLog("QA: nothing to edit"); return
        }
        let input: PHContentEditingInput? = await withCheckedContinuation { c in
            let o = PHContentEditingInputRequestOptions(); o.isNetworkAccessAllowed = true
            asset.requestContentEditingInput(with: o) { input, _ in c.resume(returning: input) }
        }
        guard let input, let url = input.fullSizeImageURL, let image = UIImage(contentsOfFile: url.path),
              let cg = image.cgImage?.cropping(to: CGRect(x: 0, y: 0, width: image.cgImage!.width / 2, height: image.cgImage!.height / 2)),
              let jpeg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.9) else { appLog("QA: edit input failed"); return }
        let output = PHContentEditingOutput(contentEditingInput: input)
        output.adjustmentData = PHAdjustmentData(formatIdentifier: "app.lelvo.qa", formatVersion: "1", data: Data("crop".utf8))
        do {
            try jpeg.write(to: output.renderedContentURL)
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest(for: asset).contentEditingOutput = output
            }
            appLog("QA: cropped the newest backed-up photo")
        } catch { appLog("QA: edit failed: \(error.localizedDescription)") }
    }
}
#endif
