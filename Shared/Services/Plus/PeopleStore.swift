import Foundation
import Photos
import Vision
import CoreGraphics
import LelvoCore

/// Persists Step 10 (People & Pets) user edits (`PeopleOverrides`) and clusters strictly on-device.
/// Uses Apple's built-in Vision (`VNDetectFaceRectanglesRequest` + `VNGenerateImageFeaturePrintRequest`) on
/// **local device photos only** (0 MB extra download; never downloads Telegram or Drive cloud files for ML —
/// compliant with Telegram API 1.5). Model-swappable for future 2027+ MobileFaceNet/EdgeFace embeddings.
@MainActor
final class PeopleStore: ObservableObject {
    static let shared = PeopleStore()

    @Published private(set) var overrides: PeopleOverrides
    @Published private(set) var clusters: [PersonCluster] = []
    @Published private(set) var detectedFaces: [DetectedFace] = []
    @Published private(set) var isScanning = false
    @Published private(set) var scanProgress: (done: Int, total: Int)?

    private let fileURL: URL
    private let facesFileURL: URL

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("people-overrides.json")
        self.facesFileURL = dir.appendingPathComponent("people-faces.json")
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(PeopleOverrides.self, from: data) {
            self.overrides = decoded
        } else {
            self.overrides = PeopleOverrides()
        }
        let facesURL = self.facesFileURL
        Task.detached(priority: .utility) { [weak self] in
            guard let data = try? Data(contentsOf: facesURL),
                  let saved = try? JSONDecoder().decode([DetectedFace].self, from: data),
                  !saved.isEmpty else { return }
            let owner = self
            await MainActor.run {
                guard let owner, owner.detectedFaces.isEmpty else { return }
                owner.detectedFaces = saved
                owner.recluster()
            }
        }
    }

    func updateFaces(_ faces: [DetectedFace]) {
        self.detectedFaces = faces
        persistFaces(faces)
        recluster()
    }

    /// Scans local Photos library thumbnails on-device off the main thread using Apple Vision (zero network IO).
    /// Incrementally skips photos already scanned so repeat scans stay fast.
    func scanLocalFaces(limit: Int = 500) async {
        guard !isScanning else { return }
        isScanning = true
        defer {
            isScanning = false
            scanProgress = nil
        }

        let pendingLocked = LockedFolderStore.shared.pendingLocalIds
        let store = AppEnvironment.shared.store
        let assets: [PHAsset] = await Task.detached(priority: .utility) {
            // Never scan or expose Locked Folder photos in People & Pets (privacy guardrail).
            let lockedIds = pendingLocked.union(((try? store.lockedItems()) ?? []).compactMap(\.localIdentifier))
            let opts = PHFetchOptions()
            opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            opts.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
            opts.fetchLimit = limit
            let result = PHAsset.fetchAssets(with: opts)
            var list: [PHAsset] = []
            list.reserveCapacity(result.count)
            result.enumerateObjects { a, _, _ in
                if !lockedIds.contains(a.localIdentifier) {
                    list.append(a)
                }
            }
            return list
        }.value

        guard !assets.isEmpty else { return }
        let alreadyScannedPhotos = Set(detectedFaces.map(\.photoKey))
        let toScan = assets.filter { !alreadyScannedPhotos.contains($0.localIdentifier) }
        guard !toScan.isEmpty else {
            recluster()
            return
        }
        scanProgress = (0, toScan.count)

        var found = detectedFaces
        let manager = PHImageManager.default()
        let reqOpts = PHImageRequestOptions()
        reqOpts.deliveryMode = .fastFormat
        reqOpts.isNetworkAccessAllowed = false // Strictly local on-device thumbnails only.
        reqOpts.isSynchronous = true

        for (index, asset) in toScan.enumerated() {
            if Task.isCancelled { break }
            let photoKey = asset.localIdentifier
            let facesInPhoto = await Task.detached(priority: .utility) { () -> [DetectedFace] in
                var cgImg: CGImage?
                manager.requestImage(
                    for: asset,
                    targetSize: CGSize(width: 512, height: 512),
                    contentMode: .aspectFit,
                    options: reqOpts
                ) { img, _ in
                    #if os(iOS)
                    cgImg = img?.cgImage
                    #else
                    cgImg = img?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                    #endif
                }
                guard let image = cgImg else { return [] }
                return Self.extractFaces(from: image, photoKey: photoKey)
            }.value
            found.append(contentsOf: facesInPhoto)
            if (index + 1) % 10 == 0 || index + 1 == toScan.count {
                scanProgress = (index + 1, toScan.count)
            }
        }

        detectedFaces = found
        persistFaces(found)
        recluster()
    }

    private nonisolated static func extractFaces(from cgImage: CGImage, photoKey: String) -> [DetectedFace] {
        let faceReq = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([faceReq])
        guard let observations = faceReq.results, !observations.isEmpty else { return [] }

        let width = CGFloat(cgImage.width)
        let height = CGFloat(cgImage.height)
        var out: [DetectedFace] = []

        for (idx, obs) in observations.enumerated() {
            let bb = obs.boundingBox
            let cropRect = CGRect(
                x: max(0, bb.origin.x * width),
                y: max(0, (1.0 - bb.origin.y - bb.size.height) * height),
                width: min(width, bb.size.width * width),
                height: min(height, bb.size.height * height)
            ).integral
            guard cropRect.width >= 24, cropRect.height >= 24,
                  let cropped = cgImage.cropping(to: cropRect) else { continue }

            let fpReq = VNGenerateImageFeaturePrintRequest()
            let fpHandler = VNImageRequestHandler(cgImage: cropped, options: [:])
            try? fpHandler.perform([fpReq])
            guard let fp = fpReq.results?.first as? VNFeaturePrintObservation,
                  fp.elementType == .float else { continue }

            let floats: [Float] = fp.data.withUnsafeBytes { raw in
                let ptr = raw.bindMemory(to: Float.self)
                return Array(ptr.prefix(min(ptr.count, 512)))
            }
            guard !floats.isEmpty else { continue }
            out.append(DetectedFace(faceId: "\(photoKey)#f\(idx)", photoKey: photoKey, embedding: floats))
        }
        return out
    }

    func rename(clusterId: String, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            overrides.namesByCluster.removeValue(forKey: clusterId)
        } else {
            overrides.namesByCluster[clusterId] = trimmed
        }
        saveAndRecluster()
    }

    func merge(source: PersonCluster, into target: PersonCluster) {
        overrides.merge(
            sourceClusterId: source.id,
            into: target.id,
            targetFaceIds: target.faceIds,
            sourceFaceIds: source.faceIds
        )
        saveAndRecluster()
    }

    func split(faceId: String) {
        overrides.removeFace(faceId)
        saveAndRecluster()
    }

    func setHidden(clusterId: String, hidden: Bool) {
        if hidden {
            overrides.hiddenClusters.insert(clusterId)
        } else {
            overrides.hiddenClusters.remove(clusterId)
        }
        saveAndRecluster()
    }

    private func persistFaces(_ faces: [DetectedFace]) {
        let url = facesFileURL
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(faces) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private func saveAndRecluster() {
        let snapshot = overrides
        let url = fileURL
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
        recluster()
    }

    private func recluster() {
        clusters = PeopleClustering.cluster(faces: detectedFaces, overrides: overrides, threshold: 0.72)
    }
}
