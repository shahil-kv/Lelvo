package app.lelvo.telegram

import app.lelvo.core.support.AppLog
import app.lelvo.core.session.SessionWatch
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull
import org.drinkless.tdlib.Client
import org.drinkless.tdlib.TdApi
import java.io.File
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * Read from the database key store: a store that fails to answer is not the same as a key that was never made.
 * iOS learned this the hard way: an older build made a new key after a failed read and lost the session.
 */
sealed interface StoredKey {
    data class Found(val key: ByteArray) : StoredKey
    data object Missing : StoredKey
    data object Failed : StoredKey
}

interface DatabaseKeyStore {
    fun read(): StoredKey
    fun write(key: ByteArray)
}

data class TelegramConfig(
    val apiId: Int,
    val apiHash: String,
    val useTestDc: Boolean,
    val dataDir: File,
    val cacheDir: File,
    val deviceModel: String,
    val systemVersion: String = "",
    val appVersion: String,
    val languageCode: String,
)

/**
 * One TDLib client for the process: sign-in, requests as suspend calls, updates as a flow. The Android counterpart
 * of the sign-in half of iOS `TDService`.
 */
class TdClient(private val config: TelegramConfig?, private val keys: DatabaseKeyStore) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val lock = Any()
    private var client: Client? = null
    private val closedClients = HashSet<Client>()
    private val initializingClients = HashSet<Client>()
    private val failedParamsClients = HashSet<Client>()
    private val sessionWatch = SessionWatch()
    private var interactiveLogin = false
    private var freshLoginAtMs = 0L
    /** True for the first two minutes after an interactive sign-in (false when resuming an existing session). */
    val isFreshLoginSession: Boolean
        get() = synchronized(lock) { freshLoginAtMs > 0L && System.currentTimeMillis() - freshLoginAtMs < 120_000L }
    private var startingOver = false
    private val sendWaiters = HashMap<Long, CompletableDeferred<TdApi.Message>>()
    /** Send results that arrived before anyone awaited them (TDLib can confirm before `sendMessage` returns). */
    private val finishedSends = HashMap<Long, Result<TdApi.Message>>()

    private val _auth = MutableStateFlow<AuthStep>(if (config == null) AuthStep.NeedsCredentials else AuthStep.Starting)
    val auth: StateFlow<AuthStep> = _auth

    private val _updates = MutableSharedFlow<TdApi.Object>(extraBufferCapacity = 256)
    val updates: SharedFlow<TdApi.Object> = _updates

    /** TDLib is connected to Telegram (`connectionStateReady`), so its `unix_time` is Telegram's clock. */
    private val _connected = MutableStateFlow(false)
    val connected: StateFlow<Boolean> = _connected

    /** Emits once each time the session was ended outside this app (Telegram → Devices, or by Telegram). */
    private val _sessionEndedElsewhere = MutableSharedFlow<Unit>(extraBufferCapacity = 1)
    val sessionEndedElsewhere: SharedFlow<Unit> = _sessionEndedElsewhere

    // Separate folders for the test servers: their sessions and files must never mix with the real ones.
    private val databaseDir get() = File(config!!.dataDir, if (config.useTestDc) "tdlib-test" else "tdlib")
    private val filesDir get() = File(config!!.cacheDir, if (config.useTestDc) "tdlib-files-test" else "tdlib-files")

    fun start() {
        if (config == null) { _auth.value = AuthStep.NeedsCredentials; return }
        databaseDir.mkdirs(); filesDir.mkdirs()
        // Errors only: TDLib's own log can contain phone numbers and message text.
        Client.execute(TdApi.SetLogVerbosityLevel(1))
        synchronized(lock) {
            if (client != null) return
            lateinit var created: Client
            created = Client.create({ obj -> handle(obj, created) }, { e -> AppLog.warn("update handler failed", e) }, null)
            client = created
            if (_auth.value == AuthStep.Closed || _auth.value == AuthStep.LoggingOut || _auth.value == AuthStep.NeedsCredentials) {
                _auth.value = AuthStep.Starting
            }
        }
        // Safety net in case `AuthorizationStateWaitTdlibParameters` arrived during `Client.create`.
        scope.launch {
            val current = synchronized(lock) { client } ?: return@launch
            val state = runCatching { send(TdApi.GetAuthorizationState()) }.getOrNull() ?: return@launch
            if (isCurrent(current) && state is TdApi.AuthorizationStateWaitTdlibParameters) {
                setParameters(current)
            }
        }
    }

    suspend fun <T : TdApi.Object> send(function: TdApi.Function<T>): T {
        val c = synchronized(lock) { client } ?: throw TelegramException(0, "Telegram isn't running")
        return suspendCancellableCoroutine { cont ->
            c.send(function) { result ->
                if (result is TdApi.Error) cont.resumeWithException(TelegramException(result.code, result.message))
                else @Suppress("UNCHECKED_CAST") cont.resume(result as T)
            }
        }
    }

    // MARK: Sign-in

    private suspend fun waitForSignInReady(timeoutMs: Long = 15_000) {
        if (synchronized(lock) { client == null }) start()
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            val step = _auth.value
            val current = synchronized(lock) { client }
            val needsRetry = current != null && synchronized(lock) { current in failedParamsClients }
            when (step) {
                AuthStep.Starting, AuthStep.LoggingOut, AuthStep.Closed -> {
                    if (step == AuthStep.Closed && current == null) start()
                    if (step == AuthStep.Starting && needsRetry && current != null) setParameters(current)
                    delay(100)
                }
                else -> return
            }
        }
    }

    suspend fun submitPhone(phone: String) {
        waitForSignInReady()
        try {
            send(TdApi.SetAuthenticationPhoneNumber(phone, null))
        } catch (e: TelegramException) {
            if (e.code == 400 && e.message.contains("setTdlibParameters", ignoreCase = true)) {
                AppLog.warn("submitPhone: TDLib still needed parameters; initializing and retrying")
                synchronized(lock) { client }?.let { setParameters(it) }
                waitForSignInReady()
                send(TdApi.SetAuthenticationPhoneNumber(phone, null))
            } else {
                throw e
            }
        }
    }
    suspend fun submitCode(code: String) { send(TdApi.CheckAuthenticationCode(code)) }

    /** Asks Telegram for the code the other way it offered; the new state arrives as a fresh [AuthStep.WaitCode]. */
    suspend fun resendCode() { send(TdApi.ResendAuthenticationCode(TdApi.ResendCodeReasonUserRequest())) }
    suspend fun submitPassword(password: String) { send(TdApi.CheckAuthenticationPassword(password)) }

    /**
     * Deletes a channel and every message in it for all members (Settings › Delete library, iOS `deleteChannel`). Only
     * for a channel this account can delete for everyone; otherwise it refuses rather than just leaving it, which would
     * look deleted but isn't. A channel that is already gone counts as deleted. Returns false when it refused.
     */
    suspend fun deleteChannel(chatId: Long): Boolean {
        val chat = try {
            send(TdApi.GetChat(chatId))
        } catch (e: TelegramException) {
            if (e.code == 400 && e.message.contains("not found", ignoreCase = true)) {
                AppLog.info("Delete library: the channel was already gone")
                return true
            }
            throw e
        }
        if (!chat.canBeDeletedForAllUsers) return false
        send(TdApi.DeleteChat(chatId))
        AppLog.info("Delete library: the channel was deleted")
        return true
    }

    suspend fun logOut() {
        synchronized(lock) { sessionWatch.ownSignOut() }
        runCatching { send(TdApi.LogOut()) }
    }

    /** Signs out and starts a fresh login, like "Use a different Telegram account" on iOS. */
    suspend fun switchAccount() {
        val old = synchronized(lock) { client }
        if (old != null) {
            synchronized(lock) { sessionWatch.ownSignOut() }
            if (_auth.value == AuthStep.Ready) {
                try {
                    send(TdApi.LogOut())
                } catch (_: Throwable) {
                    runCatching { send(TdApi.Close()) }
                }
            } else {
                runCatching { send(TdApi.Close()) }
            }
            waitUntilClosed(old)
        }
        synchronized(lock) { if (client === old) client = null }
        start()
    }

    // MARK: Updates

    private fun isCurrent(c: Client) = synchronized(lock) { client === c }

    /** Days without use after which Telegram deletes the account (and the library with it); null when unknown. */
    /**
     * Telegram's clock in epoch ms (iOS `telegramTime`), waiting up to [timeoutMs] for a connection; null when it
     * isn't known. Recently Deleted dates and the 30-day cleanup use it, so a wrong phone clock can't delete early.
     */
    suspend fun telegramTimeMs(timeoutMs: Long = 0): Long? {
        if (!connected.value) {
            kotlinx.coroutines.withTimeoutOrNull(timeoutMs) { connected.first { it } } ?: return null
        }
        val seconds = (runCatching { send(TdApi.GetOption("unix_time")) }.getOrNull() as? TdApi.OptionValueInteger)?.value ?: return null
        return if (seconds > 0) seconds * 1000 else null
    }

    suspend fun accountTtlDays(): Int? = runCatching { send(TdApi.GetAccountTtl()).days }.getOrNull()

    /** 730 days is Telegram's maximum. */
    suspend fun setAccountTtl(days: Int) {
        send(TdApi.SetAccountTtl(TdApi.AccountTtl(days)))
        AppLog.info("Account self-destruct set to $days days")
    }

    /** Sends text and returns the message only once Telegram has stored it (not TDLib's local, pending copy). */
    suspend fun sendText(chatId: Long, text: String): TdApi.Message {
        val content = TdApi.InputMessageText(TdApi.FormattedText(text, emptyArray()), null, false)
        val pending = send(TdApi.SendMessage(chatId, null, null, null, null, content))
        return withTimeoutOrNull(30_000) { awaitSent(pending.id) }
            ?: throw TelegramException(408, "Request timeout")
    }

    suspend fun awaitSent(pendingId: Long): TdApi.Message {
        val waiter = synchronized(lock) {
            finishedSends.remove(pendingId)?.let { return it.getOrThrow() }
            CompletableDeferred<TdApi.Message>().also { sendWaiters[pendingId] = it }
        }
        return try { waiter.await() } finally { synchronized(lock) { sendWaiters.remove(pendingId) } }
    }

    internal fun finishSend(oldId: Long, result: Result<TdApi.Message>) {
        val waiter = synchronized(lock) {
            sendWaiters.remove(oldId) ?: run { finishedSends[oldId] = result; null }
        } ?: return
        result.fold({ waiter.complete(it) }, { waiter.completeExceptionally(it) })
    }

    private fun handle(obj: TdApi.Object, from: Client) {
        when (obj) {
            is TdApi.UpdateMessageSendSucceeded -> finishSend(obj.oldMessageId, Result.success(obj.message))
            is TdApi.UpdateMessageSendFailed -> finishSend(obj.oldMessageId, Result.failure(TelegramException(obj.error.code, obj.error.message)))
            is TdApi.UpdateConnectionState -> if (isCurrent(from)) _connected.value = obj.state is TdApi.ConnectionStateReady
            else -> Unit
        }
        if (obj is TdApi.UpdateAuthorizationState) {
            if (obj.authorizationState is TdApi.AuthorizationStateClosed) {
                synchronized(lock) {
                    closedClients.add(from)
                    initializingClients.remove(from)
                    failedParamsClients.remove(from)
                }
            }
            // A client being replaced (sign out, other account) must not drive the sign-in screens or clear the new one.
            if (!isCurrent(from)) return
            handleAuth(obj.authorizationState, from)
        }
        _updates.tryEmit(obj)
    }

    private fun handleAuth(state: TdApi.AuthorizationState, from: Client) {
        // Every step, by name only (no number, code or hint): an unexplained sign-out on the emulator left no trace.
        if (state !is TdApi.AuthorizationStateReady) AppLog.info("Telegram: ${state.javaClass.simpleName.removePrefix("AuthorizationState")}")
        when (state) {
            is TdApi.AuthorizationStateWaitTdlibParameters -> scope.launch { setParameters(from) }
            is TdApi.AuthorizationStateWaitPhoneNumber -> {
                synchronized(lock) { interactiveLogin = true }
                _auth.value = AuthStep.WaitPhone
            }
            is TdApi.AuthorizationStateWaitCode -> {
                synchronized(lock) { interactiveLogin = true }
                _auth.value = AuthStep.WaitCode(
                    CodeInfo.describe(state.codeInfo), CodeInfo.length(state.codeInfo.type),
                    CodeInfo.delivery(state.codeInfo.type), CodeInfo.resend(state.codeInfo),
                )
            }
            is TdApi.AuthorizationStateWaitPassword -> {
                synchronized(lock) { interactiveLogin = true }
                _auth.value = AuthStep.WaitPassword(state.passwordHint.orEmpty())
            }
            is TdApi.AuthorizationStateWaitEmailAddress, is TdApi.AuthorizationStateWaitEmailCode -> {
                synchronized(lock) { interactiveLogin = true }
                _auth.value = AuthStep.WaitEmail
            }
            is TdApi.AuthorizationStateWaitOtherDeviceConfirmation -> {
                synchronized(lock) { interactiveLogin = true }
                _auth.value = AuthStep.WaitOtherDevice(state.link)
            }
            is TdApi.AuthorizationStateWaitRegistration, is TdApi.AuthorizationStateWaitPremiumPurchase ->
                _auth.value = AuthStep.WaitRegistration
            is TdApi.AuthorizationStateReady -> {
                synchronized(lock) {
                    sessionWatch.ready()
                    if (interactiveLogin) {
                        freshLoginAtMs = System.currentTimeMillis()
                        interactiveLogin = false
                    }
                }
                _auth.value = AuthStep.Ready
                AppLog.info("Telegram session ready")
            }
            is TdApi.AuthorizationStateLoggingOut -> {
                synchronized(lock) { sessionWatch.loggingOut() }
                _auth.value = AuthStep.LoggingOut
            }
            is TdApi.AuthorizationStateClosing -> _auth.value = AuthStep.LoggingOut
            is TdApi.AuthorizationStateClosed -> {
                var pendingSends: List<CompletableDeferred<TdApi.Message>> = emptyList()
                val endedElsewhere = synchronized(lock) {
                    if (client === from) {
                        client = null
                        pendingSends = sendWaiters.values.toList()
                        sendWaiters.clear()
                    }
                    sessionWatch.closed()
                }
                pendingSends.forEach { it.completeExceptionally(TelegramException(0, "Connection closed")) }
                _auth.value = AuthStep.Closed
                if (endedElsewhere) {
                    AppLog.info("The Telegram session was ended outside this app")
                    _sessionEndedElsewhere.tryEmit(Unit)
                }
                // TDLib can't sign in again on a closed instance; start a fresh one so the phone step shows.
                if (!startingOver) start()
            }
        }
    }

    private suspend fun setParameters(from: Client) {
        val cfg = config ?: return
        val shouldRun = synchronized(lock) {
            if (client !== from || from in initializingClients) false
            else {
                initializingClients.add(from)
                failedParamsClients.remove(from)
                true
            }
        }
        if (!shouldRun) return
        try {
            // A key store that doesn't answer usually does a moment later; until then, wait rather than guess.
            var key: ByteArray? = null
            for (attempt in 0 until 40) {
                when (val read = keys.read()) {
                    is StoredKey.Found -> if (read.key.size == 32) { key = read.key; break } else {
                        key = newKey(); break
                    }
                    StoredKey.Missing -> { key = newKey(); break }
                    StoredKey.Failed -> delay(500)
                }
            }
            if (key == null) {
                synchronized(lock) { failedParamsClients.add(from) }
                AppLog.error("Couldn't read Telegram's database key; not starting Telegram")
                return
            }
            val p = TdApi.SetTdlibParameters().apply {
                useTestDc = cfg.useTestDc
                databaseDirectory = databaseDir.path
                filesDirectory = filesDir.path
                databaseEncryptionKey = key
                useFileDatabase = true
                useChatInfoDatabase = true
                // No message database: interrupted sends are reconciled from history instead of auto-resent (as on iOS).
                useMessageDatabase = false
                useSecretChats = false
                apiId = cfg.apiId
                apiHash = cfg.apiHash
                systemLanguageCode = cfg.languageCode
                deviceModel = cfg.deviceModel
                systemVersion = cfg.systemVersion
                applicationVersion = cfg.appVersion
            }
            try {
                send(p)
            } catch (e: TelegramException) {
                AppLog.error("setTdlibParameters failed: ${e.message}")
                if (e.message.contains("database encryption key", ignoreCase = true)) startOverAfterLostDatabaseKey(from)
                else {
                    synchronized(lock) { failedParamsClients.add(from) }
                    if (app.lelvo.core.session.TelegramErrors.keysRejected(e.message)) _auth.value = AuthStep.NeedsCredentials
                }
            }
        } finally {
            synchronized(lock) { initializingClients.remove(from) }
        }
    }

    private fun newKey(): ByteArray = ByteArray(32).also { java.security.SecureRandom().nextBytes(it); keys.write(it) }

    /**
     * TDLib's database doesn't open with the saved key. The session in it can't be recovered, so start a new database
     * and sign in again, instead of hanging. Only Telegram's session and cache go: the library, its keys and the index stay.
     */
    private suspend fun startOverAfterLostDatabaseKey(failed: Client) {
        synchronized(lock) {
            if (client !== failed || startingOver) return
            startingOver = true
            sessionWatch.ownSignOut()
        }
        AppLog.warn("Telegram's data on this device doesn't open with its saved key; starting it again, sign-in needed")
        runCatching { send(TdApi.Close()) }
        waitUntilClosed(failed)
        databaseDir.deleteRecursively(); filesDir.deleteRecursively()
        synchronized(lock) { if (client === failed) client = null; startingOver = false }
        start()
    }

    /** Waits until [old] has fully closed, so a new client never opens the database while the old one still holds it. */
    private suspend fun waitUntilClosed(old: Client?, timeoutMs: Long = 15_000) {
        if (old == null) return
        withTimeoutOrNull(timeoutMs) { while (synchronized(lock) { old !in closedClients }) delay(100) }
        synchronized(lock) { closedClients.remove(old) }
    }
}
