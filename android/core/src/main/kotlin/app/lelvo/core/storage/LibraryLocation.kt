package app.lelvo.core.storage

import app.lelvo.core.format.DriveFormat
import app.lelvo.core.format.JsonFields
import app.lelvo.core.format.JsonIO
import app.lelvo.core.onboarding.StorageKind

/**
 * Where a library lives: a Telegram channel or a Drive library folder (CLOUD_FORMAT §1, §10.1).
 * The app keeps one current location; everything that belongs to a library (its key, scan position, snapshots)
 * is tied to [key], so switching can never apply one library's state to another.
 */
sealed class LibraryLocation {
    abstract val kind: StorageKind
    abstract val key: String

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
    }

    companion object {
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
                else -> throw IllegalArgumentException("Unknown library kind: $kind")
            }
        }
    }
}
