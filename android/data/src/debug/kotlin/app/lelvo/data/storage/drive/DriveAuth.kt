package app.lelvo.data.storage.drive

import android.content.Intent
import android.content.IntentSender

/**
 * Google Drive OAuth access behind an interface (Debug-only until Phase 3.9).
 *
 * Implementations request only [DRIVE_FILE_SCOPE] and must never log tokens, codes, or raw auth payloads
 * (AGENTS.md rule 4).
 */
interface DriveAuth {
    /**
     * Returns a current OAuth access token without showing UI.
     *
     * When [forceRefresh] is true (for example after HTTP 401), any cached token is cleared first.
     * Throws [app.lelvo.core.storage.StorageError.AuthExpired] or [app.lelvo.core.storage.StorageError.AuthRevoked]
     * if user consent is needed or access was revoked.
     */
    suspend fun accessToken(forceRefresh: Boolean = false): String

    /**
     * Interactive sign-in entry point. Returns [DriveAuthStep.SignedIn] if Play services already holds a valid
     * grant, or [DriveAuthStep.NeedsConsent] with an [IntentSender] for the Activity to launch Google's consent sheet.
     */
    suspend fun authorizeInteractive(): DriveAuthStep

    /**
     * Completes an interactive consent flow started from [DriveAuthStep.NeedsConsent].
     * Returns true when `drive.file` access was granted and a token is ready; false when the user cancelled.
     */
    suspend fun handleConsentResult(data: Intent?): Boolean

    /**
     * Forgets this device's cached token only. NEVER revokes the OAuth grant: a revoke signs every device out
     * (spike 3.1, Q13).
     */
    suspend fun signOut()

    companion object {
        const val DRIVE_FILE_SCOPE: String = "https://www.googleapis.com/auth/drive.file"
    }
}

sealed interface DriveAuthStep {
    data object SignedIn : DriveAuthStep
    data class NeedsConsent(val intentSender: IntentSender) : DriveAuthStep
}
