package app.lelvo.core.backup

import app.lelvo.core.crypto.FileCrypto
import app.lelvo.core.format.PartLayout
import app.lelvo.core.index.ItemKind
import app.lelvo.core.index.ItemStatus
import app.lelvo.core.index.LibraryIndexer
import app.lelvo.core.index.LibraryItem

/**
 * Keeps every upload within Telegram's limit of two at once, notes included (iOS `UploadSlots`). A waiting note takes
 * the next free slot, so a long backup can't hold it back for hours. Not thread-safe: the engine holds a lock.
 */
class UploadSlots(val limit: Int) {
    private var used = 0
    private var noteWaiting = false

    fun acquireForLane(activeLimit: Int = limit): Boolean {
        val cap = minOf(limit, maxOf(1, activeLimit))
        if (used >= cap || noteWaiting) return false
        used++
        return true
    }

    /** Call again until it returns true: until then, the note counts as waiting. */
    fun acquireForNote(): Boolean {
        if (used >= limit) { noteWaiting = true; return false }
        noteWaiting = false
        used++
        return true
    }

    /** The note gave up (cancelled). Without this the lanes would wait for it for ever. */
    fun stopWaitingForNote() { noteWaiting = false }

    fun release() { used = maxOf(0, used - 1) }
}

/**
 * Adaptive upload pacing for Telegram (#153, iOS `UploadPacing`): keeps healthy accounts at full speed (2 lanes,
 * 1.5 s per message), warms up a brand-new login session gently for the first 8 sends, and backs off temporarily
 * after a `FLOOD_WAIT` before recovering back to full speed after sustained clean sends. Not thread-safe: caller
 * holds a lock.
 */
class UploadPacing(private val baseSpacingMs: Long = BASE_SPACING_MS) {
    var floodLevel: Int = 0
        private set
    var cleanSends: Int = 0
        private set
    var warmupDone: Int = 0
        private set

    fun isWarmingUp(freshSession: Boolean): Boolean = freshSession && warmupDone < WARMUP_SENDS

    fun spacingMs(freshSession: Boolean): Long {
        val flood = if (floodLevel == 0) baseSpacingMs else FLOOD_SPACINGS_MS[minOf(floodLevel, FLOOD_SPACINGS_MS.lastIndex)]
        return if (isWarmingUp(freshSession)) maxOf(flood, WARMUP_SPACING_MS) else flood
    }

    fun maxConcurrent(freshSession: Boolean, normalLimit: Int = 2): Int =
        if (floodLevel > 0 || isWarmingUp(freshSession)) 1 else maxOf(1, normalLimit)

    fun recordFloodWait() {
        floodLevel = minOf(floodLevel + 1, FLOOD_SPACINGS_MS.lastIndex)
        cleanSends = 0
    }

    fun recordSendSuccess(freshSession: Boolean) {
        if (freshSession && warmupDone < WARMUP_SENDS) warmupDone++
        if (floodLevel == 0) return
        cleanSends++
        if (cleanSends >= RECOVERY_SENDS) {
            floodLevel--
            cleanSends = 0
        }
    }

    companion object {
        const val BASE_SPACING_MS = 1_500L
        const val WARMUP_SPACING_MS = 2_500L
        const val WARMUP_SENDS = 8
        const val RECOVERY_SENDS = 10
        val FLOOD_SPACINGS_MS = longArrayOf(1_500L, 3_000L, 5_000L, 8_000L)

        /** Plain-language wait duration so long `FLOOD_WAIT` pauses read naturally ("in 37 min" instead of "in 2213 s"). */
        fun formatWait(seconds: Long): String {
            val clamped = maxOf(1L, seconds)
            if (clamped < 60L) return "in $clamped s"
            val minutes = (clamped + 59L) / 60L
            return "in $minutes min"
        }
    }
}

/**
 * The order a run uploads in (iOS `UploadOrder`): a half-done upload first (some parts already in the channel), then
 * items the user manually chose, then automatic-backup items. Within each tier, photos go before videos, newest first.
 */
object UploadOrder {
    fun sorted(items: List<LibraryItem>): List<LibraryItem> =
        items.sortedWith(compareBy<LibraryItem> { rank(it) }.thenByDescending { it.createdAt ?: Long.MIN_VALUE })

    /** 0 half-done, 1 chosen photo, 2 chosen video, 3 auto photo, 4 auto video. The queue query uses the same order. */
    fun rank(item: LibraryItem): Int = when {
        item.hasCloudParts || item.uploadResume.isNotEmpty() -> 0
        item.chosen -> if (item.kind == ItemKind.Video) 2 else 1
        else -> if (item.kind == ItemKind.Video) 4 else 3
    }

    /**
     * True when the extras JSON has a part or a resume point. The Android queue query looks for these same
     * characters, so its order matches [sorted]. A false match only changes order, and the upload still checks the item.
     */
    fun extrasMarkInProgress(extras: String): Boolean = extras.contains("\"res\"") || extras.contains("\"p\":{\"")

    /** True when the extras JSON marks the item chosen. Same characters as the count query. */
    fun extrasMarkChosen(extras: String): Boolean = extras.contains("\"ch\":1")
}

/**
 * Tells a slow upload from a stuck one (iOS `UploadStall`). TDLib reports every piece it uploads; when those reports
 * stop for [timeoutMs], the send is waiting on a connection that won't come back by itself (TDLib never fails it). A
 * slow upload, including Telegram's speed limit for accounts without Premium, still moves and is never called stuck.
 */
class UploadStall(startedAt: Long, val timeoutMs: Long = DEFAULT_TIMEOUT_MS) {
    var sent: Long = -1
        private set
    var movedAt: Long = startedAt
        private set
    private var checkedAt: Long? = null

    /** Only new bytes count as moving: TDLib repeats a file's state when other fields change. */
    fun record(sent: Long, now: Long) {
        if (sent == this.sent) return
        this.sent = sent
        movedAt = now
    }

    fun restart(now: Long) { movedAt = now }

    fun isStalled(now: Long): Boolean = now - movedAt >= timeoutMs

    /**
     * The watchdog's periodic look. A gap of more than [SUSPEND_GAP_MS] since the last look means the process was
     * frozen (Doze, cached app): TDLib was frozen too, so that time doesn't count against the upload.
     */
    fun check(now: Long): Boolean {
        checkedAt?.let { if (now - it > SUSPEND_GAP_MS) movedAt = now }
        checkedAt = now
        return isStalled(now)
    }

    companion object {
        const val DEFAULT_TIMEOUT_MS = 180_000L
        const val SUSPEND_GAP_MS = 30_000L
    }
}

/** Upload speed over the last few seconds, for a "time left" estimate (iOS `TransferRate`). */
class TransferRate {
    private val samples = ArrayDeque<Pair<Long, Long>>()

    /** Bytes sent so far for the current file. Going backwards means a new file (or a retry): start over. */
    fun record(bytes: Long, now: Long) {
        samples.lastOrNull()?.let { if (bytes < it.second) samples.clear() }
        samples.addLast(now to bytes)
        while (samples.isNotEmpty() && now - samples.first().first > WINDOW_MS) samples.removeFirst()
    }

    val bytesPerSecond: Double?
        get() {
            val first = samples.firstOrNull() ?: return null
            val last = samples.last()
            val span = (last.first - first.first) / 1000.0
            if (span < MINIMUM_SPAN_MS / 1000.0) return null
            return (last.second - first.second) / span
        }

    fun secondsLeft(total: Long): Int? {
        val rate = bytesPerSecond ?: return null
        val sent = samples.lastOrNull()?.second ?: return null
        if (rate <= 0 || total <= sent) return null
        return kotlin.math.ceil((total - sent) / rate).toInt()
    }

    companion object {
        const val WINDOW_MS = 20_000L
        const val MINIMUM_SPAN_MS = 3_000L
    }
}

/** What the Backup tab says is left to do, in one place (iOS `BackupCounts`). */
data class BackupCounts(val activeQueue: Int = 0, val notQueued: Int = 0, val failed: Int = 0, val retryable: Int = 0) {
    /** Everything "Back up now" would upload. */
    val left: Int get() = activeQueue + notQueued

    fun pending(autoBackup: Boolean): Int = activeQueue + if (autoBackup) notQueued else 0

    companion object {
        /**
         * The Backup header when a run is done but some items failed (iOS `BackupCounts.failedHeadline`). When every one
         * of them only lost its cloud copy ([missing]), say that and offer to back them up again (D2).
         */
        fun failedHeadline(failed: Int, missing: Int, storage: app.lelvo.core.support.StorageWords = app.lelvo.core.support.StorageWords(null)): String {
            val one = failed == 1
            return if (missing > 0 && missing == failed) {
                "${"%,d".format(failed)} ${if (one) "photo is" else "photos are"} no longer in ${storage.yourLibrary}. Back ${if (one) "it" else "them"} up again?"
            } else "Backup complete, ${"%,d".format(failed)} item${if (one) "" else "s"} couldn't be backed up"
        }

        /** The Retry button under the header (iOS `BackupCounts.retryLabel`). */
        fun retryLabel(retryable: Int, failed: Int, missing: Int): String =
            if (missing > 0 && missing == failed) "Back up again" else "Retry ${"%,d".format(retryable)} failed"

        /** Failed only because its cloud copy is gone (iOS `MediaItem.isMissingFromCloud`). */
        fun isMissingFromCloud(item: LibraryItem): Boolean =
            item.status == ItemStatus.Failed &&
                (item.lastError == LibraryIndexer.NOT_FOUND || item.lastError == LibraryIndexer.LEGACY_NOT_FOUND)

        /**
         * [queued]: items in the queue, uploading included. [candidates]: phone ids the backup covers. [known]: phone
         * ids the index has in any state. [offBackup]: photos deleted from the backup on purpose.
         */
        fun compute(
            queued: List<LibraryItem>, failed: List<LibraryItem>, candidates: Collection<String>, known: Set<String>,
            offBackup: Set<String>, autoBackup: Boolean, ignored: Set<String> = emptySet(),
        ): BackupCounts {
            // [ignored]: failed photos set aside as unreadable and unchanged since. They stay under Failed with their reason,
            // but a retry can't help them, so they are not retryable (iOS `BackupCounts.compute`).
            // Nothing can upload an incomplete item with no photo on this phone: it belongs under Failed.
            val uploadable = queued.filter { !it.isStrandedInCloud }
            return fromParts(
                uploadable = uploadable.size,
                chosenUploadable = uploadable.count { it.chosen },
                stranded = queued.count { it.isStrandedInCloud },
                failed = failed.size,
                retryableFailed = failed.count { !it.isStrandedInCloud && it.localId !in ignored },
                newOnPhone = candidates.count { it !in known && it !in offBackup },
                autoBackup = autoBackup,
            )
        }

        /**
         * The same numbers as [compute], from counts rather than lists. A large library never has to load every queued
         * photo just to draw the Backup tab.
         */
        fun fromParts(
            uploadable: Int, chosenUploadable: Int, stranded: Int, failed: Int, retryableFailed: Int,
            newOnPhone: Int, autoBackup: Boolean,
        ): BackupCounts {
            val active = if (autoBackup) uploadable else chosenUploadable
            return BackupCounts(
                activeQueue = active,
                notQueued = newOnPhone + (uploadable - active),
                failed = failed + stranded,
                retryable = retryableFailed,
            )
        }

        /** Photos on this phone the user deleted from the backup, which a backup skips until they choose otherwise. */
        fun removedFromBackup(trashed: List<LibraryItem>, offBackup: Set<String>, known: Set<String>, present: Set<String>): List<String> {
            val inTrash = trashed.mapNotNull { it.localId }.toSet()
            // In the index and not in the trash means it's back in the library, whatever an older mark says.
            val gone = offBackup - known
            return ((inTrash + gone) intersect present).sorted()
        }
    }
}

object Dedupe {
    /**
     * Whether a photo with the same original bytes as [twin] is really the same photo. Android keeps no edit beside
     * the original, so [editHash] is null here unless a future version adds one; kept for parity with iOS, where a
     * cropped copy taken for a duplicate lost its crop.
     */
    fun isSamePhoto(editHash: String?, twin: LibraryItem): Boolean = editHash == null || twin.roleHashes["e"] == editHash

    /**
     * The hash saved when the item was last tried still describes its file, so a retry can skip hashing a big video
     * again: only when the file's modification date and size are unchanged (iOS `canReuseHashes`).
     */
    fun canReuseHashes(item: LibraryItem, modified: Long?, size: Long, pairedSize: Long?): Boolean {
        if (item.sha256.isEmpty() || item.assetModifiedAt == null || item.assetModifiedAt != modified) return false
        if (size != item.fileSize || pairedSize != item.pairedVideoSize) return false
        if (pairedSize != null && item.roleHashes["pv"] == null) return false
        return true
    }
}

object PhotoChangeScan {
    /**
     * Queued items whose photo was deleted from the phone before it was uploaded (iOS `queuedButDeleted`). When none of
     * them is found while the phone has photos, nothing is dropped (a MediaStore hiccup, not 50 deletions). Items with
     * parts in the channel are never dropped: their row is the only local record of those messages.
     */
    fun queuedButDeleted(items: List<LibraryItem>, present: Set<String>, libraryIsEmpty: Boolean): List<LibraryItem> {
        if (present.isEmpty() && !libraryIsEmpty) return emptyList()
        return items.filter {
            it.status == ItemStatus.Queued && !it.hasCloudParts && it.uploadResume.isEmpty() && it.localId != null && it.localId !in present
        }
    }
}

/**
 * When to store a screen copy (role `d`) of a photo (iOS `ScreenCopyPolicy`): a 2048 px JPEG of a few hundred KB opens
 * in well under a second where a 30 MB RAW took seconds. Normal photos of a few MB are skipped.
 */
object ScreenCopyPolicy {
    const val MAX_PIXEL = 2048
    const val JPEG_QUALITY = 82
    const val MINIMUM_BYTES = 5L shl 20
    const val MAXIMUM_SIZE_RATIO = 0.5
    private val raw = setOf("dng", "arw", "cr2", "cr3", "nef", "nrw", "raf", "orf", "rw2", "pef", "srw", "x3f", "3fr", "iiq")

    fun isRaw(filename: String): Boolean = filename.substringAfterLast('.', "").lowercase() in raw

    fun hasScreenCopy(item: LibraryItem): Boolean {
        val have = item.parts["d"]?.size ?: 0
        return have > 0 && have == (item.expectedParts["d"] ?: 1)
    }

    fun shouldMake(item: LibraryItem): Boolean {
        if (item.kind == ItemKind.Video || item.screenCopySkipped || hasScreenCopy(item)) return false
        return item.fileSize >= MINIMUM_BYTES || isRaw(item.filename)
    }

    fun isWorthKeeping(copyBytes: Long, originalBytes: Long): Boolean = originalBytes > 0 && copyBytes <= originalBytes * MAXIMUM_SIZE_RATIO
}

object UploadNames {
    /** File name stored on Telegram for an encrypted part (docs/CLOUD_FORMAT.md §3). Android never writes plain ones. */
    fun encrypted(itemId: String, role: String, part: Int?): String =
        if (part == null) "$itemId.$role.cge" else "$itemId.$role.p${"%03d".format(part + 1)}.cge"

    /**
     * Bytes needed on disk to upload files of these sizes: the largest encrypted part, the only thing written. Unlike
     * iOS (`PartLayout.spaceNeeded`), nothing is exported first: Android reads the photo straight from MediaStore.
     */
    fun spaceNeeded(sizes: List<Long>, limit: Long): Long =
        sizes.maxOfOrNull { PartLayout.forUpload(FileCrypto.encryptedSize(it), limit).sizeOfPart(0) } ?: 0

    /** Room left for the system and TDLib's own files while a part is on disk. */
    const val SPACE_MARGIN = 200L shl 20
}

/**
 * Which backed-up photos may be removed from the phone (iOS `FreeUpSpaceService` and `EditCheck.mayLoseEdit`). Only
 * items complete in the cloud, checked in Telegram in the last day, and unchanged on the phone since their backup.
 */
object FreeUpSpace {
    const val VERIFICATION_LIFETIME_MS = 24L * 60 * 60 * 1000

    /** Backed up, complete, linked to a photo on this phone, and not in Locked Folder (#129). */
    fun isCandidate(item: LibraryItem): Boolean =
        item.status == ItemStatus.BackedUp && item.localId != null && item.isCompleteInCloud

    /** Free Up’s offer list: never Locked Folder items (Google Photos). Explicit “remove after lock” still uses [isCandidate]. */
    fun isFreeUpOffer(item: LibraryItem): Boolean = isCandidate(item) && !item.locked

    /**
     * Changed on the phone since its backup: removing it could lose that change. Android keeps no separate edit, so an
     * edit shows as a new size or a newer modification date (a minute's slack: favoriting moves the date too).
     */
    fun mayHaveChanged(item: LibraryItem, phoneSize: Long, phoneModified: Long?): Boolean {
        if (phoneSize != item.fileSize) return true
        val since = item.assetModifiedAt ?: return false
        return phoneModified != null && phoneModified > since + 60_000
    }

    fun isFreshlyVerified(item: LibraryItem, now: Long): Boolean = item.verifiedAt?.let { now - it in 0 until VERIFICATION_LIFETIME_MS } ?: false

    fun bytes(items: List<LibraryItem>): Long = items.sumOf { it.fileSize + (it.pairedVideoSize ?: 0) }
}

/** The same content backed up as more than one item (iOS `CloudDuplicateGroup`): [keep] stays, [extras] can go. */
data class CloudDuplicateGroup(val keep: LibraryItem, val extras: List<LibraryItem>) {
    val wastedBytes: Long get() = extras.sumOf { it.fileSize + (it.pairedVideoSize ?: 0) + (it.editedSize ?: 0) }

    companion object {
        /** Keeps the one linked to a photo on this phone, else the oldest upload. Newest groups first. */
        fun find(backedUp: List<LibraryItem>, onPhone: Set<String>): List<CloudDuplicateGroup> =
            backedUp.filter { it.sha256.isNotEmpty() && it.status == ItemStatus.BackedUp }
                // Include edit state and edit hash (matching iOS) so two copies with distinct edits are never merged.
                .groupBy { Triple(it.sha256, it.hasEdit == true, it.roleHashes["e"]) }.values
                .filter { it.size > 1 }
                .map { group ->
                    val sorted = group.sortedWith(
                        compareBy<LibraryItem> { if (it.localId?.let(onPhone::contains) == true) 0 else 1 }.thenBy { it.uploadedAt ?: Long.MAX_VALUE },
                    )
                    CloudDuplicateGroup(sorted.first(), sorted.drop(1))
                }
                .sortedByDescending { it.keep.createdAt ?: Long.MIN_VALUE }
    }
}
