package app.lelvo.data.backup

import android.os.StatFs
import app.lelvo.core.backup.KeptPart
import app.lelvo.core.backup.UploadNames
import app.lelvo.core.crypto.FileCrypto
import app.lelvo.core.format.CaptionCodec
import app.lelvo.core.format.CaptionMeta
import app.lelvo.core.format.DriveFormat
import app.lelvo.core.format.PartLayout
import app.lelvo.core.index.RemoteFile
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.ObjectMeta
import app.lelvo.core.storage.OutgoingObject
import app.lelvo.core.storage.StorageConfirmation
import app.lelvo.core.storage.StorageError
import app.lelvo.core.storage.StorageProvider
import app.lelvo.core.support.AppLog
import app.lelvo.data.LibraryException
import app.lelvo.data.LibraryService
import app.lelvo.data.storage.ActiveStorage
import app.lelvo.data.storage.TelegramProvider
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.io.File
import java.io.InputStream
import java.security.DigestInputStream
import java.security.MessageDigest
import java.util.UUID
import kotlin.coroutines.coroutineContext

/** One file of an item to upload: the caption role, where its bytes come from and its caption (without `p`/`e`). */
class Resource(val role: String, val size: Long, val meta: CaptionMeta, val open: () -> InputStream)

/** Not enough free space for the part being uploaded: the user frees space first, so it isn't retried at once. */
class NotEnoughSpaceException(val needed: Long) : Exception(
    "Not enough free space on this phone. Free up ${(needed + (1L shl 20) - 1) shr 20} MB on your phone and tap Retry.",
)

/** Storage confirmed a part with a different size than was sent. */
class SizeMismatchException(expected: Long, actual: Long) : Exception("Storage confirmed $actual bytes instead of $expected.")

/**
 * Uploads resources in format 1/2 (iOS `CloudUploader`), always CGFE-encrypted: split above the provider's part
 * limit, one confirmed object per part via [StorageProvider.put], and [StorageConfirmation] (size + checksum) before
 * anything counts as uploaded. Only one part is on disk at a time: the photo is encrypted straight from MediaStore
 * into each part.
 *
 * For providers that resume an upload across process death (Drive, `limits.requiresChecksum == true`), the in-flight
 * part file and its encryption resume point are kept in [KeptPart] until confirmed so a resumed session receives
 * the exact same ciphertext bytes.
 */
class CloudUploader(
    private val library: LibraryService,
    private val storage: ActiveStorage,
    private val staging: File,
) {
    /** Runs right before each part is sent (waits out a FLOOD_WAIT that started meanwhile). */
    var beforeSend: suspend () -> Unit = {}

    /**
     * Uploads [resource], skipping parts already confirmed in [existing]; an encrypted resume also needs [resume].
     * [checkpoint] runs after every confirmed part (parts, expected count, resume point), so progress survives the
     * app being killed.
     */
    suspend fun upload(
        itemId: String, resource: Resource, existing: List<RemoteFile>, resume: FileCrypto.ResumePoint?,
        checkpoint: suspend (List<RemoteFile>, Int, FileCrypto.ResumePoint?) -> Unit,
        progress: (Long, Long) -> Unit,
    ): List<RemoteFile> = withContext(Dispatchers.IO) {
        val runLoc = coroutineContext[BackupRunLocation]?.location
        val provider = if (runLoc != null) {
            storage.provider(runLoc) ?: throw StorageError.NoLibrary
        } else {
            storage.requireCurrent()
        }
        val keys = library.keys ?: throw LibraryException("Unlock your library to back up.")
        uploadWithProvider(
            provider = provider,
            masterKey = keys.master,
            captionKey = keys.captionKey,
            staging = staging,
            itemId = itemId,
            resource = resource,
            existing = existing,
            resume = resume,
            beforeSend = beforeSend,
            checkpoint = checkpoint,
            progress = progress,
            availableBytes = { runCatching { StatFs(staging.path).availableBytes }.getOrDefault(Long.MAX_VALUE) },
        )
    }

    internal companion object {
        suspend fun uploadWithProvider(
            provider: StorageProvider,
            masterKey: ByteArray,
            captionKey: ByteArray,
            staging: File,
            itemId: String,
            resource: Resource,
            existing: List<RemoteFile>,
            resume: FileCrypto.ResumePoint?,
            beforeSend: suspend () -> Unit = {},
            checkpoint: suspend (List<RemoteFile>, Int, FileCrypto.ResumePoint?) -> Unit = { _, _, _ -> },
            progress: (Long, Long) -> Unit = { _, _ -> },
            availableBytes: () -> Long = { Long.MAX_VALUE },
            /** Held key provider; defaults to a defensive copy of [masterKey] for the whole upload. */
            masterKeyForRebuild: () -> ByteArray? = { masterKey.copyOf() },
        ): List<RemoteFile> {
            val chunk = if (resource.role == "sp") FileCrypto.FAST_VERSION_CHUNK_SIZE else FileCrypto.DEFAULT_CHUNK_SIZE
            val streamSize = FileCrypto.encryptedSize(resource.size, chunk)
            val partLimit = if (provider is TelegramProvider) provider.uploadLimit() else provider.limits.partSize
            val layout = PartLayout.forUpload(streamSize, partLimit)

            var done = existing
            val matchesLayout = done.size <= layout.partCount && done.withIndex().all { (i, f) -> f.size == layout.sizeOfPart(i) }
            // Already complete (a retry after a later role failed): nothing to send again. iOS sends such a role again.
            if (matchesLayout && done.size == layout.partCount) return done

            val digest = MessageDigest.getInstance("SHA-256")
            var encryptor: FileCrypto.Encryptor
            if (done.isNotEmpty() && matchesLayout && resume != null &&
                resume.continues(done.map { it.size }, layout, chunk, resource.meta.h)
            ) {
                encryptor = FileCrypto.Encryptor.resuming(resource.open(), resource.size, masterKey, resume)
                AppLog.info("Resuming the upload of ${resource.role} at part ${done.size + 1} of ${layout.partCount}")
            } else {
                if (done.isNotEmpty()) {
                    // No resume point that matches (the file or the part limit changed): start this file over. The old
                    // parts must go first: a scan keeps the lowest ref of each part, so a stale part 1 would win.
                    provider.delete(done.map { it.ref })
                    done = emptyList()
                    checkpoint(done, layout.partCount, null)
                    AppLog.info("Starting the upload of ${resource.role} over: an earlier try can't be continued")
                }
                // Hashed as it's encrypted, to prove the bytes sent are the bytes the caption's hash describes.
                encryptor = FileCrypto.Encryptor(DigestInputStream(resource.open(), digest), resource.size, masterKey, chunk)
            }
            var fresh = done.isEmpty()

            val needed = layout.sizeOfPart(0) + UploadNames.SPACE_MARGIN
            staging.mkdirs()
            val free = availableBytes()
            if (free < needed) throw NotEnoughSpaceException(needed - free)

            // Providers that resume across process death (Drive) need the exact same bytes: CGFE uses random nonces,
            // so a re-encrypted part would never match a saved session.
            val keepsParts = provider.limits.requiresChecksum
            if (keepsParts) KeptPart.prune(staging)

            val work = File(staging, "up-${UUID.randomUUID()}").apply { mkdirs() }
            try {
                for (index in done.size until layout.partCount) {
                    coroutineContext.ensureActive()
                    val partSize = layout.sizeOfPart(index)
                    val partName = UploadNames.encrypted(itemId, resource.role, if (layout.isSplit) index else null)
                    val base = index * layout.partSize
                    val keptKey = KeptPart.Key(itemId, resource.role, index)

                    var partFile = File(work, partName)
                    val partSha256: String
                    val point: FileCrypto.ResumePoint?

                    val kept = if (keepsParts) KeptPart.load(keptKey, staging) else null
                    // Check against where the encryptor stands NOW (not the saved `resume` passed in): after a
                    // start-over, `resume` belongs to an abandoned stream with a different salt.
                    val continuingNow = if (index == 0) null else encryptor.resumePoint(resource.meta.h)
                    if (kept != null &&
                        kept.matches(
                            size = partSize,
                            base = base,
                            partCount = layout.partCount,
                            plaintextHash = resource.meta.h,
                            encrypted = true,
                            continuing = continuingNow,
                        ) &&
                        (kept.after != null || index == layout.partCount - 1)
                    ) {
                        partFile = KeptPart.partFile(keptKey, staging)
                        partSha256 = kept.sha256
                        point = kept.after
                        fresh = false
                        val keptAfter = kept.after
                        if (keptAfter != null) {
                            // Rebuild the encryptor after the kept bytes with their salt; never carry on with the old
                            // encryptor (it would re-emit this part's range as the next part).
                            val key = masterKeyForRebuild()?.takeIf { it.isNotEmpty() }
                                ?: throw LibraryException("Unlock your library to back up.")
                            encryptor.close()
                            encryptor = FileCrypto.Encryptor.resuming(resource.open(), resource.size, key, keptAfter)
                        }
                        AppLog.info("Continuing the upload of ${resource.role} from part ${index + 1} of ${layout.partCount}, kept from before")
                    } else {
                        partSha256 = writeAndHash(partSize, encryptor, partFile)
                        point = encryptor.resumePoint(resource.meta.h)
                        if (index == layout.partCount - 1 && fresh) {
                            val sent = PhoneFiles.hex(digest.digest())
                            if (sent != resource.meta.h) {
                                // Changed after it was hashed: the caption would describe other bytes. Nothing of it stays.
                                provider.delete(done.map { it.ref })
                                checkpoint(emptyList(), layout.partCount, null)
                                throw FileChangedException()
                            }
                        }
                        if (keepsParts) {
                            partFile = KeptPart.save(
                                part = partFile,
                                key = keptKey,
                                staging = staging,
                                record = KeptPart(
                                    size = partSize,
                                    sha256 = partSha256,
                                    base = base,
                                    partCount = layout.partCount,
                                    plaintextHash = resource.meta.h,
                                    encrypted = true,
                                    fileSalt = point.fileSalt,
                                    after = point,
                                ),
                            )
                        }
                    }

                    val meta = resource.meta.copy(
                        p = if (layout.isSplit) listOf(index.toLong(), layout.partCount.toLong(), layout.partSize) else null,
                        e = 1, src = "android",
                    )
                    val caption = CaptionCodec.encode(meta, captionKey)
                    beforeSend()
                    // Opaque names on providers other than Telegram (D-010, CLOUD_FORMAT §10.2).
                    val storedName = if (provider.kind == StorageKind.Telegram) partName else DriveFormat.newObjectName()
                    // Encrypted parts never attach a plaintext thumbnail.
                    val outgoing = OutgoingObject(
                        name = storedName,
                        file = partFile,
                        size = partSize,
                        meta = ObjectMeta.Caption(caption),
                        sha256 = partSha256,
                        thumbnail = null,
                    )
                    val stored = try {
                        provider.put(outgoing) { sent -> progress(base + sent, streamSize) }
                    } catch (e: StorageError.IntegrityMismatch) {
                        // Those bytes didn't arrive as sent: drop the kept part so the next try makes them fresh.
                        if (keepsParts) KeptPart.remove(keptKey, staging)
                        throw e
                    }
                    if (!StorageConfirmation.confirms(stored, outgoing, requireChecksum = provider.limits.requiresChecksum)) {
                        runCatching { provider.delete(listOf(stored.ref)) }
                            .onFailure { if (it is CancellationException) throw it }
                        if (keepsParts) KeptPart.remove(keptKey, staging)
                        if (stored.size != outgoing.size) {
                            throw SizeMismatchException(outgoing.size, stored.size)
                        }
                        throw StorageError.IntegrityMismatch
                    }
                    val messageId = stored.ref.telegramMessageId ?: stored.ref.id.toLongOrNull() ?: 0L
                    done = done + RemoteFile(
                        messageId = messageId,
                        fileId = stored.readHandle.orEmpty(),
                        uniqueId = stored.contentId.orEmpty(),
                        size = stored.size,
                        provider = stored.ref.provider,
                        objectId = stored.ref.id,
                    )
                    checkpoint(done, layout.partCount, point)
                    partFile.delete()
                    if (keepsParts) KeptPart.remove(keptKey, staging)
                    progress((index + 1) * layout.partSize, streamSize)
                }
            } finally {
                runCatching { encryptor.close() }
                work.deleteRecursively()
            }
            return done
        }

        private fun writeAndHash(length: Long, from: FileCrypto.Encryptor, to: File): String {
            val partDigest = MessageDigest.getInstance("SHA-256")
            to.outputStream().buffered(1 shl 20).use { out ->
                var left = length
                while (left > 0) {
                    val bytes = from.read(minOf(left, 4L shl 20).toInt())
                    if (bytes.isEmpty()) throw FileChangedException()
                    partDigest.update(bytes)
                    out.write(bytes)
                    left -= bytes.size
                }
            }
            return PhoneFiles.hex(partDigest.digest())
        }
    }
}
