package app.lelvo.data.storage

import android.content.Context
import android.content.Intent
import app.lelvo.core.storage.StorageError
import app.lelvo.core.storage.StorageProvider
import java.io.File

/** Release builds ship with Drive disabled until Phase 3.9 (D-004). */
object DriveBridgeFactory {
    fun create(@Suppress("UNUSED_PARAMETER") context: Context, @Suppress("UNUSED_PARAMETER") sessionDir: File): DriveBridge =
        ReleaseDriveBridge
}

private object ReleaseDriveBridge : DriveBridge {
    override val isAvailable: Boolean = false
    override suspend fun authorizeInteractive(): DriveSignInStep = throw StorageError.Refused
    override suspend fun handleConsentResult(data: Intent?): Boolean = false
    override suspend fun signOutDeviceOnly() {}
    override suspend fun libraries(): List<DriveLibraryChoice> = emptyList()
    override suspend fun librariesInTrash(): List<DriveLibraryChoice> = emptyList()
    override suspend fun createLibrary(title: String, staging: File): DriveLibraryChoice = throw StorageError.Refused
    override suspend fun writeHeader(folderId: String, lines: List<String>, staging: File) = throw StorageError.Refused
    override suspend fun replaceHeader(folderId: String, lines: List<String>, staging: File) = throw StorageError.Refused
    override suspend fun repairHeader(folderId: String, lines: List<String>, staging: File): Boolean = false
    override suspend fun goneSince(folderId: String, token: String?): Pair<Set<String>, String>? = null
    override suspend fun readHeaderLines(folderId: String): List<String>? = null
    override suspend fun renameFolder(folderId: String, newTitle: String) = throw StorageError.Refused
    override fun provider(folderId: String, hadItems: () -> Boolean): StorageProvider = throw StorageError.Refused
}
