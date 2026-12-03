package app.lelvo.core.index

/**
 * A photo or video on this phone, as the timeline needs it (iOS uses `PHAsset`). [localId] is the MediaStore id;
 * [takenAt] is the capture date and [addedAt] when it came to the phone, both in epoch ms. Files without a capture
 * date (no EXIF date, and Android doesn't let an app set one) are placed by [PhoneAsset.date].
 */
data class PhoneAsset(
    val localId: String,
    val takenAt: Long?,
    val isVideo: Boolean,
    val duration: Double? = null,
    val width: Int = 0,
    val height: Int = 0,
    val isFavorite: Boolean = false,
    val filename: String = "",
    val addedAt: Long? = null,
    /** The folder it's in (MediaStore bucket: Camera, Screenshots, WhatsApp Images…), Android's own "albums". */
    val bucketId: String? = null,
    val bucketName: String? = null,
    /** When the file last changed (epoch s), so a photo's location is read again only after an edit. */
    val modifiedAt: Long? = null,
)

/** Where a phone file sits in time: its capture date, else [captureDate]'s best guess. */
val PhoneAsset.date: Long? get() = captureDate(takenAt, modifiedAt, addedAt)

/**
 * A phone file's date in epoch ms. [taken] (EXIF or the video's own date) when it has one. Screenshots, saved images
 * and many downloads have none; then the earliest of the file's modified time ([modifiedSeconds]) and when it was
 * added. Added alone moves to the day of the copy when photos come over to a new phone or back from a backup, so a
 * whole library of screenshots landed on one day; the modified time travels with the file, as gallery apps use it.
 */
fun captureDate(taken: Long?, modifiedSeconds: Long?, added: Long?): Long? {
    if (taken != null) return taken
    val modified = modifiedSeconds?.takeIf { it > 0 }?.times(1000)
    return when {
        modified == null -> added
        added == null || added <= 0 -> modified
        else -> minOf(modified, added)
    }
}

/** What a tile's small badge says about its backup (iOS `BackupBadge`, same meanings and words). */
enum class BackupBadge(val label: String, val explanation: String) {
    BackedUp("On phone and in the cloud", "Safe: on this phone and verified in your library."),
    PhoneOnly("Only on this phone", "Not backed up. It isn't in your backup selection (Settings) or isn't queued yet."),
    CloudOnly("Only in the cloud", "Not on this phone (deleted here or from another device). Opens from your storage."),
    Waiting("Waiting to upload", "Queued. It uploads on the next backup run."),
    Uploading("Uploading now", "Being uploaded right now."),
    Failed("Backup failed", "The upload didn't go through. Backup → Failed shows why; tap Retry."),
    TooLarge("Too large to back up", "Larger than your storage allows, so it stays on this phone only.");

    fun explanation(storage: app.lelvo.core.support.StorageWords): String = when (this) {
        BackedUp -> "Safe: on this phone and verified in ${storage.yourLibrary}."
        CloudOnly -> "Not on this phone (deleted here or from another device). Opens from ${storage.name}."
        TooLarge -> "Larger than ${storage.name} allows, so it stays on this phone only."
        PhoneOnly, Waiting, Uploading, Failed -> explanation
    }
}

/** One tile in the unified timeline: a phone photo, a cloud item, or both (iOS `GalleryEntry`). */
data class GalleryEntry(val id: String, val date: Long?, val asset: PhoneAsset?, val item: LibraryItem?) {
    val isVideo: Boolean get() = asset?.isVideo ?: (item?.kind == ItemKind.Video)
    val isLive: Boolean get() = asset == null && item?.kind == ItemKind.LivePhoto
    val duration: Double? get() = asset?.duration ?: item?.duration
    val isCloudOnly: Boolean get() = asset == null

    /** The phone decides for a photo on it; otherwise the Telegram library's favorite. */
    val isFavorite: Boolean get() = asset?.isFavorite ?: (item?.favorite == true)

    val badge: BackupBadge
        get() {
            val item = item ?: return BackupBadge.PhoneOnly
            return when (item.status) {
                ItemStatus.BackedUp -> if (asset == null) BackupBadge.CloudOnly else BackupBadge.BackedUp
                ItemStatus.TooLarge -> BackupBadge.TooLarge
                ItemStatus.Queued -> BackupBadge.Waiting
                ItemStatus.Uploading -> BackupBadge.Uploading
                ItemStatus.Failed -> BackupBadge.Failed
                // Deleted from the cloud: only the phone copy is left.
                ItemStatus.Trashed -> BackupBadge.PhoneOnly
            }
        }
}

/** What a grid shows: everything, or one of the filters (iOS `GalleryFilter`). Serializable so a screen keeps it. */
sealed class GalleryFilter(val title: String) : java.io.Serializable {
    data object Videos : GalleryFilter("Videos") { private fun readResolve(): Any = Videos }
    data object LivePhotos : GalleryFilter("Live Photos") { private fun readResolve(): Any = LivePhotos }
    data object Favorites : GalleryFilter("Favorites") { private fun readResolve(): Any = Favorites }
    data object InCloud : GalleryFilter("In the cloud") { private fun readResolve(): Any = InCloud }
    data object CloudOnly : GalleryFilter("Only in the cloud") { private fun readResolve(): Any = CloudOnly }
    data object NotBackedUp : GalleryFilter("Not backed up") { private fun readResolve(): Any = NotBackedUp }

    /** A Lelvo album: the name in the caption `a` and the albums notes, shared with every device. */
    data class Album(val name: String) : GalleryFilter(name)

    /** A folder on this phone (MediaStore bucket). */
    data class Folder(val name: String, val bucketId: String) : GalleryFilter(name)

    /** A fixed set of timeline entries by id: a day, a memory, search results. */
    data class Matching(val name: String, val ids: Set<String>) : GalleryFilter(name)

    /** Locked folder (ids live in `LockedFolderStore`; caller supplies the filtered list). */
    data object Locked : GalleryFilter("Locked") { private fun readResolve(): Any = Locked }

    fun matches(e: GalleryEntry): Boolean = when (this) {
        Videos -> e.isVideo
        LivePhotos -> e.isLive
        Favorites -> e.asset?.isFavorite == true || e.item?.favorite == true
        InCloud -> e.badge == BackupBadge.BackedUp || e.badge == BackupBadge.CloudOnly
        CloudOnly -> e.isCloudOnly
        NotBackedUp -> e.badge in setOf(BackupBadge.PhoneOnly, BackupBadge.Waiting, BackupBadge.Failed)
        is Album -> e.item?.albums?.contains(name) == true
        is Folder -> e.asset?.bucketId == bucketId
        is Matching -> e.id in ids
        Locked -> true
    }

    companion object {
        /** The Photos tab's menu. */
        val entries: List<GalleryFilter> get() = listOf(InCloud, CloudOnly, NotBackedUp, Videos, LivePhotos, Favorites)
    }
}

object Gallery {
    /**
     * Phone photos and cloud items in one newest-first list (iOS `GalleryModel.merge`). Every phone photo is a tile,
     * with its backup item when linked. A cloud item is a tile of its own only when it's backed up, not hidden, and
     * its photo isn't on this phone. [assets] must be newest first by capture date, else date added. [aliases]: phone
     * photos that are copies of a backed-up item (phone id → item id) show that item's badge instead of looking unknown.
     */
    fun merge(assets: List<PhoneAsset>, items: List<LibraryItem>, aliases: Map<String, String> = emptyMap()): List<GalleryEntry> {
        val byId = if (aliases.isEmpty()) emptyMap() else items.associateBy { it.id }
        val byLocal = HashMap<String, LibraryItem>()
        for (item in items) {
            val id = item.localId ?: continue
            // A backed-up item wins over a queued duplicate of the same photo.
            val have = byLocal[id]
            if (have == null || (have.status != ItemStatus.BackedUp && item.status == ItemStatus.BackedUp)) byLocal[id] = item
        }
        val present = HashSet<String>(assets.size * 2)
        val onPhone = HashSet<String>()
        val local = ArrayList<GalleryEntry>(assets.size)
        var reorder = false
        for (a in assets) {
            present += a.localId
            val item = byLocal[a.localId] ?: aliases[a.localId]?.let(byId::get)
            if (item != null) onPhone += item.id
            // No capture date on the phone: the backup's, when it's the same photo (saved back from the cloud), else
            // the file's own dates, so it still has a place.
            val date = a.takenAt ?: item?.createdAt ?: a.date
            if (date != a.takenAt) reorder = true
            local += GalleryEntry(a.localId, date, a, item)
        }
        if (reorder) local.sortByDescending { it.date ?: Long.MIN_VALUE }
        val cloud = items
            .filter { it.status == ItemStatus.BackedUp && !it.hidden && it.id !in onPhone && (it.localId == null || it.localId !in present) }
            .sortedWith(compareBy<LibraryItem> { it.createdAt == null }.thenByDescending { it.createdAt ?: 0 }.thenBy { it.id })
            .map { GalleryEntry("cloud-${it.id}", it.createdAt, null, it) }
        val out = ArrayList<GalleryEntry>(local.size + cloud.size)
        var i = 0
        var j = 0
        while (i < local.size || j < cloud.size) {
            if (j >= cloud.size || (i < local.size && (local[i].date ?: Long.MIN_VALUE) >= (cloud[j].date ?: Long.MIN_VALUE))) out += local[i++]
            else out += cloud[j++]
        }
        return out
    }
}
