package app.lelvo.android.index

import android.content.ContentValues
import android.database.sqlite.SQLiteDatabase
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import app.lelvo.core.index.ItemStatus
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.data.index.IndexDatabase
import app.lelvo.data.index.LibraryStore
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Verifies Room AutoMigration 5 -> 6 against a real v5 SQLite database created with the exact
 * v5 schema (`schemas/app.lelvo.data.index.IndexDatabase/5.json`): every row is kept with
 * `provider = 'telegram'` and `object_id = ''`, and an unknown provider row is skipped on read.
 */
@RunWith(AndroidJUnit4::class)
class IndexDatabaseMigrationTest {
    private val context get() = InstrumentationRegistry.getInstrumentation().targetContext
    private val dbName = "migration-v5-v6-test.db"

    @After
    fun tearDown() {
        context.deleteDatabase(dbName)
    }

    @Test
    fun migrate5To6KeepsEveryRowWithTelegramProviderAndSkipsUnknownProviderRow() {
        context.deleteDatabase(dbName)
        val dbFile = context.getDatabasePath(dbName)
        dbFile.parentFile?.mkdirs()

        // 1. Build a real v5 database matching schemas/.../5.json verbatim.
        SQLiteDatabase.openOrCreateDatabase(dbFile, null).use { sqlite ->
            sqlite.execSQL(
                "CREATE TABLE IF NOT EXISTS `items` (`id` TEXT NOT NULL, `local_id` TEXT, `sha256` TEXT NOT NULL, " +
                    "`status` TEXT NOT NULL, `created_at` INTEGER, `kind` TEXT NOT NULL, `filename` TEXT NOT NULL, " +
                    "`width` INTEGER NOT NULL, `height` INTEGER NOT NULL, `duration` REAL, `file_size` INTEGER NOT NULL, " +
                    "`favorite` INTEGER NOT NULL, `locked` INTEGER NOT NULL DEFAULT 0, `hidden` INTEGER NOT NULL, " +
                    "`latitude` REAL, `longitude` REAL, `uploaded_at` INTEGER, `verified_at` INTEGER, " +
                    "`extras` TEXT NOT NULL, PRIMARY KEY(`id`))",
            )
            sqlite.execSQL("CREATE INDEX IF NOT EXISTS `index_items_local_id` ON `items` (`local_id`)")
            sqlite.execSQL("CREATE INDEX IF NOT EXISTS `index_items_sha256` ON `items` (`sha256`)")
            sqlite.execSQL("CREATE INDEX IF NOT EXISTS `index_items_status` ON `items` (`status`)")
            sqlite.execSQL("CREATE INDEX IF NOT EXISTS `index_items_created_at` ON `items` (`created_at`)")
            sqlite.execSQL("CREATE TABLE IF NOT EXISTS `trash_notes` (`message_id` INTEGER NOT NULL, `date` INTEGER NOT NULL, `op` TEXT NOT NULL, `ids` TEXT NOT NULL, PRIMARY KEY(`message_id`))")
            sqlite.execSQL("CREATE TABLE IF NOT EXISTS `meta_notes` (`message_id` INTEGER NOT NULL, `date` INTEGER NOT NULL, `op` TEXT NOT NULL, `ids` TEXT NOT NULL, `album` TEXT, PRIMARY KEY(`message_id`))")
            sqlite.execSQL("CREATE TABLE IF NOT EXISTS `meta` (`key` TEXT NOT NULL, `value` TEXT NOT NULL, PRIMARY KEY(`key`))")
            sqlite.execSQL("CREATE TABLE IF NOT EXISTS `no_backup` (`key` TEXT NOT NULL, PRIMARY KEY(`key`))")
            sqlite.execSQL("CREATE TABLE IF NOT EXISTS `trash_outbox` (`item_id` TEXT NOT NULL, `chat_id` INTEGER NOT NULL, `op` TEXT NOT NULL, PRIMARY KEY(`item_id`))")
            sqlite.execSQL("CREATE TABLE IF NOT EXISTS `meta_outbox` (`item_id` TEXT NOT NULL, `key` TEXT NOT NULL, `chat_id` INTEGER NOT NULL, `value` INTEGER NOT NULL, PRIMARY KEY(`item_id`, `key`))")
            sqlite.execSQL("CREATE TABLE IF NOT EXISTS `phone_favorite` (`item_id` TEXT NOT NULL, `value` INTEGER NOT NULL, PRIMARY KEY(`item_id`))")
            sqlite.execSQL("CREATE TABLE IF NOT EXISTS `ignored_assets` (`local_id` TEXT NOT NULL, `reason` TEXT NOT NULL, `modified` TEXT NOT NULL, `ignored_at` INTEGER NOT NULL, PRIMARY KEY(`local_id`))")
            sqlite.execSQL("CREATE TABLE IF NOT EXISTS room_master_table (id INTEGER PRIMARY KEY,identity_hash TEXT)")
            sqlite.execSQL("INSERT OR REPLACE INTO room_master_table (id,identity_hash) VALUES(42, '8dc15495087f376c2ba16c0bad37e9a9')")

            fun insertV5Item(id: String, msgId: Long, filename: String, kind: String) {
                val extras = """{"e":{"o":1},"enc":1,"p":{"o":[{"f":"r-$msgId","m":$msgId,"s":2048,"u":"u-$msgId"}]}}"""
                val cv = ContentValues().apply {
                    put("id", id)
                    put("local_id", "local-$id")
                    put("sha256", "sha-$id")
                    put("status", ItemStatus.BackedUp.code)
                    put("created_at", 1_700_000_000_000L + msgId)
                    put("kind", kind)
                    put("filename", filename)
                    put("width", 1920)
                    put("height", 1080)
                    put("file_size", 2048L)
                    put("favorite", 0)
                    put("locked", 0)
                    put("hidden", 0)
                    put("uploaded_at", 1_700_000_100_000L)
                    put("extras", extras)
                }
                sqlite.insertOrThrow("items", null, cv)
            }

            insertV5Item("v5-photo-1", 1001L, "IMG_1001.JPG", "photo")
            insertV5Item("v5-video-2", 1002L, "VID_1002.MP4", "video")
            sqlite.version = 5
        }

        // 2. Open with Room v6: runs AutoMigration(5, 6) and Room's full v6 schema validation.
        val store = LibraryStore(IndexDatabase.open(context, dbName))
        try {
            runBlocking {
                val items = store.allItems().associateBy { it.id }
                assertEquals(2, items.size)
                val photo = items.getValue("v5-photo-1")
                val orig = photo.parts.getValue("o").single()
                assertEquals(StorageKind.Telegram, orig.provider)
                assertEquals("1001", orig.objectId)
                assertEquals(1001L, orig.messageId)
                assertEquals("VID_1002.MP4", items.getValue("v5-video-2").filename)
            }
        } finally {
            store.close()
        }

        // 3. Verify the SQLite schema is now v6, every migrated row has provider='telegram' and object_id='',
        //    then insert a row with an unknown future provider to verify LibraryStore.toItem skips the whole row.
        SQLiteDatabase.openDatabase(dbFile.path, null, SQLiteDatabase.OPEN_READWRITE).use { sqlite ->
            assertEquals(6, sqlite.version)
            val cols = HashMap<String, Pair<String, String>>()
            sqlite.rawQuery("SELECT id, provider, object_id FROM items ORDER BY id", null).use { c ->
                while (c.moveToNext()) cols[c.getString(0)] = c.getString(1) to c.getString(2)
            }
            assertEquals(2, cols.size)
            assertEquals("telegram" to "", cols["v5-photo-1"])
            assertEquals("telegram" to "", cols["v5-video-2"])

            val futureExtras = """{"e":{"o":1},"enc":1,"p":{"o":[{"f":"","m":0,"oid":"s3-1","pr":"s3","s":4096,"u":""}]}}"""
            sqlite.execSQL(
                "INSERT INTO items (id, local_id, sha256, status, created_at, kind, filename, width, height, duration, " +
                    "file_size, favorite, locked, hidden, latitude, longitude, uploaded_at, verified_at, provider, object_id, extras) " +
                    "VALUES ('future-1', NULL, 'sha-f', 'backedUp', 1700000000000, 'photo', 'IMG_F.JPG', 100, 100, NULL, " +
                    "4096, 0, 0, 0, NULL, NULL, 1700000000000, NULL, 'telegram', 's3-1', ?)",
                arrayOf(futureExtras),
            )
        }

        val reopened = LibraryStore(IndexDatabase.open(context, dbName))
        try {
            runBlocking {
                assertNull(reopened.item("future-1"))
                assertNotNull(reopened.item("v5-photo-1"))
                assertEquals(2, reopened.allItems().size)
            }
        } finally {
            reopened.close()
        }
    }
}
