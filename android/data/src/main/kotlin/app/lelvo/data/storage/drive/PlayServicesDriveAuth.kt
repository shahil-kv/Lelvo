package app.lelvo.data.storage.drive

import android.content.Context
import android.content.Intent
import app.lelvo.core.storage.StorageError
import app.lelvo.core.support.AppLog
import com.google.android.gms.auth.GoogleAuthUtil
import com.google.android.gms.auth.api.identity.AuthorizationRequest
import com.google.android.gms.auth.api.identity.AuthorizationResult
import com.google.android.gms.auth.api.identity.Identity
import com.google.android.gms.common.api.ApiException
import com.google.android.gms.common.api.CommonStatusCodes
import com.google.android.gms.common.api.Scope
import com.google.android.gms.tasks.Task
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * Google Play services Authorization API implementation of [DriveAuth] (issue #148, Debug-only).
 *
 * Uses package name + signing-key SHA-1 registered in Google Cloud Console (no OAuth client secret or client ID
 * embedded in the app). Tokens stay in memory only and are never logged.
 */
class PlayServicesDriveAuth(
    context: Context,
) : DriveAuth {
    private val appContext = context.applicationContext
    private val client = Identity.getAuthorizationClient(appContext)
    private val scope = Scope(DriveAuth.DRIVE_FILE_SCOPE)

    @Volatile private var cachedToken: String? = null

    override suspend fun accessToken(forceRefresh: Boolean): String {
        val current = cachedToken
        if (!forceRefresh && !current.isNullOrBlank()) return current

        if (forceRefresh) {
            cachedToken = null
            if (!current.isNullOrBlank()) clearPlayServicesToken(current)
        }

        val result = authorize()
        if (result.hasResolution()) {
            AppLog.warn("Drive silent auth needs user consent")
            throw StorageError.AuthExpired
        }
        return extractAndCacheToken(result)
    }

    override suspend fun authorizeInteractive(): DriveAuthStep {
        val result = authorize()
        if (result.hasResolution()) {
            val pending = result.pendingIntent
                ?: throw StorageError.AuthExpired
            return DriveAuthStep.NeedsConsent(pending.intentSender)
        }
        extractAndCacheToken(result)
        return DriveAuthStep.SignedIn
    }

    override suspend fun handleConsentResult(data: Intent?): Boolean {
        if (data == null) return false
        val result = try {
            withContext(Dispatchers.IO) {
                client.getAuthorizationResultFromIntent(data)
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: ApiException) {
            if (e.statusCode == CommonStatusCodes.CANCELED) return false
            AppLog.warn("Drive consent failed (status=${e.statusCode})")
            throw mapApiException(e)
        } catch (e: Exception) {
            AppLog.warn("Drive consent failed (${e.javaClass.simpleName})")
            throw StorageError.AuthExpired
        }
        extractAndCacheToken(result)
        return true
    }

    /**
     * Forgets this device's cached token only (Q13). `GoogleAuthUtil.clearToken` clears the local Play services
     * cache on this device and never calls `AuthorizationClient.revokeAccess` or Google's revoke endpoint, so the
     * user's other devices keep backing up.
     */
    override suspend fun signOut() {
        val token = cachedToken
        cachedToken = null
        if (!token.isNullOrBlank()) {
            clearPlayServicesToken(token)
        }
    }

    private suspend fun authorize(): AuthorizationResult {
        val request = AuthorizationRequest.builder()
            .setRequestedScopes(listOf(scope))
            .build()
        return try {
            awaitTask(client.authorize(request))
        } catch (e: CancellationException) {
            throw e
        } catch (e: ApiException) {
            AppLog.warn("Drive authorize failed (status=${e.statusCode})")
            throw mapApiException(e)
        } catch (e: Exception) {
            // Not Google saying the sign-in is wrong (Play services busy, a timeout): wait and try again, like iOS treats
            // an unreadable Keychain or a Wi-Fi login page (EDGE_CASES F4, F5). Never a sign-out.
            AppLog.warn("Drive authorize failed (${e.javaClass.simpleName})")
            throw StorageError.TransientServerError
        }
    }

    private fun extractAndCacheToken(result: AuthorizationResult): String {
        val granted = result.grantedScopes
        if (granted.isNotEmpty() && !granted.contains(DriveAuth.DRIVE_FILE_SCOPE)) {
            cachedToken = null
            AppLog.warn("Drive auth missing required drive.file scope")
            throw StorageError.AuthRevoked
        }
        val token = result.accessToken
        if (token.isNullOrBlank()) {
            cachedToken = null
            throw StorageError.AuthExpired
        }
        cachedToken = token
        return token
    }

    private suspend fun clearPlayServicesToken(token: String) {
        withContext(Dispatchers.IO) {
            runCatching { GoogleAuthUtil.clearToken(appContext, token) }
        }
    }

    private fun mapApiException(e: ApiException): StorageError = storageErrorFor(e.statusCode)

    private suspend fun <T> awaitTask(task: Task<T>): T = suspendCancellableCoroutine { cont ->
        task.addOnSuccessListener { value ->
            if (cont.isActive) cont.resume(value)
        }.addOnFailureListener { error ->
            if (cont.isActive) cont.resumeWithException(error)
        }.addOnCanceledListener {
            if (cont.isActive) cont.cancel()
        }
    }

    internal companion object {
        /**
         * Only Google's own "sign in again" answers mean signed out. Anything else (no network, a timeout, Play services
         * busy or updating) is a wait, so the backup pauses instead of asking the user to sign in for nothing.
         */
        fun storageErrorFor(statusCode: Int): StorageError = when (statusCode) {
            CommonStatusCodes.CANCELED -> StorageError.Cancelled
            CommonStatusCodes.NETWORK_ERROR -> StorageError.NetworkUnavailable
            CommonStatusCodes.SIGN_IN_REQUIRED,
            CommonStatusCodes.RESOLUTION_REQUIRED,
            CommonStatusCodes.INVALID_ACCOUNT,
            -> StorageError.AuthExpired
            else -> StorageError.TransientServerError
        }
    }
}
