package app.lelvo.data

import android.content.Context
import app.lelvo.core.storage.ShareExpiry
import app.lelvo.core.storage.ShareHostKind
import app.lelvo.core.storage.ShareLink
import app.lelvo.core.storage.ShareManifest
import app.lelvo.core.storage.SharedMediaEntry
import app.lelvo.core.storage.StorageError
import app.lelvo.core.support.AppLog
import app.lelvo.data.storage.DriveBridge
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull
import java.io.File
import java.util.UUID

data class ActiveShareLink(
    val id: String,
    val title: String,
    val urlString: String,
    val manifestFileId: String,
    val blobFileIds: List<String>,
    val itemCount: Int,
    val createdAtSec: Long,
    val expiresAtSec: Long?,
    val allowDownload: Boolean,
) {
    val allRemoteFileIds: List<String> get() = listOf(manifestFileId) + blobFileIds
    fun isExpired(nowSec: Long = System.currentTimeMillis() / 1000L): Boolean =
        expiresAtSec != null && nowSec >= expiresAtSec
}

data class ShareLinkUiState(
    val activeLinks: List<ActiveShareLink> = emptyList(),
    val isWorking: Boolean = false,
    val progress: Pair<Int, Int>? = null,
    val errorMessage: String? = null,
)

/**
 * Manages zero-knowledge encrypted share links on Google Drive (Step 7, Plus) on Android.
 * Mirrors `Shared/Services/Plus/ShareLinkService.swift`:
 * - Strictly Drive/S3 only — NEVER Telegram (Telegram API terms).
 * - Generates a fresh 256-bit `shareKey` per link placed strictly in `#fragment`.
 * - One-tap revoke deletes the encrypted manifest and all shared blob files from Drive.
 */
class ShareLinkService(
    context: Context,
    private val plus: PlusStore,
    private val drive: DriveBridge,
) {
    data class ShareInput(
        val id: String,
        val name: String,
        val mime: String,
        val width: Int = 0,
        val height: Int = 0,
        val data: ByteArray,
        val previewData: ByteArray? = null,
    )

    private val storageFile = File(context.applicationContext.noBackupFilesDir, "active-share-links.json")
    private val stagingDir = File(context.applicationContext.cacheDir, "share-staging").apply { mkdirs() }

    private val _state = MutableStateFlow(ShareLinkUiState(activeLinks = loadLinks()))
    val state: StateFlow<ShareLinkUiState> = _state.asStateFlow()

    fun clearError() {
        _state.value = _state.value.copy(errorMessage = null)
    }

    /** Removes local share link records (which hold `#key` URLs) and staging files on sign-out / reset. */
    fun reset() {
        runCatching { storageFile.delete() }
        runCatching { File(storageFile.parentFile, "${storageFile.name}.tmp").delete() }
        runCatching { stagingDir.listFiles()?.forEach { it.delete() } }
        _state.value = ShareLinkUiState()
    }

    suspend fun createLink(
        title: String,
        items: List<ShareInput>,
        expiry: ShareExpiry,
        allowDownload: Boolean,
    ): ActiveShareLink? = withContext(Dispatchers.IO) {
        _state.value = _state.value.copy(errorMessage = null)
        if (!plus.isPlus.value) {
            _state.value = _state.value.copy(errorMessage = "Lelvo Plus is required to create encrypted share links.")
            return@withContext null
        }
        if (items.isEmpty()) {
            _state.value = _state.value.copy(errorMessage = "Choose at least one photo to share.")
            return@withContext null
        }
        if (items.any { it.data.isEmpty() }) {
            _state.value = _state.value.copy(errorMessage = "One of the selected files couldn't be read.")
            return@withContext null
        }
        if (items.any { it.data.size.toLong() > ShareLink.MAX_ITEM_BYTES }) {
            _state.value = _state.value.copy(
                errorMessage = "Files over 100 MB can't be shared by encrypted link yet. Share the file directly instead.",
            )
            return@withContext null
        }
        if (!drive.isAvailable) {
            _state.value = _state.value.copy(
                errorMessage = "Connect Google Drive first. Encrypted share links use Google Drive, never Telegram.",
            )
            return@withContext null
        }
        if (_state.value.isWorking) return@withContext null
        _state.value = _state.value.copy(isWorking = true, progress = 0 to items.size)

        val shareKey = ShareLink.generateKey()
        val shareId = UUID.randomUUID().toString().lowercase()
        val nowSec = System.currentTimeMillis() / 1000L
        val expiresAtSec = expiry.expiresAtSec(nowSec)
        val uploadedAllIds = mutableListOf<String>()
        val uploadedBlobIds = mutableListOf<String>()
        var succeeded = false

        try {
            val folderId = drive.ensureSharesFolder()
            val entries = ArrayList<SharedMediaEntry>(items.size)

            items.forEachIndexed { idx, item ->
                val encrypted = ShareLink.encryptBlob(item.data, shareKey, item.id)
                val tmp = File(stagingDir, "share-${UUID.randomUUID()}.lvb")
                val fileId = try {
                    tmp.writeBytes(encrypted)
                    drive.uploadPublicEncryptedFile(folderId, "${shareId}_$idx.lvb", tmp)
                } finally {
                    tmp.delete()
                }
                uploadedAllIds += fileId
                uploadedBlobIds += fileId

                var thumbFileId: String? = null
                val preview = item.previewData
                if (preview != null && preview.isNotEmpty()) {
                    val encThumb = ShareLink.encryptBlob(preview, shareKey, ShareLink.thumbItemId(item.id))
                    val thumbTmp = File(stagingDir, "share-${UUID.randomUUID()}.lvt")
                    val tid = try {
                        thumbTmp.writeBytes(encThumb)
                        drive.uploadPublicEncryptedFile(folderId, "${shareId}_${idx}_preview.lvt", thumbTmp)
                    } finally {
                        thumbTmp.delete()
                    }
                    uploadedAllIds += tid
                    uploadedBlobIds += tid
                    thumbFileId = tid
                }

                entries += SharedMediaEntry(
                    id = item.id,
                    name = item.name,
                    mime = item.mime,
                    size = item.data.size.toLong(),
                    width = item.width,
                    height = item.height,
                    objectId = fileId,
                    thumbId = thumbFileId,
                )
                _state.value = _state.value.copy(progress = (idx + 1) to items.size)
            }

            val cleanTitle = title.trim().ifEmpty { "Shared Photos" }
            val manifest = ShareManifest(
                id = shareId,
                title = cleanTitle,
                createdAt = nowSec,
                expiresAt = expiresAtSec,
                allowDownload = allowDownload,
                items = entries,
            )
            val sealedManifest = ShareLink.encryptManifest(manifest, shareKey)
            val manifestTmp = File(stagingDir, "share-${UUID.randomUUID()}.lvs")
            val manifestFileId = try {
                manifestTmp.writeBytes(sealedManifest)
                drive.uploadPublicEncryptedFile(folderId, "$shareId.lvs", manifestTmp)
            } finally {
                manifestTmp.delete()
            }
            uploadedAllIds += manifestFileId

            val url = ShareLink.buildUrl(ShareHostKind.Drive, manifestFileId, shareKey)
            val record = ActiveShareLink(
                id = shareId,
                title = cleanTitle,
                urlString = url,
                manifestFileId = manifestFileId,
                blobFileIds = uploadedBlobIds.toList(),
                itemCount = entries.size,
                createdAtSec = nowSec,
                expiresAtSec = expiresAtSec,
                allowDownload = allowDownload,
            )
            val updated = listOf(record) + _state.value.activeLinks
            saveLinks(updated)
            succeeded = true
            _state.value = _state.value.copy(activeLinks = updated, isWorking = false, progress = null)
            AppLog.info("ShareLink: created encrypted Drive link (${entries.size} items)")
            record
        } catch (e: CancellationException) {
            throw e
        } catch (e: StorageError) {
            _state.value = _state.value.copy(errorMessage = e.userMessage)
            null
        } catch (e: Exception) {
            AppLog.warn("ShareLink: create failed (${e.message})")
            _state.value = _state.value.copy(errorMessage = "Couldn't create the share link. Try again.")
            null
        } finally {
            if (!succeeded) {
                if (uploadedAllIds.isNotEmpty()) {
                    withContext(NonCancellable) {
                        runCatching { drive.deleteFiles(uploadedAllIds) }
                    }
                }
                _state.value = _state.value.copy(isWorking = false, progress = null)
            }
        }
    }

    suspend fun revoke(link: ActiveShareLink) = withContext(Dispatchers.IO) {
        if (_state.value.isWorking) return@withContext
        if (!drive.isAvailable) {
            _state.value = _state.value.copy(errorMessage = "Reconnect Google Drive to revoke this link.")
            return@withContext
        }
        _state.value = _state.value.copy(isWorking = true, errorMessage = null)
        try {
            drive.deleteFiles(link.allRemoteFileIds)
            val updated = _state.value.activeLinks.filterNot { it.id == link.id }
            saveLinks(updated)
            _state.value = _state.value.copy(activeLinks = updated, isWorking = false)
            AppLog.info("ShareLink: revoked encrypted Drive link (${link.allRemoteFileIds.size} files deleted)")
        } catch (e: CancellationException) {
            _state.value = _state.value.copy(isWorking = false)
            throw e
        } catch (e: Throwable) {
            AppLog.warn("ShareLink: revoke failed (${e.message})")
            _state.value = _state.value.copy(
                isWorking = false,
                errorMessage = "Couldn't delete all shared files from Google Drive. Check your connection and try again.",
            )
        }
    }

    private fun loadLinks(): List<ActiveShareLink> {
        if (!storageFile.isFile) return emptyList()
        val arr = runCatching { Json.parseToJsonElement(storageFile.readText(Charsets.UTF_8)) as? JsonArray }.getOrNull()
            ?: return emptyList()
        return arr.mapNotNull { elem ->
            val obj = elem as? JsonObject ?: return@mapNotNull null
            runCatching {
                ActiveShareLink(
                    id = (obj["id"] as? JsonPrimitive)?.contentOrNull ?: return@runCatching null,
                    title = (obj["title"] as? JsonPrimitive)?.contentOrNull ?: "Shared Photos",
                    urlString = (obj["urlString"] as? JsonPrimitive)?.contentOrNull ?: return@runCatching null,
                    manifestFileId = (obj["manifestFileId"] as? JsonPrimitive)?.contentOrNull ?: return@runCatching null,
                    blobFileIds = (obj["blobFileIds"] as? JsonArray)
                        ?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }.orEmpty(),
                    itemCount = (obj["itemCount"] as? JsonPrimitive)?.intOrNull ?: 0,
                    createdAtSec = (obj["createdAtSec"] as? JsonPrimitive)?.longOrNull ?: 0L,
                    expiresAtSec = (obj["expiresAtSec"] as? JsonPrimitive)?.longOrNull,
                    allowDownload = (obj["allowDownload"] as? JsonPrimitive)?.booleanOrNull ?: true,
                )
            }.getOrNull()
        }
    }

    private fun saveLinks(links: List<ActiveShareLink>) {
        val arr = JsonArray(
            links.map { l ->
                val map = LinkedHashMap<String, kotlinx.serialization.json.JsonElement>()
                map["id"] = JsonPrimitive(l.id)
                map["title"] = JsonPrimitive(l.title)
                map["urlString"] = JsonPrimitive(l.urlString)
                map["manifestFileId"] = JsonPrimitive(l.manifestFileId)
                map["blobFileIds"] = JsonArray(l.blobFileIds.map { JsonPrimitive(it) })
                map["itemCount"] = JsonPrimitive(l.itemCount)
                map["createdAtSec"] = JsonPrimitive(l.createdAtSec)
                l.expiresAtSec?.let { map["expiresAtSec"] = JsonPrimitive(it) }
                map["allowDownload"] = JsonPrimitive(l.allowDownload)
                JsonObject(map)
            },
        )
        val tmp = File(storageFile.parentFile, "${storageFile.name}.tmp")
        tmp.writeText(arr.toString(), Charsets.UTF_8)
        if (!tmp.renameTo(storageFile)) {
            tmp.copyTo(storageFile, overwrite = true)
            tmp.delete()
        }
    }
}
