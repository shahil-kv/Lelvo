package app.lelvo.android.signin

import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import app.lelvo.android.R
import app.lelvo.android.onboarding.OnboardingPage
import app.lelvo.android.onboarding.PrimaryButton
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.core.onboarding.OnboardingCopy
import app.lelvo.core.storage.StorageError
import app.lelvo.data.storage.DriveBridge
import app.lelvo.data.storage.DriveSignInStep
import kotlinx.coroutines.launch

/**
 * Step-2 Google Drive sign-in page (phase-3-drive.md, Google API Services User Data Policy):
 * explains in context what Lelvo accesses, then opens Google's native Play services consent sheet.
 */
@Composable
fun DriveSignInScreen(
    drive: DriveBridge,
    copy: OnboardingCopy.DriveSetup,
    onSignedIn: () -> Unit,
    onBack: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }

    val consentLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.StartIntentSenderForResult(),
    ) { result ->
        scope.launch {
            busy = true
            try {
                if (drive.handleConsentResult(result.data)) {
                    error = null
                    onSignedIn()
                }
            } catch (e: StorageError) {
                error = e.userMessage
            } catch (_: Exception) {
                error = "Google sign-in didn't finish. Try again."
            } finally {
                busy = false
            }
        }
    }

    BackHandler(enabled = !busy, onBack = onBack)

    OnboardingPage(
        icon = R.drawable.ic_cloud,
        title = copy.title,
        subtitle = copy.body,
        onBack = if (!busy) onBack else null,
        error = error,
        busy = busy,
        button = PrimaryButton(
            title = copy.button,
            enabled = !busy && drive.isAvailable,
            busyTitle = "Connecting to Google…",
        ) {
            if (busy) return@PrimaryButton
            busy = true
            error = null
            scope.launch {
                try {
                    when (val step = drive.authorizeInteractive()) {
                        DriveSignInStep.SignedIn -> onSignedIn()
                        is DriveSignInStep.NeedsConsent -> {
                            consentLauncher.launch(IntentSenderRequest.Builder(step.intentSender).build())
                        }
                    }
                } catch (e: StorageError) {
                    error = e.userMessage
                } catch (_: Exception) {
                    error = "Couldn't reach Google. Check your connection and try again."
                } finally {
                    busy = false
                }
            }
        },
    ) {
        Surface(
            shape = RoundedCornerShape(20.dp),
            color = MaterialTheme.colorScheme.surfaceContainer,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column(
                Modifier.padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                copy.points.forEachIndexed { idx, point ->
                    val icon = when (idx) {
                        0 -> R.drawable.ic_lock
                        1 -> R.drawable.ic_folder
                        else -> R.drawable.ic_cloud
                    }
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                        verticalAlignment = Alignment.Top,
                    ) {
                        Box(
                            Modifier
                                .size(32.dp)
                                .clip(CircleShape)
                                .background(Lelvo.colors.accentSoft),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                painterResource(icon),
                                contentDescription = null,
                                modifier = Modifier.size(18.dp),
                                tint = Lelvo.colors.accent,
                            )
                        }
                        Text(
                            point,
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurface,
                            modifier = Modifier.weight(1f),
                        )
                    }
                }
            }
        }
        Spacer(Modifier.height(12.dp))
        Text(
            copy.footnote,
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}
