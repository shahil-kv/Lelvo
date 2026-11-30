package app.lelvo.android.debug

import android.os.Bundle
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.lifecycle.lifecycleScope
import app.lelvo.data.storage.drive.DriveAuthStep
import app.lelvo.data.storage.drive.PlayServicesDriveAuth
import kotlinx.coroutines.launch

/**
 * Debug-only helper Activity to grant `drive.file` consent on `Pixel_9` and mirror Apple's `-driveConformance`
 * (`Shared/Debug/DriveConformanceView.swift`). Never compiled into Release builds.
 */
class DriveConformanceActivity : ComponentActivity() {
    private lateinit var auth: PlayServicesDriveAuth
    private val lines = mutableStateListOf<String>()
    private var busy by mutableStateOf(false)
    private var signedIn by mutableStateOf(false)

    private val consentLauncher = registerForActivityResult(
        ActivityResultContracts.StartIntentSenderForResult(),
    ) { result ->
        lifecycleScope.launch {
            busy = true
            try {
                val ok = auth.handleConsentResult(result.data)
                signedIn = ok
                append(if (ok) "Signed in (drive.file granted)" else "Sign-in cancelled")
            } catch (e: Exception) {
                append("Sign-in failed: ${e.javaClass.simpleName}")
            } finally {
                busy = false
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        auth = PlayServicesDriveAuth(this)

        setContent {
            MaterialTheme {
                Scaffold { padding ->
                    Column(
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(padding)
                            .padding(16.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Text("Drive check (Debug)", style = MaterialTheme.typography.titleLarge)
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Button(onClick = ::signIn, enabled = !busy) {
                                Text(if (signedIn) "Re-check sign-in" else "Sign in with Google")
                            }
                            OutlinedButton(onClick = ::signOut, enabled = !busy && signedIn) {
                                Text("Sign out (device)")
                            }
                        }
                        if (busy) {
                            CircularProgressIndicator()
                        }
                        LazyColumn(
                            modifier = Modifier
                                .fillMaxWidth()
                                .weight(1f),
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            items(lines) { line ->
                                Text(line, fontFamily = FontFamily.Monospace)
                            }
                        }
                    }
                }
            }
        }

        if (intent?.getBooleanExtra("autoSignIn", false) == true) {
            signIn()
        }
    }

    private fun signIn() {
        if (busy) return
        busy = true
        lifecycleScope.launch {
            try {
                when (val step = auth.authorizeInteractive()) {
                    DriveAuthStep.SignedIn -> {
                        signedIn = true
                        append("Signed in silently (drive.file)")
                    }
                    is DriveAuthStep.NeedsConsent -> {
                        append("Opening Google consent sheet")
                        consentLauncher.launch(IntentSenderRequest.Builder(step.intentSender).build())
                    }
                }
            } catch (e: Exception) {
                append("Auth error: ${e.javaClass.simpleName}")
            } finally {
                busy = false
            }
        }
    }

    private fun signOut() {
        if (busy) return
        busy = true
        lifecycleScope.launch {
            try {
                auth.signOut()
                signedIn = false
                append("Signed out on this device (grant kept)")
            } finally {
                busy = false
            }
        }
    }

    private fun append(msg: String) {
        lines += msg
        Log.i("DriveConformance", msg)
    }
}
