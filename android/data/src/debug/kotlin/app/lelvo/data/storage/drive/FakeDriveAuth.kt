package app.lelvo.data.storage.drive

import android.content.Intent
import app.lelvo.core.storage.StorageError

/**
 * In-memory [DriveAuth] fake for unit and integration tests.
 *
 * Supports rotating tokens on `forceRefresh = true` and injecting auth errors.
 */
class FakeDriveAuth(
    initialToken: String = "ya29.fake-test-token-initial",
    private val refreshedToken: String = "ya29.fake-test-token-refreshed",
) : DriveAuth {
    @Volatile var token: String? = initialToken
    @Volatile var nextError: StorageError? = null
    @Volatile var refreshCount: Int = 0
        private set
    @Volatile var signOutCount: Int = 0
        private set

    override suspend fun accessToken(forceRefresh: Boolean): String {
        nextError?.let { throw it }
        if (forceRefresh) {
            refreshCount++
            token = refreshedToken
        }
        return token ?: throw StorageError.AuthExpired
    }

    override suspend fun authorizeInteractive(): DriveAuthStep {
        nextError?.let { throw it }
        if (token == null) token = refreshedToken
        return DriveAuthStep.SignedIn
    }

    override suspend fun handleConsentResult(data: Intent?): Boolean = data != null

    override suspend fun signOut() {
        signOutCount++
        token = null
    }
}
