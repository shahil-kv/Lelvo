package app.lelvo.data.storage.drive

import app.lelvo.core.storage.StorageError
import com.google.android.gms.common.api.CommonStatusCodes
import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

/** EDGE_CASES F4/F5 on Android: only Google's own "sign in again" answers stop the backup as signed out. */
class PlayServicesDriveAuthTest {
    @Test
    fun onlySignInAnswersMeanSignedOut() {
        val map = PlayServicesDriveAuth::storageErrorFor
        assertEquals(StorageError.AuthExpired, map(CommonStatusCodes.SIGN_IN_REQUIRED))
        assertEquals(StorageError.AuthExpired, map(CommonStatusCodes.RESOLUTION_REQUIRED))
        assertEquals(StorageError.AuthExpired, map(CommonStatusCodes.INVALID_ACCOUNT))
        assertEquals(StorageError.NetworkUnavailable, map(CommonStatusCodes.NETWORK_ERROR))
        assertEquals(StorageError.Cancelled, map(CommonStatusCodes.CANCELED))
        // A timeout or Play services being busy is a wait, never a sign-out.
        for (code in listOf(CommonStatusCodes.TIMEOUT, CommonStatusCodes.INTERNAL_ERROR, CommonStatusCodes.API_NOT_CONNECTED)) {
            assertEquals(StorageError.TransientServerError, map(code))
            assertNull(map(code).runStopCause)
        }
    }
}
