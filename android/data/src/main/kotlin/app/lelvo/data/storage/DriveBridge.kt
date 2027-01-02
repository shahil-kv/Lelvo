package app.lelvo.data.storage

import android.content.Intent
import android.content.IntentSender
import app.lelvo.core.format.LibraryHeader
import app.lelvo.core.storage.StorageProvider
import java.io.File
import java.time.Instant

/** One Drive library discovered by its hidden `appProperties` tags (§10.1). */
data class DriveLibraryChoice(
    val folderId: String,
    val libraryId: String,
    val title: String,
    val createdTime: Instant? = null,
    val modifiedTime: Instant? = null,
    val cachedHeader: LibraryHeader? = null,
    val appProperties: Map<String, String> = emptyMap(),
)

sealed interface DriveSignInStep {
    data object SignedIn : DriveSignInStep
    data class NeedsConsent(val intentSender: IntentSender) : DriveSignInStep
}

/**
 * Seam between `main` data/app code and Debug-only Google Drive code (`play-services-auth`, #148).
 * Release builds supply a stub with `isAvailable == false` so zero Drive code ships until Phase 3.9 (D-004).
 */
interface DriveBridge {
    val isAvailable: Boolean
    suspend fun authorizeInteractive(): DriveSignInStep
    suspend fun handleConsentResult(data: Intent?): Boolean
    suspend fun signOutDeviceOnly()
    suspend fun libraries(): List<DriveLibraryChoice>
    suspend fun librariesInTrash(): List<DriveLibraryChoice>
    suspend fun createLibrary(title: String, staging: File): DriveLibraryChoice
    suspend fun createLibrary(title: String, staging: File, writeReadMe: Boolean): DriveLibraryChoice =
        createLibrary(title, staging)
    suspend fun writeHeader(folderId: String, lines: List<String>, staging: File)
    suspend fun writeInitialHeader(folderId: String, lines: List<String>, staging: File) =
        writeHeader(folderId, lines, staging)
    suspend fun writeReadMe(folderId: String, staging: File) {}
    suspend fun replaceHeader(folderId: String, lines: List<String>, staging: File)
    suspend fun readHeaderLines(folderId: String): List<String>?
    suspend fun readHeaderLines(folderId: String, knownAppProperties: Map<String, String>?): List<String>? =
        readHeaderLines(folderId)
    /** Puts back a deleted `library.cg` or its copy (§10.1) from the header this unlocked device holds. True if it wrote. */
    suspend fun repairHeader(folderId: String, lines: List<String>, staging: File): Boolean
    suspend fun renameFolder(folderId: String, newTitle: String)
    /**
     * Files of this library deleted, trashed or moved out since [token] (EDGE_CASES F9) and the next token; with no
     * token, starts following from now. Null when Drive no longer knows the token (a full scan catches up).
     */
    suspend fun goneSince(folderId: String, token: String?): Pair<Set<String>, String>?
    fun provider(folderId: String, hadItems: () -> Boolean): StorageProvider

    /** Ensures the dedicated `Lelvo Shares` folder exists on Drive (Step 7 encrypted share links). */
    suspend fun ensureSharesFolder(): String =
        throw UnsupportedOperationException("Google Drive sharing is not available in this build.")

    /** Uploads an encrypted share file into [folderId] and grants read-only access to the ciphertext only. */
    suspend fun uploadPublicEncryptedFile(folderId: String, name: String, file: File): String =
        throw UnsupportedOperationException("Google Drive sharing is not available in this build.")

    /** Deletes shared encrypted files on revoke (best-effort idempotent). */
    suspend fun deleteFiles(fileIds: List<String>) {}
}
