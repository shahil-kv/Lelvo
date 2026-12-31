package app.lelvo.core.storage

import app.lelvo.core.format.DriveFormat
import app.lelvo.core.format.JsonFields
import app.lelvo.core.format.JsonIO
import app.lelvo.core.format.LibraryNames
import app.lelvo.core.onboarding.StorageKind
import java.security.MessageDigest

/**
 * Where a library lives: a Telegram channel or a Drive library folder (CLOUD_FORMAT §1, §10.1).
 * The app keeps one current location; everything that belongs to a library (its key, scan position, snapshots)
 * is tied to [key], so switching can never apply one library's state to another.
 */
sealed class LibraryLocation {
    abstract val kind: StorageKind
    abstract val key: String

    /** Four stable characters that distinguish two libraries with the same name (in pickers and password managers). */
    val shortId: String
        get() = when (this) {
            is Telegram -> kotlin.math.abs(chatId).toString().takeLast(4)
            is Drive -> libraryId.takeLast(4)
            is S3, is WebDAV -> MessageDigest.getInstance("SHA-256")
                .digest(key.toByteArray(Charsets.UTF_8))
                .take(2)
                .joinToString("") { "%02x".format(it) }
        }

    /** Distinct username handed to Android Autofill so saving a second library's passphrase never overwrites the first. */
    fun autofillAccount(title: String): String = autofillAccount(title, shortId)

    val telegramChatId: Long?
        get() = (this as? Telegram)?.chatId

    val driveFolderId: String?
        get() = (this as? Drive)?.folderId

    /** The same library, whatever folder id it was found at (the tag is the identity). */
    fun isSameLibrary(other: LibraryLocation): Boolean = key == other.key

    data class Telegram(val chatId: Long) : LibraryLocation() {
        override val kind: StorageKind = StorageKind.Telegram
        /** Telegram keeps the bare chat id it always used, so existing installs read their saved state unchanged. */
        override val key: String = chatId.toString()
    }

    /** [folderId] is where it is now; [libraryId] is its hidden tag, which never changes (§10.1). */
    data class Drive(val folderId: String, val libraryId: String) : LibraryLocation() {
        init {
            require(folderId.isNotBlank()) { "folderId must not be blank" }
            require(DriveFormat.isLibraryId(libraryId)) { "Not a valid Drive library id" }
        }

        override val kind: StorageKind = StorageKind.OwnCloud
        override val key: String = "drive:$libraryId"
    }

    /** S3-compatible BYO cloud bucket + optional prefix (Cloudflare R2, Backblaze B2, AWS S3, Wasabi, MinIO). */
    data class S3(val bucket: String, val prefix: String = "") : LibraryLocation() {
        init {
            require(bucket.isNotBlank()) { "bucket must not be blank" }
        }

        override val kind: StorageKind = StorageKind.S3
        override val key: String = "s3:$bucket:$prefix"
    }

    /** Personal server or NAS over WebDAV (Nextcloud, Synology, QNAP, Hetzner Storage Box, custom server). */
    data class WebDAV(val endpoint: String, val folder: String = "Lelvo") : LibraryLocation() {
        init {
            require(endpoint.isNotBlank()) { "endpoint must not be blank" }
        }

        override val kind: StorageKind = StorageKind.WebDAV
        override val key: String = "webdav:$endpoint:$folder"
    }

    fun toJson(): String = when (this) {
        is Telegram -> JsonIO.obj(
            "kind" to JsonIO.str("telegram"),
            "chatId" to JsonIO.num(chatId),
        ).toString()

        is Drive -> JsonIO.obj(
            "kind" to JsonIO.str("drive"),
            "folderId" to JsonIO.str(folderId),
            "libraryId" to JsonIO.str(libraryId),
        ).toString()

        is S3 -> JsonIO.obj(
            "kind" to JsonIO.str("s3"),
            "bucket" to JsonIO.str(bucket),
            "prefix" to JsonIO.str(prefix),
        ).toString()

        is WebDAV -> JsonIO.obj(
            "kind" to JsonIO.str("webdav"),
            "endpoint" to JsonIO.str(endpoint),
            "folder" to JsonIO.str(folder),
        ).toString()
    }

    companion object {
        fun autofillAccount(title: String, shortId: String? = null): String {
            val base = LibraryNames.plain(title).ifEmpty { LibraryNames.DEFAULT }
            return if (shortId.isNullOrEmpty()) base else "$base (#$shortId)"
        }

        /**
         * Decodes a saved JSON location. Throws [IllegalArgumentException] for an unknown kind or invalid library id:
         * a location from a newer version is never guessed or read as Telegram.
         */
        fun fromJson(text: String): LibraryLocation {
            val obj = JsonIO.parseObject(text)
                ?: throw IllegalArgumentException("Expected JSON object for LibraryLocation")
            val f = JsonFields(obj)
            return when (val kind = f.string("kind")) {
                "telegram" -> Telegram(chatId = f.long("chatId"))
                "drive" -> {
                    val libraryId = f.string("libraryId")
                    if (!DriveFormat.isLibraryId(libraryId)) {
                        throw IllegalArgumentException("Not a valid Drive library id")
                    }
                    val folderId = f.string("folderId")
                    if (folderId.isBlank()) {
                        throw IllegalArgumentException("Blank Drive folderId")
                    }
                    Drive(folderId = folderId, libraryId = libraryId)
                }
                "s3" -> {
                    val bucket = f.string("bucket")
                    if (bucket.isBlank()) throw IllegalArgumentException("Blank S3 bucket")
                    val prefix = runCatching { f.string("prefix") }.getOrDefault("")
                    S3(bucket = bucket, prefix = prefix)
                }
                "webdav" -> {
                    val endpoint = f.string("endpoint")
                    if (endpoint.isBlank()) throw IllegalArgumentException("Blank WebDAV endpoint")
                    val folder = runCatching { f.string("folder") }.getOrDefault("Lelvo")
                    WebDAV(endpoint = endpoint, folder = folder)
                }
                else -> throw IllegalArgumentException("Unknown library kind: $kind")
            }
        }
    }
}
