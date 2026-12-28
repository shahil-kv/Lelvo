package app.lelvo.core.search

import java.time.Instant
import java.time.ZoneId
import java.time.ZoneOffset

/** Step 10: On-Device People & Pets clustering (mirrors Swift `PeopleClustering`). */
class DetectedFace(
    val faceId: String,
    val photoKey: String,
    rawEmbedding: FloatArray,
) {
    val embedding: FloatArray = SemanticVector.normalize(rawEmbedding)
}

data class PersonCluster(
    val id: String,
    val name: String? = null,
    val coverFaceId: String? = null,
    val faceIds: List<String>,
    val photoKeys: List<String>,
    val isHidden: Boolean = false,
)

class PeopleOverrides(
    val forcedClusterByFace: MutableMap<String, String> = LinkedHashMap(),
    val namesByCluster: MutableMap<String, String> = LinkedHashMap(),
    val hiddenClusters: MutableSet<String> = LinkedHashSet(),
    val coverFaceByCluster: MutableMap<String, String> = LinkedHashMap(),
) {
    fun merge(
        sourceClusterId: String,
        intoTargetClusterId: String,
        targetFaceIds: List<String>,
        sourceFaceIds: List<String>,
    ) {
        if (sourceClusterId == intoTargetClusterId) return
        for (fid in targetFaceIds) forcedClusterByFace[fid] = intoTargetClusterId
        for (fid in sourceFaceIds) forcedClusterByFace[fid] = intoTargetClusterId
        val sourceName = namesByCluster.remove(sourceClusterId)
        if (!sourceName.isNullOrEmpty() && namesByCluster[intoTargetClusterId].isNullOrEmpty()) {
            namesByCluster[intoTargetClusterId] = sourceName
        }
        hiddenClusters.remove(sourceClusterId)
        coverFaceByCluster.remove(sourceClusterId)
    }

    fun removeFace(faceId: String, newClusterId: String) {
        forcedClusterByFace[faceId] = newClusterId
    }

    fun setCover(clusterId: String, faceId: String) {
        coverFaceByCluster[clusterId] = faceId
    }
}

object PeopleClustering {
    fun cluster(
        faces: List<DetectedFace>,
        overrides: PeopleOverrides = PeopleOverrides(),
        threshold: Float = 0.62f,
    ): List<PersonCluster> {
        if (faces.isEmpty()) return emptyList()

        class Bucket(
            val id: String,
            val faceIds: MutableList<String>,
            val photoKeys: MutableSet<String>,
            val sumVector: FloatArray,
            var centroid: FloatArray,
        )

        val buckets = ArrayList<Bucket>()
        val indexById = HashMap<String, Int>()

        fun appendFace(face: DetectedFace, idx: Int) {
            val b = buckets[idx]
            b.faceIds += face.faceId
            b.photoKeys += face.photoKey
            if (b.sumVector.size == face.embedding.size) {
                for (i in face.embedding.indices) b.sumVector[i] += face.embedding[i]
                b.centroid = SemanticVector.normalize(b.sumVector)
            }
        }

        val validFaces = faces.filter { f -> f.embedding.isNotEmpty() && f.embedding.any { it != 0f } }
        if (validFaces.isEmpty()) return emptyList()
        val sorted = validFaces.sortedBy { it.faceId }
        val remaining = ArrayList<DetectedFace>()
        for (face in sorted) {
            val forced = overrides.forcedClusterByFace[face.faceId]
            if (forced != null) {
                val idx = indexById[forced]
                if (idx != null) {
                    appendFace(face, idx)
                } else {
                    indexById[forced] = buckets.size
                    buckets += Bucket(forced, mutableListOf(face.faceId), mutableSetOf(face.photoKey), face.embedding.copyOf(), face.embedding.copyOf())
                }
            } else {
                remaining += face
            }
        }

        for (face in remaining) {
            var bestIdx = -1
            var bestScore = threshold
            for (i in buckets.indices) {
                val sim = SemanticVector.dot(face.embedding, buckets[i].centroid)
                if (sim >= bestScore) {
                    bestScore = sim
                    bestIdx = i
                }
            }
            if (bestIdx >= 0) {
                appendFace(face, bestIdx)
            } else {
                val id = "person-${face.faceId}"
                indexById[id] = buckets.size
                buckets += Bucket(id, mutableListOf(face.faceId), mutableSetOf(face.photoKey), face.embedding.copyOf(), face.embedding.copyOf())
            }
        }

        return buckets.map { b ->
            PersonCluster(
                id = b.id,
                name = overrides.namesByCluster[b.id],
                coverFaceId = overrides.coverFaceByCluster[b.id] ?: b.faceIds.firstOrNull(),
                faceIds = b.faceIds.toList(),
                photoKeys = b.photoKeys.sorted(),
                isHidden = b.id in overrides.hiddenClusters,
            )
        }.sortedWith(
            compareByDescending<PersonCluster> { !it.name.isNullOrEmpty() }
                .thenByDescending { it.photoKeys.size }
                .thenBy { it.id },
        )
    }
}

/** Step 11: Offline Travel Mode (Pinned Albums) + Library Insights. */
data class OfflinePinPlan(
    val pinnedAlbumIds: Set<String> = emptySet(),
    val pinFavorites: Boolean = false,
) {
    fun isPinned(isPlus: Boolean, isFavorite: Boolean, albums: List<String>): Boolean {
        if (!isPlus) return false
        if (pinFavorites && isFavorite) return true
        return albums.any { it in pinnedAlbumIds }
    }
}

data class YearInsight(val year: Int, val itemCount: Int, val totalBytes: Long)

data class LibraryInsightsReport(
    val totalItems: Int,
    val totalBytes: Long,
    val photoCount: Int,
    val videoCount: Int,
    val livePhotoCount: Int,
    val geotaggedCount: Int,
    val byYear: List<YearInsight>,
)

object LibraryInsights {
    data class Sample(
        val createdAtMs: Long?,
        val bytes: Long,
        val isVideo: Boolean,
        val isLivePhoto: Boolean,
        val hasLocation: Boolean,
    )

    fun compute(samples: List<Sample>, zone: ZoneId = ZoneOffset.UTC): LibraryInsightsReport {
        var totalBytes = 0L
        var photos = 0; var videos = 0; var live = 0; var geo = 0
        val byYearMap = HashMap<Int, Pair<Int, Long>>()

        for (s in samples) {
            val sz = maxOf(0L, s.bytes)
            totalBytes += sz
            when {
                s.isLivePhoto -> live++
                s.isVideo -> videos++
                else -> photos++
            }
            if (s.hasLocation) geo++
            s.createdAtMs?.let { ms ->
                val y = Instant.ofEpochMilli(ms).atZone(zone).year
                val cur = byYearMap[y] ?: (0 to 0L)
                byYearMap[y] = (cur.first + 1) to (cur.second + sz)
            }
        }

        val byYear = byYearMap.entries
            .map { YearInsight(it.key, it.value.first, it.value.second) }
            .sortedByDescending { it.year }

        return LibraryInsightsReport(samples.size, totalBytes, photos, videos, live, geo, byYear)
    }
}
