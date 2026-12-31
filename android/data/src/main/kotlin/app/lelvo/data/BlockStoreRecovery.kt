package app.lelvo.data

import android.content.Context
import app.lelvo.core.support.AppLog
import com.google.android.gms.auth.blockstore.Blockstore
import com.google.android.gms.auth.blockstore.DeleteBytesRequest
import com.google.android.gms.auth.blockstore.RetrieveBytesRequest
import com.google.android.gms.auth.blockstore.StoreBytesData
import com.google.android.gms.tasks.Task
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * End-to-end encrypted cloud backup for recovery keys on Android via Google Play Services Block Store.
 *
 * When the user has a Google account with Android E2EE backup and a screen lock enabled, Block Store encrypts these
 * bytes with their device lock screen and restores them automatically on a new Android phone — matching iCloud
 * Keychain on iOS/macOS. On phones without Play Services (or with E2EE backup off), every call degrades cleanly to
 * no-op / null so local hardware-backed [SecretStore] continues working without errors.
 */
class BlockStoreRecovery(context: Context) {
    private val client = runCatching { Blockstore.getClient(context.applicationContext) }.getOrNull()

    /** True when Google Play Services reports end-to-end encrypted cloud backup is available on this phone. */
    suspend fun isCloudBackupAvailable(): Boolean {
        val c = client ?: return false
        return runCatching { c.isEndToEndEncryptionAvailable.await() }.getOrDefault(false)
    }

    /**
     * Stores [bytes] under [keyName] in Block Store with cloud backup enabled when E2EE is available.
     * Returns true when backed up to cloud-synced Block Store, false when unavailable or failed.
     */
    suspend fun save(keyName: String, bytes: ByteArray): Boolean {
        val c = client ?: return false
        return try {
            val cloud = runCatching { c.isEndToEndEncryptionAvailable.await() }.getOrDefault(false)
            val data = StoreBytesData.Builder()
                .setKey(keyName)
                .setBytes(bytes)
                .setShouldBackupToCloud(cloud)
                .build()
            c.storeBytes(data).await()
            cloud
        } catch (e: Exception) {
            AppLog.warn("Block Store save skipped (${e.javaClass.simpleName})")
            false
        }
    }

    /** Retrieves bytes stored under [keyName] from Block Store (including cloud-restored entries on a new phone). */
    suspend fun read(keyName: String): ByteArray? {
        val c = client ?: return null
        return try {
            val request = RetrieveBytesRequest.Builder()
                .setKeys(listOf(keyName))
                .build()
            val response = c.retrieveBytes(request).await()
            response.blockstoreDataMap[keyName]?.bytes?.takeIf { it.isNotEmpty() }
        } catch (e: Exception) {
            AppLog.warn("Block Store read skipped (${e.javaClass.simpleName})")
            null
        }
    }

    /** Checks which of [keyNames] currently exist in Block Store without exposing values. */
    suspend fun existingKeys(keyNames: Collection<String>): Set<String> {
        val c = client ?: return emptySet()
        if (keyNames.isEmpty()) return emptySet()
        return try {
            val request = RetrieveBytesRequest.Builder()
                .setKeys(keyNames.toList())
                .build()
            val response = c.retrieveBytes(request).await()
            response.blockstoreDataMap
                .filterValues { it.bytes.isNotEmpty() }
                .keys
        } catch (e: Exception) {
            AppLog.warn("Block Store check skipped (${e.javaClass.simpleName})")
            emptySet()
        }
    }

    suspend fun delete(keyName: String) {
        val c = client ?: return
        try {
            val request = DeleteBytesRequest.Builder()
                .setKeys(listOf(keyName))
                .build()
            c.deleteBytes(request).await()
        } catch (e: Exception) {
            AppLog.warn("Block Store delete skipped (${e.javaClass.simpleName})")
        }
    }
}

private suspend fun <T> Task<T>.await(): T = suspendCancellableCoroutine { cont ->
    addOnSuccessListener { result -> if (cont.isActive) cont.resume(result) }
    addOnFailureListener { e -> if (cont.isActive) cont.resumeWithException(e) }
    addOnCanceledListener { cont.cancel() }
}
