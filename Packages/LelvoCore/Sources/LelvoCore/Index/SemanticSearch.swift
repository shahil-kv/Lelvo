import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

/// A single semantic search hit with its cosine similarity score in [-1, 1].
public struct SemanticMatch: Equatable, Sendable {
    public let key: String
    public let score: Float

    public init(key: String, score: Float) {
        self.key = key
        self.score = score
    }
}

/// Output of `HybridSearchRanker.rank(...)`, merging Layer 1 (exact/OCR/tags) and Layer 2 (MobileCLIP2 semantic).
public struct HybridSearchResult: Equatable, Sendable {
    public let orderedKeys: [String]
    public let semanticOnlyKeys: Set<String>
    public let needsPlusForQuery: Bool

    public init(orderedKeys: [String], semanticOnlyKeys: Set<String>, needsPlusForQuery: Bool) {
        self.orderedKeys = orderedKeys
        self.semanticOnlyKeys = semanticOnlyKeys
        self.needsPlusForQuery = needsPlusForQuery
    }
}

/// On-demand model descriptor hosted on GitHub Releases with pinned SHA-256 verification.
public struct SemanticModelSpec: Equatable, Sendable {
    public let id: String
    public let filename: String
    public let expectedBytes: Int64
    public let sha256Hex: String
    public let downloadURL: URL

    public init(id: String, filename: String, expectedBytes: Int64, sha256Hex: String, downloadURL: URL) {
        self.id = id
        self.filename = filename
        self.expectedBytes = expectedBytes
        self.sha256Hex = sha256Hex
        self.downloadURL = downloadURL
    }

    public func verifies(size: Int64, sha256: String) -> Bool {
        guard expectedBytes > 0, size == expectedBytes else { return false }
        guard sha256Hex.count == 64, sha256Hex.allSatisfy(\.isHexDigit) else { return false }
        return sha256.lowercased() == sha256Hex.lowercased()
    }
}

/// Pure policy gate encoding thermal, upload, battery and Plus-entitlement rules (PRIOR_ART.md: Ente lessons).
public enum SemanticIndexingPolicy {
    public static func shouldRun(
        isPlus: Bool,
        modelReady: Bool,
        isUploading: Bool,
        isThermalThrottled: Bool,
        isBatterySaver: Bool,
        chargingOnly: Bool,
        isCharging: Bool
    ) -> Bool {
        guard isPlus, modelReady else { return false }
        if isUploading || isThermalThrottled || isBatterySaver { return false }
        if chargingOnly && !isCharging { return false }
        return true
    }
}

/// Cross-platform L2-normalized embedding codec (IEEE-754 float16 little-endian, 2 bytes/dim = 1 KB for 512 dims)
/// and fast cosine similarity via Accelerate/vDSP on Apple.
public enum SemanticVector {
    public static let defaultDimensions = 512

    /// Returns an L2-normalized copy of `values`. Zero/non-finite vectors become all zeros (never NaN/Inf).
    public static func normalize(_ values: [Float]) -> [Float] {
        guard !values.isEmpty else { return [] }
        var sumSq: Double = 0
        for v in values {
            guard v.isFinite else { return Array(repeating: 0, count: values.count) }
            let d = Double(v)
            sumSq += d * d
        }
        guard sumSq > 1e-12 else { return Array(repeating: 0, count: values.count) }
        let invNorm = Float(1.0 / sqrt(sumSq))
        return values.map { $0 * invNorm }
    }

    /// Encodes a float vector as IEEE-754 half-precision (float16) little-endian bytes (bit-identical with Kotlin).
    public static func encodeFloat16(_ values: [Float]) -> Data {
        var data = Data(capacity: values.count * 2)
        for v in values {
            let bits = floatToHalfBits(v)
            data.append(UInt8(bits & 0xFF))
            data.append(UInt8((bits >> 8) & 0xFF))
        }
        return data
    }

    /// Decodes IEEE-754 half-precision (float16) little-endian bytes back into `[Float]`.
    public static func decodeFloat16(_ data: Data) -> [Float] {
        let count = data.count / 2
        guard count > 0 else { return [] }
        var out = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for i in 0..<count {
                let lo = UInt16(ptr[i * 2])
                let hi = UInt16(ptr[i * 2 + 1])
                out[i] = halfBitsToFloat(lo | (hi << 8))
            }
        }
        return out
    }

    /// Fast dot product (equals cosine similarity when both inputs are L2-normalized).
    public static func dot(_ a: [Float], _ b: [Float]) -> Float {
        let n = min(a.count, b.count)
        guard n > 0 else { return 0 }
        #if canImport(Accelerate)
        var result: Float = 0
        vDSP_dotpr(a, 1, b, 1, &result, vDSP_Length(n))
        return result.isFinite ? result : 0
        #else
        var sum: Float = 0
        for i in 0..<n { sum += a[i] * b[i] }
        return sum.isFinite ? sum : 0
        #endif
    }

    // MARK: - IEEE-754 binary16 bit conversion (portable across x86_64, arm64, Swift & Kotlin)

    public static func floatToHalfBits(_ value: Float) -> UInt16 {
        let bits = value.bitPattern
        let sign = UInt16((bits >> 16) & 0x8000)
        let exp = Int((bits >> 23) & 0xFF) - 127 + 15
        let mantissa = bits & 0x007F_FFFF

        if ((bits >> 23) & 0xFF) == 0xFF {
            // Inf or NaN
            if mantissa == 0 { return sign | 0x7C00 }
            return sign | 0x7C00 | UInt16(max(1, mantissa >> 13))
        }
        if exp <= 0 {
            if exp < -10 { return sign }
            let m = mantissa | 0x0080_0000
            let shift = 14 - exp
            let halfMant = m >> shift
            // Round to nearest even
            let roundBit = (m >> (shift - 1)) & 1
            let sticky = (m & ((1 << (shift - 1)) - 1)) != 0 ? 1 : 0
            let inc = (roundBit == 1 && (sticky == 1 || (halfMant & 1) == 1)) ? 1 : 0
            return sign | UInt16(halfMant + UInt32(inc))
        }
        if exp >= 31 {
            return sign | 0x7C00
        }
        var half = sign | UInt16(exp << 10) | UInt16(mantissa >> 13)
        let roundBit = (mantissa >> 12) & 1
        let sticky = (mantissa & 0x0FFF) != 0 ? 1 : 0
        if roundBit == 1 && (sticky == 1 || (half & 1) == 1) {
            half &+= 1
        }
        return half
    }

    public static func halfBitsToFloat(_ bits: UInt16) -> Float {
        let sign = UInt32(bits & 0x8000) << 16
        let exp = Int((bits >> 10) & 0x1F)
        let mant = UInt32(bits & 0x03FF)

        if exp == 0 {
            if mant == 0 { return Float(bitPattern: sign) }
            // Subnormal
            var m = mant
            var e = 127 - 14
            while (m & 0x0400) == 0 {
                m <<= 1
                e -= 1
            }
            m &= 0x03FF
            return Float(bitPattern: sign | (UInt32(e) << 23) | (m << 13))
        }
        if exp == 31 {
            if mant == 0 { return Float(bitPattern: sign | 0x7F80_0000) }
            return Float(bitPattern: sign | 0x7FC0_0000 | (mant << 13))
        }
        let floatExp = UInt32(exp - 15 + 127) << 23
        return Float(bitPattern: sign | floatExp | (mant << 13))
    }
}

/// In-memory contiguous vector index for sub-15 ms cosine similarity search over tens of thousands of local photos.
public struct SemanticVectorIndex: Sendable {
    public struct Entry: Sendable {
        public let key: String
        public let vector: [Float]

        public init(key: String, vector: [Float]) {
            self.key = key
            self.vector = vector
        }
    }

    public let dimensions: Int
    private let keys: [String]
    /// Flattened row-major matrix (`keys.count * dimensions`) for cache-friendly linear scans.
    private let matrix: [Float]

    public var count: Int { keys.count }

    public init(dimensions: Int = SemanticVector.defaultDimensions, entries: [Entry]) {
        self.dimensions = dimensions
        var k: [String] = []
        k.reserveCapacity(entries.count)
        var m: [Float] = []
        m.reserveCapacity(entries.count * dimensions)
        for entry in entries where entry.vector.count == dimensions {
            k.append(entry.key)
            m.append(contentsOf: entry.vector)
        }
        self.keys = k
        self.matrix = m
    }

    /// Returns top `limit` matches with cosine similarity >= `minScore`, sorted by score descending then key ascending.
    public func search(
        queryNormalized: [Float],
        minScore: Float = 0.22,
        limit: Int = 200
    ) -> [SemanticMatch] {
        guard !keys.isEmpty, queryNormalized.count == dimensions, limit > 0 else { return [] }
        let n = keys.count
        var scores = [Float](repeating: 0, count: n)

        #if canImport(Accelerate)
        // Matrix-vector multiply: scores = matrix (n x d) * queryNormalized (d x 1)
        matrix.withUnsafeBufferPointer { mPtr in
            queryNormalized.withUnsafeBufferPointer { qPtr in
                scores.withUnsafeMutableBufferPointer { sPtr in
                    guard let mBase = mPtr.baseAddress, let qBase = qPtr.baseAddress, let sBase = sPtr.baseAddress else { return }
                    vDSP_mmul(mBase, 1, qBase, 1, sBase, 1, vDSP_Length(n), 1, vDSP_Length(dimensions))
                }
            }
        }
        #else
        for row in 0..<n {
            let offset = row * dimensions
            var sum: Float = 0
            for j in 0..<dimensions {
                sum += matrix[offset + j] * queryNormalized[j]
            }
            scores[row] = sum
        }
        #endif

        var matches: [SemanticMatch] = []
        for i in 0..<n {
            let s = scores[i]
            if s.isFinite && s >= minScore {
                matches.append(SemanticMatch(key: keys[i], score: s))
            }
        }
        matches.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            return a.key < b.key
        }
        if matches.count > limit {
            return Array(matches.prefix(limit))
        }
        return matches
    }
}

/// Deterministic hybrid ranker combining Layer 1 (Free metadata + Plus OCR/tags) and Layer 2 (Semantic CLIP).
public enum HybridSearchRanker {
    public static func rank(
        freeHits: [String],
        plusLayer1Hits: [String],
        semanticHits: [SemanticMatch],
        isPlus: Bool,
        plusOffered: Bool,
        maxSemantic: Int = 200
    ) -> HybridSearchResult {
        if !isPlus {
            let needsPlus = plusOffered && freeHits.isEmpty && (!plusLayer1Hits.isEmpty || !semanticHits.isEmpty)
            return HybridSearchResult(orderedKeys: freeHits, semanticOnlyKeys: [], needsPlusForQuery: needsPlus)
        }

        var seen = Set<String>()
        var ordered: [String] = []
        ordered.reserveCapacity(plusLayer1Hits.count + min(semanticHits.count, maxSemantic))

        // Tier 1: Exact Layer 1 hits (dates, places, filenames, OCR, scene tags) stay anchored first.
        for key in plusLayer1Hits where seen.insert(key).inserted {
            ordered.append(key)
        }
        for key in freeHits where seen.insert(key).inserted {
            ordered.append(key)
        }

        // Tier 2: Semantic matches ranked by descending cosine similarity.
        var semanticOnly = Set<String>()
        var addedSemantic = 0
        for hit in semanticHits {
            if addedSemantic >= maxSemantic { break }
            if seen.insert(hit.key).inserted {
                ordered.append(hit.key)
                semanticOnly.insert(hit.key)
                addedSemantic += 1
            }
        }

        return HybridSearchResult(
            orderedKeys: ordered,
            semanticOnlyKeys: semanticOnly,
            needsPlusForQuery: false
        )
    }
}
