package app.lelvo.core.support

import app.lelvo.core.onboarding.StorageKind

/**
 * The words for where the library lives, so every screen says "your Google Drive library" for a Drive library and
 * "your Telegram library" for a channel (AGENTS.md style: say "your Telegram library"). Without a library yet the
 * words stay neutral. Mirrors Swift `StorageWords`.
 */
data class StorageWords(val kind: StorageKind?) {
    /** "Telegram", "Google Drive", or "your storage" before one is chosen. */
    val name: String
        get() = when (kind) {
            StorageKind.Telegram -> "Telegram"
            StorageKind.OwnCloud -> "Google Drive"
            StorageKind.LelvoCloud -> "Lelvo Cloud"
            null -> "your storage"
        }

    /** "your Telegram library", "your Google Drive library", "your library". */
    val yourLibrary: String
        get() = when (kind) {
            StorageKind.Telegram -> "your Telegram library"
            StorageKind.OwnCloud -> "your Google Drive library"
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
}
