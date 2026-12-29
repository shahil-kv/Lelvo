package app.lelvo.data.storage

import android.content.Context
import android.content.Intent
import app.lelvo.core.storage.StorageProvider
import app.lelvo.data.SecretStore
import app.lelvo.data.storage.drive.DriveAuth
import app.lelvo.data.storage.drive.DriveAuthStep
import app.lelvo.data.storage.drive.DriveHttp
import app.lelvo.data.storage.drive.DriveProvider
import app.lelvo.data.storage.drive.PlayServicesDriveAuth
import app.lelvo.data.storage.drive.UploadSessionStore
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import java.io.File

/**
 * Encrypted resumable upload session store backed by [SecretStore] so Drive `upload_id=` session URIs survive
 * process death without sitting in plaintext on disk. Migrates and deletes any legacy plaintext file on first read.
 */
internal class EncryptedUploadSessionStore(
    private val secrets: SecretStore,
    private val legacyFile: File,
) : UploadSessionStore {
    private val lock = Any()

    override fun load(key: String): String? = synchronized(lock) { readMap()[key] }

    override fun save(key: String, sessionUri: String) {
        synchronized(lock) {
            val map = readMap().toMutableMap()
            map[key] = sessionUri
            writeMap(map)
        }
    }

    override fun clear(key: String) {
        synchronized(lock) {
            val map = readMap().toMutableMap()
            if (map.remove(key) != null) writeMap(map)
        }
    }

    private fun readMap(): Map<String, String> {
        when (val stored = secrets.read(SECRET_NAME)) {
            is SecretStore.Read.Found -> return parseMap(stored.value.toString(Charsets.UTF_8))
            SecretStore.Read.Failed -> return emptyMap()
            SecretStore.Read.Missing -> Unit
        }
        if (!legacyFile.isFile) return emptyMap()
        val legacy = runCatching { parseMap(legacyFile.readText(Charsets.UTF_8)) }.getOrDefault(emptyMap())
        if (legacy.isNotEmpty()) {
            runCatching { writeMap(legacy) }
        }
        legacyFile.delete()
        File(legacyFile.parentFile, "${legacyFile.name}.tmp").delete()
        return legacy
    }

    private fun parseMap(raw: String): Map<String, String> {
        val obj = runCatching { Json.parseToJsonElement(raw) as? JsonObject }.getOrNull() ?: return emptyMap()
        return obj.entries.mapNotNull { (k, v) -> (v as? JsonPrimitive)?.contentOrNull?.let { k to it } }.toMap()
    }

    private fun writeMap(map: Map<String, String>) {
        if (map.isEmpty()) {
            secrets.delete(SECRET_NAME)
        } else {
            val json = JsonObject(map.mapValues { JsonPrimitive(it.value) }).toString()
            secrets.write(SECRET_NAME, json.toByteArray(Charsets.UTF_8))
        }
        if (legacyFile.exists()) legacyFile.delete()
    }

    internal companion object {
        const val SECRET_NAME = "drive-upload-sessions"
    }
}

object DriveBridgeFactory {
    fun create(context: Context, sessionDir: File, secrets: SecretStore = SecretStore(context)): DriveBridge = DebugDriveBridge(
        auth = PlayServicesDriveAuth(context.applicationContext),
        sessionStore = EncryptedUploadSessionStore(secrets, File(sessionDir, "drive-upload-sessions.json")),
    )
}

internal class DebugDriveBridge(
    private val auth: DriveAuth,
    private val sessionStore: UploadSessionStore,
    private val http: DriveHttp = DriveHttp(auth),
) : DriveBridge {
    override val isAvailable: Boolean = true

    override suspend fun authorizeInteractive(): DriveSignInStep = when (val step = auth.authorizeInteractive()) {
        DriveAuthStep.SignedIn -> DriveSignInStep.SignedIn
        is DriveAuthStep.NeedsConsent -> DriveSignInStep.NeedsConsent(step.intentSender)
    }

    override suspend fun handleConsentResult(data: Intent?): Boolean = auth.handleConsentResult(data)

    override suspend fun signOutDeviceOnly() = auth.signOut()

    override suspend fun libraries(): List<DriveLibraryChoice> =
        DriveProvider.libraries(http).map { DriveLibraryChoice(it.folderId, it.libraryId, it.title) }

    override suspend fun librariesInTrash(): List<DriveLibraryChoice> =
        DriveProvider.librariesInTrash(http).map { DriveLibraryChoice(it.folderId, it.libraryId, it.title) }

    override suspend fun createLibrary(title: String, staging: File): DriveLibraryChoice {
        val lib = DriveProvider.createLibrary(http, title, staging)
        return DriveLibraryChoice(lib.folderId, lib.libraryId, lib.title)
    }

    override suspend fun writeHeader(folderId: String, lines: List<String>, staging: File) {
        DriveProvider(http = http, auth = auth, folderId = folderId, sessionStore = sessionStore)
            .writeHeader(lines, staging)
    }

    override suspend fun replaceHeader(folderId: String, lines: List<String>, staging: File) {
        DriveProvider(http = http, auth = auth, folderId = folderId, sessionStore = sessionStore)
            .replaceHeader(lines, staging)
    }

    override suspend fun readHeaderLines(folderId: String): List<String>? =
        DriveProvider(http = http, auth = auth, folderId = folderId, sessionStore = sessionStore)
            .readHeader()?.lines

    override suspend fun repairHeader(folderId: String, lines: List<String>, staging: File): Boolean {
        val done = DriveProvider(http = http, auth = auth, folderId = folderId, sessionStore = sessionStore)
            .repairHeader(lines, staging)
        return done.file || done.copy
    }

    override suspend fun goneSince(folderId: String, token: String?): Pair<Set<String>, String>? =
        DriveProvider(http = http, auth = auth, folderId = folderId, sessionStore = sessionStore).goneSince(token)

    override suspend fun renameFolder(folderId: String, newTitle: String) {
        http.renameFile(folderId, newTitle)
    }

    override fun provider(folderId: String, hadItems: () -> Boolean): StorageProvider =
        DriveProvider(
            http = http,
            auth = auth,
            folderId = folderId,
            sessionStore = sessionStore,
            hadItemsPreviously = hadItems,
        )
}
