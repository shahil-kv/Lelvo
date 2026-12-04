package app.lelvo.data.backup

import app.lelvo.core.backup.KeptPart
import app.lelvo.core.backup.RunStopCause
import app.lelvo.core.backup.RunStopClassifier
import app.lelvo.core.backup.TelegramErrorKind
import app.lelvo.core.crypto.FileCrypto
import app.lelvo.core.crypto.Hashing
import app.lelvo.core.format.CaptionCodec
import app.lelvo.core.format.CaptionMeta
import app.lelvo.core.format.DriveFormat
import app.lelvo.core.format.Kind
import app.lelvo.core.format.PartLayout
import app.lelvo.core.format.Role
import app.lelvo.core.index.RemoteFile
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.FakeStorageProvider
import app.lelvo.core.storage.OutgoingObject
import app.lelvo.core.storage.ProviderLimits
import app.lelvo.core.storage.StorageError
import app.lelvo.core.storage.StorageProvider
import app.lelvo.core.storage.StoredObject
import app.lelvo.data.LibraryException
import app.lelvo.data.storage.TelegramProvider
import app.lelvo.data.storage.TelegramUploadPacer
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.jupiter.api.io.TempDir
import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import java.util.concurrent.atomic.AtomicInteger
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

class CloudUploaderTest {
    private val masterKey = ByteArray(32) { (it + 3).toByte() }
    private val captionKey = ByteArray(32) { (it + 9).toByte() }

    private fun makeResource(file: File, id: String = "item-1"): Resource {
        val bytes = file.readBytes()
        val sha = Hashing.sha256Hex(bytes)
        val meta = CaptionMeta(
            id = id,
            r = Role.ORIGINAL,
            k = Kind.PHOTO,
            h = sha,
            n = file.name,
            s = bytes.size.toLong(),
            m = "image/jpeg",
            t = 1_700_000_000L,
            e = 1,
        )
        return Resource(role = "o", size = bytes.size.toLong(), meta = meta) { file.inputStream() }
    }

    @Test fun sharedPacerCapsPeakConcurrencyAtTwoAcrossLanesNotesAndDirectPuts(@TempDir dir: File) = runBlocking<Unit> {
        val pacer = TelegramUploadPacer(
            maxConcurrent = BackupEngine.MAX_CONCURRENT_UPLOADS,
            spacingMs = 5L,
        )
        val active = AtomicInteger(0)
        val peak = AtomicInteger(0)
        val completed = AtomicInteger(0)

        val base = FakeStorageProvider(
            kind = StorageKind.Telegram,
            limits = ProviderLimits(parallelUploads = 2, maxObjectSize = 2L shl 20, partSize = 2L shl 20),
        )
        val pacedProvider = object : StorageProvider by base {
            override suspend fun put(obj: OutgoingObject, progress: (Long) -> Unit): StoredObject = pacer.withSlot {
                val now = active.incrementAndGet()
                peak.accumulateAndGet(now, ::maxOf)
                try {
                    delay(20L)
                    base.put(obj, progress)
                } finally {
                    active.decrementAndGet()
                    completed.incrementAndGet()
                }
            }
        }

        val staging = File(dir, "staging")
        // > 2 MiB splits into 3 parts at a 2 MiB upload limit (PartLayout.forUpload splits when size > limit).
        val payload = ByteArray(2_200_000) { (it % 251).toByte() }
        val sha = Hashing.sha256Hex(payload)

        // Launch 8 concurrent jobs mixing engine lanes, note slots, and direct puts; each uploads 2 parts (16 total).
        coroutineScope {
            val jobs = (1..8).map { i ->
                async(Dispatchers.Default) {
                    val itemId = "00000000-0000-0000-0000-0000000000%02d".format(i)
                    val file = File(dir, "photo-$i.jpg").apply { writeBytes(payload) }
                    val res = Resource(
                        role = "o",
                        size = payload.size.toLong(),
                        meta = CaptionMeta(
                            id = itemId,
                            r = Role.ORIGINAL,
                            k = Kind.PHOTO,
                            h = sha,
                            n = file.name,
                            s = payload.size.toLong(),
                            m = "image/jpeg",
                            e = 1,
                        ),
                        open = { ByteArrayInputStream(payload) },
                    )
                    when (i % 3) {
                        0 -> pacer.withLaneSlot {
                            CloudUploader.uploadWithProvider(
                                provider = pacedProvider,
                                masterKey = masterKey,
                                captionKey = captionKey,
                                staging = staging,
                                itemId = itemId,
                                resource = res,
                                existing = emptyList(),
                                resume = null,
                            )
                        }
                        1 -> pacer.withNoteSlot {
                            CloudUploader.uploadWithProvider(
                                provider = pacedProvider,
                                masterKey = masterKey,
                                captionKey = captionKey,
                                staging = staging,
                                itemId = itemId,
                                resource = res,
                                existing = emptyList(),
                                resume = null,
                            )
                        }
                        else -> CloudUploader.uploadWithProvider(
                            provider = pacedProvider,
                            masterKey = masterKey,
                            captionKey = captionKey,
                            staging = staging,
                            itemId = itemId,
                            resource = res,
                            existing = emptyList(),
                            resume = null,
                        )
                    }
                }
            }
            jobs.awaitAll()
        }

        assertTrue(completed.get() >= 16, "Expected at least 16 parts uploaded, got ${completed.get()}")
        assertTrue(peak.get() <= BackupEngine.MAX_CONCURRENT_UPLOADS, "Peak concurrency ${peak.get()} exceeded 2")
        assertEquals(2, peak.get(), "Expected both upload slots to be used concurrently")
    }

    @Test fun sizeMismatchLeavesItemNotBackedUpAndKeepsLocalFile(@TempDir dir: File) = runBlocking<Unit> {
        val provider = FakeStorageProvider(kind = StorageKind.Telegram)
        provider.setTruncateNextPut(16L)

        val localFile = File(dir, "original.jpg").apply { writeBytes(ByteArray(4096) { (it % 199).toByte() }) }
        val localBytesBefore = localFile.readBytes()
        val staging = File(dir, "staging")
        val checkpoints = mutableListOf<List<RemoteFile>>()

        assertFailsWith<SizeMismatchException> {
            CloudUploader.uploadWithProvider(
                provider = provider,
                masterKey = masterKey,
                captionKey = captionKey,
                staging = staging,
                itemId = "item-mismatch",
                resource = makeResource(localFile, "item-mismatch"),
                existing = emptyList(),
                resume = null,
                checkpoint = { parts, _, _ -> checkpoints += parts },
            )
        }

        // Never checkpointed as backed up, bad remote object cleaned up, local file untouched.
        assertTrue(checkpoints.isEmpty(), "Bad part must never be checkpointed as backed up")
        assertTrue(provider.list(null, 50).objects.isEmpty(), "Truncated object must be deleted from provider")
        assertTrue(localFile.exists(), "Local file must never be deleted on size mismatch")
        assertTrue(localFile.readBytes().contentEquals(localBytesBefore))
    }

    @Test fun checksumMismatchThrowsIntegrityMismatchAndDeletesBadObject(@TempDir dir: File) = runBlocking<Unit> {
        val base = FakeStorageProvider(kind = StorageKind.OwnCloud)
        val corruptChecksumProvider = object : StorageProvider by base {
            override suspend fun put(obj: OutgoingObject, progress: (Long) -> Unit): StoredObject =
                base.put(obj, progress).copy(sha256 = "0".repeat(64))
        }

        val localFile = File(dir, "photo.jpg").apply { writeBytes(ByteArray(2048) { 42 }) }
        val checkpoints = mutableListOf<List<RemoteFile>>()

        assertFailsWith<StorageError.IntegrityMismatch> {
            CloudUploader.uploadWithProvider(
                provider = corruptChecksumProvider,
                masterKey = masterKey,
                captionKey = captionKey,
                staging = File(dir, "staging"),
                itemId = "item-bad-sha",
                resource = makeResource(localFile, "item-bad-sha"),
                existing = emptyList(),
                resume = null,
                checkpoint = { parts, _, _ -> checkpoints += parts },
            )
        }

        assertTrue(checkpoints.isEmpty())
        assertTrue(base.list(null, 50).objects.isEmpty())
        assertTrue(localFile.exists())
    }

    @Test fun uploadedPartPreservesFormat1CgfeHandlesAndNoPlaintextThumbnail(@TempDir dir: File) = runBlocking<Unit> {
        val base = FakeStorageProvider(kind = StorageKind.Telegram)
        var sawThumbnail = false
        val provider = object : StorageProvider by base {
            override suspend fun put(obj: OutgoingObject, progress: (Long) -> Unit): StoredObject {
                if (obj.thumbnail != null) sawThumbnail = true
                return base.put(obj, progress).copy(
                    readHandle = "tg-remote-1",
                    contentId = "tg-unique-1",
                    previewHandle = null,
                )
            }
        }
        val plaintext = ByteArray(1024) { (it * 7).toByte() }
        val localFile = File(dir, "sample.jpg").apply { writeBytes(plaintext) }
        val itemId = "00000000-0000-0000-0000-000000000099"

        val parts = CloudUploader.uploadWithProvider(
            provider = provider,
            masterKey = masterKey,
            captionKey = captionKey,
            staging = File(dir, "staging"),
            itemId = itemId,
            resource = makeResource(localFile, itemId),
            existing = emptyList(),
            resume = null,
        )

        assertEquals(false, sawThumbnail, "Encrypted parts must never attach a plaintext thumbnail")
        assertEquals(1, parts.size)
        val part = parts.single()
        assertEquals(StorageKind.Telegram, part.provider)
        assertEquals(part.messageId.toString(), part.objectId)
        assertEquals("tg-remote-1", part.fileId)
        assertEquals("tg-unique-1", part.uniqueId)
        assertEquals(FileCrypto.encryptedSize(plaintext.size.toLong(), FileCrypto.DEFAULT_CHUNK_SIZE), part.size)

        val received = base.received().single()
        val decodedCaption = CaptionCodec.decode(received.meta.caption, captionKey)
        assertEquals(itemId, decodedCaption.id)
        assertEquals(Hashing.sha256Hex(plaintext), decodedCaption.h)
        assertTrue(FileCrypto.decrypt(received.data, masterKey).contentEquals(plaintext))
    }

    @Test fun diskFullAndFloodWaitMapToExpectedStopCauses() {
        assertEquals(RunStopCause.ChannelUnavailable, StorageError.LibraryUnavailable.runStopCause)
        assertEquals(RunStopCause.SessionEnded, StorageError.AuthRevoked.runStopCause)
        assertEquals(TelegramErrorKind.FloodWait(42), StorageError.RateLimited(42).telegramKind)
        assertTrue(TelegramProvider.isDiskFull(IOException("write failed: ENOSPC (No space left on device)")))
        assertTrue(RunStopClassifier.isDiskFull(null, "No space left on device"))
    }

    @Test fun driveKillAndResumeReusesExactKeptPartBytesAndContinuesCiphertext(@TempDir dir: File) = runBlocking<Unit> {
        // Use a small part limit so a 3 MiB photo splits into multiple parts.
        val partLimit = 2L shl 20
        val base = FakeStorageProvider(
            kind = StorageKind.OwnCloud,
            limits = ProviderLimits(parallelUploads = 2, maxObjectSize = partLimit, partSize = partLimit, requiresChecksum = true),
        )
        val seenNames = mutableListOf<String>()
        val seenShaByAttempt = mutableListOf<String>()
        var failFirstPut = true
        val flakyProvider = object : StorageProvider by base {
            override suspend fun put(obj: OutgoingObject, progress: (Long) -> Unit): StoredObject {
                seenNames += obj.name
                seenShaByAttempt += obj.sha256.orEmpty()
                if (failFirstPut) {
                    failFirstPut = false
                    // Simulate process death / network cut mid-upload after KeptPart was persisted.
                    throw StorageError.NetworkUnavailable
                }
                return base.put(obj, progress)
            }
        }

        val plaintext = ByteArray(2_300_000) { ((it * 13) % 251).toByte() }
        val localFile = File(dir, "video.mp4").apply { writeBytes(plaintext) }
        val staging = File(dir, "staging")
        val itemId = "00000000-0000-0000-0000-000000000101"

        // First run fails during part 0 put; KeptPart must stay on disk.
        assertFailsWith<StorageError.NetworkUnavailable> {
            CloudUploader.uploadWithProvider(
                provider = flakyProvider,
                masterKey = masterKey,
                captionKey = captionKey,
                staging = staging,
                itemId = itemId,
                resource = makeResource(localFile, itemId),
                existing = emptyList(),
                resume = null,
            )
        }
        val keptKey0 = KeptPart.Key(itemId, "o", 0)
        assertTrue(KeptPart.load(keptKey0, staging) != null, "KeptPart must survive an interrupted Drive upload")

        // Second run resumes after simulated kill: must send the EXACT same SHA-256 for part 0,
        // continue part 1+ with the same CGFE salt, and clean up KeptPart afterwards.
        val parts = CloudUploader.uploadWithProvider(
            provider = flakyProvider,
            masterKey = masterKey,
            captionKey = captionKey,
            staging = staging,
            itemId = itemId,
            resource = makeResource(localFile, itemId),
            existing = emptyList(),
            resume = null,
        )

        assertTrue(parts.size >= 2, "Expected split upload, got ${parts.size} parts")
        assertTrue(seenNames.all { DriveFormat.isObjectName(it) }, "All Drive names must be opaque: $seenNames")
        assertEquals(seenShaByAttempt[0], seenShaByAttempt[1], "Resumed part 0 must send the exact same bytes")
        assertEquals(null, KeptPart.load(keptKey0, staging), "KeptPart must be removed after confirmation")

        // Concatenating all uploaded parts must decrypt cleanly to the original plaintext.
        val combined = base.received().fold(ByteArray(0)) { acc, item -> acc + item.data }
        assertTrue(FileCrypto.decrypt(combined, masterKey).contentEquals(plaintext))
    }

    @Test fun staleKeptPartWithDifferentSaltIsRefusedAfterStartOver(@TempDir dir: File) = runBlocking<Unit> {
        // Bug (a): if an earlier upload started over with a fresh salt, a stale KeptPart for part 1
        // from the abandoned stream must NOT be reused even if an old `resume` point was passed in.
        val partLimit = 2L shl 20
        val base = FakeStorageProvider(
            kind = StorageKind.OwnCloud,
            limits = ProviderLimits(parallelUploads = 2, maxObjectSize = partLimit, partSize = partLimit, requiresChecksum = true),
        )
        val plaintext = ByteArray(2_300_000) { ((it * 7) % 241).toByte() }
        val localFile = File(dir, "clip.mp4").apply { writeBytes(plaintext) }
        val staging = File(dir, "staging")
        val itemId = "00000000-0000-0000-0000-000000000102"
        val res = makeResource(localFile, itemId)

        val streamSize = FileCrypto.encryptedSize(plaintext.size.toLong(), FileCrypto.DEFAULT_CHUNK_SIZE)
        val layout = PartLayout.forUpload(streamSize, partLimit)
        val part1Size = layout.sizeOfPart(1)
        val part1Base = layout.partSize

        // Plant a stale KeptPart for part 1 belonging to an abandoned salt.
        val staleSalt = ByteArray(16) { 0x5A }
        val staleKey = KeptPart.Key(itemId, "o", 1)
        val staleBytes = ByteArray(part1Size.toInt()) { 0x11 }
        val staleFile = File(dir, "stale.part").apply { writeBytes(staleBytes) }
        val staleSha = Hashing.sha256Hex(staleBytes)
        val staleAfter = FileCrypto.ResumePoint(part1Base + part1Size, FileCrypto.DEFAULT_CHUNK_SIZE, staleSalt, null, res.meta.h)
        KeptPart.save(
            staleFile,
            staleKey,
            staging,
            KeptPart(part1Size, staleSha, part1Base, layout.partCount, res.meta.h, true, staleSalt, staleAfter),
        )

        // Upload starts fresh (existing = empty), passing the abandoned resume point as a trap.
        val abandonedResume = FileCrypto.ResumePoint(part1Base, FileCrypto.DEFAULT_CHUNK_SIZE, staleSalt, ByteArray(12) { 1 }, res.meta.h)
        val parts = CloudUploader.uploadWithProvider(
            provider = base,
            masterKey = masterKey,
            captionKey = captionKey,
            staging = staging,
            itemId = itemId,
            resource = res,
            existing = emptyList(),
            resume = abandonedResume,
        )

        assertEquals(layout.partCount, parts.size)
        val received = base.received()
        assertTrue(Hashing.sha256Hex(received[1].data) != staleSha, "Stale kept part must be refused")
        val combined = received.fold(ByteArray(0)) { acc, item -> acc + item.data }
        assertTrue(FileCrypto.decrypt(combined, masterKey).contentEquals(plaintext))
    }

    @Test fun missingMasterKeyWhenRebuildingEncryptorFromKeptPartThrows(@TempDir dir: File) = runBlocking<Unit> {
        // Bug (b): if the master key is missing when rebuilding the encryptor after reusing a kept part,
        // throw rather than silently carrying on with the old encryptor.
        val partLimit = 2L shl 20
        val base = FakeStorageProvider(
            kind = StorageKind.OwnCloud,
            limits = ProviderLimits(parallelUploads = 2, maxObjectSize = partLimit, partSize = partLimit, requiresChecksum = true),
        )
        var failFirst = true
        val flaky = object : StorageProvider by base {
            override suspend fun put(obj: OutgoingObject, progress: (Long) -> Unit): StoredObject {
                if (failFirst) {
                    failFirst = false
                    throw StorageError.NetworkUnavailable
                }
                return base.put(obj, progress)
            }
        }
        val plaintext = ByteArray(2_300_000) { (it % 239).toByte() }
        val localFile = File(dir, "locked.mp4").apply { writeBytes(plaintext) }
        val staging = File(dir, "staging")
        val itemId = "00000000-0000-0000-0000-000000000103"

        assertFailsWith<StorageError.NetworkUnavailable> {
            CloudUploader.uploadWithProvider(
                provider = flaky,
                masterKey = masterKey,
                captionKey = captionKey,
                staging = staging,
                itemId = itemId,
                resource = makeResource(localFile, itemId),
                existing = emptyList(),
                resume = null,
            )
        }

        // Second run reuses kept part 0, but masterKeyForRebuild returns null -> must throw LibraryException.
        assertFailsWith<LibraryException> {
            CloudUploader.uploadWithProvider(
                provider = flaky,
                masterKey = masterKey,
                captionKey = captionKey,
                staging = staging,
                itemId = itemId,
                resource = makeResource(localFile, itemId),
                existing = emptyList(),
                resume = null,
                masterKeyForRebuild = { null },
            )
        }
    }
}
