package app.lelvo.core.format

import app.lelvo.core.crypto.CaptionBox
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.ObjectRef
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import java.util.Base64

/**
 * Per-library linked device presence and soft remote sign-out (zero-server, encrypted with `captionKey`).
 * Mirrors iOS `DeviceLog.swift` byte-for-byte so iOS, macOS, and Android read each other's device records.
 */
object DeviceLog {
    const val PLAIN_PREFIX = "CGD1:"
    const val ENCRYPTED_PREFIX = "CGD1E:"
    private const val CAPTION_AAD = "CGD1E"

    private val json = Json { ignoreUnknownKeys = true }

    /** Respects Telegram channel limits (7 days) while keeping cloud folders fresh daily (24 hours). */
    fun heartbeatIntervalSeconds(kind: StorageKind): Long = when (kind) {
        StorageKind.Telegram -> 7L * 86_400L
        else -> 86_400L
    }

    fun shouldPublishHeartbeat(lastPublishedEpochSec: Long?, nowEpochSec: Long, kind: StorageKind): Boolean {
        if (lastPublishedEpochSec == null) return true
        return (nowEpochSec - lastPublishedEpochSec) >= heartbeatIntervalSeconds(kind)
    }

    enum class Op(val wire: String) {
        SEEN("seen"),
        REVOKE("revoke");

        companion object {
            fun of(raw: String): Op? = entries.firstOrNull { it.wire == raw }
        }
    }

    enum class Platform(val wire: String, val label: String) {
        IOS("ios", "iPhone"),
        MACOS("macos", "Mac"),
        ANDROID("android", "Android");

        companion object {
            fun of(raw: String?): Platform? = entries.firstOrNull { it.wire == raw }
        }
    }

    data class Payload(
        val v: Int = 1,
        val op: String,
        val id: String,
        val name: String? = null,
        val os: String? = null,
        val app: String? = null,
        val ts: Long,
    ) {
        val opEnum: Op? get() = Op.of(op)
        val platformEnum: Platform? get() = Platform.of(os)

        fun toJsonObject(): JsonObject = buildJsonObject {
            put("v", v)
            put("op", op)
            put("id", id)
            name?.let { put("name", it) }
            os?.let { put("os", it) }
            app?.let { put("app", it) }
            put("ts", ts)
        }

        companion object {
            fun fromJsonObject(obj: JsonObject): Payload? {
                val v = obj["v"]?.jsonPrimitive?.intOrNull ?: return null
                val op = obj["op"]?.jsonPrimitive?.content ?: return null
                val id = obj["id"]?.jsonPrimitive?.content ?: return null
                val ts = obj["ts"]?.jsonPrimitive?.longOrNull ?: return null
                val name = (obj["name"] as? JsonPrimitive)?.takeIf { it.isString }?.content
                val os = (obj["os"] as? JsonPrimitive)?.takeIf { it.isString }?.content
                val app = (obj["app"] as? JsonPrimitive)?.takeIf { it.isString }?.content
                return Payload(v = v, op = op, id = id, name = name, os = os, app = app, ts = ts)
            }
        }
    }

    data class Entry(
        val payload: Payload,
        val ref: ObjectRef,
        val dateEpochSec: Long,
    )

    data class Device(
        val id: String,
        val name: String,
        val platform: Platform,
        val appVersion: String?,
        val firstSeenEpochSec: Long,
        val lastActiveEpochSec: Long,
        val refs: List<ObjectRef>,
    )

    data class Snapshot(
        val devices: List<Device>,
        val currentDeviceRevoked: Boolean,
    )

    fun isNote(caption: String): Boolean =
        caption.startsWith(PLAIN_PREFIX) || caption.startsWith(ENCRYPTED_PREFIX)

    fun caption(payload: Payload, captionKey: ByteArray?): String {
        val raw = payload.toJsonObject().toString().toByteArray(Charsets.UTF_8)
        if (captionKey == null) return PLAIN_PREFIX + raw.toString(Charsets.UTF_8)
        val sealed = CaptionBox.seal(raw, captionKey, CAPTION_AAD)
        return ENCRYPTED_PREFIX + Base64.getEncoder().encodeToString(sealed)
    }

    fun parseCaption(text: String, captionKey: ByteArray?): Payload? {
        val rawBytes = when {
            text.startsWith(PLAIN_PREFIX) -> {
                if (captionKey != null) return null
                text.substring(PLAIN_PREFIX.length).toByteArray(Charsets.UTF_8)
            }
            text.startsWith(ENCRYPTED_PREFIX) -> {
                val key = captionKey ?: return null
                val blob = runCatching { Base64.getDecoder().decode(text.substring(ENCRYPTED_PREFIX.length)) }.getOrNull()
                    ?: return null
                CaptionBox.openOrNull(blob, key, CAPTION_AAD) ?: return null
            }
            else -> return null
        }
        val obj = runCatching { json.parseToJsonElement(rawBytes.toString(Charsets.UTF_8)).jsonObject }.getOrNull()
            ?: return null
        val payload = Payload.fromJsonObject(obj) ?: return null
        if (payload.v != 1 || payload.opEnum == null || payload.id.isBlank()) return null
        return payload
    }

    fun reduce(
        entries: List<Entry>,
        currentDeviceId: String?,
        localUnlockedEpochSec: Long? = null,
    ): Snapshot {
        val byId = entries.groupBy { it.payload.id }
        val devices = ArrayList<Device>()
        var revokedCurrent = false

        for ((deviceId, group) in byId) {
            val seenEntries = group.filter { it.payload.opEnum == Op.SEEN }
            val revokeEntries = group.filter { it.payload.opEnum == Op.REVOKE }
            val newestRevokeTs = revokeEntries.maxOfOrNull { it.payload.ts }
            val latestSeen = seenEntries.maxWithOrNull(compareBy<Entry> { it.payload.ts }.thenBy { it.dateEpochSec })

            if (deviceId == currentDeviceId && newestRevokeTs != null) {
                if (localUnlockedEpochSec != null) {
                    if (newestRevokeTs > localUnlockedEpochSec) revokedCurrent = true
                } else if (latestSeen == null || newestRevokeTs >= latestSeen.payload.ts) {
                    revokedCurrent = true
                }
            }

            if (latestSeen == null) continue
            if (newestRevokeTs != null && newestRevokeTs >= latestSeen.payload.ts) continue

            val firstTs = seenEntries.minOfOrNull { it.payload.ts } ?: latestSeen.payload.ts
            val platform = latestSeen.payload.platformEnum ?: Platform.ANDROID
            val name = latestSeen.payload.name?.trim()?.ifEmpty { null } ?: platform.label
            devices += Device(
                id = deviceId,
                name = name,
                platform = platform,
                appVersion = latestSeen.payload.app,
                firstSeenEpochSec = firstTs,
                lastActiveEpochSec = latestSeen.payload.ts,
                refs = seenEntries.map { it.ref },
            )
        }

        devices.sortWith(
            compareByDescending<Device> { it.id == currentDeviceId }
                .thenByDescending { it.lastActiveEpochSec }
                .thenBy { it.name.lowercase() },
        )

        return Snapshot(devices = devices, currentDeviceRevoked = revokedCurrent)
    }
}
