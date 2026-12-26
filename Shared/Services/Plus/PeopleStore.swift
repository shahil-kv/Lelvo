import Foundation
import LelvoCore

/// Persists Step 10 (People & Pets) user edits (`PeopleOverrides`) and clusters strictly on-device.
/// Local photos only — never downloads Telegram or Drive files for ML (Telegram API 1.5).
@MainActor
final class PeopleStore: ObservableObject {
    static let shared = PeopleStore()

    @Published private(set) var overrides: PeopleOverrides
    @Published private(set) var clusters: [PersonCluster] = []
    @Published private(set) var detectedFaces: [DetectedFace] = []

    private let fileURL: URL

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("people-overrides.json")
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(PeopleOverrides.self, from: data) {
            self.overrides = decoded
        } else {
            self.overrides = PeopleOverrides()
        }
    }

    func updateFaces(_ faces: [DetectedFace]) {
        self.detectedFaces = faces
        recluster()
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

    private func saveAndRecluster() {
        if let data = try? JSONEncoder().encode(overrides) {
            try? data.write(to: fileURL, options: .atomic)
        }
        recluster()
    }

    private func recluster() {
        clusters = PeopleClustering.cluster(faces: detectedFaces, overrides: overrides)
    }
}
