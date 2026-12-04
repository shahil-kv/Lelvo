package app.lelvo.core.index

import app.lelvo.core.crypto.FileCrypto
import app.lelvo.core.format.FieldException
import app.lelvo.core.format.JsonFields
import app.lelvo.core.format.JsonIO
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.ObjectRef
import app.lelvo.core.storage.storageKindFromWire
import app.lelvo.core.storage.wireName
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject

/** A stored object part (Telegram message or another provider's object). Never log [fileId], [uniqueId] or [objectId]. */
data class RemoteFile(
    val messageId: Long,
    val fileId: String,
    val uniqueId: String,
    val size: Long,
    val provider: StorageKind = StorageKind.Telegram,
    val objectId: String = messageId.toString(),
) {
    val ref: ObjectRef get() = ObjectRef(provider = provider, id = objectId)
}

/** Same values as the iOS `MediaKind`. */
enum class ItemKind(val code: String) {
    Photo("photo"), Video("video"), LivePhoto("livePhoto");

    companion object {
        fun of(code: String): ItemKind = entries.firstOrNull { it.code == code } ?: Photo
    }
}

/** Same values as the iOS `ItemStatus`. Only [BackedUp] counts as backed up. */
enum class ItemStatus(val code: String) {
    Queued("queued"), Uploading("uploading"), BackedUp("backedUp"), TooLarge("tooLarge"), Failed("failed"), Trashed("trashed");

    companion object {
        // An unknown status is never read as backed up: that could let a photo be deleted from the phone.
        fun of(code: String): ItemStatus = entries.firstOrNull { it.code == code } ?: Failed
    }
}

/** One photo or video in the local index, a cache of what the channel holds (iOS `MediaItem`). */
data class LibraryItem(
    val id: String,
    /** MediaStore id of the copy on this phone, when there is one. */
    val localId: String?,
    /** SHA-256 of the original; empty when the channel has no original for it. */
    val sha256: String,
    val filename: String,
    val kind: ItemKind,
    /** Epoch milliseconds. */
    val createdAt: Long?,
    val latitude: Double? = null,
    val longitude: Double? = null,
    val width: Int = 0,
    val height: Int = 0,
    val duration: Double? = null,
    /** Plaintext size of the original. */
    val fileSize: Long,
    val status: ItemStatus,
    val favorite: Boolean = false,
    /** Locked Folder (#129): hidden from Lelvo timelines on every device until unlocked. */
    val locked: Boolean = false,
    val hidden: Boolean = false,
    val uploadedAt: Long? = null,
    val verifiedAt: Long? = null,
    val albums: List<String> = emptyList(),
    /** Parts per caption role (`o`, `pv`, `t`, `d`, `sp`…), in part order. */
    val parts: Map<String, List<RemoteFile>> = emptyMap(),
    /** Expected part count per role, from the caption `p` field. */
    val expectedParts: Map<String, Int> = emptyMap(),
    val encrypted: Boolean = false,
    val mimeType: String? = null,
    val codec: String? = null,
    val hdr: Int? = null,
    val tzOffsetMinutes: Int? = null,
    /** The caption `l` field: the asset this was uploaded from, on the device that uploaded it. */
    val sourceLocalId: String? = null,
    /** The original declares an edited version (`ed`), or one is in the channel. */
    val hasEdit: Boolean = false,
    /** SHA-256 per role (the `h` caption field). */
    val roleHashes: Map<String, String> = emptyMap(),
    /** File names of the extra roles (`ad`, `ad2`, `ra`, `epv`, `md`). */
    val roleNames: Map<String, String> = emptyMap(),
    val pairedVideoName: String? = null,
    val pairedVideoSize: Long? = null,
    val editedName: String? = null,
    val editedSize: Long? = null,
    val lastError: String? = null,
    /** When it went into Recently Deleted (epoch ms): the note's Telegram date, the same on every device. */
    val trashedAt: Long? = null,
    // Job queue, local only (iOS `MediaItem` job fields).
    val attempts: Int = 0,
    /** Don't start before this time, epoch ms (FLOOD_WAIT or backoff). */
    val notBefore: Long? = null,
    /** The last failure was a passing error (network, timeout), so a later run may retry it (iOS `transientFailure`). */
    val transientFailure: Boolean = false,
    /** When a run last retried it on its own, epoch ms. */
    val autoRetriedAt: Long? = null,
    /** Queued because the user picked it (Back up, Retry): runs that aren't "Back up now" upload only these. */
    val chosen: Boolean = false,
    /** The file's `DATE_MODIFIED` (epoch ms) when it was hashed, so a retry of an unchanged file reuses the hash. */
    val assetModifiedAt: Long? = null,
    /** No screen copy will be made: not much smaller, or the photo can't be decoded. */
    val screenCopySkipped: Boolean = false,
    /** No fast version will be made: not smaller, or the video can't be converted. */
    val streamingCopySkipped: Boolean = false,
    /** Per role: where an interrupted encrypted upload stopped, so a retry sends only the missing parts. */
    val uploadResume: Map<String, FileCrypto.ResumePoint> = emptyMap(),
    /** ThumbHash (Base64) from the caption's `th`: a blurred placeholder before the thumbnail has downloaded. Lives in the
     *  extras column, so rows saved before it existed read as null and no database migration is needed. */
    val thumbHash: String? = null,
) {
    /** Roles that must be in the cloud, as iOS `requiredCaptionRoles`: the thumbnail for encrypted items, the edit when declared. */
    val requiredRoles: List<String>
        get() = buildList {
            add("o")
            if (kind == ItemKind.LivePhoto) add("pv")
            if (encrypted) add("t")
            if (hasEdit) add("e")
        }

    /** Every required role present with all of its parts (iOS `isCompleteInCloud`). */
    val isCompleteInCloud: Boolean
        get() = requiredRoles.all { role ->
            val have = parts[role]?.size ?: 0
            have > 0 && have == (expectedParts[role] ?: 1)
        }

    /** Some of its messages are in the channel. */
    val hasCloudParts: Boolean get() = parts.values.any { it.isNotEmpty() }

    /**
     * Incomplete in the channel with no photo on this phone to upload from, so a retry here can't help (iOS
     * `isStrandedInCloud`). Another device may still have the photo.
     */
    val isStrandedInCloud: Boolean
        get() = localId == null && hasCloudParts && status != ItemStatus.BackedUp && status != ItemStatus.Trashed

    /**
     * Rebuilt from the channel, with what only this phone knows taken from [local]: which photo it is and when it was
     * backed up and checked (iOS `keepingLocalState`).
     */
    fun keepingLocalState(local: LibraryItem): LibraryItem = copy(
        localId = local.localId, verifiedAt = local.verifiedAt, uploadedAt = local.uploadedAt ?: uploadedAt,
        assetModifiedAt = local.assetModifiedAt ?: assetModifiedAt, chosen = local.chosen,
        screenCopySkipped = local.screenCopySkipped, streamingCopySkipped = local.streamingCopySkipped,
        // Safe to keep: a resume is used only when the parts in the channel end exactly where it says.
        uploadResume = local.uploadResume,
        // Locked Folder is MetaLog-only (not in captions). Keep across scan merge like iOS (#129).
        locked = if (local.locked) true else locked,
        // A hash this phone made stays until a caption brings one.
        thumbHash = thumbHash ?: local.thumbHash,
    )

    /** [files] as the parts of [role], with the resume point kept only while the role is incomplete (iOS `setParts`). */
    fun withParts(role: String, files: List<RemoteFile>, expected: Int, resume: FileCrypto.ResumePoint? = null): LibraryItem {
        val points = uploadResume.toMutableMap()
        if (files.isEmpty() || files.size >= expected || resume == null) points.remove(role) else points[role] = resume
        return copy(parts = parts + (role to files), expectedParts = expectedParts + (role to expected), uploadResume = points)
    }

    /** Its photo is no longer on this phone (iOS `photoLeftDevice`). */
    fun photoLeftDevice(): LibraryItem =
        copy(localId = null, chosen = false, status = if (isCompleteInCloud) ItemStatus.BackedUp else ItemStatus.Failed)

    val allMessageIds: List<Long> get() = parts.values.flatten().map { it.messageId }.distinct().sorted()

    /** Every stored object of this item, each where it is stored (Telegram message or Drive file), for deleting and existence checks. */
    val allRefs: List<ObjectRef>
        get() = parts.values.flatten().map { it.ref }.distinct()
            .sortedWith(compareBy({ it.provider.wireName }, { it.id }))

    /** Bytes stored in the library for this item. */
    val cloudBytes: Long get() = parts.values.flatten().sumOf { it.size }
}

/** Thrown by [ItemExtras.decode] when a row references a storage provider this version doesn't recognise. */
class UnknownStorageProviderException(val wireName: String) : Exception("Unknown storage provider: $wireName")

/** Everything of an item that isn't its own column, as one JSON column in the index. Local cache only, not the format. */
object ItemExtras {
    data class Extras(
        val albums: List<String> = emptyList(),
        val parts: Map<String, List<RemoteFile>> = emptyMap(),
        val expectedParts: Map<String, Int> = emptyMap(),
        val encrypted: Boolean = false,
        val mimeType: String? = null,
        val codec: String? = null,
        val hdr: Int? = null,
        val tzOffsetMinutes: Int? = null,
        val sourceLocalId: String? = null,
        val hasEdit: Boolean = false,
        val roleHashes: Map<String, String> = emptyMap(),
        val roleNames: Map<String, String> = emptyMap(),
        val pairedVideoName: String? = null,
        val pairedVideoSize: Long? = null,
        val editedName: String? = null,
        val editedSize: Long? = null,
        val lastError: String? = null,
        val trashedAt: Long? = null,
        val attempts: Int = 0,
        val notBefore: Long? = null,
        val transientFailure: Boolean = false,
        val autoRetriedAt: Long? = null,
        val chosen: Boolean = false,
        val assetModifiedAt: Long? = null,
        val screenCopySkipped: Boolean = false,
        val streamingCopySkipped: Boolean = false,
        val uploadResume: Map<String, FileCrypto.ResumePoint> = emptyMap(),
        val thumbHash: String? = null,
    )

    private fun strings(map: Map<String, String>): JsonElement? = map.takeIf { it.isNotEmpty() }?.let { m -> JsonObject(m.mapValues { JsonIO.str(it.value)!! }) }

    fun encode(item: LibraryItem): String = JsonIO.obj(
        "a" to JsonIO.strings(item.albums.takeIf { it.isNotEmpty() }),
        "am" to JsonIO.num(item.assetModifiedAt),
        "at" to JsonIO.num(item.attempts.takeIf { it > 0 }),
        "ch" to JsonIO.num(if (item.chosen) 1 else null),
        "nb" to JsonIO.num(item.notBefore),
        "tf" to JsonIO.num(if (item.transientFailure) 1 else null),
        "ar" to JsonIO.num(item.autoRetriedAt),
        "res" to item.uploadResume.takeIf { it.isNotEmpty() }?.let { m -> JsonObject(m.mapValues { encodeResume(it.value) }) },
        "scs" to JsonIO.num(if (item.screenCopySkipped) 1 else null),
        "sps" to JsonIO.num(if (item.streamingCopySkipped) 1 else null),
        "c" to JsonIO.str(item.codec),
        "e" to JsonObject(item.expectedParts.mapValues { JsonIO.num(it.value)!! }),
        "ed" to JsonIO.num(if (item.hasEdit) 1 else null),
        "en" to JsonIO.str(item.editedName),
        "enc" to JsonIO.num(if (item.encrypted) 1 else null),
        "err" to JsonIO.str(item.lastError),
        "es" to JsonIO.num(item.editedSize),
        "hdr" to JsonIO.num(item.hdr),
        "l" to JsonIO.str(item.sourceLocalId),
        "m" to JsonIO.str(item.mimeType),
        "p" to JsonObject(
            item.parts.mapValues { (_, files) ->
                JsonArray(
                    files.map {
                        val isDefaultTelegram = it.provider == StorageKind.Telegram && it.objectId == it.messageId.toString()
                        JsonIO.obj(
                            "f" to JsonIO.str(it.fileId),
                            "m" to JsonIO.num(it.messageId),
                            "oid" to if (isDefaultTelegram) null else JsonIO.str(it.objectId),
                            "pr" to if (isDefaultTelegram) null else JsonIO.str(it.provider.wireName),
                            "s" to JsonIO.num(it.size),
                            "u" to JsonIO.str(it.uniqueId),
                        )
                    },
                )
            },
        ),
        "pn" to JsonIO.str(item.pairedVideoName),
        "ps" to JsonIO.num(item.pairedVideoSize),
        "rh" to strings(item.roleHashes),
        "rn" to strings(item.roleNames),
        "ta" to JsonIO.num(item.trashedAt),
        "th" to JsonIO.str(item.thumbHash),
        "tz" to JsonIO.num(item.tzOffsetMinutes),
    ).toString()

    /** A row that can't be read gives no parts: the item then looks incomplete and a scan fills it in again. */
    fun decode(text: String): Extras = try {
        val f = JsonFields(JsonIO.parseObject(text) ?: throw FieldException("extras"))
        val parts = (f.objOrNull("p") ?: JsonObject(emptyMap())).mapValues { (role, files) ->
            (files as? JsonArray ?: throw FieldException(role)).map {
                val r = JsonFields(it as? JsonObject ?: throw FieldException(role))
                val m = r.longOrNull("m") ?: 0L
                val prRaw = r.stringOrNull("pr")
                // Missing "pr" is a legacy v5 Telegram row; an unknown provider name skips the whole row (never read as Telegram).
                val provider = if (prRaw == null) StorageKind.Telegram else storageKindFromWire(prRaw)
                    ?: throw UnknownStorageProviderException(prRaw)
                val objectId = r.stringOrNull("oid") ?: m.toString()
                RemoteFile(
                    messageId = m,
                    fileId = r.stringOrNull("f") ?: "",
                    uniqueId = r.stringOrNull("u") ?: "",
                    size = r.long("s"),
                    provider = provider,
                    objectId = objectId,
                )
            }
        }
        fun ints(key: String) = f.objOrNull(key)?.let { o -> JsonFields(o).let { of -> o.keys.associateWith { of.int(it) } } } ?: emptyMap()
        fun texts(key: String) = f.objOrNull(key)?.let { o -> JsonFields(o).let { of -> o.keys.associateWith { of.string(it) } } } ?: emptyMap()
        Extras(
            albums = f.stringsOrNull("a") ?: emptyList(), parts = parts, expectedParts = ints("e"),
            encrypted = f.intOrNull("enc") == 1, mimeType = f.stringOrNull("m"), codec = f.stringOrNull("c"), hdr = f.intOrNull("hdr"),
            tzOffsetMinutes = f.intOrNull("tz"), sourceLocalId = f.stringOrNull("l"), hasEdit = f.intOrNull("ed") == 1,
            roleHashes = texts("rh"), roleNames = texts("rn"), pairedVideoName = f.stringOrNull("pn"), pairedVideoSize = f.longOrNull("ps"),
            editedName = f.stringOrNull("en"), editedSize = f.longOrNull("es"), lastError = f.stringOrNull("err"),
            trashedAt = f.longOrNull("ta"),
            attempts = f.intOrNull("at") ?: 0, notBefore = f.longOrNull("nb"),
            transientFailure = f.intOrNull("tf") == 1, autoRetriedAt = f.longOrNull("ar"), chosen = f.intOrNull("ch") == 1,
            assetModifiedAt = f.longOrNull("am"), screenCopySkipped = f.intOrNull("scs") == 1,
            streamingCopySkipped = f.intOrNull("sps") == 1,
            uploadResume = f.objOrNull("res")?.mapNotNull { (role, v) -> decodeResume(v)?.let { role to it } }?.toMap() ?: emptyMap(),
            thumbHash = f.stringOrNull("th"),
        )
    } catch (_: FieldException) {
        Extras()
    }

    /** [item] with the fields that live in the extras column taken from [e]. */
    fun apply(item: LibraryItem, e: Extras): LibraryItem = item.copy(
        albums = e.albums, parts = e.parts, expectedParts = e.expectedParts, encrypted = e.encrypted, mimeType = e.mimeType,
        codec = e.codec, hdr = e.hdr, tzOffsetMinutes = e.tzOffsetMinutes, sourceLocalId = e.sourceLocalId, hasEdit = e.hasEdit,
        roleHashes = e.roleHashes, roleNames = e.roleNames, pairedVideoName = e.pairedVideoName, pairedVideoSize = e.pairedVideoSize,
        editedName = e.editedName, editedSize = e.editedSize, lastError = e.lastError, trashedAt = e.trashedAt,
        attempts = e.attempts, notBefore = e.notBefore,
        transientFailure = e.transientFailure, autoRetriedAt = e.autoRetriedAt, chosen = e.chosen, assetModifiedAt = e.assetModifiedAt,
        screenCopySkipped = e.screenCopySkipped, streamingCopySkipped = e.streamingCopySkipped, uploadResume = e.uploadResume,
        thumbHash = e.thumbHash,
    )

    private fun hexOf(b: ByteArray) = b.joinToString("") { "%02x".format(it) }
    private fun bytesOf(h: String) = ByteArray(h.length / 2) { h.substring(it * 2, it * 2 + 2).toInt(16).toByte() }

    private fun encodeResume(p: FileCrypto.ResumePoint): JsonElement = JsonIO.obj(
        "c" to JsonIO.num(p.chunkSize), "h" to JsonIO.str(p.plaintextHash), "n" to JsonIO.str(p.nonce?.let(::hexOf)),
        "o" to JsonIO.num(p.cipherOffset), "s" to JsonIO.str(hexOf(p.fileSalt)),
    )

    /** An unreadable point is dropped: the upload of that role then starts over, which is always safe. */
    private fun decodeResume(e: JsonElement): FileCrypto.ResumePoint? = try {
        val f = JsonFields(e as? JsonObject ?: return null)
        FileCrypto.ResumePoint(f.long("o"), f.int("c"), bytesOf(f.string("s")), f.stringOrNull("n")?.let(::bytesOf), f.string("h"))
    } catch (_: Exception) {
        null
    }
}
