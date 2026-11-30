package app.lelvo.android.drive

import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import app.lelvo.core.format.DriveFormat
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.ListCursor
import app.lelvo.core.storage.ObjectInfo
import app.lelvo.core.storage.ObjectMeta
import app.lelvo.core.storage.ObjectRef
import app.lelvo.core.storage.OutgoingObject
import app.lelvo.core.storage.StorageConfirmation
import app.lelvo.core.storage.StorageError
import app.lelvo.core.storage.StoredObject
import app.lelvo.data.storage.drive.DriveHttp
import app.lelvo.data.storage.drive.DriveProvider
import app.lelvo.data.storage.drive.InMemoryUploadSessionStore
import app.lelvo.data.storage.drive.PlayServicesDriveAuth
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.security.MessageDigest
import java.time.Duration
import java.time.Instant
import java.util.UUID
import java.util.concurrent.atomic.AtomicLong

/**
 * Debug-only live conformance check against real Google Drive on `Pixel_9` (mirrors Apple's `-driveConformance`).
 *
 * Opt-in via instrumentation argument `driveConformance=true` so regular offline `connectedDebugAndroidTest`
 * runs stay fast and self-contained. Works in its own `"Lelvo Conformance"` folder and deletes it in `finally`.
 * Reports PASS/FAIL lines only — never logs tokens, file IDs, or session URIs (AGENTS.md rule 4).
 */
@RunWith(AndroidJUnit4::class)
class DriveLiveConformanceTest {

    private companion object {
        const val TAG = "DriveConformance"
        const val FOLDER_NAME = "Lelvo Conformance"
    }

    @Test
    fun liveDriveConformanceSuitePasses() = runBlocking {
        val args = InstrumentationRegistry.getArguments()
        assumeTrue(
            "Pass -Pandroid.testInstrumentationRunnerArguments.driveConformance=true to run live Drive check",
            args.getString("driveConformance") == "true",
        )

        val targetContext = InstrumentationRegistry.getInstrumentation().targetContext
        val testContext = InstrumentationRegistry.getInstrumentation().context
        val auth = PlayServicesDriveAuth(targetContext)
        val http = DriveHttp(auth)
        val scratch = File(targetContext.cacheDir, "drive-conformance-${UUID.randomUUID()}").apply { mkdirs() }

        val startedAt = System.nanoTime()
        var failed = 0
        val report = mutableListOf<String>()

        fun record(name: String, ok: Boolean, detail: String? = null) {
            if (!ok) failed++
            val line = if (ok) "PASS $name" else "FAIL $name${detail?.let { ": $it" } ?: ""}"
            report += line
            Log.i(TAG, line)
        }

        val folder = http.createFolder(name = FOLDER_NAME)
        try {
            val provider = DriveProvider(http = http, auth = auth, folderId = folder.id)

            // 1. Shared provider-conformance.json scenarios.
            val vectorsText = testContext.assets.open("provider-conformance.json").bufferedReader().use { it.readText() }
            val scenarios = JSONObject(vectorsText).getJSONArray("scenarios")
            for (i in 0 until scenarios.length()) {
                val scenario = scenarios.getJSONObject(i)
                if (scenario.optBoolean("fakeOnly", false)) continue
                val name = scenario.getString("name")
                val err = runCatching { playScenario(scenario, provider, scratch) }.exceptionOrNull()
                record("scenario/$name", err == null, err?.javaClass?.simpleName)
            }

            // 2. Multi-chunk (>16 MiB) resumable upload, simulated kill after chunk 1 (8 MiB), resume from saved session.
            val chunkSize = DriveHttp.DEFAULT_CHUNK_SIZE_BYTES
            val totalSize = 2 * chunkSize + 123_457
            val bigBytes = ByteArray(totalSize) { i -> ((i * 31) + 7).toByte() }
            val bigFile = File(scratch, "big.bin").apply { writeBytes(bigBytes) }
            val bigSha = sha256Hex(bigBytes)
            val outgoing = OutgoingObject(
                name = DriveFormat.newObjectName(),
                file = bigFile,
                size = totalSize.toLong(),
                meta = ObjectMeta.Caption("CG1E:live-check"),
                sha256 = bigSha,
            )

            val sessions = InMemoryUploadSessionStore()
            val killedProvider = DriveProvider(http = DriveHttp(auth), auth = auth, folderId = folder.id, sessionStore = sessions)
            val killJob = launch {
                killedProvider.put(outgoing) { sent ->
                    if (sent >= chunkSize.toLong()) {
                        throw CancellationException("simulated kill after 8 MiB chunk")
                    }
                }
            }
            killJob.join()

            val firstProgress = AtomicLong(-1L)
            val resumedProvider = DriveProvider(http = DriveHttp(auth), auth = auth, folderId = folder.id, sessionStore = sessions)
            val stored = resumedProvider.put(outgoing) { sent ->
                firstProgress.compareAndSet(-1L, sent)
            }
            val resumedFrom = firstProgress.get()
            record(
                "resumable upload continues from saved session (${resumedFrom / (1024 * 1024)} MiB)",
                resumedFrom >= chunkSize.toLong(),
            )
            record(
                "size and SHA-256 confirm the upload",
                StorageConfirmation.confirms(stored, outgoing, requireChecksum = true),
            )

            // 3. Ranged read across the 8 MiB chunk boundary.
            val start = chunkSize.toLong() - 100L
            val end = chunkSize.toLong() + 99L
            val slice = provider.read(stored.ref, start..end, priority = 32)
            record(
                "ranged read across chunk edge",
                slice.contentEquals(bigBytes.copyOfRange(start.toInt(), end.toInt() + 1)),
            )

            // 4. describe() reports exact size and SHA-256.
            val info = provider.describe(stored.ref)
            record("describe reports size and SHA-256", info == ObjectInfo(totalSize.toLong(), bigSha))

            // 5. account() free space and serverTime() clock.
            val account = provider.account()
            record("free space known", account.freeBytes != null)

            val clock = provider.serverTime(timeoutMs = 10_000L)
            val clockOk = clock != null && Duration.between(clock, Instant.now()).abs().seconds < 300
            record("server clock within 5 min", clockOk)

            // 6. Caption > 16,384 UTF-8 bytes refused without uploading.
            val hugeCaption = "CG1E:" + "A".repeat(DriveFormat.MAX_CAPTION_BYTES)
            val refusedOk = try {
                provider.put(OutgoingObject(DriveFormat.newObjectName(), bigFile, totalSize.toLong(), ObjectMeta.Caption(hugeCaption)))
                false
            } catch (_: StorageError.Refused) {
                true
            }
            record("caption over 16 KB refused", refusedOk)

            // 7. Header file tagged lelvoKind=header: write, read back, refuse replace, excluded from list.
            val headerLines = listOf("#cloudgallery-library cg:2;e2e:1;a2:2,19456,1;s:AAAA;wk:BBBB;rk:CCCC")
            provider.writeHeader(headerLines, scratch)
            val readBack = provider.readHeader()
            record("header write and read back", readBack?.lines == headerLines)
            val refuseReplace = try {
                provider.writeHeader(headerLines, scratch)
                false
            } catch (_: StorageError.Refused) {
                true
            }
            record("header never replaced", refuseReplace)

            // Clean up the large test object inside the folder.
            provider.delete(listOf(stored.ref))
            record("delete large object and list excludes header", provider.list(null, 100).objects.isEmpty())

            val elapsedSec = (System.nanoTime() - startedAt) / 1_000_000_000.0
            Log.i(TAG, "%s in %.1f s".format(if (failed == 0) "ALL PASSED" else "$failed FAILED", elapsedSec))
            assertEquals("Live Drive conformance had failures:\n${report.joinToString("\n")}", 0, failed)
        } finally {
            runCatching { http.deleteFile(folder.id) }
            scratch.deleteRecursively()
        }
    }

    private suspend fun playScenario(scenario: JSONObject, provider: DriveProvider, scratch: File) {
        val steps = scenario.getJSONArray("steps")
        val refs = LinkedHashMap<String, ObjectRef>()
        val sent = LinkedHashMap<String, Pair<OutgoingObject, StoredObject>>()

        fun namesOf(found: Collection<ObjectRef>): List<String> =
            found.mapNotNull { ref -> refs.entries.firstOrNull { it.value == ref }?.key }

        fun stringList(arr: JSONArray?): List<String> {
            if (arr == null) return emptyList()
            return List(arr.length()) { arr.getString(it) }
        }

        for (i in 0 until steps.length()) {
            val step = steps.getJSONObject(i)
            when (val op = step.getString("op")) {
                "put" -> {
                    val data = unhex(step.optString("hex", ""))
                    val tmp = File(scratch, "sc-${UUID.randomUUID()}.cg").apply { writeBytes(data) }
                    try {
                        val out = OutgoingObject(
                            name = DriveFormat.newObjectName(),
                            file = tmp,
                            size = data.size.toLong(),
                            meta = ObjectMeta.Caption("CG1E:conformance"),
                            sha256 = sha256Hex(data),
                        )
                        val stored = provider.put(out) {}
                        assertEquals(StorageKind.OwnCloud, stored.ref.provider)
                        val alias = step.getString("as")
                        refs[alias] = stored.ref
                        sent[alias] = out to stored
                    } finally {
                        tmp.delete()
                    }
                }

                "confirm" -> {
                    val pair = sent.getValue(step.getString("ref"))
                    val want = step.getBoolean("expect")
                    assertEquals(want, StorageConfirmation.confirms(pair.second, pair.first, requireChecksum = true))
                }

                "listAll" -> {
                    val pageSize = step.optInt("pageSize", 100)
                    val all = mutableListOf<ObjectRef>()
                    var cursor: ListCursor? = null
                    do {
                        val page = provider.list(after = cursor, pageSize = pageSize)
                        all += page.objects.map { it.ref }
                        cursor = page.next
                    } while (cursor != null)
                    val want = stringList(step.getJSONArray("expect"))
                    assertEquals(want, namesOf(all))
                }

                "read" -> {
                    val ref = refs.getValue(step.getString("ref"))
                    val from = step.getLong("from")
                    val to = step.getLong("to")
                    val expectError = if (step.isNull("expectError")) null else step.optString("expectError").takeIf { it.isNotEmpty() }
                    try {
                        val got = provider.read(ref, range = from until to, priority = 32)
                        assertTrue(expectError == null)
                        assertEquals(step.getString("expectHex"), hex(got))
                    } catch (e: StorageError) {
                        assertTrue("Unexpected error $e", expectError != null)
                    }
                }

                "delete" -> {
                    val toDelete = stringList(step.optJSONArray("refs")).mapNotNull { refs[it] }
                    provider.delete(toDelete)
                }

                "exists" -> {
                    val toCheck = stringList(step.optJSONArray("refs")).mapNotNull { refs[it] }
                    val found = provider.exists(toCheck)
                    val want = stringList(step.getJSONArray("expect")).toSet()
                    assertEquals(want, namesOf(found).toSet())
                }

                "describe" -> {
                    val ref = refs.getValue(step.getString("ref"))
                    val expectSize = if (step.isNull("expectSize")) null else step.getLong("expectSize")
                    assertEquals(expectSize, provider.describe(ref)?.size)
                }

                else -> error("Unknown op: $op")
            }
        }
    }

    private fun sha256Hex(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    private fun unhex(s: String): ByteArray =
        ByteArray(s.length / 2) { i -> s.substring(i * 2, i * 2 + 2).toInt(16).toByte() }

    private fun hex(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it) }
}
