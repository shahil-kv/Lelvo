package app.lelvo.data

import android.content.Context
import android.os.Build
import app.lelvo.core.crypto.FileCrypto
import app.lelvo.core.crypto.Hashing
import app.lelvo.core.format.DeviceLog
import app.lelvo.core.format.DriveFormat
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.LibraryLocation
import app.lelvo.core.storage.ObjectMeta
import app.lelvo.core.storage.ObjectRef
import app.lelvo.core.storage.OutgoingObject
import app.lelvo.core.storage.StorageConfirmation
import app.lelvo.core.storage.StorageError
import app.lelvo.core.storage.StoredObject
import app.lelvo.core.support.AppLog
import app.lelvo.data.storage.ActiveStorage
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import java.io.File
import java.security.MessageDigest
import java.util.UUID

/**
 * Tracks devices using the active Lelvo library on Android (100% per-library, zero servers, encrypted with `captionKey`).
 * Mirrors iOS `LinkedDevicesService.swift` and respects Telegram (7-day throttle) and cloud folders (24-hour throttle),
 * deleting each device's previous heartbeat so every active device leaves at most one tiny note.
 */
class LinkedDevicesService(
    private val context: Context,
    private val library: LibraryService,
    private val storage: ActiveStorage,
    private val appVersion: String,
    private val onRevokedCurrentDevice: () -> Unit = {},
) {
    private val prefs = context.getSharedPreferences("linked_devices", Context.MODE_PRIVATE)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }

    private val _devices = MutableStateFlow<List<DeviceLog.Device>>(emptyList())
    val devices: StateFlow<List<DeviceLog.Device>> = _devices.asStateFlow()

    private val _refreshing = MutableStateFlow(false)
    val refreshing: StateFlow<Boolean> = _refreshing.asStateFlow()

    @Volatile private var activePublishJob: Job? = null

    private data class StoredRef(val provider: String, val id: String)

    private data class StoredEntry(
        val payload: DeviceLog.Payload,
        val ref: StoredRef,
        val dateEpochSec: Long,
    )

    private data class PersistedState(
        val entries: List<StoredEntry> = emptyList(),
        val lastPublishedEpochSec: Long? = null,
        val unlockedEpochSec: Long? = null,
    )

    /** Stable random per-install identifier (never a hardware serial or personal identifier). */
    val currentDeviceId: String
        get() {
            val existing = prefs.getString(KEY_INSTALL_ID, null)
            if (!existing.isNullOrEmpty()) return existing
            val fresh = UUID.randomUUID().toString().replace("-", "").take(16).lowercase()
            prefs.edit().putString(KEY_INSTALL_ID, fresh).apply()
            return fresh
        }

    /** Generic device model name (e.g. "Pixel 9", "Galaxy S25") — never a personal name. */
    val currentDeviceName: String
        get() {
            val model = Build.MODEL?.trim().orEmpty()
            val brand = Build.MANUFACTURER?.trim().orEmpty()
            if (model.isEmpty()) return "Android"
            if (brand.isNotEmpty() && !model.startsWith(brand, ignoreCase = true) && !brand.equals("google", ignoreCase = true)) {
                return "${brand.replaceFirstChar { it.uppercase() }} $model".take(40)
            }
            return model.take(40)
        }

    fun reloadForCurrentLibrary() {
        val loc = library.location
        if (loc == null || !library.isUnlocked) {
            _devices.value = emptyList()
            return
        }
        val state = loadState(loc.key)
        _devices.value = resolvedDevices(state, includeLocalFallback = true)
    }

    fun recordLocalUnlock(location: LibraryLocation) {
        val now = System.currentTimeMillis() / 1000L
        val state = loadState(location.key).copy(unlockedEpochSec = now)
        saveState(location.key, state)
        reloadForCurrentLibrary()
        scheduleHeartbeatIfNeeded()
    }

    /** Ingests `CGD1:`/`CGD1E:` objects discovered during any normal library scan (zero extra network calls). */
    fun ingest(objects: List<StoredObject>, full: Boolean, location: LibraryLocation, captionKey: ByteArray?) {
        val parsed = ArrayList<StoredEntry>()
        for (obj in objects) {
            val payload = DeviceLog.parseCaption(obj.meta.caption, captionKey) ?: continue
            parsed += StoredEntry(
                payload = payload,
                ref = StoredRef(obj.ref.provider.name, obj.ref.id),
                dateEpochSec = obj.date.epochSecond,
            )
        }
        val current = loadState(location.key)
        val merged = if (full) {
            parsed
        } else if (parsed.isNotEmpty()) {
            val byRef = LinkedHashMap<String, StoredEntry>()
            for (e in current.entries) byRef["${e.ref.provider}:${e.ref.id}"] = e
            for (e in parsed) byRef["${e.ref.provider}:${e.ref.id}"] = e
            byRef.values.toList()
        } else {
            current.entries
        }
        val updated = current.copy(entries = merged)
        saveState(location.key, updated)

        val snap = DeviceLog.reduce(toCoreEntries(updated.entries), currentDeviceId, updated.unlockedEpochSec)
        if (library.location?.key == location.key) {
            _devices.value = resolvedDevices(updated, includeLocalFallback = true)
            if (snap.currentDeviceRevoked) {
                onRevokedCurrentDevice()
            } else {
                scheduleHeartbeatIfNeeded()
            }
        }
    }

    fun scheduleHeartbeatIfNeeded(force: Boolean = false) {
        val loc = library.location ?: return
        if (!library.isUnlocked) return
        val state = loadState(loc.key)
        val now = System.currentTimeMillis() / 1000L
        if (!force && !DeviceLog.shouldPublishHeartbeat(state.lastPublishedEpochSec, now, loc.kind)) return
        if (activePublishJob?.isActive == true) return
        activePublishJob = scope.launch {
            publishHeartbeat(loc)
        }
    }

    suspend fun refresh(scanRecent: suspend () -> Unit) {
        val loc = library.location
        if (loc == null || !library.isUnlocked) {
            _devices.value = emptyList()
            return
        }
        _refreshing.value = true
        try {
            runCatching { scanRecent() }
            val state = loadState(loc.key)
            val now = System.currentTimeMillis() / 1000L
            if (DeviceLog.shouldPublishHeartbeat(state.lastPublishedEpochSec, now, loc.kind)) {
                publishHeartbeat(loc)
            }
            reloadForCurrentLibrary()
        } finally {
            _refreshing.value = false
        }
    }

    /** Soft remote sign-out: posts an encrypted `revoke` note for [device] and deletes its old heartbeat object(s). */
    suspend fun removeDevice(device: DeviceLog.Device) = withContext(Dispatchers.IO) {
        if (device.id == currentDeviceId) return@withContext
        val loc = library.location ?: throw LibraryException.noLibrary
        if (!library.isUnlocked) throw LibraryException.wrongPassphrase
        val now = System.currentTimeMillis() / 1000L
        val payload = DeviceLog.Payload(op = DeviceLog.Op.REVOKE.wire, id = device.id, ts = now)
        val ref = uploadNote(payload, loc)
        if (device.refs.isNotEmpty()) {
            runCatching { storage.current()?.delete(device.refs) }
        }
        val state = loadState(loc.key)
        val kept = state.entries.filterNot { it.payload.id == device.id && it.payload.opEnum == DeviceLog.Op.SEEN }
        val updated = state.copy(
            entries = kept + StoredEntry(payload, StoredRef(ref.provider.name, ref.id), now),
        )
        saveState(loc.key, updated)
        if (library.location?.key == loc.key) {
            _devices.value = resolvedDevices(updated, includeLocalFallback = true)
        }
    }

    suspend fun removeCurrentDeviceBeforeLeaving() = withContext(Dispatchers.IO) {
        val loc = library.location ?: return@withContext
        if (!library.isUnlocked) return@withContext
        val state = loadState(loc.key)
        val mine = toCoreEntries(state.entries)
            .filter { it.payload.id == currentDeviceId && it.payload.opEnum == DeviceLog.Op.SEEN }
            .map { it.ref }
        if (mine.isEmpty()) return@withContext
        withTimeoutOrNull(5_000L) {
            runCatching { storage.current()?.delete(mine) }
        }
    }

    private suspend fun publishHeartbeat(location: LibraryLocation) {
        if (library.location?.key != location.key || !library.isUnlocked) return
        val now = System.currentTimeMillis() / 1000L
        val payload = DeviceLog.Payload(
            op = DeviceLog.Op.SEEN.wire,
            id = currentDeviceId,
            name = currentDeviceName,
            os = DeviceLog.Platform.ANDROID.wire,
            app = appVersion,
            ts = now,
        )
        try {
            val oldState = loadState(location.key)
            val oldRefs = toCoreEntries(oldState.entries)
                .filter { it.payload.id == currentDeviceId && it.payload.opEnum == DeviceLog.Op.SEEN }
                .map { it.ref }

            val newRef = uploadNote(payload, location)
            val stale = oldRefs.filter { it != newRef }
            if (stale.isNotEmpty()) {
                runCatching { storage.current()?.delete(stale) }
            }

            val latest = loadState(location.key)
            val kept = latest.entries.filterNot { it.payload.id == currentDeviceId && it.payload.opEnum == DeviceLog.Op.SEEN }
            val updated = latest.copy(
                entries = kept + StoredEntry(payload, StoredRef(newRef.provider.name, newRef.id), now),
                lastPublishedEpochSec = now,
            )
            saveState(location.key, updated)
            if (library.location?.key == location.key) {
                _devices.value = resolvedDevices(updated, includeLocalFallback = true)
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            AppLog.warn("Skipped device heartbeat (${e.javaClass.simpleName})")
        }
    }

    private suspend fun uploadNote(payload: DeviceLog.Payload, location: LibraryLocation): ObjectRef {
        val provider = storage.current() ?: throw StorageError.NoLibrary
        val keys = library.keys ?: throw LibraryException.wrongPassphrase
        val caption = DeviceLog.caption(payload, keys.captionKey)
        val plain = "{\"v\":1}".toByteArray(Charsets.UTF_8)
        val bytes = FileCrypto.encrypt(plain, keys.master)
        val tmpDir = File(context.cacheDir, "devnote-${UUID.randomUUID()}").apply { mkdirs() }
        val fileName = if (location is LibraryLocation.Telegram) "device.cge" else DriveFormat.newObjectName()
        val tmpFile = File(tmpDir, fileName)
        return try {
            tmpFile.writeBytes(bytes)
            val outgoing = OutgoingObject(
                name = fileName,
                file = tmpFile,
                size = bytes.size.toLong(),
                meta = ObjectMeta.Caption(caption),
                sha256 = Hashing.sha256Hex(bytes),
            )
            val stored = provider.put(outgoing) {}
            if (!StorageConfirmation.confirms(stored, outgoing, provider.limits.requiresChecksum)) {
                runCatching { provider.delete(listOf(stored.ref)) }
                throw StorageError.IntegrityMismatch
            }
            stored.ref
        } finally {
            tmpDir.deleteRecursively()
        }
    }

    private fun resolvedDevices(state: PersistedState, includeLocalFallback: Boolean): List<DeviceLog.Device> {
        val list = DeviceLog.reduce(toCoreEntries(state.entries), currentDeviceId, state.unlockedEpochSec).devices.toMutableList()
        if (includeLocalFallback && list.none { it.id == currentDeviceId }) {
            val now = System.currentTimeMillis() / 1000L
            list.add(
                0,
                DeviceLog.Device(
                    id = currentDeviceId,
                    name = currentDeviceName,
                    platform = DeviceLog.Platform.ANDROID,
                    appVersion = appVersion,
                    firstSeenEpochSec = state.unlockedEpochSec ?: now,
                    lastActiveEpochSec = now,
                    refs = emptyList(),
                ),
            )
        }
        return list
    }

    private fun toCoreEntries(stored: List<StoredEntry>): List<DeviceLog.Entry> = stored.mapNotNull { e ->
        val kind = runCatching { StorageKind.valueOf(e.ref.provider) }.getOrNull() ?: return@mapNotNull null
        DeviceLog.Entry(e.payload, ObjectRef(kind, e.ref.id), e.dateEpochSec)
    }

    private fun storageKey(locationKey: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(locationKey.toByteArray(Charsets.UTF_8))
        return "state_" + digest.take(12).joinToString("") { "%02x".format(it) }
    }

    private fun loadState(locationKey: String): PersistedState {
        val raw = prefs.getString(storageKey(locationKey), null) ?: return PersistedState()
        return runCatching {
            val obj = json.parseToJsonElement(raw).jsonObject
            val entries = obj["entries"]?.jsonArray?.mapNotNull { el ->
                val e = el.jsonObject
                val payload = e["payload"]?.jsonObject?.let(DeviceLog.Payload::fromJsonObject) ?: return@mapNotNull null
                val refObj = e["ref"]?.jsonObject ?: return@mapNotNull null
                val provider = refObj["provider"]?.jsonPrimitive?.content ?: return@mapNotNull null
                val id = refObj["id"]?.jsonPrimitive?.content ?: return@mapNotNull null
                val date = e["date"]?.jsonPrimitive?.longOrNull ?: payload.ts
                StoredEntry(payload, StoredRef(provider, id), date)
            } ?: emptyList()
            PersistedState(
                entries = entries,
                lastPublishedEpochSec = obj["lastPublished"]?.jsonPrimitive?.longOrNull,
                unlockedEpochSec = obj["unlockedAt"]?.jsonPrimitive?.longOrNull,
            )
        }.getOrElse { PersistedState() }
    }

    private fun saveState(locationKey: String, state: PersistedState) {
        val obj = buildJsonObject {
            put(
                "entries",
                buildJsonArray {
                    for (entry in state.entries) {
                        add(
                            buildJsonObject {
                                put("payload", entry.payload.toJsonObject())
                                put(
                                    "ref",
                                    buildJsonObject {
                                        put("provider", entry.ref.provider)
                                        put("id", entry.ref.id)
                                    },
                                )
                                put("date", entry.dateEpochSec)
                            },
                        )
                    }
                },
            )
            state.lastPublishedEpochSec?.let { put("lastPublished", it) }
            state.unlockedEpochSec?.let { put("unlockedAt", it) }
        }
        prefs.edit().putString(storageKey(locationKey), obj.toString()).apply()
    }

    private companion object {
        const val KEY_INSTALL_ID = "install_id"
    }
}
