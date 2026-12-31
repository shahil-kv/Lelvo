package app.lelvo.core.storage

import app.lelvo.core.backup.RunStopCause
import app.lelvo.core.backup.TelegramErrorKind
import app.lelvo.core.format.JsonFields
import app.lelvo.core.format.JsonIO
import app.lelvo.core.onboarding.StorageKind
import kotlinx.serialization.json.JsonObject
import java.io.File
import java.time.Instant
import kotlin.math.pow

// The storage-provider contract (docs/phase2/phase-2-storage-abstraction.md). Mirrors
// Packages/LelvoCore/Sources/LelvoCore/Storage/StorageProvider.swift. Providers only ever see CGFE
// ciphertext, opaque names and already-encrypted captions (D-010); the confirmation rule lives in
// `StorageConfirmation`, not in each provider, so no provider can relax it.

/** Wire name matching Swift's `StorageKind.rawValue` for cross-platform JSON (refs, conformance vectors). */
val StorageKind.wireName: String
    get() = when (this) {
        StorageKind.Telegram -> "telegram"
        StorageKind.OwnCloud -> "drive"
        StorageKind.S3 -> "s3"
        StorageKind.WebDAV -> "webdav"
        StorageKind.LelvoCloud -> "lelvoCloud"
    }

/** Parses a wire name produced by [StorageKind.wireName] or Swift's `StorageKind.rawValue`. */
fun storageKindFromWire(name: String): StorageKind? = when (name) {
    "telegram" -> StorageKind.Telegram
    "drive", "ownCloud", "owncloud" -> StorageKind.OwnCloud
    "s3" -> StorageKind.S3
    "webdav" -> StorageKind.WebDAV
    "lelvoCloud", "lelvocloud" -> StorageKind.LelvoCloud
    else -> null
}

/** What a provider can take at once. The engine never runs more than [parallelUploads] puts (Telegram: 2, AGENTS.md 3). */
data class ProviderLimits(
    val parallelUploads: Int,
    /** Largest single object; bigger resources are split (CLOUD_FORMAT §5). */
    val maxObjectSize: Long,
    val partSize: Long,
    /**
     * A part counts as stored only when the provider's SHA-256 matches the bytes sent, not size alone (Drive, format
     * v2). Telegram reports no checksum, so it stays size-only.
     */
    val requiresChecksum: Boolean = false,
)

/** One stored object. Telegram: the message id as text. Drive: the file id. */
data class ObjectRef(
    val provider: StorageKind,
    val id: String,
) {
    fun toJsonObject(): JsonObject = JsonIO.obj(
        "provider" to JsonIO.str(provider.wireName),
        "id" to JsonIO.str(id),
    )

    fun toJson(): String = toJsonObject().toString()

    /** The message id of a Telegram ref; null for any other provider. */
    val telegramMessageId: Long?
        get() = if (provider == StorageKind.Telegram) id.toLongOrNull() else null

    companion object {
        /** A Telegram document message in the library channel (CLOUD_FORMAT §3). */
        fun telegram(messageId: Long): ObjectRef = ObjectRef(provider = StorageKind.Telegram, id = messageId.toString())

        fun fromJson(obj: JsonObject): ObjectRef {
            val f = JsonFields(obj)
            val providerName = f.string("provider")
            val provider = storageKindFromWire(providerName)
                ?: throw IllegalArgumentException("Unknown storage provider: $providerName")
            return ObjectRef(provider = provider, id = f.string("id"))
        }

        fun fromJson(text: String): ObjectRef {
            val obj = JsonIO.parseObject(text)
                ?: throw IllegalArgumentException("Expected JSON object for ObjectRef")
            return fromJson(obj)
        }
    }
}

/** The `CG1`/`CG1E`/`CGT1`/`CGM1`/`CGX1` caption string, already encrypted in E2E libraries. */
sealed interface ObjectMeta {
    val caption: String

    data class Caption(override val caption: String) : ObjectMeta
}

data class OutgoingThumbnail(
    val file: File,
    val width: Int,
    val height: Int,
)

data class OutgoingObject(
    /** Opaque on every provider except old plain Telegram libraries (CLOUD_FORMAT §3). */
    val name: String,
    val file: File,
    /** Bytes the engine sends; the stored size must equal it. */
    val size: Long,
    val meta: ObjectMeta,
    /** SHA-256 (lowercase hex) of the bytes sent, checked when the provider reports one. */
    val sha256: String? = null,
    /**
     * A preview the provider may show next to the object (old plain Telegram libraries only: never set for
     * encrypted parts, whose preview would be plaintext). Providers without previews ignore it.
     */
    val thumbnail: OutgoingThumbnail? = null,
)

data class StoredObject(
    val ref: ObjectRef,
    val size: Long,
    /** SHA-256 (lowercase hex) when the provider reports one. Telegram reports size only. */
    val sha256: String?,
    val date: Instant,
    val meta: ObjectMeta,
    /** Provider handle for fast reads besides [ref]. Telegram: remote file id (CLOUD_FORMAT §7.1). Never logged. */
    val readHandle: String? = null,
    /** Provider stable id for the stored bytes. Telegram: unique file id. Never logged. */
    val contentId: String? = null,
    /** Handle for the provider's own preview when it made one (old plain Telegram libraries). Never logged. */
    val previewHandle: String? = null,
)

/** Size (and checksum, if known) of a stored object, returned by [StorageProvider.describe]. */
data class ObjectInfo(
    val size: Long,
    val sha256: String?,
)

/** Where a restore scan continues. Opaque to the engine: Telegram keeps a message id, Drive a page token. */
data class ListCursor(val value: String)

data class ObjectPage(
    val objects: List<StoredObject>,
    /** null only when the provider says the listing is complete. An empty page can still carry a next cursor. */
    val next: ListCursor?,
)

data class AccountSummary(
    val displayName: String,
    /** null when the provider has no quota to show (Telegram). */
    val freeBytes: Long?,
)

/** The library header line as stored (CLOUD_FORMAT §1). */
data class LibraryHeaderRecord(val lines: List<String>)

/** The canonical errors (CONTRACTS.md §3). Retry logic and messages switch on these, never on provider codes. */
sealed class StorageError(message: String) : Exception(message) {
    data object AuthExpired : StorageError("Auth expired")
    data object AuthRevoked : StorageError("Auth revoked")
    data object QuotaExceeded : StorageError("Quota exceeded")

    /** Wait exactly this long: Telegram `FLOOD_WAIT_X`, Drive backoff or `Retry-After`. */
    data class RateLimited(val retryAfterSeconds: Int) : StorageError("Rate limited (${retryAfterSeconds}s)")

    data object NetworkUnavailable : StorageError("Network unavailable")
    data object TransientServerError : StorageError("Transient server error")
    data object IntegrityMismatch : StorageError("Integrity mismatch")
    data object NotFound : StorageError("Not found")
    data object Cancelled : StorageError("Cancelled")

    /** The provider won't take this, and trying again won't change it (a frozen or restricted Telegram account). */
    data object Refused : StorageError("Refused")

    /** No library is set up on this device. Never means an object is gone. */
    data object NoLibrary : StorageError("No library")

    /** The library can't be written to any more (Telegram: channel deleted, left, no rights). Stops the run. */
    data object LibraryUnavailable : StorageError("Library unavailable")

    /** Waiting and trying again can fix it without the user doing anything. */
    val isRetryable: Boolean
        get() = when (this) {
            is RateLimited, NetworkUnavailable, TransientServerError -> true
            AuthExpired, AuthRevoked, QuotaExceeded, IntegrityMismatch, NotFound, Cancelled, Refused, NoLibrary, LibraryUnavailable -> false
        }

    /** The classification the backup job machine already uses, so existing FLOOD_WAIT and retry handling reads storage errors like Telegram's. */
    val telegramKind: TelegramErrorKind
        get() = when (this) {
            is RateLimited -> TelegramErrorKind.FloodWait(retryAfterSeconds)
            NetworkUnavailable, TransientServerError, IntegrityMismatch -> TelegramErrorKind.Transient
            AuthExpired, AuthRevoked -> TelegramErrorKind.Auth
            QuotaExceeded, NotFound, Cancelled, Refused, NoLibrary, LibraryUnavailable -> TelegramErrorKind.Permanent
        }

    /** Errors every file would hit, which stop the whole run ([RunStopCause]), like the Telegram ones do. */
    val runStopCause: RunStopCause?
        get() = when (this) {
            AuthExpired, AuthRevoked -> RunStopCause.SessionEnded
            LibraryUnavailable -> RunStopCause.ChannelUnavailable
            // Not NoLibrary: a provider pinned to a library says that after a switch, and the switch stops the run
            // itself. Stopping with "library unavailable" would show a problem with the new library that isn't there.
            QuotaExceeded -> RunStopCause.StorageFull
            else -> null
        }

    /** Plain user-facing sentence explaining what happened and what happens next. */
    val userMessage: String
        get() = when (this) {
            AuthExpired -> "You're signed out of your storage. Sign in again to keep backing up."
            AuthRevoked -> "Lelvo no longer has access to your storage. Sign in again to keep backing up."
            QuotaExceeded -> "Your storage is full. Free up space there, and backup continues."
            is RateLimited -> if (retryAfterSeconds > 0) {
                "Your storage asked Lelvo to slow down. It tries again in $retryAfterSeconds s."
            } else {
                "Your storage asked Lelvo to slow down. It tries again shortly."
            }
            NetworkUnavailable -> "Not connected. Lelvo tries again when you're online."
            TransientServerError -> "Your storage didn't answer. Lelvo tries again shortly."
            IntegrityMismatch -> "A file didn't arrive complete. It will be sent again."
            NotFound -> "That file is no longer in your library."
            Cancelled -> "Cancelled."
            Refused -> "Your storage refused this. Open it to see why."
            NoLibrary -> "No library is set up on this device."
            LibraryUnavailable -> "Lelvo can't add to your library any more. Open library settings to check it."
        }

    companion object {
        /** The Telegram classification the backup job machine already uses, in canonical terms. */
        fun fromTelegram(kind: TelegramErrorKind): StorageError = when (kind) {
            // Telegram's wait is exact; 0 would mean "back off", so a FLOOD_WAIT always waits at least a second.
            is TelegramErrorKind.FloodWait -> RateLimited(retryAfterSeconds = maxOf(1, kind.seconds))
            TelegramErrorKind.Transient -> TransientServerError
            TelegramErrorKind.Auth -> AuthExpired
            TelegramErrorKind.Permanent -> Refused
        }
    }
}

interface StorageProvider {
    val kind: StorageKind
    val limits: ProviderLimits

    /**
     * Creating a library and writing its header are part of each provider's setup, like sign-in:
     * Telegram pins a message and sets the description (CLOUD_FORMAT §1), Drive writes `library.cg`.
     * Reading is shared.
     */
    suspend fun readHeader(): LibraryHeaderRecord?
    suspend fun title(): String

    suspend fun put(obj: OutgoingObject, progress: (Long) -> Unit = {}): StoredObject
    suspend fun list(after: ListCursor? = null, pageSize: Int): ObjectPage
    suspend fun read(ref: ObjectRef, range: LongRange, priority: Int): ByteArray
    suspend fun download(ref: ObjectRef, to: File, progress: (Long) -> Unit = {})

    /** The refs still stored (Recently Deleted, Recover). */
    suspend fun exists(refs: List<ObjectRef>): Set<ObjectRef>

    /**
     * Objects created after [createdAfter], for quick delta scans (Drive). Never used to decide something is gone;
     * only a full [list] may. Providers without time-filtered listing fall back to [list].
     */
    suspend fun listCreatedAfter(
        createdAfter: Instant,
        after: ListCursor? = null,
        pageSize: Int = 1000,
    ): ObjectPage = list(after = after, pageSize = pageSize)

    /**
     * Size (and checksum) of a fully stored object; null when it is gone or not complete. Free Up Space
     * checks every part with this right before deleting a phone copy (CLOUD_FORMAT §8). Throws when the
     * provider can't say.
     */
    suspend fun describe(ref: ObjectRef): ObjectInfo?

    /**
     * [describe] for many refs at once; a ref that is gone or incomplete is left out. Providers that can answer for
     * many objects in a few calls do (Drive lists the folder: EDGE_CASES F8); the default asks one at a time.
     */
    suspend fun describeAll(refs: List<ObjectRef>): Map<ObjectRef, ObjectInfo> {
        val out = LinkedHashMap<ObjectRef, ObjectInfo>()
        for (ref in refs.toSet()) describe(ref)?.let { out[ref] = it }
        return out
    }

    /** Idempotent: deleting an object that is already gone succeeds. */
    suspend fun delete(refs: List<ObjectRef>)

    suspend fun account(): AccountSummary

    /**
     * The provider's clock, for Recently Deleted's 30 days (CLOUD_FORMAT §7.2). `null` when it isn't
     * known within [timeoutMs]: callers then never trust the device clock for a delete.
     */
    suspend fun serverTime(timeoutMs: Long = 0L): Instant?
    suspend fun signOut()

    /**
     * Removes the whole library, only at the user's request (Settings › Delete library, after they typed its name).
     * Telegram deletes the channel for everyone; Drive moves the library folder to Drive's trash, which Google empties
     * after 30 days (QUESTIONS Q14). Idempotent: a library that is already gone succeeds. iOS `removeLibrary()`.
     */
    suspend fun removeLibrary()
}

/** Telegram lets only the account that made a channel delete it for everyone. Nothing was deleted. */
class LibraryNotOwnedException : Exception("Only the account that made this library can delete it. Nothing was deleted.")

/** The "type the library's name" step of Delete library, as GitHub does for a repository (iOS `LibraryDeletionCheck`). */
object LibraryDeletionCheck {
    /**
     * True only when [typed] is the library's name exactly, apart from spaces at either end that a keyboard may add.
     * Case counts and nothing is guessed: a near miss must never delete a library. An empty name never matches.
     */
    fun nameMatches(typed: String, title: String): Boolean {
        val want = title.trim()
        return want.isNotEmpty() && typed.trim() == want
    }
}

/** The one rule for "this part is stored" (AGENTS.md 1), shared by every provider. */
object StorageConfirmation {
    fun confirms(stored: StoredObject, sent: OutgoingObject, requireChecksum: Boolean = false): Boolean {
        if (stored.size != sent.size || stored.size < 0L) return false
        // A checksum both sides know must match; one side without it falls back to size only when not required (Telegram).
        val mine = sent.sha256
        val theirs = stored.sha256
        if (mine != null && theirs != null) {
            return mine.equals(theirs, ignoreCase = true)
        }
        return !requireChecksum
    }
}

/** How long to wait before trying a storage call again, the same on every platform (provider-conformance.json). */
object StorageRetry {
    /** The longest backoff Google suggests (`maximum_backoff` 32 or 64 s, Drive "limits" guide). */
    const val MAX_BACKOFF: Double = 64.0

    /**
     * `null`: don't retry on its own. A server-given wait is kept exactly, never shortened (AGENTS.md 3);
     * a rate limit without one (Drive's 403/429 carry none) and other passing errors back off as
     * `min(2^attempt + jitter, 64)` s. [jitter] is `0..1` s, chosen by the caller so tests stay exact.
     */
    fun delay(error: StorageError, attempt: Int, jitter: Double): Double? = when (error) {
        is StorageError.RateLimited -> {
            if (error.retryAfterSeconds > 0) {
                error.retryAfterSeconds.toDouble()
            } else {
                backoff(attempt, jitter)
            }
        }
        StorageError.NetworkUnavailable,
        StorageError.TransientServerError,
        -> backoff(attempt, jitter)
        StorageError.AuthExpired,
        StorageError.AuthRevoked,
        StorageError.QuotaExceeded,
        StorageError.IntegrityMismatch,
        StorageError.NotFound,
        StorageError.Cancelled,
        StorageError.Refused,
        StorageError.NoLibrary,
        StorageError.LibraryUnavailable,
        -> null
    }

    private fun backoff(attempt: Int, jitter: Double): Double {
        val exp = 2.0.pow(attempt.coerceIn(0, 16))
        return minOf(exp + jitter.coerceIn(0.0, 1.0), MAX_BACKOFF)
    }
}
