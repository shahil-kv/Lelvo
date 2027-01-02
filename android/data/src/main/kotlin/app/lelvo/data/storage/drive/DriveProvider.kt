package app.lelvo.data.storage.drive

import app.lelvo.core.format.DriveFormat
import app.lelvo.core.format.HeaderResult
import app.lelvo.core.format.LibraryHeader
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
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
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
 *   checksum is NOT a confirmation: asks again for about 7 s ([CHECKSUM_WAITS_MS]), else deletes the uploaded file and
 *   throws [StorageError.IntegrityMismatch].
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
    /** Files this app deleted, shared by every provider of this app run (one is made per use). */
    private val ownDeletes: MutableSet<String> = SHARED_OWN_DELETES,
) : StorageProvider {

    /** One library as Drive holds it. [title] is the folder's current name (the user may have renamed it). */
    data class Library(
        val folderId: String,
        val libraryId: String,
        val title: String,
        val createdTime: Instant? = null,
        val modifiedTime: Instant? = null,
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

    override suspend fun readHeader(): LibraryHeaderRecord? = readHeader(knownAppProperties = null)

    suspend fun readHeader(knownAppProperties: Map<String, String>?): LibraryHeaderRecord? {
        val file = headerFileLines()
        // `library.cg` wins; the folder's copy is read only when the file is gone (§10.1).
        val copy = if (file.isEmpty()) {
            val props = knownAppProperties ?: http.getFileMeta(requireFolder())?.appProperties.orEmpty()
            DriveFormat.HeaderCopy.lines(props)
        } else {
            emptyList()
        }
        val lines = DriveFormat.chosenHeader(file, copy)
        return if (lines.isEmpty()) null else LibraryHeaderRecord(lines)
    }

    /** `library.cg`'s lines; empty when there is no such file (deleted or in Drive's trash). */
    private suspend fun headerFileLines(): List<String> {
        val folder = requireFolder()
        // Single request matching either the hidden header tag or the legacy filename (§10.1). Tagged files win.
        val all = http.findHeaderFiles(folder, DriveFormat.HEADER_FILE_NAME, DriveFormat.Tag.KIND, DriveFormat.Tag.HEADER)
        val tagged = all.filter { it.appProperties[DriveFormat.Tag.KIND] == DriveFormat.Tag.HEADER }
        val candidates = tagged.ifEmpty { all }
        val headerFile = candidates
            .sortedBy { DriveFormat.OrderKey(it.createdTime ?: Instant.EPOCH, it.id) }
            .firstOrNull()
            ?: return emptyList()
        val size = headerFile.size ?: return emptyList()
        if (size <= 0L) return emptyList()
        return DriveFormat.headerLines(http.readRange(headerFile.id, 0L until size))
    }

    /**
     * Setup helper: writes `library.cg` tagged `lelvoKind=header` and its copy in the folder's tags (§10.1). Never
     * replaces an existing header (library flags never change) and never writes into a trashed folder.
     */
    suspend fun writeHeader(lines: List<String>, tempDir: File): DriveFileMeta {
        ensureFolderUsable()
        if (readHeader() != null) throw StorageError.Refused
        val stored = uploadHeaderFile(lines, tempDir)
        // The copy is the spare: if this fails, [repairHeader] adds it the next time the library is opened.
        DriveFormat.HeaderCopy.tags(lines)?.let { tags ->
            runCatching { http.setAppProperties(requireFolder(), tags) }.onFailure { if (it is CancellationException) throw it }
        }
        return stored
    }

    /**
     * Fast setup helper for a freshly created folder: skips `ensureFolderUsable()` and `readHeader()` and writes
     * `library.cg` and the folder's `appProperties` header copy concurrently.
     */
    suspend fun writeInitialHeader(lines: List<String>, tempDir: File): DriveFileMeta = coroutineScope {
        val folder = requireFolder()
        folderCheckedAt = Instant.now()
        val copyJob = async {
            DriveFormat.HeaderCopy.tags(lines)?.let { tags ->
                runCatching { http.setAppProperties(folder, tags) }.onFailure { if (it is CancellationException) throw it }
            }
        }
        val stored = uploadHeaderFile(lines, tempDir)
        copyJob.await()
        stored
    }

    /**
     * Replaces an existing library header (Change Passphrase / New Recovery Key): uploads the new `library.cg` first
     * so the folder is never left without a header, updates the `appProperties` copy, then deletes the old file(s).
     */
    suspend fun replaceHeader(lines: List<String>, tempDir: File): DriveFileMeta {
        ensureFolderUsable()
        val folder = requireFolder()
        val tagged = http.findTagged(DriveFormat.Tag.KIND, DriveFormat.Tag.HEADER, parentId = folder)
        val existing = tagged.ifEmpty { http.findFilesByName(folder, DriveFormat.HEADER_FILE_NAME) }
        val oldIds = existing.map { it.id }
        val stored = uploadHeaderFile(lines, tempDir)
        DriveFormat.HeaderCopy.tags(lines)?.let { tags ->
            runCatching { http.setAppProperties(folder, tags) }.onFailure { if (it is CancellationException) throw it }
        }
        for (id in oldIds) http.deleteFile(id)
        return stored
    }

    /** What [repairHeader] put back. */
    data class HeaderRepair(val file: Boolean, val copy: Boolean)

    /**
     * Puts back whichever header copy is missing (§10.1): `library.cg` deleted or trashed in Drive, or a folder made
     * before the copy existed. [lines] is the header this device unlocked the library with. Never replaces a
     * `library.cg` that is there, and never writes a header that differs from the one Drive still holds.
     */
    suspend fun repairHeader(lines: List<String>, tempDir: File): HeaderRepair {
        if (lines.isEmpty()) return HeaderRepair(file = false, copy = false)
        ensureFolderUsable()
        val folder = http.getFileMeta(requireFolder()) ?: throw StorageError.LibraryUnavailable
        val copy = DriveFormat.HeaderCopy.lines(folder.appProperties)
        var file = headerFileLines()
        var wroteFile = false
        if (file.isEmpty()) {
            // A device holding another header keeps out; with the same header, the copy's own text goes back (a
            // format 2 header's decoy line differs on every write).
            if (copy.isNotEmpty() && !sameHeader(copy, lines)) return HeaderRepair(file = false, copy = false)
            file = copy.ifEmpty { lines }
            uploadHeaderFile(file, tempDir)
            wroteFile = true
        }
        var wroteCopy = false
        if (copy != file) {
            DriveFormat.HeaderCopy.tags(file)?.let { tags ->
                http.setAppProperties(folder.id, tags)
                wroteCopy = true
            }
        }
        return HeaderRepair(wroteFile, wroteCopy)
    }

    private suspend fun uploadHeaderFile(lines: List<String>, tempDir: File): DriveFileMeta {
        val folder = requireFolder()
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
            stored = withChecksum(stored, data.size.toLong())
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
            meta = withChecksum(meta, obj.size)
            if (!DriveFormat.confirms(obj.size, expectedSha, meta.size ?: -1L, meta.sha256Checksum)) {
                runCatching { http.deleteFile(meta.id) }
                    .onFailure { if (it is CancellationException) throw it }
                throw StorageError.IntegrityMismatch
            }
            toStoredObject(meta, fallbackCaption = caption)
        }
    }

    /**
     * §10.3: Drive works the checksum out after the upload; the answer, and the first reads after it, can come without
     * it. Asks again a few times (about 7 s) before the caller calls it wrong, since deleting a good upload means sending
     * it all again (rclone: SHA-256 missing on some files). A wrong size needs no waiting. Same as iOS `withChecksum`.
     */
    private suspend fun withChecksum(file: DriveFileMeta, size: Long): DriveFileMeta {
        var current = file
        for (waitMs in CHECKSUM_WAITS_MS) {
            if (current.sha256Checksum != null || current.size != size) break
            if (waitMs > 0) http.pause(waitMs)
            http.getFileMeta(current.id)?.let { current = it }
        }
        return current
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

    /**
     * Objects created after [createdAfter], for quick delta scans (foreground catch-up and polling). Never used to
     * decide that something is gone: only a full [list] may.
     */
    override suspend fun listCreatedAfter(
        createdAfter: Instant,
        after: ListCursor?,
        pageSize: Int,
    ): ObjectPage {
        val folder = requireFolder()
        val page = http.listFiles(
            folderId = folder,
            pageToken = after?.value,
            pageSize = pageSize,
            createdAfter = createdAfter,
        )
        val objects = page.files
            .asSequence()
            .filter { f ->
                !f.trashed &&
                    !f.appProperties.containsKey(DriveFormat.Tag.KIND) &&
                    f.name != DriveFormat.HEADER_FILE_NAME
            }
            .map { f -> toStoredObject(f, fallbackCaption = "") }
            .toList()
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
        val mine = refs.filter { it.provider == StorageKind.OwnCloud && it.id.isNotBlank() }
        if (mine.size >= LIST_INSTEAD_FROM) return describeAll(mine).keys
        val present = LinkedHashSet<ObjectRef>(refs.size)
        for (ref in refs) {
            if (ref.provider != StorageKind.OwnCloud || ref.id.isBlank()) continue
            if (http.getFileMeta(ref.id) != null) {
                present += ref
            }
        }
        return present
    }

    override suspend fun describeAll(refs: List<ObjectRef>): Map<ObjectRef, ObjectInfo> {
        val folder = requireFolder()
        val mine = refs.filter { it.provider == StorageKind.OwnCloud && it.id.isNotBlank() }.toSet()
        val out = LinkedHashMap<ObjectRef, ObjectInfo>()
        if (mine.size < LIST_INSTEAD_FROM) {
            for (ref in mine) describe(ref)?.let { out[ref] = it }
            return out
        }
        // A file that isn't in the folder counts as gone, even if the user moved it elsewhere in Drive (owner,
        // 2026-11-30: single files moved out are the user's care). That only ever keeps a phone copy.
        val listed = http.sizes(folder)
        for (ref in mine) {
            val (size, sha) = listed[ref.id] ?: continue
            if (size != null) out[ref] = ObjectInfo(size = size, sha256 = sha)
        }
        return out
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
            ownDeletes += ref.id
            http.deleteFile(ref.id)
        }
    }

    /**
     * Files of this library deleted, trashed or moved out of its folder since [token] by anyone but this app run (the
     * Drive website, another device), from Drive's change list: one call when nothing changed, never a listing of the
     * library (EDGE_CASES F9). With no [token], starts following from now. Null when Drive no longer knows the token:
     * the caller then needs a full scan to catch up.
     */
    suspend fun goneSince(token: String?): Pair<Set<String>, String>? {
        val folder = requireFolder()
        if (token == null) return emptySet<String>() to http.startPageToken()
        val (changes, next) = try {
            http.changes(token)
        } catch (_: StorageError.NotFound) {
            return null
        } catch (_: StorageError.Refused) {
            return null
        }
        // Only the last change of a file counts (trashed, then restored, is there).
        val last = LinkedHashMap<String, DriveHttp.Change>()
        for (c in changes) last[c.fileId] = c
        val gone = last.values
            .filter { c -> c.removed || c.trashed || (c.parents.isNotEmpty() && folder !in c.parents) }
            .map { it.fileId }.toMutableSet()
        synchronized(ownDeletes) {
            val mine = gone.filter { it in ownDeletes }.toSet()
            ownDeletes.removeAll(mine)
            gone.removeAll(mine)
        }
        return gone to next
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

    /**
     * To Drive's trash, not a real delete (Q14): a mistake can still be undone from drive.google.com for 30 days.
     * A folder that is already gone or already in the trash counts as removed (iOS `DriveProvider.removeLibrary`).
     */
    override suspend fun removeLibrary() {
        if (http.getFileMeta(folderId) == null) return
        try { http.setTrashed(folderId, true) } catch (_: StorageError.NotFound) {}
    }

    private fun toStoredObject(f: DriveFileMeta, fallbackCaption: String): StoredObject = StoredObject(
        ref = ObjectRef(StorageKind.OwnCloud, f.id),
        size = f.size ?: -1L,
        sha256 = f.sha256Checksum,
        date = f.createdTime ?: Instant.EPOCH,
        meta = ObjectMeta.Caption(f.description ?: fallbackCaption),
    )

    companion object {
        val SHARED_OWN_DELETES: MutableSet<String> = java.util.Collections.synchronizedSet(HashSet())

        /** From this many refs, one folder listing (1,000 files a call) beats a call per file (EDGE_CASES F8). */
        const val LIST_INSTEAD_FROM = 50

        /** Waits between asks for a checksum Drive hasn't worked out yet (0 = at once). Same as iOS. */
        internal val CHECKSUM_WAITS_MS = longArrayOf(0, 1_000, 2_000, 4_000)

        /** Parallel uploads for Google Drive (stays well under Google's ~10 req/s limit; Telegram stays at 2). */
        const val PARALLEL_UPLOADS: Int = 4
        private const val FOLDER_CHECK_TTL_SECONDS: Long = 60L

        /** One discovered library folder plus its inline verified encrypted header (if present in `appProperties`). */
        data class LibraryDiscovery(
            val library: Library,
            val header: LibraryHeader?,
            val appProperties: Map<String, String>,
        )

        /**
         * Every library this app made, oldest first, wherever the user moved them and whatever they are named now
         * (§10.1). Untagged folders or folders without a valid `lelvoLibraryId` are ignored.
         */
        suspend fun libraries(http: DriveHttp): List<Library> =
            librariesWithDiscoveryInfo(http).map { it.library }

        /**
         * Same as [libraries], plus each folder's parsed encrypted `LibraryHeader` from `appProperties` (allowing
         * discovery and opening modern libraries to skip per-folder `library.cg` requests).
         */
        suspend fun librariesWithDiscoveryInfo(http: DriveHttp): List<LibraryDiscovery> =
            http.findTagged(DriveFormat.Tag.KIND, DriveFormat.Tag.LIBRARY)
                .mapNotNull { f ->
                    val id = DriveFormat.libraryId(f.appProperties) ?: return@mapNotNull null
                    val copyLines = DriveFormat.HeaderCopy.lines(f.appProperties)
                    val parsed = if (copyLines.isNotEmpty()) {
                        (LibraryHeader.parse(copyLines.joinToString("\n")) as? HeaderResult.Found)
                            ?.header
                            ?.takeIf { it.encrypted }
                    } else {
                        null
                    }
                    LibraryDiscovery(
                        library = Library(folderId = f.id, libraryId = id, title = f.name, createdTime = f.createdTime, modifiedTime = f.modifiedTime),
                        header = parsed,
                        appProperties = f.appProperties,
                    )
                }

        /**
         * Libraries in Drive's trash (§10.1): nothing is lost yet, and the UI can tell the user to restore it from
         * Drive's trash. Uses the same `DriveFormat.libraryId` validation as [libraries].
         */
        suspend fun librariesInTrash(http: DriveHttp): List<Library> =
            http.findTagged(DriveFormat.Tag.KIND, DriveFormat.Tag.LIBRARY, inTrash = true)
                .mapNotNull { f ->
                    val id = DriveFormat.libraryId(f.appProperties) ?: return@mapNotNull null
                    Library(folderId = f.id, libraryId = id, title = f.name, createdTime = f.createdTime, modifiedTime = f.modifiedTime)
                }

        /**
         * Creates a new library folder inside the `Lelvo` root folder (creating `Lelvo` the first time) with
         * `#4E01F1` colour and optional `Read me - Lelvo.txt` (§10.1). Never modifies or deletes an existing library.
         */
        suspend fun createLibrary(
            http: DriveHttp,
            title: String = DriveFormat.DEFAULT_LIBRARY_TITLE,
            staging: File,
            writeReadMe: Boolean = true,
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
            if (writeReadMe) {
                writeReadMe(http, folder.id, staging)
            }
            return Library(folderId = folder.id, libraryId = libraryId, title = folder.name, createdTime = folder.createdTime, modifiedTime = folder.modifiedTime)
        }

        /** Uploads the courtesy read-me file into [folderId]. A library works without it, so failures are ignored. */
        suspend fun writeReadMe(http: DriveHttp, folderId: String, staging: File) {
            staging.mkdirs()
            val note = File(staging, "readme-${UUID.randomUUID()}.txt")
            try {
                note.writeText(DriveFormat.READ_ME_TEXT, Charsets.UTF_8)
                runCatching {
                    http.uploadResumable(
                        folderId = folderId,
                        name = DriveFormat.READ_ME_NAME,
                        description = null,
                        file = note,
                        appProperties = mapOf(DriveFormat.Tag.KIND to DriveFormat.Tag.README),
                    )
                }.onFailure { if (it is CancellationException) throw it }
            } finally {
                note.delete()
            }
        }

        /** Same library header: the line readers use, not the text (the decoy line is random on every write). */
        internal fun sameHeader(a: List<String>, b: List<String>): Boolean {
            val x = LibraryHeader.parse(a.joinToString("\n")) as? HeaderResult.Found
            val y = LibraryHeader.parse(b.joinToString("\n")) as? HeaderResult.Found
            return if (x != null && y != null) x.header.line == y.header.line else a == b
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
