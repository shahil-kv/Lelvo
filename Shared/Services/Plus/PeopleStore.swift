import Foundation
import Photos
import Vision
import CoreGraphics
import LelvoCore

/// Persists Step 10 (People & Pets) user edits (`PeopleOverrides`) and clusters strictly on-device.
/// Uses Apple's built-in Vision (`VNDetectFaceRectanglesRequest` + `VNRecognizeAnimalsRequest` +
/// `VNGenerateImageFeaturePrintRequest`) on **local device photos only** (0 MB extra download; never downloads
/// Telegram or Drive cloud files for ML — compliant with Telegram API 1.5).
/// Model-swappable for future MobileFaceNet/EdgeFace embeddings.
@MainActor
final class PeopleStore: ObservableObject {
    static let shared = PeopleStore()

    @Published private(set) var overrides: PeopleOverrides
    @Published private(set) var clusters: [PersonCluster] = []
    @Published private(set) var detectedFaces: [DetectedFace] = []
    @Published private(set) var isScanning = false
    @Published private(set) var scanProgress: (done: Int, total: Int)?

    private var scannedPhotoKeys: Set<String> = []
    private var reclusterGeneration: Int = 0
    private let fileURL: URL
    private let facesFileURL: URL
    private let scannedFileURL: URL

    private init() {
        let dir = AppPaths.support
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("people-overrides.json")
        self.facesFileURL = dir.appendingPathComponent("people-faces.json")
        self.scannedFileURL = dir.appendingPathComponent("people-scanned.json")
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(PeopleOverrides.self, from: data) {
            self.overrides = decoded
        } else {
            self.overrides = PeopleOverrides()
        }
        let facesURL = self.facesFileURL
        let scannedURL = self.scannedFileURL
        Task.detached(priority: .utility) { [weak self] in
            let savedFaces = (try? Data(contentsOf: facesURL))
                .flatMap { try? JSONDecoder().decode([DetectedFace].self, from: $0) } ?? []
            let savedScanned = (try? Data(contentsOf: scannedURL))
                .flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
            let owner = self
            await MainActor.run {
                guard let owner else { return }
                if owner.scannedPhotoKeys.isEmpty && !savedScanned.isEmpty {
                    owner.scannedPhotoKeys = Set(savedScanned)
                }
                if owner.detectedFaces.isEmpty && !savedFaces.isEmpty {
                    let pendingLocked = LockedFolderStore.shared.pendingLocalIds
                    owner.detectedFaces = savedFaces.filter { !pendingLocked.contains($0.photoKey) }
                    owner.recluster()
                }
            }
        }
    }

    /// Resolves the photo key to display as a cluster's circular avatar, honoring user cover overrides.
    func coverPhotoKey(for cluster: PersonCluster) -> String? {
        if let coverId = cluster.coverFaceId,
           let face = detectedFaces.first(where: { $0.faceId == coverId }) {
            return face.photoKey
        }
        return cluster.photoKeys.first
    }

    func updateFaces(_ faces: [DetectedFace]) {
        self.detectedFaces = faces
        persistFaces(faces)
        recluster()
    }

    /// Immediately strips newly Locked Folder photos from People & Pets (privacy guardrail).
    func purgeLockedPhotos(_ lockedLocalIds: Set<String>) {
        guard !lockedLocalIds.isEmpty else { return }
        let before = detectedFaces.count
        let filtered = detectedFaces.filter { !lockedLocalIds.contains($0.photoKey) }
        let scannedChanged = !scannedPhotoKeys.isDisjoint(with: lockedLocalIds)
        if scannedChanged {
            scannedPhotoKeys.subtract(lockedLocalIds)
            persistScanned(scannedPhotoKeys)
        }
        guard filtered.count != before else { return }
        detectedFaces = filtered
        persistFaces(filtered)
        recluster()
    }

    /// Wipes all persisted face embeddings, scanned markers, and user names on sign-out / device reset (AGENTS.md Rule 4).
    func reset() {
        reclusterGeneration += 1
        overrides = PeopleOverrides()
        detectedFaces = []
        clusters = []
        scannedPhotoKeys = []
        scanProgress = nil
        let urls = [fileURL, facesFileURL, scannedFileURL]
        Task.detached(priority: .utility) {
            for url in urls { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Scans local Photos library thumbnails on-device off the main thread using Apple Vision (zero network IO).
    /// Incrementally skips photos already scanned (including photos with zero faces) so repeat scans stay fast.
    func scanLocalFaces(limit: Int = 500) async {
        guard !isScanning else { return }
        isScanning = true
        defer {
            isScanning = false
            scanProgress = nil
        }

        let pendingLocked = LockedFolderStore.shared.pendingLocalIds
        let store = AppEnvironment.shared.store
        let (assets, lockedIds): ([PHAsset], Set<String>) = await Task.detached(priority: .utility) {
            // Never scan or expose Locked Folder photos in People & Pets (privacy guardrail).
            let locked = pendingLocked.union(((try? store.lockedItems()) ?? []).compactMap(\.localIdentifier))
            let opts = PHFetchOptions()
            opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            opts.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
            opts.fetchLimit = limit
            let result = PHAsset.fetchAssets(with: opts)
            var list: [PHAsset] = []
            list.reserveCapacity(result.count)
            result.enumerateObjects { a, _, _ in
                if !locked.contains(a.localIdentifier) {
                    list.append(a)
                }
            }
            return (list, locked)
        }.value

        if !lockedIds.isEmpty {
            purgeLockedPhotos(lockedIds)
        }
        guard !assets.isEmpty else { return }

        let knownScanned = scannedPhotoKeys.union(detectedFaces.map(\.photoKey))
        let toScan = assets.filter { !knownScanned.contains($0.localIdentifier) }
        guard !toScan.isEmpty else {
            recluster()
            return
        }
        scanProgress = (0, toScan.count)

        var found = detectedFaces
        var scanned = knownScanned
        let manager = PHImageManager.default()
        let reqOpts = PHImageRequestOptions()
        reqOpts.deliveryMode = .fastFormat
        reqOpts.isNetworkAccessAllowed = false // Strictly local on-device thumbnails only.
        reqOpts.isSynchronous = true

        for (index, asset) in toScan.enumerated() {
            if Task.isCancelled { break }
            let photoKey = asset.localIdentifier
            let facesInPhoto = await Task.detached(priority: .utility) { () -> [DetectedFace]? in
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
                guard let image = cgImg else { return nil }
                return Self.extractFacesAndPets(from: image, photoKey: photoKey)
            }.value
            if let facesInPhoto {
                scanned.insert(photoKey)
                found.append(contentsOf: facesInPhoto)
            }
            if (index + 1) % 10 == 0 || index + 1 == toScan.count {
                scanProgress = (index + 1, toScan.count)
            }
        }

        scannedPhotoKeys = scanned
        detectedFaces = found
        persistScanned(scanned)
        persistFaces(found)
        recluster()
    }

    private nonisolated static func extractFacesAndPets(from cgImage: CGImage, photoKey: String) -> [DetectedFace] {
        let faceReq = VNDetectFaceRectanglesRequest()
        let animalReq = VNRecognizeAnimalsRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([faceReq, animalReq])

        let faceBoxes = (faceReq.results ?? []).map { ("f", $0.boundingBox) }
        let petBoxes = (animalReq.results ?? [])
            .filter { $0.confidence >= 0.6 }
            .map { ("p", $0.boundingBox) }
        let allBoxes = faceBoxes + petBoxes
        guard !allBoxes.isEmpty else { return [] }

        let width = CGFloat(cgImage.width)
        let height = CGFloat(cgImage.height)
        var out: [DetectedFace] = []

        for (idx, (prefix, bb)) in allBoxes.enumerated() {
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
            out.append(DetectedFace(faceId: "\(photoKey)#\(prefix)\(idx)", photoKey: photoKey, embedding: floats))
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

    /// Removes a photo from `clusterId` ("Not this person") by moving its matching faces into a fresh cluster.
    func removePhoto(_ photoKey: String, from clusterId: String) {
        guard let cluster = clusters.first(where: { $0.id == clusterId }) else { return }
        let clusterFaceSet = Set(cluster.faceIds)
        let matchingFaces = detectedFaces.filter { $0.photoKey == photoKey && clusterFaceSet.contains($0.faceId) }
        guard !matchingFaces.isEmpty else { return }
        let splitClusterId = "person-split-\(UUID().uuidString.lowercased())"
        for face in matchingFaces {
            overrides.removeFace(face.faceId, newClusterId: splitClusterId)
        }
        saveAndRecluster()
    }

    /// Sets the cover photo for `clusterId` using the first face belonging to `photoKey` in that cluster.
    func setCover(clusterId: String, photoKey: String) {
        guard let cluster = clusters.first(where: { $0.id == clusterId }) else { return }
        let clusterFaceSet = Set(cluster.faceIds)
        guard let face = detectedFaces.first(where: { $0.photoKey == photoKey && clusterFaceSet.contains($0.faceId) }) else {
            return
        }
        overrides.setCover(clusterId: clusterId, faceId: face.faceId)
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
        Task.detached(priority: .utility) { Self.writePrivateJSON(faces, to: url) }
    }

    private func persistScanned(_ keys: Set<String>) {
        let url = scannedFileURL
        let list = Array(keys)
        Task.detached(priority: .utility) { Self.writePrivateJSON(list, to: url) }
    }

    private func saveAndRecluster() {
        let snapshot = overrides
        let url = fileURL
        Task.detached(priority: .utility) { Self.writePrivateJSON(snapshot, to: url) }
        recluster()
    }

    private nonisolated static func writePrivateJSON<T: Encodable>(_ value: T, to url: URL) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        var target = url
        #if os(iOS)
        try? data.write(to: target, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: target, options: .atomic)
        #endif
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }

    /// Runs O(N×K) cosine clustering off `@MainActor` (AGENTS.md Rule 5) with generation ordering.
    private func recluster() {
        reclusterGeneration += 1
        let gen = reclusterGeneration
        let faces = detectedFaces
        let currentOverrides = overrides
        Task.detached(priority: .userInitiated) { [weak self] in
            let next = PeopleClustering.cluster(faces: faces, overrides: currentOverrides, threshold: 0.72)
            let owner = self
            await MainActor.run {
                guard let owner, owner.reclusterGeneration == gen else { return }
                owner.clusters = next
            }
        }
    }
}
