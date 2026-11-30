package app.lelvo.data.storage

import android.content.Intent
import android.content.IntentSender
import app.lelvo.core.storage.StorageProvider
import java.io.File

/** One Drive library discovered by its hidden `appProperties` tags (§10.1). */
data class DriveLibraryChoice(
    val folderId: String,
    val libraryId: String,
    val title: String,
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
    suspend fun writeHeader(folderId: String, lines: List<String>, staging: File)
    suspend fun readHeaderLines(folderId: String): List<String>?
    suspend fun renameFolder(folderId: String, newTitle: String)
    fun provider(folderId: String, hadItems: () -> Boolean): StorageProvider
}
