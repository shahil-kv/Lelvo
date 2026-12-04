package app.lelvo.core.format

import java.time.Instant
import java.time.OffsetDateTime
import java.util.UUID

/** Format 2: libraries in Google Drive (CLOUD_FORMAT §10, issue #149). Swift: `DriveFormat`. Telegram libraries never use this. */
object DriveFormat {
    const val HEADER_FILE_NAME = "library.cg"

    /** The folder in My Drive that holds every library (§10.1). The user may rename or move it. */
    const val ROOT_FOLDER_NAME = "Lelvo"
    const val DEFAULT_LIBRARY_TITLE = "Lelvo Library"

    /** Lelvo's colour for its folders; Drive shows the nearest colour it has. */
    const val FOLDER_COLOR = "#4E01F1"
    const val READ_ME_NAME = "Read me - Lelvo.txt"
    const val READ_ME_TEXT =
        "This folder holds a Lelvo library. Your photos and videos in it are end-to-end encrypted, so they open only in the Lelvo app.\n\n" +
            "You can rename this folder or move it. Please don't edit, move or delete the files inside it: Lelvo needs them to show and restore your photos and videos.\n\n" +
            "Lelvo is not affiliated with or endorsed by Google.\n"

    /** Hidden tags (`appProperties`): the only thing that identifies Lelvo's folders and files (§10.1). */
    object Tag {
        const val KIND = "lelvoKind"
        const val LIBRARY_ID = "lelvoLibraryId"
        const val ROOT = "root"
        const val LIBRARY = "library"
        const val HEADER = "header"
        const val README = "readme"
    }

    private val libraryIdPattern = Regex("^[0-9a-f]{32}$")

    fun isLibraryId(id: String): Boolean = libraryIdPattern.matches(id)

    fun newLibraryId(): String = UUID.randomUUID().toString().replace("-", "").lowercase()

    /** §10.1: the library id of a folder whose tags make it a library; null for anything else, whatever its name. */
    fun libraryId(appProperties: Map<String, String>): String? {
        if (appProperties[Tag.KIND] != Tag.LIBRARY) return null
        return appProperties[Tag.LIBRARY_ID]?.takeIf(::isLibraryId)
    }

    /** Drive keeps a 16 KB `description` and refuses 25 KB (spike 3.1). */
    const val MAX_CAPTION_BYTES = 16_384

    /** Fixed per-file limit (§10.6): the same as standard Telegram, so one part sits beside the export. */
    const val PART_LIMIT = PartLayout.STANDARD_LIMIT

    private val objectName = Regex("^[0-9a-f]{32}\\.cg$")

    /** §10.2: a longer caption is a writer bug, and the object is not written. */
    fun captionFits(caption: String): Boolean = caption.toByteArray(Charsets.UTF_8).size <= MAX_CAPTION_BYTES

    /** §10.2: 32 lowercase hex characters + `.cg`. */
    fun isObjectName(name: String): Boolean = objectName.matches(name)

    fun newObjectName(): String = UUID.randomUUID().toString().replace("-", "").lowercase() + ".cg"

    /** §10.1: header lines from `library.cg`. */
    fun headerLines(data: ByteArray): List<String> =
        data.toString(Charsets.UTF_8).split('\n')
            .map { it.removeSuffix("\r").trim(' ', '\t') }
            .filter { it.isNotEmpty() }

    fun headerData(lines: List<String>): ByteArray = lines.joinToString("\n").toByteArray(Charsets.UTF_8)

    /**
     * §10.1: the header's second copy, in the library folder's hidden tags (`lelvoHeader00`, … plus `lelvoHeaderSha`).
     * A user can delete `library.cg` in Drive but can't see or edit a folder's tags, and the recovery key is no help
     * without a header. Drive allows 124 bytes for a tag's key and value together and 30 tags per app on a file.
     */
    object HeaderCopy {
        const val KEY_PREFIX = "lelvoHeader"
        const val SHA_KEY = "lelvoHeaderSha"
        const val CHUNK_BYTES = 100
        const val MAX_CHUNKS = 25

        fun key(index: Int): String = KEY_PREFIX + index.toString().padStart(2, '0')

        /** The tags holding [lines], null for every unused chunk key (Drive removes it); null when not ASCII or too long. */
        fun tags(lines: List<String>): Map<String, String?>? {
            val text = headerData(lines)
            if (text.isEmpty() || text.any { it < 0 } || text.size > CHUNK_BYTES * MAX_CHUNKS) return null
            val out = linkedMapOf<String, String?>(SHA_KEY to sha(text))
            for (i in 0 until MAX_CHUNKS) {
                val start = i * CHUNK_BYTES
                out[key(i)] = if (start < text.size) String(text, start, minOf(CHUNK_BYTES, text.size - start), Charsets.US_ASCII) else null
            }
            return out
        }

        /** The header lines in a folder's tags; empty when there is no copy or it fails its checksum. */
        fun lines(appProperties: Map<String, String>): List<String> {
            val text = StringBuilder()
            for (i in 0 until MAX_CHUNKS) text.append(appProperties[key(i)] ?: break)
            if (text.isEmpty()) return emptyList()
            val bytes = text.toString().toByteArray(Charsets.UTF_8)
            if (appProperties[SHA_KEY] != sha(bytes)) return emptyList()
            return headerLines(bytes)
        }

        private fun sha(bytes: ByteArray): String =
            java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }.take(16)
    }

    /** §10.1: the header a reader uses: `library.cg`'s lines when it has any, else the folder's copy. */
    fun chosenHeader(file: List<String>, copy: List<String>): List<String> = file.ifEmpty { copy }

    /** Where an object sits in the object order (§10.4), in place of a Telegram message id. */
    data class OrderKey(val created: Instant, val fileId: String) : Comparable<OrderKey> {
        override fun compareTo(other: OrderKey): Int {
            val byTime = created.compareTo(other.created)
            if (byTime != 0) return byTime
            // UTF-8 bytes, unsigned, as Swift compares them.
            val a = fileId.toByteArray(Charsets.UTF_8)
            val b = other.fileId.toByteArray(Charsets.UTF_8)
            for (i in 0 until minOf(a.size, b.size)) {
                val d = (a[i].toInt() and 0xff) - (b[i].toInt() and 0xff)
                if (d != 0) return d
            }
            return a.size - b.size
        }
    }

    /** RFC 3339 `createdTime` as an instant; null when it can't be read. */
    fun date(s: String): Instant? = runCatching { OffsetDateTime.parse(s).toInstant() }.getOrNull()

    /** §10.3: size and SHA-256 must both match; no checksum is no confirmation. */
    fun confirms(sentSize: Long, sentSha256: String, storedSize: Long, storedSha256: String?): Boolean =
        sentSize == storedSize && storedSha256 != null && storedSha256.equals(sentSha256, ignoreCase = true)

    /** Message ids for the indexer (§7 step 3 keeps the lowest), in object order: 1 for the first object. */
    fun orderedRanks(keys: List<OrderKey>): Map<OrderKey, Long> =
        keys.sorted().withIndex().associate { (i, k) -> k to (i + 1).toLong() }
}
