package app.lelvo.data.storage.drive

import app.lelvo.core.format.DriveFormat
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.AccountSummary
import app.lelvo.core.storage.LibraryHeaderRecord
import app.lelvo.core.storage.ListCursor
import app.lelvo.core.storage.ObjectInfo
import app.lelvo.core.storage.ObjectMeta
import app.lelvo.core.storage.ObjectPage
import app.lelvo.core.storage.ObjectRef
import app.lelvo.core.storage.OutgoingObject
import app.lelvo.core.storage.ProviderLimits
import app.lelvo.core.storage.StorageError
import app.lelvo.core.storage.StorageProvider
import app.lelvo.core.storage.StoredObject
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.io.File
import java.security.MessageDigest
import java.time.Duration
import java.time.Instant
import java.util.UUID

/**
 * Google Drive implementation of [StorageProvider] (Task 3.5, Debug-only until 3.9; CLOUD_FORMAT §10).
 *
 * Pinned to one library folder ([folderId]), found by its hidden `appProperties` tags (never by name, description,
 * or place: the user may rename or move it), under the `drive.file` scope (Q12). Never sees plaintext: every object
 * holds CGFE ciphertext with an opaque name (`DriveFormat.newObjectName()`) and its encrypted caption in Drive's
 * `description` field (Q9, 16,384 UTF-8 byte cap).
 *
 * Format v2 & prior-art invariants (`docs/CLOUD_FORMAT.md` §10, `docs/phase2/PRIOR_ART.md`):
 * - Library layout (§10.1): My Drive -> `Lelvo` (`lelvoKind=root`) -> one folder per library
 *   (`lelvoKind=library`, `lelvoLibraryId=<32 hex>`), both `#4E01F1`, plus `Read me - Lelvo.txt` (`lelvoKind=readme`)
 *   and `library.cg` (`lelvoKind=header`, never replaced). Lelvo never deletes, trashes, renames, or moves library
 *   folders or `Lelvo`.
 * - Trash (§10.1): before uploading (cached 60 s) and when a library that had items lists empty, checks the folder;
 *   if gone or in Drive's trash, throws [StorageError.LibraryUnavailable].
 * - Confirmation (§10.3): size AND `sha256Checksum` must match (`limits.requiresChecksum = true`). A missing
 *   checksum is NOT a confirmation: re-fetches once, else deletes the uploaded file and throws
 *   [StorageError.IntegrityMismatch].
 * - Object order (§10.4): `list()` requests `orderBy=createdTime` and skips files with a `lelvoKind` tag.
 * - Real deletes: `delete()` calls `files.delete` (`404` = idempotent success), bypassing Drive's 30-day trash.
 * - Sign-out (Q13): forgets this device's cached token only; never revokes the grant.
 * - Parallelism: capped at 2 concurrent puts via [Semaphore] until 3.8 measures more.
 */
class DriveProvider(
    private val http: DriveHttp,
    private val auth: DriveAuth,
    val folderId: String,
    private val sessionStore: UploadSessionStore = InMemoryUploadSessionStore(),
    private val hadItemsPreviously: () -> Boolean = { false },
    private val clock: () -> Instant = Instant::now,
) : StorageProvider {

    /** One library as Drive holds it. [title] is the folder's current name (the user may have renamed it). */
    data class Library(
        val folderId: String,
        val libraryId: String,
        val title: String,
    )

    override val kind: StorageKind = StorageKind.OwnCloud

    override val limits: ProviderLimits = ProviderLimits(
        parallelUploads = PARALLEL_UPLOADS,
        maxObjectSize = DriveFormat.PART_LIMIT,
        partSize = DriveFormat.PART_LIMIT,
        requiresChecksum = true,
    )

    private val uploadSlots = Semaphore(limits.parallelUploads)
    private val folderCheckLock = Mutex()
    private var folderCheckedAt: Instant? = null

    private fun requireFolder(): String {
        if (folderId.isBlank()) throw StorageError.NoLibrary
        return folderId
    }

    /**
     * Throws [StorageError.LibraryUnavailable] when the folder is gone or in Drive's trash: anything uploaded
     * there would be purged with it, so nothing may count as backed up. Cached for 60 seconds.
     */
    private suspend fun ensureFolderUsable(forceRefresh: Boolean = false) {
        val folder = requireFolder()
        folderCheckLock.withLock {
            val now = clock()
            val last = folderCheckedAt
            if (!forceRefresh && last != null && Duration.between(last, now).seconds < FOLDER_CHECK_TTL_SECONDS) {
                return
            }
            if (http.getFileMeta(folder) == null) {
                folderCheckedAt = null
                throw StorageError.LibraryUnavailable
            }
            folderCheckedAt = now
        }
    }

    override suspend fun readHeader(): LibraryHeaderRecord? {
        val folder = requireFolder()
        // By its tag first, then by name only if no file has the tag (§10.1). First in object order (§10.4) wins.
        val tagged = http.findTagged(DriveFormat.Tag.KIND, DriveFormat.Tag.HEADER, parentId = folder)
        val candidates = tagged.ifEmpty { http.findFilesByName(folder, DriveFormat.HEADER_FILE_NAME) }
        val headerFile = candidates
            .sortedBy { DriveFormat.OrderKey(it.createdTime ?: Instant.EPOCH, it.id) }
            .firstOrNull()
            ?: return null
        val size = headerFile.size ?: return null
        if (size <= 0L) return null
        val bytes = http.readRange(headerFile.id, 0L until size)
        val lines = DriveFormat.headerLines(bytes)
        return if (lines.isEmpty()) null else LibraryHeaderRecord(lines)
    }

    /**
     * Setup helper: writes `library.cg` tagged `lelvoKind=header` (§10.1). Never replaces an existing header
     * (library flags never change) and never writes into a trashed folder.
     */
    suspend fun writeHeader(lines: List<String>, tempDir: File): DriveFileMeta {
        val folder = requireFolder()
        ensureFolderUsable()
        if (readHeader() != null) throw StorageError.Refused
        val data = DriveFormat.headerData(lines)
        val expectedSha = sha256Hex(data)
        tempDir.mkdirs()
        val tmp = File(tempDir, "header-${UUID.randomUUID()}.cg")
        try {
            tmp.writeBytes(data)
            var stored = http.uploadResumable(
                folderId = folder,
                name = DriveFormat.HEADER_FILE_NAME,
                description = null,
                file = tmp,
                appProperties = mapOf(DriveFormat.Tag.KIND to DriveFormat.Tag.HEADER),
            )
            if (stored.sha256Checksum == null) {
                http.getFileMeta(stored.id)?.let { stored = it }
            }
            if (!DriveFormat.confirms(data.size.toLong(), expectedSha, stored.size ?: -1L, stored.sha256Checksum)) {
                runCatching { http.deleteFile(stored.id) }
                    .onFailure { if (it is CancellationException) throw it }
                throw StorageError.IntegrityMismatch
            }
            return stored
        } finally {
            tmp.delete()
        }
    }

    /** The folder's current name in Drive (the user may rename it there). */
    override suspend fun title(): String {
        val folder = requireFolder()
        val meta = http.getFileMeta(folder) ?: throw StorageError.LibraryUnavailable
        return meta.name
    }

    override suspend fun put(obj: OutgoingObject, progress: (Long) -> Unit): StoredObject {
        val folder = requireFolder()
        val caption = obj.meta.caption
        // §10.2: a caption longer than 16,384 UTF-8 bytes is a writer bug and never uploaded.
        if (!DriveFormat.captionFits(caption)) {
            throw StorageError.Refused
        }
        val expectedSha = obj.sha256?.lowercase() ?: sha256Hex(obj.file)
        return uploadSlots.withPermit {
            ensureFolderUsable()
            // Key names the exact bytes: a saved session is only ever resumed with the same ciphertext bytes.
            val sessionKey = "$folder:$expectedSha:${obj.size}"
            var meta = http.uploadResumable(
                folderId = folder,
                name = obj.name,
                description = caption,
                file = obj.file,
                sessionKey = sessionKey,
                sessionStore = sessionStore,
                progress = progress,
            )
            // §10.3: Drive computes sha256Checksum asynchronously in rare cases; fetch once more before rejecting.
            if (meta.sha256Checksum == null) {
                http.getFileMeta(meta.id)?.let { meta = it }
            }
            if (!DriveFormat.confirms(obj.size, expectedSha, meta.size ?: -1L, meta.sha256Checksum)) {
                runCatching { http.deleteFile(meta.id) }
                    .onFailure { if (it is CancellationException) throw it }
                throw StorageError.IntegrityMismatch
            }
            toStoredObject(meta, fallbackCaption = caption)
        }
    }

    override suspend fun list(after: ListCursor?, pageSize: Int): ObjectPage {
        val folder = requireFolder()
        val page = http.listFiles(
            folderId = folder,
            pageToken = after?.value,
            pageSize = pageSize,
        )
        // §10.2: skip trashed files, any file with a `lelvoKind` tag (header, readme), and untagged `library.cg`.
        val objects = page.files
            .asSequence()
            .filter { f ->
                !f.trashed &&
                    !f.appProperties.containsKey(DriveFormat.Tag.KIND) &&
                    f.name != DriveFormat.HEADER_FILE_NAME
            }
            .map { f -> toStoredObject(f, fallbackCaption = "") }
            .toList()

        // PRIOR_ART.md & §10.1/§10.5: an empty listing of a library that had items is never "all deleted".
        // Check if the folder was trashed/removed first (throws LibraryUnavailable), else retry as transient.
        if (after == null && page.nextPageToken == null && objects.isEmpty() && hadItemsPreviously()) {
            ensureFolderUsable(forceRefresh = true)
            throw StorageError.TransientServerError
        }

        return ObjectPage(
            objects = objects,
            next = page.nextPageToken?.let(::ListCursor),
        )
    }

    override suspend fun read(ref: ObjectRef, range: LongRange, priority: Int): ByteArray {
        requireFolder()
        if (ref.provider != StorageKind.OwnCloud || ref.id.isBlank()) throw StorageError.NotFound
        return http.readRange(ref.id, range)
    }

    override suspend fun download(ref: ObjectRef, to: File, progress: (Long) -> Unit) {
        requireFolder()
        if (ref.provider != StorageKind.OwnCloud || ref.id.isBlank()) throw StorageError.NotFound
        http.downloadFile(ref.id, to, progress)
    }

    override suspend fun exists(refs: List<ObjectRef>): Set<ObjectRef> {
        requireFolder()
        if (refs.isEmpty()) return emptySet()
        val present = LinkedHashSet<ObjectRef>(refs.size)
        for (ref in refs) {
            if (ref.provider != StorageKind.OwnCloud || ref.id.isBlank()) continue
            if (http.getFileMeta(ref.id) != null) {
                present += ref
            }
        }
        return present
    }

    override suspend fun describe(ref: ObjectRef): ObjectInfo? {
        requireFolder()
        if (ref.provider != StorageKind.OwnCloud || ref.id.isBlank()) return null
        val meta = http.getFileMeta(ref.id) ?: return null
        val size = meta.size ?: return null
        return ObjectInfo(size = size, sha256 = meta.sha256Checksum)
    }

    override suspend fun delete(refs: List<ObjectRef>) {
        requireFolder()
        for (ref in refs) {
            if (ref.provider != StorageKind.OwnCloud || ref.id.isBlank()) continue
            http.deleteFile(ref.id)
        }
    }

    override suspend fun account(): AccountSummary {
        val about = http.about()
        return AccountSummary(
            displayName = about.displayName,
            freeBytes = about.freeBytes,
        )
    }

    override suspend fun serverTime(timeoutMs: Long): Instant? {
        return try {
            if (timeoutMs > 0L) {
                withTimeoutOrNull(timeoutMs) { http.serverTime() }
            } else {
                http.serverTime()
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            null
        }
    }

    /** Forgets this device's cached token only; never revokes the grant (Q13). */
    override suspend fun signOut() {
        auth.signOut()
    }

    private fun toStoredObject(f: DriveFileMeta, fallbackCaption: String): StoredObject = StoredObject(
        ref = ObjectRef(StorageKind.OwnCloud, f.id),
        size = f.size ?: -1L,
        sha256 = f.sha256Checksum,
        date = f.createdTime ?: Instant.EPOCH,
        meta = ObjectMeta.Caption(f.description ?: fallbackCaption),
    )

    companion object {
        const val PARALLEL_UPLOADS: Int = 2
        private const val FOLDER_CHECK_TTL_SECONDS: Long = 60L

        /**
         * Every library this app made, oldest first, wherever the user moved them and whatever they are named now
         * (§10.1). Untagged folders or folders without a valid `lelvoLibraryId` are ignored.
         */
        suspend fun libraries(http: DriveHttp): List<Library> =
            http.findTagged(DriveFormat.Tag.KIND, DriveFormat.Tag.LIBRARY)
                .mapNotNull { f ->
                    val id = DriveFormat.libraryId(f.appProperties) ?: return@mapNotNull null
                    Library(folderId = f.id, libraryId = id, title = f.name)
                }

        /**
         * Libraries in Drive's trash (§10.1): nothing is lost yet, and the UI can tell the user to restore it from
         * Drive's trash. Uses the same `DriveFormat.libraryId` validation as [libraries].
         */
        suspend fun librariesInTrash(http: DriveHttp): List<Library> =
            http.findTagged(DriveFormat.Tag.KIND, DriveFormat.Tag.LIBRARY, inTrash = true)
                .mapNotNull { f ->
                    val id = DriveFormat.libraryId(f.appProperties) ?: return@mapNotNull null
                    Library(folderId = f.id, libraryId = id, title = f.name)
                }

        /**
         * Creates a new library folder inside the `Lelvo` root folder (creating `Lelvo` the first time) with
         * `#4E01F1` colour and `Read me - Lelvo.txt` (§10.1). Never modifies or deletes an existing library.
         */
        suspend fun createLibrary(
            http: DriveHttp,
            title: String = DriveFormat.DEFAULT_LIBRARY_TITLE,
            staging: File,
        ): Library {
            val trimmed = title.trim().ifEmpty { DriveFormat.DEFAULT_LIBRARY_TITLE }
            val root = http.findTagged(DriveFormat.Tag.KIND, DriveFormat.Tag.ROOT).firstOrNull()
                ?: http.createFolder(
                    name = DriveFormat.ROOT_FOLDER_NAME,
                    appProperties = mapOf(DriveFormat.Tag.KIND to DriveFormat.Tag.ROOT),
                    colorRgb = DriveFormat.FOLDER_COLOR,
                )
            val libraryId = DriveFormat.newLibraryId()
            val folder = http.createFolder(
                name = trimmed,
                parentId = root.id,
                appProperties = mapOf(
                    DriveFormat.Tag.KIND to DriveFormat.Tag.LIBRARY,
                    DriveFormat.Tag.LIBRARY_ID to libraryId,
                ),
                colorRgb = DriveFormat.FOLDER_COLOR,
            )
            // The read-me is a courtesy: a library works without it, so a failure here never stops setup.
            staging.mkdirs()
            val note = File(staging, "readme-${UUID.randomUUID()}.txt")
            try {
                note.writeText(DriveFormat.READ_ME_TEXT, Charsets.UTF_8)
                runCatching {
                    http.uploadResumable(
                        folderId = folder.id,
                        name = DriveFormat.READ_ME_NAME,
                        description = null,
                        file = note,
                        appProperties = mapOf(DriveFormat.Tag.KIND to DriveFormat.Tag.README),
                    )
                }.onFailure { if (it is CancellationException) throw it }
            } finally {
                note.delete()
            }
            return Library(folderId = folder.id, libraryId = libraryId, title = folder.name)
        }

        private fun sha256Hex(bytes: ByteArray): String {
            val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
            return digest.joinToString("") { "%02x".format(it) }
        }

        private suspend fun sha256Hex(file: File): String = withContext(Dispatchers.IO) {
            val md = MessageDigest.getInstance("SHA-256")
            file.inputStream().buffered(64 * 1024).use { input ->
                val buf = ByteArray(64 * 1024)
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    md.update(buf, 0, n)
                }
            }
            md.digest().joinToString("") { "%02x".format(it) }
        }
    }
}
