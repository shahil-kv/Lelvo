package app.lelvo.core.backup

import app.lelvo.core.crypto.FileCrypto
import app.lelvo.core.format.JsonIO
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull
import java.io.File
import java.util.Base64

/**
 * A part kept on disk until its provider confirms it, so an upload resumed after the app was killed sends exactly
 * the bytes the saved session started with (Drive, phase-3-drive.md). An encrypted part made again would differ:
 * CGFE seals each chunk with a new nonce. The record says where encryption got to after the part ([after]), so the
 * next part continues the same ciphertext with the same salt.
 *
 * The part file is complete before its record is written, so a record always describes a whole file.
 */
data class KeptPart(
    val size: Long,
    /** SHA-256 (lowercase hex) of the part's bytes; the provider's resumable session is keyed by it. */
    val sha256: String,
    /** Offset of the part in the stored stream. */
    val base: Long,
    val partCount: Int,
    /** The resource's plaintext hash: a changed photo never reuses old bytes. */
    val plaintextHash: String,
    val encrypted: Boolean,
    /** The CGFE salt of the file these bytes belong to. */
    val fileSalt: ByteArray?,
    /** Where encryption stands after this part. */
    val after: FileCrypto.ResumePoint?,
) {
    data class Key(
        val itemId: String,
        val role: String,
        val index: Int,
    ) {
        val fileName: String
            get() {
                val safe = { s: String -> s.filter { it.isLetterOrDigit() || it == '-' } }
                return "${safe(itemId)}.${safe(role)}.$index"
            }
    }

    /**
     * True when these kept bytes are exactly the part the upload needs now. [continuing] is where this upload's
     * ciphertext stands right now (null for the first part): a later part must belong to the same ciphertext.
     */
    fun matches(
        size: Long,
        base: Long,
        partCount: Int,
        plaintextHash: String,
        encrypted: Boolean,
        continuing: FileCrypto.ResumePoint?,
    ): Boolean {
        if (this.size != size ||
            this.base != base ||
            this.partCount != partCount ||
            this.plaintextHash != plaintextHash ||
            this.encrypted != encrypted ||
            sha256.length != 64
        ) {
            return false
        }
        if (!encrypted) return true
        if (base == 0L) return continuing == null
        val salt = fileSalt ?: return false
        return continuing != null &&
            continuing.cipherOffset == base &&
            continuing.plaintextHash == plaintextHash &&
            continuing.fileSalt.contentEquals(salt)
    }

    override fun equals(other: Any?): Boolean = other is KeptPart &&
        size == other.size &&
        sha256 == other.sha256 &&
        base == other.base &&
        partCount == other.partCount &&
        plaintextHash == other.plaintextHash &&
        encrypted == other.encrypted &&
        (fileSalt?.contentEquals(other.fileSalt) ?: (other.fileSalt == null)) &&
        after == other.after

    override fun hashCode(): Int {
        var r = size.hashCode()
        r = 31 * r + sha256.hashCode()
        r = 31 * r + base.hashCode()
        r = 31 * r + partCount
        r = 31 * r + plaintextHash.hashCode()
        r = 31 * r + encrypted.hashCode()
        r = 31 * r + (fileSalt?.contentHashCode() ?: 0)
        r = 31 * r + (after?.hashCode() ?: 0)
        return r
    }

    companion object {
        /** Resumable sessions last about a week; older kept parts are useless. */
        const val MAX_AGE_MS: Long = 7L * 24L * 3600L * 1000L

        internal fun folder(staging: File): File = File(staging, "kept")

        fun partFile(key: Key, staging: File): File = File(folder(staging), "${key.fileName}.part")

        internal fun recordFile(key: Key, staging: File): File = File(folder(staging), "${key.fileName}.json")

        /** The record, when both it and a part file of its size are there. */
        fun load(key: Key, staging: File): KeptPart? {
            val recFile = recordFile(key, staging)
            if (!recFile.isFile) return null
            val kept = runCatching { decode(recFile.readText(Charsets.UTF_8)) }.getOrNull() ?: return null
            val pFile = partFile(key, staging)
            if (!pFile.isFile || pFile.length() != kept.size) return null
            return kept
        }

        /** Moves the finished part into the kept folder, then writes its record atomically. Returns the part's new place. */
        fun save(part: File, key: Key, staging: File, record: KeptPart): File {
            val dir = folder(staging)
            dir.mkdirs()
            remove(key, staging)
            val dst = partFile(key, staging)
            if (!part.renameTo(dst)) {
                part.copyTo(dst, overwrite = true)
                part.delete()
            }
            val rec = recordFile(key, staging)
            val tmpRec = File(dir, "${key.fileName}.json.tmp")
            tmpRec.writeText(encode(record), Charsets.UTF_8)
            if (!tmpRec.renameTo(rec)) {
                tmpRec.copyTo(rec, overwrite = true)
                tmpRec.delete()
            }
            return dst
        }

        fun remove(key: Key, staging: File) {
            recordFile(key, staging).delete()
            partFile(key, staging).delete()
        }

        /** Removes kept parts older than a session lasts. Cheap: the folder holds at most a few files. */
        fun prune(staging: File, nowMs: Long = System.currentTimeMillis()) {
            val dir = folder(staging)
            val entries = dir.listFiles() ?: return
            for (file in entries) {
                if (nowMs - file.lastModified() > MAX_AGE_MS) {
                    file.delete()
                }
            }
        }

        internal fun encode(kept: KeptPart): String {
            val fields = mutableListOf(
                "size" to JsonIO.num(kept.size),
                "sha256" to JsonIO.str(kept.sha256),
                "base" to JsonIO.num(kept.base),
                "partCount" to JsonIO.num(kept.partCount.toLong()),
                "plaintextHash" to JsonIO.str(kept.plaintextHash),
                "encrypted" to JsonPrimitive(kept.encrypted),
            )
            if (kept.fileSalt != null) {
                fields += "fileSalt" to JsonIO.str(Base64.getEncoder().encodeToString(kept.fileSalt))
            }
            if (kept.after != null) {
                val afterFields = mutableListOf(
                    "cipherOffset" to JsonIO.num(kept.after.cipherOffset),
                    "chunkSize" to JsonIO.num(kept.after.chunkSize.toLong()),
                    "fileSalt" to JsonIO.str(Base64.getEncoder().encodeToString(kept.after.fileSalt)),
                    "plaintextHash" to JsonIO.str(kept.after.plaintextHash),
                )
                if (kept.after.nonce != null) {
                    afterFields += "nonce" to JsonIO.str(Base64.getEncoder().encodeToString(kept.after.nonce))
                }
                fields += "after" to JsonIO.obj(*afterFields.toTypedArray())
            }
            return JsonIO.obj(*fields.toTypedArray()).toString()
        }

        internal fun decode(text: String): KeptPart? {
            val obj = JsonIO.parseObject(text) ?: return null
            val size = (obj["size"] as? JsonPrimitive)?.longOrNull ?: return null
            val sha256 = (obj["sha256"] as? JsonPrimitive)?.contentOrNull ?: return null
            val base = (obj["base"] as? JsonPrimitive)?.longOrNull ?: return null
            val partCount = (obj["partCount"] as? JsonPrimitive)?.intOrNull ?: return null
            val plaintextHash = (obj["plaintextHash"] as? JsonPrimitive)?.contentOrNull ?: return null
            val encrypted = (obj["encrypted"] as? JsonPrimitive)?.booleanOrNull ?: return null
            val fileSalt = (obj["fileSalt"] as? JsonPrimitive)?.contentOrNull?.let {
                runCatching { Base64.getDecoder().decode(it) }.getOrNull()
            }
            val afterObj = obj["after"] as? JsonObject
            val after = if (afterObj != null) {
                val cipherOffset = (afterObj["cipherOffset"] as? JsonPrimitive)?.longOrNull ?: return null
                val chunkSize = (afterObj["chunkSize"] as? JsonPrimitive)?.intOrNull ?: return null
                val saltB64 = (afterObj["fileSalt"] as? JsonPrimitive)?.contentOrNull ?: return null
                val salt = runCatching { Base64.getDecoder().decode(saltB64) }.getOrNull() ?: return null
                val pHash = (afterObj["plaintextHash"] as? JsonPrimitive)?.contentOrNull ?: return null
                val nonce = (afterObj["nonce"] as? JsonPrimitive)?.contentOrNull?.let {
                    runCatching { Base64.getDecoder().decode(it) }.getOrNull() ?: return null
                }
                FileCrypto.ResumePoint(cipherOffset, chunkSize, salt, nonce, pHash)
            } else {
                null
            }
            return KeptPart(
                size = size,
                sha256 = sha256,
                base = base,
                partCount = partCount,
                plaintextHash = plaintextHash,
                encrypted = encrypted,
                fileSalt = fileSalt,
                after = after,
            )
        }
    }
}
