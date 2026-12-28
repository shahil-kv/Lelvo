package app.lelvo.core.search

import java.time.Instant
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class Wave3CoreTest {
    @Test
    fun peopleClusteringGroupsSimilarFacesAndRespectsManualMergeAndSplit() {
        val a1 = DetectedFace("f1", "p1", floatArrayOf(1f, 0f, 0f, 0f))
        val a2 = DetectedFace("f2", "p2", floatArrayOf(0.98f, 0.15f, 0f, 0f))
        val b1 = DetectedFace("f3", "p3", floatArrayOf(0f, 1f, 0f, 0f))

        val initial = PeopleClustering.cluster(listOf(a1, a2, b1))
        assertEquals(2, initial.size)
        assertEquals(listOf("p1", "p2"), initial[0].photoKeys)

        val overrides = PeopleOverrides()
        overrides.namesByCluster[initial[0].id] = "Alice"
        overrides.merge(initial[1].id, initial[0].id, initial[0].faceIds, initial[1].faceIds)
        val merged = PeopleClustering.cluster(listOf(a1, a2, b1), overrides)
        assertEquals(1, merged.size)
        assertEquals("Alice", merged[0].name)
        assertEquals(listOf("p1", "p2", "p3"), merged[0].photoKeys)

        overrides.removeFace("f3", "bob-split")
        overrides.hiddenClusters += "bob-split"
        overrides.setCover(initial[0].id, "f2")
        val split = PeopleClustering.cluster(listOf(a1, a2, b1), overrides)
        assertEquals(2, split.size)
        assertTrue(split.first { it.id == "bob-split" }.isHidden)
        assertEquals("f2", split.first { it.id == initial[0].id }.coverFaceId)

        // Merging a named source into an unnamed target preserves the name; zero-norm embeddings are skipped.
        val nameCarry = PeopleOverrides()
        nameCarry.namesByCluster[initial[1].id] = "Bob"
        nameCarry.merge(initial[1].id, initial[0].id, initial[0].faceIds, initial[1].faceIds)
        val zeroFace = DetectedFace("zero", "p0", floatArrayOf(0f, 0f, 0f, 0f))
        val carried = PeopleClustering.cluster(listOf(a1, a2, b1, zeroFace), nameCarry)
        assertEquals(1, carried.size)
        assertEquals("Bob", carried[0].name)
    }

    @Test
    fun offlinePinPlanAndLibraryInsightsWorkAccurately() {
        val plan = OfflinePinPlan(pinnedAlbumIds = setOf("Goa"), pinFavorites = true)
        assertTrue(plan.isPinned(isPlus = true, isFavorite = true, albums = emptyList()))
        assertTrue(plan.isPinned(isPlus = true, isFavorite = false, albums = listOf("Goa")))
        assertFalse(plan.isPinned(isPlus = true, isFavorite = false, albums = listOf("Work")))
        assertFalse(plan.isPinned(isPlus = false, isFavorite = true, albums = listOf("Goa")))

        val report = LibraryInsights.compute(
            listOf(
                LibraryInsights.Sample(Instant.parse("2025-06-01T00:00:00Z").toEpochMilli(), 1000L, false, false, true),
                LibraryInsights.Sample(Instant.parse("2026-12-01T00:00:00Z").toEpochMilli(), 5000L, true, false, false),
                LibraryInsights.Sample(Instant.parse("2026-12-02T00:00:00Z").toEpochMilli(), 2000L, false, true, true),
            ),
        )
        assertEquals(3, report.totalItems)
        assertEquals(8000L, report.totalBytes)
        assertEquals(2, report.geotaggedCount)
        assertEquals(listOf(2026, 2025), report.byYear.map { it.year })
    }
}
