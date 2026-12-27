package app.lelvo.core.search

import kotlin.math.min
import kotlin.math.sqrt

/** A single semantic search hit with its cosine similarity score in [-1, 1]. */
data class SemanticMatch(
    val key: String,
    val score: Float,
)

/** Output of [HybridSearchRanker.rank], merging Layer 1 (exact/OCR/tags) and Layer 2 (MobileCLIP2 semantic). */
data class HybridSearchResult(
    val orderedKeys: List<String>,
    val semanticOnlyKeys: Set<String>,
    val needsPlusForQuery: Boolean,
)

/** On-demand model descriptor hosted on GitHub Releases with pinned SHA-256 verification. */
data class SemanticModelSpec(
    val id: String,
    val filename: String,
    val expectedBytes: Long,
    val sha256Hex: String,
    val downloadUrl: String,
) {
    fun verifies(size: Long, sha256: String): Boolean {
        if (expectedBytes <= 0L || size != expectedBytes) return false
        if (sha256Hex.length != 64 || !sha256Hex.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }) return false
        return sha256.equals(sha256Hex, ignoreCase = true)
    }
}

/** Pure policy gate encoding thermal, upload, battery and Plus-entitlement rules (PRIOR_ART.md: Ente lessons). */
object SemanticIndexingPolicy {
    fun shouldRun(
        isPlus: Boolean,
        modelReady: Boolean,
        isUploading: Boolean,
        isThermalThrottled: Boolean,
        isBatterySaver: Boolean,
        chargingOnly: Boolean,
        isCharging: Boolean,
    ): Boolean {
        if (!isPlus || !modelReady) return false
        if (isUploading || isThermalThrottled || isBatterySaver) return false
        if (chargingOnly && !isCharging) return false
        return true
    }
}

/**
 * Cross-platform L2-normalized embedding codec (IEEE-754 float16 little-endian, 2 bytes/dim = 1 KB for 512 dims)
 * and fast cosine similarity. Bit-identical with Swift `SemanticVector`.
 */
object SemanticVector {
    const val DEFAULT_DIMENSIONS = 512

    fun normalize(values: FloatArray): FloatArray {
        if (values.isEmpty()) return FloatArray(0)
        var sumSq = 0.0
        for (v in values) {
            if (!v.isFinite()) return FloatArray(values.size)
            val d = v.toDouble()
            sumSq += d * d
        }
        if (sumSq <= 1e-12) return FloatArray(values.size)
        val invNorm = (1.0 / sqrt(sumSq)).toFloat()
        return FloatArray(values.size) { values[it] * invNorm }
    }

    fun encodeFloat16(values: FloatArray): ByteArray {
        val out = ByteArray(values.size * 2)
        for (i in values.indices) {
            val bits = floatToHalfBits(values[i])
            out[i * 2] = (bits and 0xFF).toByte()
            out[i * 2 + 1] = ((bits ushr 8) and 0xFF).toByte()
        }
        return out
    }

    fun decodeFloat16(bytes: ByteArray): FloatArray {
        val count = bytes.size / 2
        if (count <= 0) return FloatArray(0)
        val out = FloatArray(count)
        for (i in 0 until count) {
            val lo = bytes[i * 2].toInt() and 0xFF
            val hi = bytes[i * 2 + 1].toInt() and 0xFF
            out[i] = halfBitsToFloat(lo or (hi shl 8))
        }
        return out
    }

    fun dot(a: FloatArray, b: FloatArray): Float {
        val n = min(a.size, b.size)
        if (n <= 0) return 0f
        var sum = 0f
        for (i in 0 until n) sum += a[i] * b[i]
        return if (sum.isFinite()) sum else 0f
    }

    fun floatToHalfBits(value: Float): Int {
        val bits = value.toRawBits()
        val sign = (bits ushr 16) and 0x8000
        val rawExp = (bits ushr 23) and 0xFF
        val exp = rawExp - 127 + 15
        val mantissa = bits and 0x007F_FFFF

        if (rawExp == 0xFF) {
            if (mantissa == 0) return sign or 0x7C00
            return sign or 0x7C00 or maxOf(1, mantissa ushr 13)
        }
        if (exp <= 0) {
            if (exp < -10) return sign
            val m = mantissa or 0x0080_0000
            val shift = 14 - exp
            val halfMant = m ushr shift
            val roundBit = (m ushr (shift - 1)) and 1
            val sticky = if ((m and ((1 shl (shift - 1)) - 1)) != 0) 1 else 0
            val inc = if (roundBit == 1 && (sticky == 1 || (halfMant and 1) == 1)) 1 else 0
            return sign or (halfMant + inc)
        }
        if (exp >= 31) {
            return sign or 0x7C00
        }
        var half = sign or (exp shl 10) or (mantissa ushr 13)
        val roundBit = (mantissa ushr 12) and 1
        val sticky = if ((mantissa and 0x0FFF) != 0) 1 else 0
        if (roundBit == 1 && (sticky == 1 || (half and 1) == 1)) {
            half += 1
        }
        return half and 0xFFFF
    }

    fun halfBitsToFloat(bits: Int): Float {
        val sign = (bits and 0x8000) shl 16
        val exp = (bits ushr 10) and 0x1F
        val mant = bits and 0x03FF

        if (exp == 0) {
            if (mant == 0) return Float.fromBits(sign)
            var m = mant
            var e = 127 - 14
            while ((m and 0x0400) == 0) {
                m = m shl 1
                e -= 1
            }
            m = m and 0x03FF
            return Float.fromBits(sign or (e shl 23) or (m shl 13))
        }
        if (exp == 31) {
            if (mant == 0) return Float.fromBits(sign or 0x7F80_0000)
            return Float.fromBits(sign or 0x7FC0_0000 or (mant shl 13))
        }
        val floatExp = (exp - 15 + 127) shl 23
        return Float.fromBits(sign or floatExp or (mant shl 13))
    }
}

/** In-memory contiguous vector index for fast cosine similarity search over local photos. */
class SemanticVectorIndex(
    val dimensions: Int = SemanticVector.DEFAULT_DIMENSIONS,
    entries: List<Entry>,
) {
    class Entry(val key: String, val vector: FloatArray)

    private val keys: Array<String>
    private val matrix: FloatArray

    val count: Int get() = keys.size

    init {
        val valid = entries.filter { it.vector.size == dimensions }
        keys = Array(valid.size) { valid[it].key }
        matrix = FloatArray(valid.size * dimensions)
        for (i in valid.indices) {
            System.arraycopy(valid[i].vector, 0, matrix, i * dimensions, dimensions)
        }
    }

    fun search(
        queryNormalized: FloatArray,
        minScore: Float = 0.22f,
        limit: Int = 200,
    ): List<SemanticMatch> {
        if (keys.isEmpty() || queryNormalized.size != dimensions || limit <= 0) return emptyList()
        val matches = ArrayList<SemanticMatch>()
        val n = keys.size
        for (row in 0 until n) {
            val offset = row * dimensions
            var sum = 0f
            var j = 0
            while (j < dimensions) {
                sum += matrix[offset + j] * queryNormalized[j]
                j++
            }
            if (sum.isFinite() && sum >= minScore) {
                matches += SemanticMatch(keys[row], sum)
            }
        }
        matches.sortWith(compareByDescending<SemanticMatch> { it.score }.thenBy { it.key })
        return if (matches.size > limit) matches.subList(0, limit) else matches
    }
}

/** Deterministic hybrid ranker combining Layer 1 (Free metadata + Plus OCR/tags) and Layer 2 (Semantic CLIP). */
object HybridSearchRanker {
    fun rank(
        freeHits: List<String>,
        plusLayer1Hits: List<String>,
        semanticHits: List<SemanticMatch>,
        isPlus: Boolean,
        plusOffered: Boolean,
        maxSemantic: Int = 200,
    ): HybridSearchResult {
        if (!isPlus) {
            val needsPlus = plusOffered && freeHits.isEmpty() && (plusLayer1Hits.isNotEmpty() || semanticHits.isNotEmpty())
            return HybridSearchResult(orderedKeys = freeHits, semanticOnlyKeys = emptySet(), needsPlusForQuery = needsPlus)
        }

        val seen = HashSet<String>(plusLayer1Hits.size + min(semanticHits.size, maxSemantic))
        val ordered = ArrayList<String>(plusLayer1Hits.size + min(semanticHits.size, maxSemantic))

        for (key in plusLayer1Hits) if (seen.add(key)) ordered += key
        for (key in freeHits) if (seen.add(key)) ordered += key

        val semanticOnly = HashSet<String>()
        var addedSemantic = 0
        for (hit in semanticHits) {
            if (addedSemantic >= maxSemantic) break
            if (seen.add(hit.key)) {
                ordered += hit.key
                semanticOnly += hit.key
                addedSemantic++
            }
        }

        return HybridSearchResult(
            orderedKeys = ordered,
            semanticOnlyKeys = semanticOnly,
            needsPlusForQuery = false,
        )
    }
}
