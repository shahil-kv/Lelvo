package app.lelvo.core.format

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** docs/test-vectors/format2-drive.json (CLOUD_FORMAT §10, #149). Swift runs the same file (`DriveFormatTests`). */
class DriveFormatVectorTest {
    private val v: JsonObject = Json.parseToJsonElement(
        File(System.getProperty("lelvo.vectors"), "format2-drive.json").readText(),
    ).jsonObject

    private fun JsonObject.str(k: String) = getValue(k).jsonPrimitive.content
    private fun list(o: JsonObject, k: String) = o.getValue(k).jsonArray.map { it.jsonObject }
    private fun key(o: JsonObject) = DriveFormat.OrderKey(DriveFormat.date(o.str("t"))!!, o.str("f"))

    @Test
    fun version() = assertEquals(2, v.getValue("v").jsonPrimitive.int)

    @Test
    fun captionCap() {
        val cap = v.getValue("captionCap").jsonObject
        assertEquals(DriveFormat.MAX_CAPTION_BYTES, cap.getValue("maxBytes").jsonPrimitive.int)
        for (c in list(cap, "cases")) {
            val s = c.str("repeat").repeat(c.getValue("count").jsonPrimitive.int)
            assertEquals(c.getValue("fits").jsonPrimitive.boolean, DriveFormat.captionFits(s), c.toString())
        }
    }

    @Test
    fun objectNames() {
        for (c in v.getValue("objectNames").jsonArray.map { it.jsonObject }) {
            assertEquals(c.getValue("valid").jsonPrimitive.boolean, DriveFormat.isObjectName(c.str("name")), c.str("name"))
        }
        assertTrue(DriveFormat.isObjectName(DriveFormat.newObjectName()))
    }

    @Test
    fun headerFile() {
        val h = v.getValue("headerFile").jsonObject
        assertEquals(DriveFormat.HEADER_FILE_NAME, h.str("name"))
        val lines = DriveFormat.headerLines(h.str("content").toByteArray(Charsets.UTF_8))
        assertEquals(h.getValue("lines").jsonArray.map { it.jsonPrimitive.content }, lines)
        assertEquals(lines, DriveFormat.headerLines(DriveFormat.headerData(lines)))
    }

    @Test
    fun objectOrder() {
        val o = v.getValue("order").jsonObject
        assertEquals(o.getValue("sorted").jsonArray.map { it.jsonPrimitive.content }, list(o, "objects").map(::key).sorted().map { it.fileId })
    }

    @Test
    fun duplicatesKeepTheFirstInOrder() {
        val d = v.getValue("duplicates").jsonObject
        val objs = list(d, "objects").map { key(it) to "${it.str("id")}/${it.str("r")}/${it.getValue("part").jsonPrimitive.int}" }
        val ranks = DriveFormat.orderedRanks(objs.map { it.first })
        val kept = mutableMapOf<String, String>()
        val orphans = mutableListOf<String>()
        for ((k, slot) in objs.sortedBy { ranks.getValue(it.first) }) {
            if (slot in kept) orphans += k.fileId else kept[slot] = k.fileId
        }
        assertEquals(d.getValue("kept").jsonArray.map { it.jsonPrimitive.content }.toSet(), kept.values.toSet())
        assertEquals(d.getValue("orphans").jsonArray.map { it.jsonPrimitive.content }.toSet(), orphans.toSet())
    }

    @Test
    fun newestNoteWins() {
        val n = v.getValue("notesNewestWins").jsonObject
        assertEquals(n.str("winner"), list(n, "notes").map(::key).max().fileId)
    }

    @Test
    fun confirmation() {
        for (c in v.getValue("confirmation").jsonArray.map { it.jsonObject }) {
            val got = DriveFormat.confirms(
                c.getValue("sentSize").jsonPrimitive.long, c.str("sentSha"),
                c.getValue("storedSize").jsonPrimitive.long, c.getValue("storedSha").jsonPrimitive.contentOrNull,
            )
            assertEquals(c.getValue("confirmed").jsonPrimitive.boolean, got, c.toString())
        }
    }

    @Test
    fun layoutAndTags() {
        val l = v.getValue("layout").jsonObject
        assertEquals(DriveFormat.ROOT_FOLDER_NAME, l.str("rootFolderName"))
        assertEquals(DriveFormat.DEFAULT_LIBRARY_TITLE, l.str("defaultLibraryTitle"))
        assertEquals(DriveFormat.FOLDER_COLOR, l.str("folderColorRgb"))
        assertEquals(DriveFormat.READ_ME_NAME, l.str("readMeName"))
        val t = l.getValue("tags").jsonObject
        assertEquals(DriveFormat.Tag.KIND, t.str("kindKey"))
        assertEquals(DriveFormat.Tag.LIBRARY_ID, t.str("libraryIdKey"))
        assertEquals(DriveFormat.Tag.ROOT, t.str("root"))
        assertEquals(DriveFormat.Tag.LIBRARY, t.str("library"))
        assertEquals(DriveFormat.Tag.HEADER, t.str("header"))
        assertEquals(DriveFormat.Tag.README, t.str("readme"))
        for (c in list(l, "libraryIds")) {
            assertEquals(c.getValue("valid").jsonPrimitive.boolean, DriveFormat.isLibraryId(c.str("id")), c.toString())
        }
        assertTrue(DriveFormat.isLibraryId(DriveFormat.newLibraryId()))
        for (f in list(l, "folders")) {
            val tags = f.getValue("appProperties").jsonObject.mapValues { it.value.jsonPrimitive.content }
            assertEquals(f.getValue("isLibrary").jsonPrimitive.boolean, DriveFormat.libraryId(tags) != null, f.toString())
        }
    }

    @Test
    fun parts() {
        val p = v.getValue("parts").jsonObject
        assertEquals(DriveFormat.PART_LIMIT, p.getValue("limit").jsonPrimitive.long)
        assertEquals(PartLayout.partSize(DriveFormat.PART_LIMIT), p.getValue("partSize").jsonPrimitive.long)
        for (c in list(p, "cases")) {
            val layout = PartLayout.forUpload(c.getValue("size").jsonPrimitive.long, DriveFormat.PART_LIMIT)
            assertEquals(c.getValue("parts").jsonPrimitive.int, layout.partCount, c.toString())
        }
    }
}
