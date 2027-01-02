package app.lelvo.data

import android.content.Context
import app.lelvo.core.crypto.Argon2id
import app.lelvo.core.crypto.E2EKeys
import app.lelvo.core.crypto.RecoveryKey
import app.lelvo.core.format.HeaderResult
import app.lelvo.core.format.LibraryHeader
import app.lelvo.core.format.LibraryNames
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.LibraryLocation
import app.lelvo.core.storage.StorageError
import app.lelvo.core.support.AppLog
import app.lelvo.core.support.StorageWords
import app.lelvo.data.storage.DriveBridge
import app.lelvo.data.storage.DriveLibraryChoice
import app.lelvo.telegram.TdClient
import app.lelvo.telegram.TelegramException
import com.lambdapioneer.argon2kt.Argon2Kt
import com.lambdapioneer.argon2kt.Argon2Mode
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.drinkless.tdlib.TdApi
import java.io.File

/** What the user reads when a library can't be used. Same sentences as iOS `LibraryError`, plus Android's E2E-only rule. */
class LibraryException(message: String) : Exception(message) {
    companion object {
        val notALibrary = LibraryException("That isn't a Lelvo library. Pick another one or create a new library.")
        val wrongPassphrase = LibraryException("That passphrase or recovery key doesn't open this library.")
        val wrongRecoveryKey = LibraryException("That recovery key doesn't open this library. Check each group of four characters and try again.")
        val noRecoveryKey = LibraryException("This older library doesn't have a recovery key yet. Open it on a device where it's already unlocked and add one in Settings.")
        val newerVersion = LibraryException("This library was set up by a newer version of Lelvo. Update Lelvo to open it.")
        val damaged = LibraryException("This library's settings can't be read. Open it in Lelvo on iPhone or Mac.")
        val noLibrary = LibraryException("Choose or create your Lelvo library first.")
        val headerNotSaved = LibraryException(
            "Your storage didn't save the change. Check your connection and try again; your library still opens as before.",
        )
        val notEncrypted = LibraryException(
            "This library isn't end-to-end encrypted. Lelvo for Android opens only encrypted libraries. Open it in Lelvo on iPhone or Mac.",
        )
        val samePassphrase = LibraryException("Choose a different passphrase from your current one.")
    }
}

/**
 * The user's library (Telegram channel or Google Drive folder): finding it, its header and its keys.
 */
class LibraryService(
    private val context: Context,
    private val td: TdClient,
    private val secrets: SecretStore,
    private val drive: DriveBridge? = null,
    private val s3Provider: () -> app.lelvo.core.storage.S3Provider? = { null },
    private val webdavProvider: () -> app.lelvo.core.storage.WebDAVProvider? = { null },
) {
    private val prefs = context.getSharedPreferences("library", Context.MODE_PRIVATE)
    private val blockStore = BlockStoreRecovery(context)
    private val cloudKnownKeys = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
    @Volatile private var cloudBackupAvailable: Boolean? = null
    @Volatile private var cachedKeys: E2EKeys? = null
    /** Called whenever this phone unlocks or creates a library so linked-device presence updates cleanly. */
    var onLibraryUnlocked: ((LibraryLocation) -> Unit)? = null

    data class ChannelChoice(
        val id: Long,
        val title: String,
        val isLibrary: Boolean,
        val encrypted: Boolean,
        val drive: DriveLibraryChoice? = null,
        val hasSavedKey: Boolean = false,
    ) {
        val location: LibraryLocation
            get() = drive?.let { LibraryLocation.Drive(it.folderId, it.libraryId) } ?: LibraryLocation.Telegram(id)
        val shortId: String get() = location.shortId
        val createdAt: java.time.Instant? get() = drive?.createdTime
        val modifiedAt: java.time.Instant? get() = drive?.modifiedTime
    }

    /** Plain display title of the active library (kept locally for Autofill and recovery UI). */
    val currentTitle: String
        get() = prefs.getString(TITLE, null)?.trim()?.ifEmpty { null } ?: LibraryNames.DEFAULT

    /** Distinct username for Android Autofill so two libraries never overwrite each other in Google Password Manager. */
    val autofillAccount: String
        get() = location?.autofillAccount(currentTitle) ?: LibraryLocation.autofillAccount(currentTitle)

    private fun saveTitle(title: String) {
        val plain = LibraryNames.plain(title)
        if (plain.isNotEmpty()) prefs.edit().putString(TITLE, plain).apply()
    }

    /**
     * Where the current library lives (`Telegram(chatId)` or `Drive(folderId, libraryId)`).
     * Saved as JSON under [LOCATION]; Telegram also keeps legacy [CHAT_ID] so existing installs read unchanged.
     * An unknown location kind never decodes as Telegram (bug #1).
     */
    val location: LibraryLocation?
        get() {
            val raw = prefs.getString(LOCATION, null)
            if (raw != null) {
                return runCatching { LibraryLocation.fromJson(raw) }.getOrNull()
            }
            return if (prefs.contains(CHAT_ID)) LibraryLocation.Telegram(prefs.getLong(CHAT_ID, 0)) else null
        }

    /** Null for Drive libraries so every Telegram-only path stops on its own (bug #1). */
    val chatId: Long? get() = location?.telegramChatId

    /** False for Drive, S3, and WebDAV libraries: nothing talks to Telegram. */
    val usesTelegram: Boolean get() = location?.kind == StorageKind.Telegram || (location == null && prefs.contains(CHAT_ID))

    /** Provider-aware words for UI copy ("your Google Drive library" / "your Telegram library" / "your library"). */
    val words: StorageWords get() = StorageWords(location?.kind)

    val header: LibraryHeader?
        get() = prefs.getString(HEADER, null)?.let { (LibraryHeader.parse(it) as? HeaderResult.Found)?.header }

    val isConfigured: Boolean get() = location != null && header != null

    val isEncrypted: Boolean get() = header?.encrypted == true

    /** The keys, only when they were stored for this very library (`location.key`). */
    val keys: E2EKeys?
        get() {
            cachedKeys?.let { return it }
            val loc = location ?: return null
            val savedKey = prefs.getString(KEYS_LOCATION_KEY, null)
            val matches = if (savedKey != null) {
                savedKey == loc.key
            } else {
                val chat = loc.telegramChatId
                chat != null && prefs.contains(KEYS_CHAT_ID) && prefs.getLong(KEYS_CHAT_ID, 0) == chat
            }
            if (!matches) return null
            val raw = (secrets.read(MASTER_KEY) as? SecretStore.Read.Found)?.value ?: return null
            if (raw.size != 32) return null
            return E2EKeys(raw).also { cachedKeys = it }
        }

    val isUnlocked: Boolean get() = keys != null

    /** Drive libraries with a readable header, as choices for the library step (§10.1). */
    suspend fun driveChoices(): List<ChannelChoice> = withContext(Dispatchers.IO) {
        val d = drive ?: return@withContext emptyList()
        val libs = d.libraries()
        val secretNamesByLoc = libs.associate { lib ->
            val locKey = LibraryLocation.Drive(lib.folderId, lib.libraryId).key
            locKey to recoverySecretName(locKey)
        }
        val restoredInCloud = blockStore.existingKeys(secretNamesByLoc.values)
        cloudKnownKeys.addAll(restoredInCloud)
        val verifiedHeaders = coroutineScope {
            libs.mapIndexed { i, lib ->
                if (lib.cachedHeader != null) {
                    CompletableDeferred(i to (lib.cachedHeader as LibraryHeader?))
                } else {
                    async {
                        val lines = d.readHeaderLines(lib.folderId, lib.appProperties)
                        val parsed = lines?.let { LibraryHeader.parse(it.joinToString("\n")) }
                        val header = (parsed as? HeaderResult.Found)?.header
                        i to header
                    }
                }
            }.map { it.await() }.toMap()
        }
        val out = ArrayList<ChannelChoice>()
        for ((i, lib) in libs.withIndex()) {
            val h = verifiedHeaders[i] ?: continue
            val locKey = LibraryLocation.Drive(lib.folderId, lib.libraryId).key
            val enc = h.encrypted
            out += ChannelChoice(
                id = (i + 1).toLong(),
                title = lib.title,
                isLibrary = true,
                encrypted = enc,
                drive = if (lib.cachedHeader != null) lib else lib.copy(cachedHeader = h),
                hasSavedKey = enc && hasSavedRecoveryKey(locKey),
            )
        }
        out.sortedWith(
            compareByDescending<ChannelChoice> { it.hasSavedKey }
                .thenByDescending { it.modifiedAt ?: it.createdAt ?: java.time.Instant.EPOCH }
                .thenBy { it.title.lowercase() },
        )
    }

    /** Existing library in the configured S3 bucket, if `library.cg` is present. */
    suspend fun s3Choices(): List<ChannelChoice> = withContext(Dispatchers.IO) {
        val provider = s3Provider() ?: return@withContext emptyList()
        val record = provider.readHeader() ?: return@withContext emptyList()
        val parsed = LibraryHeader.parse(record.lines.joinToString("\n"))
        if (parsed is HeaderResult.Missing) return@withContext emptyList()
        val h = (parsed as? HeaderResult.Found)?.header
        listOf(
            ChannelChoice(
                id = 1L,
                title = provider.title(),
                isLibrary = true,
                encrypted = h?.encrypted == true,
            ),
        )
    }

    /** Creates a new E2E library in the configured S3 bucket and makes it current. */
    suspend fun createS3Library(passphrase: String): RecoveryKey {
        val provider = s3Provider() ?: throw StorageError.NoLibrary
        val made = withContext(Dispatchers.Default) { LibraryHeader.newLibrary(passphrase, argon2) }
        return withContext(Dispatchers.IO) {
            val lines = made.header.messageText.lines().filter { it.isNotBlank() }
            provider.writeHeader(lines)
            val loc = LibraryLocation.S3(bucket = provider.config.cleanBucket, prefix = provider.config.cleanPrefix)
            saveLocation(loc, made.header, setupFinished = false)
            storeKeys(made.keys)
            AppLog.info("Created S3 library (E2E, header format ${made.header.version})")
            made.recoveryKey
        }
    }

    /** Selects the existing E2E library in the configured S3 bucket; caller unlocks it next. */
    suspend fun useExistingS3() = withContext(Dispatchers.IO) {
        val provider = s3Provider() ?: throw StorageError.NoLibrary
        val record = provider.readHeader() ?: throw LibraryException.notALibrary
        val header = parseAndRequireEncrypted(record.lines.joinToString("\n"))
        val loc = LibraryLocation.S3(bucket = provider.config.cleanBucket, prefix = provider.config.cleanPrefix)
        saveLocation(loc, header, setupFinished = false)
    }

    /** Existing library in the configured WebDAV folder, if `library.cg` is present. */
    suspend fun webdavChoices(): List<ChannelChoice> = withContext(Dispatchers.IO) {
        val provider = webdavProvider() ?: return@withContext emptyList()
        val record = provider.readHeader() ?: return@withContext emptyList()
        val parsed = LibraryHeader.parse(record.lines.joinToString("\n"))
        if (parsed is HeaderResult.Missing) return@withContext emptyList()
        val h = (parsed as? HeaderResult.Found)?.header
        listOf(
            ChannelChoice(
                id = 1L,
                title = provider.title(),
                isLibrary = true,
                encrypted = h?.encrypted == true,
            ),
        )
    }

    /** Creates a new E2E library in the configured WebDAV server folder and makes it current. */
    suspend fun createWebDAVLibrary(passphrase: String): RecoveryKey {
        val provider = webdavProvider() ?: throw StorageError.NoLibrary
        val made = withContext(Dispatchers.Default) { LibraryHeader.newLibrary(passphrase, argon2) }
        return withContext(Dispatchers.IO) {
            val lines = made.header.messageText.lines().filter { it.isNotBlank() }
            provider.writeHeader(lines)
            val loc = LibraryLocation.WebDAV(endpoint = provider.config.cleanServerURL, folder = provider.config.cleanFolder)
            saveLocation(loc, made.header, setupFinished = false)
            storeKeys(made.keys)
            AppLog.info("Created WebDAV library (E2E, header format ${made.header.version})")
            made.recoveryKey
        }
    }

    /** Selects the existing E2E library in the configured WebDAV folder; caller unlocks it next. */
    suspend fun useExistingWebDAV() = withContext(Dispatchers.IO) {
        val provider = webdavProvider() ?: throw StorageError.NoLibrary
        val record = provider.readHeader() ?: throw LibraryException.notALibrary
        val header = parseAndRequireEncrypted(record.lines.joinToString("\n"))
        val loc = LibraryLocation.WebDAV(endpoint = provider.config.cleanServerURL, folder = provider.config.cleanFolder)
        saveLocation(loc, header, setupFinished = false)
    }

    private fun parseAndRequireEncrypted(raw: String): LibraryHeader = when (val r = LibraryHeader.parse(raw)) {
        is HeaderResult.Found -> {
            if (!r.header.encrypted) throw LibraryException.notEncrypted
            r.header
        }
        HeaderResult.Missing -> throw LibraryException.notALibrary
        is HeaderResult.Newer -> throw LibraryException.newerVersion
        HeaderResult.Damaged -> throw LibraryException.damaged
    }

    /** Creates a new E2E library in Google Drive (My Drive -> Lelvo -> [title]) and makes it current. */
    suspend fun createDriveLibrary(
        title: String,
        passphrase: String,
        staging: File,
        onStage: ((String) -> Unit)? = null,
    ): RecoveryKey = coroutineScope {
        val d = drive?.takeIf { it.isAvailable } ?: throw StorageError.Refused
        val clean = LibraryNames.plain(title).trim()
        onStage?.invoke("Creating library…")
        // Derive Argon2id keys on Default in parallel with creating the Drive folders on IO.
        val madeDeferred = async(Dispatchers.Default) { LibraryHeader.newLibrary(passphrase, argon2) }
        val libDeferred = async(Dispatchers.IO) { d.createLibrary(clean, staging, writeReadMe = false) }
        val made = madeDeferred.await()
        val lib = libDeferred.await()
        withContext(Dispatchers.IO) {
            onStage?.invoke("Securing library…")
            val lines = made.header.messageText.lines().filter { it.isNotBlank() }
            d.writeInitialHeader(lib.folderId, lines, staging)
            // Courtesy README never blocks setup.
            CoroutineScope(SupervisorJob() + Dispatchers.IO).launch {
                runCatching { d.writeReadMe(lib.folderId, staging) }
            }
            val loc = LibraryLocation.Drive(folderId = lib.folderId, libraryId = lib.libraryId)
            saveLocation(loc, made.header, setupFinished = false)
            storeKeys(made.keys)
            AppLog.info("Created Google Drive library (E2E, header format ${made.header.version})")
            made.recoveryKey
        }
    }

    /** Selects an existing Drive library; caller unlocks it next. */
    private val headerCheckedFor: MutableSet<String> = java.util.Collections.synchronizedSet(mutableSetOf())

    /**
     * EDGE_CASES F1: once a launch, puts back a Drive library's `library.cg` or its copy in the folder's tags when the
     * user deleted one in Drive (CLOUD_FORMAT §10.1), from the header this unlocked device holds. Never throws: a
     * failure is tried again on the next scan.
     */
    suspend fun repairDriveHeaderOnce() {
        val loc = location as? LibraryLocation.Drive ?: return
        // Drive libraries are format 2 only (§10.1).
        val h = header as? LibraryHeader.V2 ?: return
        val d = drive ?: return
        if (!isUnlocked || !headerCheckedFor.add(loc.key)) return
        try {
            val staging = File(context.cacheDir, "staging").apply { mkdirs() }
            if (d.repairHeader(loc.folderId, h.messageText.lines().filter { it.isNotBlank() }, staging)) {
                AppLog.info("Put back a missing copy of this Google Drive library's key file")
            }
        } catch (e: CancellationException) {
            headerCheckedFor.remove(loc.key)
            throw e
        } catch (e: Exception) {
            headerCheckedFor.remove(loc.key)
        }
    }

    /** Drive's change list for the current Drive library (EDGE_CASES F9); see [DriveBridge.goneSince]. */
    suspend fun driveGoneSince(token: String?): Pair<Set<String>, String>? {
        val loc = location as? LibraryLocation.Drive ?: return null
        return drive?.goneSince(loc.folderId, token)
    }

    suspend fun useExistingDrive(lib: DriveLibraryChoice): LibraryHeader = withContext(Dispatchers.IO) {
        val d = drive?.takeIf { it.isAvailable } ?: throw StorageError.Refused
        val header = lib.cachedHeader ?: run {
            val lines = d.readHeaderLines(lib.folderId, lib.appProperties.ifEmpty { null }) ?: throw LibraryException.notALibrary
            when (val r = LibraryHeader.parse(lines.joinToString("\n"))) {
                is HeaderResult.Found -> r.header
                is HeaderResult.Newer -> throw LibraryException.newerVersion
                HeaderResult.Damaged -> throw LibraryException.damaged
                HeaderResult.Missing -> throw LibraryException.notALibrary
            }
        }
        if (!header.encrypted) throw LibraryException.notEncrypted
        val loc = LibraryLocation.Drive(folderId = lib.folderId, libraryId = lib.libraryId)
        val switched = location?.isSameLibrary(loc) != true
        saveLocation(loc, header, setupFinished = false)
        saveTitle(lib.title)
        if (switched) forgetKeys()
        header
    }

    /** Renames a Drive library folder without touching its hidden tags (§10.1). */
    suspend fun renameDrive(folderId: String, title: String) = withContext(Dispatchers.IO) {
        val d = drive?.takeIf { it.isAvailable } ?: throw StorageError.Refused
        val clean = LibraryNames.plain(title).trim()
        if (clean.isEmpty()) return@withContext
        val clipped = clean.take(128)
        d.renameFolder(folderId, clipped)
        if ((location as? LibraryLocation.Drive)?.folderId == folderId) saveTitle(clipped)
        AppLog.info("Renamed Google Drive library folder")
    }

    /** Renames the current library (Telegram channel or Drive folder). */
    suspend fun renameCurrent(title: String) {
        when (val loc = location) {
            is LibraryLocation.Telegram -> rename(loc.chatId, title)
            is LibraryLocation.Drive -> renameDrive(loc.folderId, title)
            is LibraryLocation.S3, is LibraryLocation.WebDAV -> Unit
            null -> throw LibraryException.noLibrary
        }
    }

    /**
     * Set once the scan and the photos step after choosing or creating this library are done (iOS
     * `onboardingComplete`). Kept with the library, so choosing another one goes through them again.
     */
    var setupFinished: Boolean
        get() = prefs.getBoolean(SETUP_FINISHED, false)
        set(v) { prefs.edit().putBoolean(SETUP_FINISHED, v).apply() }

    init {
        // Installs that opened their library before this step existed are set up already.
        if (!prefs.contains(SETUP_FINISHED) && isConfigured && isUnlocked) setupFinished = true
    }

    /** Channels this account owns or administers, libraries first (iOS `candidateChannels`). */
    suspend fun candidateChannels(): List<ChannelChoice> = withContext(Dispatchers.IO) {
        val seen = HashSet<Long>()
        suspend fun inspect(chatIds: Iterable<Long>): List<ChannelChoice> {
            val found = ArrayList<ChannelChoice>()
            for (id in chatIds) {
                ensureActive()
                if (!seen.add(id)) continue
                val chat = runCatching { td.send(TdApi.GetChat(id)) }.getOrNull() ?: continue
                val sg = chat.type as? TdApi.ChatTypeSupergroup ?: continue
                if (!sg.isChannel) continue
                val group = runCatching { td.send(TdApi.GetSupergroup(sg.supergroupId)) }.getOrNull() ?: continue
                if (group.status !is TdApi.ChatMemberStatusCreator && group.status !is TdApi.ChatMemberStatusAdministrator) continue
                // One unreadable channel shouldn't hide the rest; it's listed, and opening it reads the header again.
                // No waiting here: one slowed-down channel would hold the whole list for minutes. Opening it waits.
                val header = try { readHeader(id, waitOutFlood = false) } catch (_: TelegramException) { HeaderResult.Damaged }
                val h = (header as? HeaderResult.Found)?.header
                val isLibrary = header !is HeaderResult.Missing
                val enc = h?.encrypted == true
                val locKey = LibraryLocation.Telegram(id).key
                found += ChannelChoice(id, LibraryNames.plain(chat.title), isLibrary, enc, hasSavedKey = enc && hasSavedRecoveryKey(locKey))
            }
            return found
        }

        // Fast path: server-side hashtag search finds real Lelvo libraries (including empty, archived, or deep channels)
        // in under a second without paging through hundreds of unrelated chats.
        val startedMs = android.os.SystemClock.elapsedRealtime()
        val out = ArrayList<ChannelChoice>()
        val hashtagIds = runCatching {
            td.send(TdApi.SearchMessages(null, "#cloudgallery-library", "", 50, null, null, 0, 0))
        }.getOrNull()?.messages?.map { it.chatId }.orEmpty()
        if (hashtagIds.isNotEmpty()) {
            out += inspect(hashtagIds)
            if (out.any { it.isLibrary }) {
                AppLog.info("Library discovery: hashtag fast path found ${out.count { it.isLibrary }} library(s) in ${android.os.SystemClock.elapsedRealtime() - startedMs} ms")
                return@withContext out.sortedWith(compareBy({ if (it.isLibrary) 0 else 1 }, { it.title.lowercase() }))
            }
        }

        // Fallback when hashtag search returned no libraries: load a bounded slice of Main and Archive.
        for ((list, pages) in listOf(TdApi.ChatListMain() to 2, TdApi.ChatListArchive() to 1)) {
            for (page in 0 until pages) {
                ensureActive()
                val ok = try {
                    td.send(TdApi.LoadChats(list, 100))
                    true
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    false
                }
                if (!ok) break
            }
        }
        // Main chat list must succeed so a failed lookup is never mistaken for "no existing library".
        val fallbackIds = ArrayList<Long>()
        td.send(TdApi.GetChats(TdApi.ChatListMain(), 200)).chatIds.forEach { fallbackIds += it }
        runCatching { td.send(TdApi.GetChats(TdApi.ChatListArchive(), 100)) }.getOrNull()?.chatIds?.forEach { fallbackIds += it }
        out += inspect(fallbackIds)
        AppLog.info("Library discovery: fallback inspected ${fallbackIds.size} chat(s), found ${out.count { it.isLibrary }} library(s) in ${android.os.SystemClock.elapsedRealtime() - startedMs} ms")
        out.sortedWith(compareBy({ if (it.isLibrary) 0 else 1 }, { it.title.lowercase() }))
    }

    /**
     * Creates a private channel with a format 2 header: the line in the description and the pinned message (iOS
     * `createLibrary`). Always end-to-end encrypted. Returns the recovery key to show once; nothing stores it.
     */
    suspend fun createLibrary(title: String, passphrase: String): RecoveryKey {
        // Argon2id takes seconds and 256 MiB: done before anything is written, so a failure leaves no empty channel.
        val made = withContext(Dispatchers.Default) { LibraryHeader.newLibrary(passphrase, argon2) }
        return withContext(Dispatchers.IO) {
            val chat = td.send(TdApi.CreateNewSupergroupChat(LibraryNames.channelTitle(title), false, true, "Lelvo Library · do not edit\n" + made.header.line, null, 0, false))
            val message = td.sendText(chat.id, made.header.messageText)
            // The description holds the header too, so a library whose pin failed still opens.
            runCatching { td.send(TdApi.PinChatMessage(chat.id, message.id, true, false)) }
                .onFailure { AppLog.warn("Pinning the library header failed") }
            decorate(chat.id)
            saveLocation(LibraryLocation.Telegram(chat.id), made.header, setupFinished = false)
            saveTitle(title)
            storeKeys(made.keys)
            AppLog.info("Created library channel (E2E, header format ${made.header.version})")
            made.recoveryKey
        }
    }

    /**
     * Gives a new library the Lelvo logo and pins it to the top of the Telegram chat list, so it's easy to find and
     * hard to mistake for a chat to clear out (iOS `decorate`). Both are extras: the library works without them.
     */
    private suspend fun decorate(chatId: Long) {
        runCatching {
            // TDLib needs a file path; the logo ships as a raw resource.
            val file = java.io.File(context.cacheDir, "library_photo.jpg")
            context.resources.openRawResource(R.raw.library_photo).use { input -> file.outputStream().use { input.copyTo(it) } }
            td.send(TdApi.SetChatPhoto(chatId, TdApi.InputChatPhotoStatic(TdApi.InputFileLocal(file.absolutePath))))
        }.onFailure { if (it is CancellationException) throw it; AppLog.warn("Setting the library photo failed") }
        // Mute notifications so backup uploads don't buzz the user's other Telegram devices.
        runCatching {
            val muted = TdApi.ChatNotificationSettings(
                false, Int.MAX_VALUE,
                true, 0L,
                true, false,
                true, true,
                true, 0L,
                true, false,
                false, true,
                false, true,
            )
            td.send(TdApi.SetChatNotificationSettings(chatId, muted))
        }.onFailure { if (it is CancellationException) throw it; AppLog.info("Library not muted in Telegram") }
        // Telegram refuses when the user's pinned chats are full; it never unpins another chat, so a refusal just
        // leaves the library unpinned.
        runCatching { td.send(TdApi.ToggleChatIsPinned(TdApi.ChatListMain(), chatId, true)) }
            .onFailure { if (it is CancellationException) throw it; AppLog.info("Library not pinned in the chat list") }
    }

    /** Renames the channel. Libraries are recognised by their header, never by name, so this is safe. */
    suspend fun rename(chatId: Long, title: String) = withContext(Dispatchers.IO) {
        val clean = title.trim()
        if (clean.isEmpty()) return@withContext
        td.send(TdApi.SetChatTitle(chatId, LibraryNames.channelTitle(clean)))
        if (this@LibraryService.chatId == chatId) saveTitle(clean)
        AppLog.info("Renamed library channel")
    }

    /** The pinned header message first, then the channel description (CLOUD_FORMAT.md §1). */
    /**
     * Missing only when Telegram answered and the channel has no header. A failed read (FLOOD_WAIT, no network)
     * throws: read as Missing, it called a library "not a library" and could send a second header.
     */
    suspend fun readHeader(chatId: Long, waitOutFlood: Boolean = true): HeaderResult {
        runCatching { td.send(TdApi.OpenChat(chatId)) }
        val pinned = pinnedMessage(chatId, waitOutFlood)
        val text = (pinned?.content as? TdApi.MessageText)?.text?.text
        if (text != null) {
            val r = LibraryHeader.parse(text)
            if (r !is HeaderResult.Missing) return r
        }
        val chat = waitingOutFlood(waitOutFlood) { td.send(TdApi.GetChat(chatId)) }
        val sg = chat.type as? TdApi.ChatTypeSupergroup ?: return HeaderResult.Missing
        val info = waitingOutFlood(waitOutFlood) { td.send(TdApi.GetSupergroupFullInfo(sg.supergroupId)) }
        return LibraryHeader.parse(info.description)
    }

    /** The pinned message, or null when there is none (TDLib answers 404). Other errors throw. */
    private suspend fun pinnedMessage(chatId: Long, waitOutFlood: Boolean = true): TdApi.Message? = try {
        waitingOutFlood(waitOutFlood) { td.send(TdApi.GetChatPinnedMessage(chatId)) }
    } catch (e: TelegramException) {
        if (e.code == 404) null else throw e
    }

    /**
     * Waits out a short FLOOD_WAIT exactly as asked and reads again, up to three times. A long one, or a fourth,
     * throws so the screen says how long to wait instead of spinning.
     */
    private suspend fun <T> waitingOutFlood(enabled: Boolean = true, read: suspend () -> T): T {
        var waits = if (enabled) 0 else 3
        while (true) {
            try {
                return read()
            } catch (e: TelegramException) {
                val wait = app.lelvo.core.session.TelegramErrors.floodWaitSeconds(e.message)?.takeIf { it <= 60 && waits < 3 } ?: throw e
                waits++
                AppLog.warn("Telegram asked to wait $wait s before reading the library header")
                kotlinx.coroutines.delay(wait * 1000L)
            }
        }
    }

    /**
     * Uses an existing library. Unlike iOS, a channel without a header is never turned into a library here: Android
     * writes only encrypted libraries, and only through [createLibrary]'s flow.
     */
    suspend fun useExisting(chatId: Long): LibraryHeader {
        val header = when (val r = readHeader(chatId)) {
            is HeaderResult.Found -> r.header
            // Never store it or "repair" it with a header of our own.
            is HeaderResult.Newer -> throw LibraryException.newerVersion
            HeaderResult.Damaged -> throw LibraryException.damaged
            HeaderResult.Missing -> throw LibraryException.notALibrary
        }
        if (!header.encrypted) throw LibraryException.notEncrypted
        val loc = LibraryLocation.Telegram(chatId)
        val switched = location?.isSameLibrary(loc) != true
        saveLocation(loc, header, setupFinished = false)
        if (switched) forgetKeys()
        return header
    }

    /**
     * Opens the library with its passphrase or recovery key. Something shaped like a recovery key is tried as one
     * first: that's instant, while Argon2id takes seconds and 256 MiB (iOS learned to order it this way).
     * If the cached header rejects [secret], refreshes once in case another device changed the passphrase or
     * recovery key while this device was sitting on the unlock screen.
     */
    suspend fun unlock(secret: String) {
        val header = header ?: throw LibraryException.notALibrary
        val shortId = location?.shortId
        try {
            storeKeys(keysFor(header, secret, expectedShortId = shortId))
        } catch (e: LibraryException) {
            if (e !== LibraryException.wrongPassphrase) throw e
            val fresh = runCatching { refreshHeader() }.getOrNull()
            if (fresh != null && fresh != header) {
                storeKeys(keysFor(fresh, secret, expectedShortId = shortId))
                return
            }
            throw e
        }
    }

    /** Step 12 (Plus): Verifies a passphrase or recovery key against the library header without changing or storing anything. */
    suspend fun verifySecret(secret: String): Boolean {
        val h = header ?: return false
        return runCatching { keysFor(h, secret, expectedShortId = location?.shortId); true }.getOrDefault(false)
    }

    private suspend fun keysFor(header: LibraryHeader, secret: String, expectedShortId: String? = null): E2EKeys = withContext(Dispatchers.Default) {
        val trimmed = secret.trim()
        if (trimmed.lowercase(java.util.Locale.ROOT).startsWith("lelvo-mk:")) {
            val payload = RecoveryKey.parseQr(trimmed)
            val mk = payload?.masterKey
            if (mk != null && payload.matchesLibrary(expectedShortId)) {
                val unlocked = when (header) {
                    is LibraryHeader.V2 -> header.unlock(mk)
                    is LibraryHeader.V1 -> header.unlock(mk)
                    else -> throw LibraryException.notEncrypted
                }
                if (unlocked != null) return@withContext unlocked
            }
            throw LibraryException.wrongPassphrase
        }
        when (header) {
            is LibraryHeader.V2 -> RecoveryKey.parseQr(trimmed)?.recoveryKey?.let { header.unlock(it) } ?: header.unlock(secret, argon2)
            is LibraryHeader.V1 -> header.unlock(secret)
            else -> throw LibraryException.notEncrypted
        } ?: throw LibraryException.wrongPassphrase
    }

    /** Another library, opened and checked but not yet in use: the current one stays as it is until [switchTo]. */
    class Opened internal constructor(val location: LibraryLocation, internal val header: LibraryHeader, internal val keys: E2EKeys) {
        val chatId: Long? get() = location.telegramChatId
    }

    /**
     * Reads another library's header and checks [secret] against it, changing nothing here. iOS forgets the current
     * library first, so a wrong passphrase left it on the old library without its key; this order can't.
     */
    suspend fun open(chatId: Long, secret: String): Opened {
        val header = when (val r = readHeader(chatId)) {
            is HeaderResult.Found -> r.header
            is HeaderResult.Newer -> throw LibraryException.newerVersion
            HeaderResult.Damaged -> throw LibraryException.damaged
            HeaderResult.Missing -> throw LibraryException.notALibrary
        }
        if (!header.encrypted) throw LibraryException.notEncrypted
        val loc = LibraryLocation.Telegram(chatId)
        return Opened(loc, header, keysFor(header, secret, expectedShortId = loc.shortId))
    }

    /** Reads another Drive library's header and checks [secret] against it, changing nothing here. */
    suspend fun openDrive(lib: DriveLibraryChoice, secret: String): Opened = withContext(Dispatchers.IO) {
        val d = drive?.takeIf { it.isAvailable } ?: throw StorageError.Refused
        val lines = d.readHeaderLines(lib.folderId) ?: throw LibraryException.notALibrary
        val header = when (val r = LibraryHeader.parse(lines.joinToString("\n"))) {
            is HeaderResult.Found -> r.header
            is HeaderResult.Newer -> throw LibraryException.newerVersion
            HeaderResult.Damaged -> throw LibraryException.damaged
            HeaderResult.Missing -> throw LibraryException.notALibrary
        }
        if (!header.encrypted) throw LibraryException.notEncrypted
        val loc = LibraryLocation.Drive(lib.folderId, lib.libraryId)
        Opened(loc, header, keysFor(header, secret, expectedShortId = loc.shortId))
    }

    /**
     * Builds the QR payload for "Link a device". Prefers the saved 52-char recovery key (Keystore / Block Store);
     * falls back to a master-key pairing QR (`lelvo-mk:1:`) when this phone unlocked via passphrase only, without
     * modifying or invalidating the user's Recovery Sheet PDF.
     */
    suspend fun pairingQrPayload(): String? {
        val loc = location ?: return null
        val saved = loadSavedRecoveryKey(loc.key)
        if (saved != null) return saved.qrPayload(loc.shortId)
        return keys?.pairingQrPayload(loc.shortId)
    }

    /** True whenever this unlocked phone can show a "Link a device" QR code. */
    suspend fun canShowPairingQr(): Boolean {
        val loc = location ?: return false
        if (header?.encrypted != true) return false
        return refreshSavedRecoveryKeyForCurrent() || (keys != null && loc.shortId.isNotEmpty())
    }

    /** Uses an opened library from now on. Its index is rebuilt by the next scan (the scanner sees the new location). */
    fun switchTo(opened: Opened) {
        saveLocation(opened.location, opened.header, setupFinished = true)
        storeKeys(opened.keys)
        AppLog.info("Switched library")
    }

    fun forget() {
        prefs.edit().clear().apply()
        forgetKeys()
    }

    // Passphrase and recovery key (header format 2, CLOUD_FORMAT.md §6.1). The master key never changes, so files,
    // captions and the stored keys stay as they are; only the header is written again.

    /** Format 1: no recovery key, and the passphrase can't change until the header is upgraded. */
    val needsHeaderUpgrade: Boolean get() = header is LibraryHeader.V1

    /**
     * Reads the header from Telegram and keeps it, so changes act on the channel's current header (iOS
     * `refreshHeader`): a copy saved earlier can be stale (another device upgraded the library), and acting on it
     * would replace a header that already has a recovery key with a new one.
     */
    suspend fun refreshHeader(): LibraryHeader {
        val loc = location ?: throw LibraryException.noLibrary
        val current = when (loc) {
            is LibraryLocation.Telegram -> when (val r = withContext(Dispatchers.IO) { readHeader(loc.chatId) }) {
                is HeaderResult.Found -> r.header
                is HeaderResult.Newer -> throw LibraryException.newerVersion
                HeaderResult.Damaged -> throw LibraryException.damaged
                HeaderResult.Missing -> throw LibraryException.notALibrary
            }
            is LibraryLocation.Drive -> {
                val d = drive?.takeIf { it.isAvailable } ?: throw StorageError.Refused
                val lines = withContext(Dispatchers.IO) { d.readHeaderLines(loc.folderId) } ?: throw LibraryException.notALibrary
                when (val r = LibraryHeader.parse(lines.joinToString("\n"))) {
                    is HeaderResult.Found -> r.header
                    is HeaderResult.Newer -> throw LibraryException.newerVersion
                    HeaderResult.Damaged -> throw LibraryException.damaged
                    HeaderResult.Missing -> throw LibraryException.notALibrary
                }
            }
            is LibraryLocation.S3 -> {
                val s3 = s3Provider() ?: throw StorageError.AuthExpired
                val record = withContext(Dispatchers.IO) { s3.readHeader() } ?: throw LibraryException.notALibrary
                when (val r = LibraryHeader.parse(record.lines.joinToString("\n"))) {
                    is HeaderResult.Found -> r.header
                    is HeaderResult.Newer -> throw LibraryException.newerVersion
                    HeaderResult.Damaged -> throw LibraryException.damaged
                    HeaderResult.Missing -> throw LibraryException.notALibrary
                }
            }
            is LibraryLocation.WebDAV -> {
                val dav = webdavProvider() ?: throw StorageError.AuthExpired
                val record = withContext(Dispatchers.IO) { dav.readHeader() } ?: throw LibraryException.notALibrary
                when (val r = LibraryHeader.parse(record.lines.joinToString("\n"))) {
                    is HeaderResult.Found -> r.header
                    is HeaderResult.Newer -> throw LibraryException.newerVersion
                    HeaderResult.Damaged -> throw LibraryException.damaged
                    HeaderResult.Missing -> throw LibraryException.notALibrary
                }
            }
        }
        if (!current.encrypted) throw LibraryException.notEncrypted
        if (current != header) prefs.edit().putString(HEADER, current.line).apply()
        return current
    }

    /**
     * A new passphrase; the recovery key keeps working. [current] can also be the recovery key, so someone who forgot
     * the passphrase sets a new one with it. A format 1 library is upgraded on the way and gets a recovery key, which
     * is returned to show; otherwise null.
     */
    suspend fun changePassphrase(current: String, new: String): RecoveryKey? {
        val loc = location ?: throw LibraryException.noLibrary
        val normNew = java.text.Normalizer.normalize(app.lelvo.core.crypto.Passphrase.normalized(new), java.text.Normalizer.Form.NFC)
        val normCur = java.text.Normalizer.normalize(app.lelvo.core.crypto.Passphrase.normalized(current), java.text.Normalizer.Form.NFC)
        if (normNew == normCur) throw LibraryException.samePassphrase
        val header = refreshHeader()
        val (changed, recovery) = withContext(Dispatchers.Default) {
            val keys = keysFor(header, current)
            when (header) {
                is LibraryHeader.V1 -> header.upgrading(keys, new, argon2)
                is LibraryHeader.V2 -> header.changingPassphrase(keys, new, argon2) to null
                else -> throw LibraryException.notEncrypted
            }
        }
        replaceHeader(loc, changed)
        AppLog.info("Changed the library passphrase")
        return recovery
    }

    /**
     * Unlocks a library with its recovery key and sets a new passphrase in one step ("Forgot passphrase?").
     * The recovery key keeps working, and the library is left unlocked on this device.
     */
    suspend fun resetPassphrase(recoveryKey: String, newPassphrase: String) {
        val loc = location ?: throw LibraryException.noLibrary
        val header = refreshHeader()
        val v2 = when (header) {
            is LibraryHeader.V2 -> header
            is LibraryHeader.V1 -> throw LibraryException.noRecoveryKey
            else -> throw LibraryException.notEncrypted
        }
        val (changed, keys) = withContext(Dispatchers.Default) {
            val parsed = RecoveryKey.parse(recoveryKey) ?: throw LibraryException.wrongRecoveryKey
            val keys = v2.unlock(parsed) ?: throw LibraryException.wrongRecoveryKey
            v2.changingPassphrase(keys, newPassphrase, argon2) to keys
        }
        replaceHeader(loc, changed)
        storeKeys(keys)
        AppLog.info("Reset the library passphrase using recovery key")
    }

    /**
     * A new recovery key; the old one stops working. The passphrase confirms it's the owner asking. A format 1
     * library is upgraded to format 2 on the way (iOS `upgradeHeader`).
     */
    suspend fun newRecoveryKey(passphrase: String): RecoveryKey {
        val loc = location ?: throw LibraryException.noLibrary
        val header = refreshHeader()
        val (replaced, recovery) = withContext(Dispatchers.Default) {
            when (header) {
                // Only the passphrase here, never a recovery key: this is the step that replaces it.
                is LibraryHeader.V1 -> header.upgrading(header.unlock(passphrase) ?: throw LibraryException.wrongPassphrase, passphrase, argon2)
                is LibraryHeader.V2 -> header.replacingRecoveryKey(header.unlock(passphrase, argon2) ?: throw LibraryException.wrongPassphrase)
                else -> throw LibraryException.notEncrypted
            }
        }
        replaceHeader(loc, replaced)
        if (hasSavedRecoveryKey) saveRecoveryKey(recovery)
        AppLog.info(if (header is LibraryHeader.V1) "Upgraded the library header to format 2 (recovery key added)" else "Replaced the library recovery key")
        return recovery
    }

    // Opt-in on-device recovery key backup sealed with Android Keystore (for viewing in Settings behind screen lock
    // to unlock another device). Deliberately separate from forgetKeys() so signing out doesn't wipe it silently.

    private fun recoverySecretName(locationKey: String): String {
        val digest = java.security.MessageDigest.getInstance("SHA-256").digest(locationKey.toByteArray(Charsets.UTF_8))
        val hex = digest.take(16).joinToString("") { "%02x".format(it) }
        return "recovery-$hex"
    }

    val isCloudKeyBackupKnownAvailable: Boolean
        get() = cloudBackupAvailable == true

    suspend fun isCloudKeyBackupAvailable(): Boolean = withContext(Dispatchers.IO) {
        blockStore.isCloudBackupAvailable().also { cloudBackupAvailable = it }
    }

    val hasSavedRecoveryKey: Boolean
        get() = location?.key?.let(::hasSavedRecoveryKey) == true

    fun hasSavedRecoveryKey(locationKey: String): Boolean {
        val name = recoverySecretName(locationKey)
        return secrets.exists(name) || name in cloudKnownKeys
    }

    /** Checks Google Block Store for the active library so a newly restored phone detects its key automatically. */
    suspend fun refreshSavedRecoveryKeyForCurrent(): Boolean = withContext(Dispatchers.IO) {
        val key = location?.key ?: return@withContext false
        val name = recoverySecretName(key)
        if (secrets.exists(name)) return@withContext true
        val found = blockStore.existingKeys(listOf(name))
        cloudKnownKeys.addAll(found)
        name in cloudKnownKeys
    }

    fun savedRecoveryKey(): RecoveryKey? = location?.key?.let(::savedRecoveryKey)

    fun savedRecoveryKey(locationKey: String): RecoveryKey? {
        val bytes = (secrets.readAuthBound(recoverySecretName(locationKey)) as? SecretStore.Read.Found)?.value ?: return null
        return RecoveryKey.parse(bytes.toString(Charsets.UTF_8))
    }

    /**
     * Reads the recovery key from local auth-bound storage first, falling back to Google Block Store (e.g. after
     * restoring onto a new Android phone). Call only after verifying the user's screen lock / biometric prompt.
     */
    suspend fun loadSavedRecoveryKey(locationKey: String? = location?.key): RecoveryKey? = withContext(Dispatchers.IO) {
        val key = locationKey ?: return@withContext null
        val name = recoverySecretName(key)
        savedRecoveryKey(key)?.let { return@withContext it }
        val restored = blockStore.read(name) ?: return@withContext null
        val parsed = RecoveryKey.parse(restored.toString(Charsets.UTF_8)) ?: return@withContext null
        // Mirror locally so subsequent opens work offline behind the hardware Keystore lock.
        secrets.writeAuthBound(name, parsed.text.toByteArray(Charsets.UTF_8))
        cloudKnownKeys.add(name)
        parsed
    }

    fun saveRecoveryKey(recovery: RecoveryKey): Boolean {
        val key = location?.key ?: return false
        return secrets.writeAuthBound(recoverySecretName(key), recovery.text.toByteArray(Charsets.UTF_8))
    }

    /** Saves the recovery key both locally (hardware Keystore) and to Google Block Store (E2EE cloud backup). */
    suspend fun saveRecoveryKeyWithCloud(recovery: RecoveryKey): Boolean = withContext(Dispatchers.IO) {
        val key = location?.key ?: return@withContext false
        val name = recoverySecretName(key)
        val payload = recovery.text.toByteArray(Charsets.UTF_8)
        val localOk = secrets.writeAuthBound(name, payload)
        val cloudOk = blockStore.save(name, payload)
        if (cloudOk) {
            cloudKnownKeys.add(name)
            cloudBackupAvailable = true
        }
        localOk || cloudOk
    }

    fun deleteSavedRecoveryKey() {
        val key = location?.key ?: return
        val name = recoverySecretName(key)
        secrets.delete(name)
        cloudKnownKeys.remove(name)
    }

    suspend fun deleteSavedRecoveryKeyWithCloud() = withContext(Dispatchers.IO) {
        val key = location?.key ?: return@withContext
        val name = recoverySecretName(key)
        secrets.delete(name)
        cloudKnownKeys.remove(name)
        blockStore.delete(name)
    }

    /**
     * Writes [new] to the active library (Telegram: description + pinned message; Drive: `library.cg` + `appProperties`).
     * Persists locally once the write itself succeeds so a trailing read hiccup never discards a new recovery key.
     */
    private suspend fun replaceHeader(loc: LibraryLocation, new: LibraryHeader.V2) = withContext(Dispatchers.IO) {
        when (loc) {
            is LibraryLocation.Drive -> {
                val d = drive?.takeIf { it.isAvailable } ?: throw StorageError.Refused
                val lines = new.messageText.lines().filter { it.isNotBlank() }
                val staging = File(context.cacheDir, "header-staging").apply { mkdirs() }
                try {
                    d.replaceHeader(loc.folderId, lines, staging)
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    AppLog.error("Writing the Drive library header failed", e)
                    throw LibraryException.headerNotSaved
                }
                prefs.edit().putString(HEADER, new.line).apply()
            }
            is LibraryLocation.S3 -> {
                val s3 = s3Provider() ?: throw StorageError.AuthExpired
                val lines = new.messageText.lines().filter { it.isNotBlank() }
                try {
                    s3.writeHeader(lines)
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    AppLog.error("Writing the S3 library header failed", e)
                    throw LibraryException.headerNotSaved
                }
                prefs.edit().putString(HEADER, new.line).apply()
            }
            is LibraryLocation.WebDAV -> {
                val dav = webdavProvider() ?: throw StorageError.AuthExpired
                val lines = new.messageText.lines().filter { it.isNotBlank() }
                try {
                    dav.writeHeader(lines)
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    AppLog.error("Writing the WebDAV library header failed", e)
                    throw LibraryException.headerNotSaved
                }
                prefs.edit().putString(HEADER, new.line).apply()
            }
            is LibraryLocation.Telegram -> {
                val chat = loc.chatId
                try {
                    td.send(TdApi.SetChatDescription(chat, "Lelvo Library · do not edit\n" + new.line))
                    val content = TdApi.InputMessageText(TdApi.FormattedText(new.messageText, emptyArray()), null, false)
                    // A failed read must not look like "no pinned header": that sent a second header and left the old one readable.
                    val pinned = pinnedMessage(chat)
                    val pinnedText = (pinned?.content as? TdApi.MessageText)?.text?.text
                    if (pinned != null && pinnedText != null && LibraryHeader.parse(pinnedText) !is HeaderResult.Missing) {
                        td.send(TdApi.EditMessageText(chat, pinned.id, null, content))
                    } else {
                        val message = td.sendText(chat, new.messageText)
                        td.send(TdApi.PinChatMessage(chat, message.id, true, false))
                    }
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    AppLog.error("Writing the library header failed", e)
                    throw LibraryException.headerNotSaved
                }
                prefs.edit().putString(HEADER, new.line).apply()
            }
        }
    }

    private fun saveLocation(loc: LibraryLocation, header: LibraryHeader, setupFinished: Boolean) {
        prefs.edit().apply {
            putString(LOCATION, loc.toJson())
            when (loc) {
                is LibraryLocation.Telegram -> putLong(CHAT_ID, loc.chatId)
                is LibraryLocation.Drive, is LibraryLocation.S3, is LibraryLocation.WebDAV -> remove(CHAT_ID)
            }
            putString(HEADER, header.line)
            putBoolean(SETUP_FINISHED, setupFinished)
        }.apply()
    }

    private fun forgetKeys() {
        secrets.delete(MASTER_KEY)
        prefs.edit().remove(KEYS_CHAT_ID).remove(KEYS_LOCATION_KEY).apply()
        cachedKeys = null
    }

    private fun storeKeys(keys: E2EKeys) {
        secrets.write(MASTER_KEY, keys.master)
        location?.let { loc ->
            prefs.edit().apply {
                putString(KEYS_LOCATION_KEY, loc.key)
                loc.telegramChatId?.let { putLong(KEYS_CHAT_ID, it) } ?: remove(KEYS_CHAT_ID)
            }.apply()
        }
        cachedKeys = keys
        location?.let { onLibraryUnlocked?.invoke(it) }
        AppLog.info("Library unlocked")
    }

    private val argon2 = Argon2id { password, salt, t, m, p, length ->
        // argon2kt runs natively and allocates outside the Java heap, so the 256 MiB cost fits on any phone.
        Argon2Kt().hash(Argon2Mode.ARGON2_ID, password, salt, t, m, p, length).rawHashAsByteArray()
    }

    private companion object {
        const val LOCATION = "location"
        const val CHAT_ID = "chatId"
        const val HEADER = "header"
        const val KEYS_CHAT_ID = "keysChatId"
        const val KEYS_LOCATION_KEY = "keysLocationKey"
        const val MASTER_KEY = "e2e-master-key"
        const val SETUP_FINISHED = "setupFinished"
        const val TITLE = "title"
    }
}
