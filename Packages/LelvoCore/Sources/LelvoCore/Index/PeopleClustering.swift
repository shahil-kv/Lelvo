import Foundation

/// A single detected face occurrence in a local photo (normalized bounding box + L2-normalized embedding).
public struct DetectedFace: Codable, Equatable, Sendable {
    public let faceId: String
    public let photoKey: String
    public let embedding: [Float]

    public init(faceId: String, photoKey: String, embedding: [Float]) {
        self.faceId = faceId
        self.photoKey = photoKey
        self.embedding = SemanticVector.normalize(embedding)
    }
}

/// A named or unnamed person/pet cluster (Ente Photos prior-art: supports name, cover, ignore/hide, merge & split).
public struct PersonCluster: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var name: String?
    public var coverFaceId: String?
    public var faceIds: [String]
    public var photoKeys: [String]
    public var isHidden: Bool

    public init(
        id: String,
        name: String? = nil,
        coverFaceId: String? = nil,
        faceIds: [String],
        photoKeys: [String],
        isHidden: Bool = false
    ) {
        self.id = id
        self.name = name
        self.coverFaceId = coverFaceId ?? faceIds.first
        self.faceIds = faceIds
        self.photoKeys = photoKeys
        self.isHidden = isHidden
    }
}

/// Persisted user edits so re-clustering never undoes manual name, merge, hide, or "not this person" fixes.
public struct PeopleOverrides: Codable, Equatable, Sendable {
    /// faceId -> clusterId forced by user ("Assign / Not this person").
    public var forcedClusterByFace: [String: String]
    /// clusterId -> display name.
    public var namesByCluster: [String: String]
    /// clusterId -> hidden (ignored crowd strangers).
    public var hiddenClusters: Set<String>
    /// clusterId -> chosen cover faceId.
    public var coverFaceByCluster: [String: String]

    public init(
        forcedClusterByFace: [String: String] = [:],
        namesByCluster: [String: String] = [:],
        hiddenClusters: Set<String> = [],
        coverFaceByCluster: [String: String] = [:]
    ) {
        self.forcedClusterByFace = forcedClusterByFace
        self.namesByCluster = namesByCluster
        self.hiddenClusters = hiddenClusters
        self.coverFaceByCluster = coverFaceByCluster
    }

    public mutating func merge(
        sourceClusterId: String,
        into targetClusterId: String,
        targetFaceIds: [String],
        sourceFaceIds: [String]
    ) {
        guard sourceClusterId != targetClusterId else { return }
        for fid in targetFaceIds { forcedClusterByFace[fid] = targetClusterId }
        for fid in sourceFaceIds { forcedClusterByFace[fid] = targetClusterId }
        if let sourceName = namesByCluster.removeValue(forKey: sourceClusterId),
           (namesByCluster[targetClusterId]?.isEmpty ?? true) {
            namesByCluster[targetClusterId] = sourceName
        }
        hiddenClusters.remove(sourceClusterId)
        coverFaceByCluster.removeValue(forKey: sourceClusterId)
    }

    public mutating func removeFace(_ faceId: String, newClusterId: String = UUID().uuidString.lowercased()) {
        forcedClusterByFace[faceId] = newClusterId
    }

    public mutating func setCover(clusterId: String, faceId: String) {
        coverFaceByCluster[clusterId] = faceId
    }
}

/// Deterministic incremental cosine clustering engine for Step 10 (On-Device People & Pets).
/// Model-agnostic: works with MobileFaceNet, EdgeFace, or any future 2027+ face embedding model.
public enum PeopleClustering {
    /// Groups `faces` into clusters using cosine similarity >= `threshold` (default `0.62` for normalized face embeddings),
    /// strictly honoring `overrides` for manual merges, splits, names, covers, and hidden clusters.
    public static func cluster(
        faces: [DetectedFace],
        overrides: PeopleOverrides = PeopleOverrides(),
        threshold: Float = 0.62
    ) -> [PersonCluster] {
        guard !faces.isEmpty else { return [] }

        struct Bucket {
            let id: String
            var faceIds: [String]
            var photoKeys: Set<String>
            var sumVector: [Float]
            var centroid: [Float]
        }

        var buckets: [Bucket] = []
        var bucketIndexById: [String: Int] = [:]

        func appendFace(_ face: DetectedFace, to index: Int) {
            buckets[index].faceIds.append(face.faceId)
            buckets[index].photoKeys.insert(face.photoKey)
            if buckets[index].sumVector.count == face.embedding.count {
                for i in 0..<face.embedding.count {
                    buckets[index].sumVector[i] += face.embedding[i]
                }
                buckets[index].centroid = SemanticVector.normalize(buckets[index].sumVector)
            }
        }

        // Pass 1: Place manually overridden faces first so user merges/splits anchor their clusters.
        // Skip degenerate empty / zero-norm embeddings so bad crops never form ghost clusters.
        let validFaces = faces.filter { !$0.embedding.isEmpty && $0.embedding.contains { $0 != 0 } }
        guard !validFaces.isEmpty else { return [] }
        let sortedFaces = validFaces.sorted { $0.faceId < $1.faceId }
        var remaining: [DetectedFace] = []
        for face in sortedFaces {
            if let forcedId = overrides.forcedClusterByFace[face.faceId] {
                if let idx = bucketIndexById[forcedId] {
                    appendFace(face, to: idx)
                } else {
                    let b = Bucket(
                        id: forcedId,
                        faceIds: [face.faceId],
                        photoKeys: [face.photoKey],
                        sumVector: face.embedding,
                        centroid: face.embedding
                    )
                    bucketIndexById[forcedId] = buckets.count
                    buckets.append(b)
                }
            } else {
                remaining.append(face)
            }
        }

        // Pass 2: Incremental greedy cosine clustering for all remaining faces.
        for face in remaining {
            var bestIdx: Int?
            var bestScore: Float = threshold
            for i in buckets.indices {
                let sim = SemanticVector.dot(face.embedding, buckets[i].centroid)
                if sim >= bestScore {
                    bestScore = sim
                    bestIdx = i
                }
            }
            if let idx = bestIdx {
                appendFace(face, to: idx)
            } else {
                let newId = "person-\(face.faceId)"
                let b = Bucket(
                    id: newId,
                    faceIds: [face.faceId],
                    photoKeys: [face.photoKey],
                    sumVector: face.embedding,
                    centroid: face.embedding
                )
                bucketIndexById[newId] = buckets.count
                buckets.append(b)
            }
        }

        // Named clusters first, then by photo count descending, then deterministic id.
        return buckets.map { b in
            PersonCluster(
                id: b.id,
                name: overrides.namesByCluster[b.id],
                coverFaceId: overrides.coverFaceByCluster[b.id] ?? b.faceIds.first,
                faceIds: b.faceIds,
                photoKeys: b.photoKeys.sorted(),
                isHidden: overrides.hiddenClusters.contains(b.id)
            )
        }.sorted { a, b in
            let aNamed = (a.name?.isEmpty == false)
            let bNamed = (b.name?.isEmpty == false)
            if aNamed != bNamed { return aNamed }
            if a.photoKeys.count != b.photoKeys.count { return a.photoKeys.count > b.photoKeys.count }
            return a.id < b.id
        }
    }
}
