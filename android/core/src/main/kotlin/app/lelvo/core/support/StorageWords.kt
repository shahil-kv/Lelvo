package app.lelvo.core.support

import app.lelvo.core.onboarding.StorageKind

/**
 * The words for where the library lives, so every screen says "your Google Drive library" for a Drive library and
 * "your Telegram library" for a channel (AGENTS.md style: say "your Telegram library"). Without a library yet the
 * words stay neutral. Mirrors Swift `StorageWords`.
 */
data class StorageWords(val kind: StorageKind?) {
    /** "Telegram", "Google Drive", "Cloud Storage (S3)", "Personal Server", or "your storage". */
    val name: String
        get() = when (kind) {
            StorageKind.Telegram -> "Telegram"
            StorageKind.OwnCloud -> "Google Drive"
            StorageKind.S3 -> "Cloud Storage (S3)"
            StorageKind.WebDAV -> "Personal Server"
            StorageKind.LelvoCloud -> "Lelvo Cloud"
            null -> "your storage"
        }

    /** "your Telegram library", "your Google Drive library", "your S3 library", etc. */
    val yourLibrary: String
        get() = when (kind) {
            StorageKind.Telegram -> "your Telegram library"
            StorageKind.OwnCloud -> "your Google Drive library"
            StorageKind.S3 -> "your S3 library"
            StorageKind.WebDAV -> "your server library"
            StorageKind.LelvoCloud -> "your Lelvo Cloud library"
            null -> "your library"
        }

    /** At the start of a sentence ("Your Google Drive library", "Your Telegram library", "Your library"). */
    @Suppress("PropertyName")
    @get:JvmName("getYourLibraryCapitalized")
    val YourLibrary: String
        get() = yourLibrary.replaceFirstChar { it.uppercaseChar() }

    /** "the Telegram library", "the Google Drive library", or "the library". */
    val theLibrary: String
        get() = when (kind) {
            null -> "the library"
            else -> "the $name library"
        }

    /** "your Telegram", "your Google Drive", "your S3 bucket", "your server", etc. */
    val yourPlace: String
        get() = when (kind) {
            StorageKind.Telegram -> "your Telegram"
            StorageKind.OwnCloud -> "your Google Drive"
            StorageKind.S3 -> "your S3 bucket"
            StorageKind.WebDAV -> "your server"
            StorageKind.LelvoCloud -> "Lelvo Cloud"
            null -> "your storage"
        }

    /** Status line while looking for existing libraries during setup. */
    val checkingPlace: String
        get() = when (kind) {
            StorageKind.Telegram -> "Checking your Telegram channels"
            StorageKind.OwnCloud -> "Checking your Google Drive"
            StorageKind.S3 -> "Checking your S3 bucket"
            StorageKind.WebDAV -> "Checking your server"
            StorageKind.LelvoCloud -> "Checking Lelvo Cloud"
            null -> "Checking your storage"
        }

    /** Subtitle when creating the first library on this storage. */
    val createLibraryDescription: String
        get() = when (kind) {
            StorageKind.Telegram -> "Lelvo makes a private, encrypted channel in your Telegram. Only you can open what's in it."
            StorageKind.OwnCloud -> "Lelvo makes a folder named Lelvo in your Google Drive, with your library inside. Only you can open what's in it."
            StorageKind.S3 -> "Lelvo keeps your encrypted library inside your S3 bucket. Only you can open what's in it."
            StorageKind.WebDAV -> "Lelvo keeps your encrypted library inside your server folder. Only you can open what's in it."
            StorageKind.LelvoCloud -> "Lelvo creates an encrypted library in Lelvo Cloud. Only you can open what's in it."
            null -> "Lelvo creates an encrypted library in your storage. Only you can open what's in it."
        }

    /** Danger-zone footer in Settings before deleting a library. */
    fun deleteSummary(libraryName: String): String = when (kind) {
        StorageKind.OwnCloud -> "Moves “$libraryName” and every photo in it to your Google Drive trash. Photos on this phone stay."
        StorageKind.Telegram, StorageKind.S3, StorageKind.WebDAV, StorageKind.LelvoCloud, null ->
            "Deletes “$libraryName” and every photo in it from $yourLibrary. Photos on this phone stay."
    }

    /** Confirmation line after a library has been deleted. */
    fun deletedConfirmation(title: String): String = when (kind) {
        StorageKind.OwnCloud -> "“$title” is in your Google Drive trash. Your photos are still on this phone."
        StorageKind.Telegram, StorageKind.S3, StorageKind.WebDAV, StorageKind.LelvoCloud, null ->
            "“$title” is gone from $name. Your photos are still on this phone."
    }

    /** Cache row label in Settings › Storage. */
    val cachedFilesLabel: String
        get() = when (kind) {
            StorageKind.Telegram -> "Videos and Telegram files"
            StorageKind.OwnCloud, StorageKind.S3, StorageKind.WebDAV, StorageKind.LelvoCloud, null -> "Videos and cached files"
        }
}
