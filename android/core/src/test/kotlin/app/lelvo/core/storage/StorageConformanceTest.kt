package app.lelvo.core.storage

import app.lelvo.core.hex
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.unhex
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.double
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.io.TempDir
import java.io.File
import java.nio.file.Path
import java.time.Instant
import java.util.UUID
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.fail

/**
 * Runs `docs/test-vectors/provider-conformance.json`. Swift runs the same file (`StorageConformanceTests`)
 * and both platforms must get the same results (D-003).
 */
class StorageConformanceTest {

    @TempDir
    lateinit var tempDir: Path

    private fun loadVectors(): JsonObject {
        val file = File(System.getProperty("lelvo.vectors"), "provider-conformance.json")
        return Json.parseToJsonElement(file.readText()).jsonObject
    }

    private fun parseError(name: String, retryAfter: Int? = null): StorageError = when (name) {
        "authExpired" -> StorageError.AuthExpired
        "authRevoked" -> StorageError.AuthRevoked
        "quotaExceeded" -> StorageError.QuotaExceeded
        "rateLimited" -> StorageError.RateLimited(retryAfterSeconds = retryAfter ?: 0)
        "networkUnavailable" -> StorageError.NetworkUnavailable
        "transientServerError" -> StorageError.TransientServerError
        "integrityMismatch" -> StorageError.IntegrityMismatch
        "notFound" -> StorageError.NotFound
        "refused" -> StorageError.Refused
        "noLibrary" -> StorageError.NoLibrary
        "libraryUnavailable" -> StorageError.LibraryUnavailable
        else -> StorageError.Cancelled
    }

    @Test
    fun fileIsVersionOne() {
        assertEquals(1, loadVectors().getValue("v").jsonPrimitive.int)
    }

    @Test
    fun scenarios() = runBlocking<Unit> {
        val scenarios = loadVectors().getValue("scenarios").jsonArray
        for (element in scenarios) {
            play(element.jsonObject, FakeStorageProvider())
        }
    }

    /** Plays one scenario. Real providers reuse this in Debug-only checks (task 2.5 / 3.5). */
    private suspend fun play(scenario: JsonObject, provider: FakeStorageProvider) {
        val scenarioName = scenario.getValue("name").jsonPrimitive.content
        val steps = scenario.getValue("steps").jsonArray
        val refs = LinkedHashMap<String, ObjectRef>()
        val sent = LinkedHashMap<String, Pair<OutgoingObject, StoredObject>>()

        fun namesOf(found: Collection<ObjectRef>): List<String> =
            found.mapNotNull { ref -> refs.entries.firstOrNull { it.value == ref }?.key }

        for (stepElement in steps) {
            val step = stepElement.jsonObject
            val op = step.getValue("op").jsonPrimitive.content
            val where = "$scenarioName / $op"
            when (op) {
                "truncateNextPut" -> {
                    provider.setTruncateNextPut(step["bytes"]?.jsonPrimitive?.long ?: 0L)
                }

                "put" -> {
                    val data = unhex(step["hex"]?.jsonPrimitive?.content ?: "")
                    val file = tempDir.resolve("conf-${UUID.randomUUID()}.bin").toFile()
                    file.writeBytes(data)
                    try {
                        val out = OutgoingObject(
                            name = "${UUID.randomUUID().toString().replace("-", "")}.cg",
                            file = file,
                            size = data.size.toLong(),
                            meta = ObjectMeta.Caption("CG1E:test"),
                        )
                        val stored = provider.put(out) {}
                        val alias = step.getValue("as").jsonPrimitive.content
                        refs[alias] = stored.ref
                        sent[alias] = out to stored
                    } finally {
                        file.delete()
                    }
                }

                "confirm" -> {
                    val refName = step.getValue("ref").jsonPrimitive.content
                    val pair = assertNotNull(sent[refName], where)
                    val want = step.getValue("expect").jsonPrimitive.boolean
                    assertEquals(want, StorageConfirmation.confirms(pair.second, pair.first), where)
                }

                "listAll" -> {
                    val pageSize = step["pageSize"]?.jsonPrimitive?.int ?: 100
                    val all = mutableListOf<ObjectRef>()
                    var cursor: ListCursor? = null
                    do {
                        val page = provider.list(after = cursor, pageSize = pageSize)
                        all += page.objects.map { it.ref }
                        cursor = page.next
                    } while (cursor != null)
                    val want = step.getValue("expect").jsonArray.map { it.jsonPrimitive.content }
                    assertEquals(want, namesOf(all), where)
                }

                "read" -> {
                    val refName = step.getValue("ref").jsonPrimitive.content
                    val ref = assertNotNull(refs[refName], where)
                    val from = step.getValue("from").jsonPrimitive.long
                    val to = step.getValue("to").jsonPrimitive.long
                    val expectError = step["expectError"]?.takeUnless { it is JsonNull }?.jsonPrimitive?.content
                    try {
                        val got = provider.read(ref, range = from until to, priority = 32)
                        assertNull(expectError, where)
                        assertEquals(step.getValue("expectHex").jsonPrimitive.content, hex(got), where)
                    } catch (e: StorageError) {
                        assertEquals(parseError(expectError ?: ""), e, where)
                    }
                }

                "delete" -> {
                    val toDelete = (step["refs"] as? JsonArray).orEmpty()
                        .mapNotNull { refs[it.jsonPrimitive.content] }
                    provider.delete(toDelete)
                }

                "exists" -> {
                    val toCheck = (step["refs"] as? JsonArray).orEmpty()
                        .mapNotNull { refs[it.jsonPrimitive.content] }
                    val found = provider.exists(toCheck)
                    val want = step.getValue("expect").jsonArray.map { it.jsonPrimitive.content }.toSet()
                    assertEquals(want, namesOf(found).toSet(), where)
                }

                "describe" -> {
                    val refName = step.getValue("ref").jsonPrimitive.content
                    val ref = assertNotNull(refs[refName], where)
                    val expectSize = step["expectSize"]?.takeUnless { it is JsonNull }?.jsonPrimitive?.long
                    val info = provider.describe(ref)
                    assertEquals(expectSize, info?.size, where)
                }

                else -> fail("$where: unknown op")
            }
        }
    }

    @Test
    fun confirmationRule() {
        val ref = ObjectRef(provider = StorageKind.OwnCloud, id = "1")
        for (element in loadVectors().getValue("confirmation").jsonArray) {
            val c = element.jsonObject
            val sentSize = c.getValue("sentSize").jsonPrimitive.long
            val storedSize = c.getValue("storedSize").jsonPrimitive.long
            val sentSha = c["sentSha"]?.takeUnless { it is JsonNull }?.jsonPrimitive?.content
            val storedSha = c["storedSha"]?.takeUnless { it is JsonNull }?.jsonPrimitive?.content
            val expect = c.getValue("expect").jsonPrimitive.boolean
            val out = OutgoingObject(
                name = "x.cg",
                file = File("/dev/null"),
                size = sentSize,
                meta = ObjectMeta.Caption("CG1E:"),
                sha256 = sentSha,
            )
            val stored = StoredObject(
                ref = ref,
                size = storedSize,
                sha256 = storedSha,
                date = Instant.EPOCH,
                meta = ObjectMeta.Caption("CG1E:"),
            )
            assertEquals(expect, StorageConfirmation.confirms(stored, out), c.toString())
        }
    }

    @Test
    fun retryPolicy() {
        for (element in loadVectors().getValue("retry").jsonArray) {
            val r = element.jsonObject
            val errName = r.getValue("error").jsonPrimitive.content
            val retryAfter = r["retryAfter"]?.takeUnless { it is JsonNull }?.jsonPrimitive?.int
            val attempt = r.getValue("attempt").jsonPrimitive.int
            val jitter = r.getValue("jitter").jsonPrimitive.double
            val expectSeconds = r["expectSeconds"]?.takeUnless { it is JsonNull }?.jsonPrimitive?.double
            val got = StorageRetry.delay(
                error = parseError(errName, retryAfter = retryAfter),
                attempt = attempt,
                jitter = jitter,
            )
            assertEquals(expectSeconds, got, r.toString())
        }
    }
}
