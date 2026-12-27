package app.lelvo.core.search

import kotlin.math.cos
import kotlin.math.sin
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class SemanticSearchTest {
    @Test
    fun float16RoundTripPreservesNormalizedUnitVector() {
        val raw = FloatArray(512) { i -> (sin(i * 0.17) * cos(i * 0.03)).toFloat() }
        val norm = SemanticVector.normalize(raw)
        val encoded = SemanticVector.encodeFloat16(norm)
        assertEquals(1024, encoded.size)

        val decoded = SemanticVector.decodeFloat16(encoded)
        assertEquals(512, decoded.size)
        assertTrue(SemanticVector.dot(norm, decoded) > 0.9995f)
    }

    @Test
    fun normalizeHandlesZeroAndNonFiniteVectorsSafely() {
        assertTrue(SemanticVector.normalize(floatArrayOf(0f, 0f, 0f)).all { it == 0f })
        assertTrue(SemanticVector.normalize(floatArrayOf(1f, Float.NaN, Float.POSITIVE_INFINITY)).all { it == 0f })
    }

    @Test
    fun vectorIndexRanksByDescendingCosineAndRespectsThreshold() {
        val q = SemanticVector.normalize(floatArrayOf(1f, 0f, 0f, 0f))
        val index = SemanticVectorIndex(
            dimensions = 4,
            entries = listOf(
                SemanticVectorIndex.Entry("far", SemanticVector.normalize(floatArrayOf(0f, 1f, 0f, 0f))),
                SemanticVectorIndex.Entry("close", SemanticVector.normalize(floatArrayOf(0.9f, 0.1f, 0f, 0f))),
                SemanticVectorIndex.Entry("exact", SemanticVector.normalize(floatArrayOf(1f, 0f, 0f, 0f))),
                SemanticVectorIndex.Entry("below", SemanticVector.normalize(floatArrayOf(0.1f, 0.99f, 0f, 0f))),
            ),
        )
        val hits = index.search(q, minScore = 0.25f, limit = 10)
        assertEquals(listOf("exact", "close"), hits.map { it.key })
        assertTrue(hits[0].score > hits[1].score)
    }

    @Test
    fun hybridRankerAnchorsExactLayer1BeforeSemanticAndEnforcesPlusGating() {
        val semantic = listOf(
            SemanticMatch("ocr1", 0.41f),
            SemanticMatch("sem1", 0.39f),
            SemanticMatch("sem2", 0.28f),
        )
        val plusRes = HybridSearchRanker.rank(
            freeHits = listOf("place1"),
            plusLayer1Hits = listOf("ocr1", "place1"),
            semanticHits = semantic,
            isPlus = true,
            plusOffered = true,
        )
        assertEquals(listOf("ocr1", "place1", "sem1", "sem2"), plusRes.orderedKeys)
        assertEquals(setOf("sem1", "sem2"), plusRes.semanticOnlyKeys)
        assertFalse(plusRes.needsPlusForQuery)

        val freeRes = HybridSearchRanker.rank(
            freeHits = emptyList(),
            plusLayer1Hits = emptyList(),
            semanticHits = semantic,
            isPlus = false,
            plusOffered = true,
        )
        assertTrue(freeRes.orderedKeys.isEmpty())
        assertTrue(freeRes.needsPlusForQuery)
    }

    @Test
    fun indexingPolicyPausesDuringUploadsThermalsAndBatterySaver() {
        assertTrue(
            SemanticIndexingPolicy.shouldRun(
                isPlus = true, modelReady = true, isUploading = false,
                isThermalThrottled = false, isBatterySaver = false, chargingOnly = false, isCharging = false,
            ),
        )
        assertFalse(
            SemanticIndexingPolicy.shouldRun(
                isPlus = true, modelReady = true, isUploading = true,
                isThermalThrottled = false, isBatterySaver = false, chargingOnly = false, isCharging = true,
            ),
        )
        assertFalse(
            SemanticIndexingPolicy.shouldRun(
                isPlus = true, modelReady = true, isUploading = false,
                isThermalThrottled = true, isBatterySaver = false, chargingOnly = false, isCharging = true,
            ),
        )
        assertFalse(
            SemanticIndexingPolicy.shouldRun(
                isPlus = true, modelReady = true, isUploading = false,
                isThermalThrottled = false, isBatterySaver = true, chargingOnly = false, isCharging = true,
            ),
        )
        assertFalse(
            SemanticIndexingPolicy.shouldRun(
                isPlus = true, modelReady = true, isUploading = false,
                isThermalThrottled = false, isBatterySaver = false, chargingOnly = true, isCharging = false,
            ),
        )
    }

    @Test
    fun modelSpecRejectsZeroSizeOrMalformedHashAndMatchesCaseInsensitively() {
        val validHash = "a1b2c3d4".repeat(8)
        val url = "https://github.com/shahil-kv/Lelvo/releases/download/models-v1/model.bin"
        val valid = SemanticModelSpec("m1", "model.bin", 1024L, validHash, url)
        assertTrue(valid.verifies(1024L, validHash.uppercase()))
        assertFalse(valid.verifies(1023L, validHash))

        val zeroBytes = SemanticModelSpec("m0", "model.bin", 0L, validHash, url)
        assertFalse(zeroBytes.verifies(0L, validHash))

        val shortHash = SemanticModelSpec("ms", "model.bin", 1024L, "abcd", url)
        assertFalse(shortHash.verifies(1024L, "abcd"))

        val nonHex = SemanticModelSpec("mn", "model.bin", 1024L, "z".repeat(64), url)
        assertFalse(nonHex.verifies(1024L, "z".repeat(64)))
    }
}
