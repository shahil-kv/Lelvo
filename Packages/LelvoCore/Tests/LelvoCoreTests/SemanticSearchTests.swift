import Foundation
import Testing
@testable import LelvoCore

@Suite("SemanticSearch")
struct SemanticSearchTests {
    @Test func float16RoundTripPreservesNormalizedUnitVector() {
        var raw = [Float](repeating: 0, count: 512)
        for i in 0..<512 {
            raw[i] = sin(Float(i) * 0.17) * cos(Float(i) * 0.03)
        }
        let norm = SemanticVector.normalize(raw)
        let encoded = SemanticVector.encodeFloat16(norm)
        #expect(encoded.count == 1024)

        let decoded = SemanticVector.decodeFloat16(encoded)
        #expect(decoded.count == 512)
        let sim = SemanticVector.dot(norm, decoded)
        #expect(sim > 0.9995)
    }

    @Test func normalizeHandlesZeroAndNonFiniteVectorsSafely() {
        let zeros = SemanticVector.normalize([0, 0, 0, 0])
        #expect(zeros == [0, 0, 0, 0])

        let bad = SemanticVector.normalize([1, .nan, 2, .infinity])
        #expect(bad == [0, 0, 0, 0])
    }

    @Test func vectorIndexRanksByDescendingCosineAndRespectsThreshold() {
        let q = SemanticVector.normalize([1, 0, 0, 0])
        let entries = [
            SemanticVectorIndex.Entry(key: "far", vector: SemanticVector.normalize([0, 1, 0, 0])),
            SemanticVectorIndex.Entry(key: "close", vector: SemanticVector.normalize([0.9, 0.1, 0, 0])),
            SemanticVectorIndex.Entry(key: "exact", vector: SemanticVector.normalize([1, 0, 0, 0])),
            SemanticVectorIndex.Entry(key: "below", vector: SemanticVector.normalize([0.1, 0.99, 0, 0])),
        ]
        let index = SemanticVectorIndex(dimensions: 4, entries: entries)
        let hits = index.search(queryNormalized: q, minScore: 0.25, limit: 10)
        #expect(hits.map(\.key) == ["exact", "close"])
        #expect(hits[0].score > hits[1].score)
    }

    @Test func hybridRankerAnchorsExactLayer1BeforeSemanticAndEnforcesPlusGating() {
        let semantic = [
            SemanticMatch(key: "ocr1", score: 0.41),
            SemanticMatch(key: "sem1", score: 0.39),
            SemanticMatch(key: "sem2", score: 0.28),
        ]

        // Plus active: exact Layer 1 hits stay first, semantic fills in unique matches.
        let plusRes = HybridSearchRanker.rank(
            freeHits: ["place1"],
            plusLayer1Hits: ["ocr1", "place1"],
            semanticHits: semantic,
            isPlus: true,
            plusOffered: true
        )
        #expect(plusRes.orderedKeys == ["ocr1", "place1", "sem1", "sem2"])
        #expect(plusRes.semanticOnlyKeys == ["sem1", "sem2"])
        #expect(!plusRes.needsPlusForQuery)

        // Free user with no free hits but semantic hits -> prompts Plus without leaking results.
        let freeRes = HybridSearchRanker.rank(
            freeHits: [],
            plusLayer1Hits: [],
            semanticHits: semantic,
            isPlus: false,
            plusOffered: true
        )
        #expect(freeRes.orderedKeys.isEmpty)
        #expect(freeRes.needsPlusForQuery)
    }

    @Test func indexingPolicyPausesDuringUploadsThermalsAndBatterySaver() {
        #expect(SemanticIndexingPolicy.shouldRun(
            isPlus: true, modelReady: true, isUploading: false,
            isThermalThrottled: false, isBatterySaver: false, chargingOnly: false, isCharging: false
        ))
        #expect(!SemanticIndexingPolicy.shouldRun(
            isPlus: true, modelReady: true, isUploading: true,
            isThermalThrottled: false, isBatterySaver: false, chargingOnly: false, isCharging: true
        ))
        #expect(!SemanticIndexingPolicy.shouldRun(
            isPlus: true, modelReady: true, isUploading: false,
            isThermalThrottled: true, isBatterySaver: false, chargingOnly: false, isCharging: true
        ))
        #expect(!SemanticIndexingPolicy.shouldRun(
            isPlus: true, modelReady: true, isUploading: false,
            isThermalThrottled: false, isBatterySaver: true, chargingOnly: false, isCharging: true
        ))
        #expect(!SemanticIndexingPolicy.shouldRun(
            isPlus: true, modelReady: true, isUploading: false,
            isThermalThrottled: false, isBatterySaver: false, chargingOnly: true, isCharging: false
        ))
    }

    @Test func tenThousandVector512DimSearchCompletesQuickly() {
        let d = 512
        var entries: [SemanticVectorIndex.Entry] = []
        entries.reserveCapacity(10_000)
        var base = [Float](repeating: 0, count: d)
        base[0] = 1
        for i in 0..<10_000 {
            var v = base
            v[1] = Float(i % 100) * 0.01
            entries.append(.init(key: "p\(i)", vector: SemanticVector.normalize(v)))
        }
        let index = SemanticVectorIndex(dimensions: d, entries: entries)
        let started = Date()
        let hits = index.search(queryNormalized: base, minScore: 0.99, limit: 50)
        let elapsedMs = Date().timeIntervalSince(started) * 1000
        #expect(hits.count == 50)
        #expect(elapsedMs < 500)
    }

    @Test func libraryStorePersistsAndIsolatesMultipleModelIdsForFutureSwaps() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lelvo-emb-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try LibraryStore(url: url)

        let v1 = SemanticVector.encodeFloat16(SemanticVector.normalize([1, 0, 0, 0]))
        let v2 = SemanticVector.encodeFloat16(SemanticVector.normalize([0, 1, 0]))

        try store.setEmbedding(key: "p1", modelId: "mobileclip2-s0-v1", dims: 4, stamp: "s1", vector: v1)
        try store.setEmbedding(key: "p1", modelId: "mobileclip3-nano-2027", dims: 3, stamp: "s1", vector: v2)

        let m1 = try store.embeddings(modelId: "mobileclip2-s0-v1")
        let m2 = try store.embeddings(modelId: "mobileclip3-nano-2027")
        #expect(m1.count == 1 && m1[0].dims == 4 && m1[0].vector == v1)
        #expect(m2.count == 1 && m2[0].dims == 3 && m2[0].vector == v2)

        try store.pruneEmbeddings(keepingModelIds: ["mobileclip3-nano-2027"])
        #expect(try store.embeddings(modelId: "mobileclip2-s0-v1").isEmpty)
        #expect(try store.embeddings(modelId: "mobileclip3-nano-2027").count == 1)

        try store.deleteEmbeddings(keys: ["p1"])
        #expect(try store.embeddings(modelId: "mobileclip3-nano-2027").isEmpty)
    }

    @Test func modelSpecRejectsZeroSizeOrMalformedHashAndMatchesCaseInsensitively() {
        let validHash = String(repeating: "a1b2c3d4", count: 8)
        let url = URL(string: "https://github.com/shahil-kv/Lelvo/releases/download/models-v1/model.bin")!
        let valid = SemanticModelSpec(id: "m1", filename: "model.bin", expectedBytes: 1024, sha256Hex: validHash, downloadURL: url)
        #expect(valid.verifies(size: 1024, sha256: validHash.uppercased()))
        #expect(!valid.verifies(size: 1023, sha256: validHash))

        let zeroBytes = SemanticModelSpec(id: "m0", filename: "model.bin", expectedBytes: 0, sha256Hex: validHash, downloadURL: url)
        #expect(!zeroBytes.verifies(size: 0, sha256: validHash))

        let shortHash = SemanticModelSpec(id: "ms", filename: "model.bin", expectedBytes: 1024, sha256Hex: "abcd", downloadURL: url)
        #expect(!shortHash.verifies(size: 1024, sha256: "abcd"))

        let nonHex = SemanticModelSpec(id: "mn", filename: "model.bin", expectedBytes: 1024, sha256Hex: String(repeating: "z", count: 64), downloadURL: url)
        #expect(!nonHex.verifies(size: 1024, sha256: String(repeating: "z", count: 64)))
    }
}
