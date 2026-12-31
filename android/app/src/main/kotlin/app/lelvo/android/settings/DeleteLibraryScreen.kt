package app.lelvo.android.settings

import android.app.KeyguardManager
import android.content.Context
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.R
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.LibraryDeletionCheck
import app.lelvo.core.storage.LibraryNotOwnedException
import app.lelvo.core.support.AppLog
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlin.coroutines.resume

/** What the delete screen shows, from the same counts as the Backup tab. */
private data class DeleteSummary(val title: String, val total: Int, val onlyInCloud: Int, val onPhone: Int)

private enum class DeleteStep { Review, Confirm, Deleting, Done }

/**
 * Settings › Delete library (iOS `DeleteLibraryView`), as a Material full-screen dialog in three locks like deleting a
 * GitHub repository: read what is lost, type the library's name, then the phone's screen lock. Phone photos are never
 * touched. [onDeleted] closes Settings and resets the app; `true` opens the storage chooser next.
 */
@Composable
fun DeleteLibraryScreen(app: LelvoApp, onCancel: () -> Unit, onDeleted: (chooseStorage: Boolean) -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val haptics = LocalHapticFeedback.current
    val drive = app.library.words.kind == StorageKind.OwnCloud
    var step by remember { mutableStateOf(DeleteStep.Review) }
    var summary by remember { mutableStateOf<DeleteSummary?>(null) }
    var typed by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    val title = summary?.title.orEmpty()
    val matches = LibraryDeletionCheck.nameMatches(typed, title)

    LaunchedEffect(Unit) {
        summary = withContext(Dispatchers.IO) {
            val s = app.backup.snapshot()
            DeleteSummary(app.libraryTitle(), s.backedUp + s.cloudOnly, s.cloudOnly, s.onPhone)
        }
    }
    // Once it starts there is no way back: Back does nothing until the app has reset.
    BackHandler { if (step == DeleteStep.Review || step == DeleteStep.Confirm) onCancel() }

    fun delete() {
        error = null
        scope.launch {
            when (confirmScreenLock(context)) {
                LockResult.Cancelled -> return@launch
                LockResult.Failed -> { error = "Couldn't confirm it's you. Nothing was deleted."; return@launch }
                LockResult.Passed, LockResult.NoLock -> Unit
            }
            step = DeleteStep.Deleting
            try {
                if (!LibraryDeletionCheck.nameMatches(typed, app.libraryTitle())) {
                    error = "The name you typed doesn't match the library's name. Nothing was deleted."
                    step = DeleteStep.Confirm
                    return@launch
                }
                val provider = app.storage.current() ?: run {
                    error = "There's no library connected to delete. Nothing was changed."
                    step = DeleteStep.Confirm
                    return@launch
                }
                AppLog.info("Delete library: confirmed by the user, stopping uploads first")
                // No upload may land in a library that is going away.
                app.pauseBackup()
                repeat(20) { if (app.backup.isRunning) delay(250) }
                withContext(Dispatchers.IO) { provider.removeLibrary() }
                AppLog.info("Delete library: done")
                haptics.performHapticFeedback(HapticFeedbackType.Confirm)
                step = DeleteStep.Done
            } catch (e: CancellationException) {
                throw e
            } catch (e: LibraryNotOwnedException) {
                error = e.message
                step = DeleteStep.Confirm
            } catch (e: Exception) {
                AppLog.warn("Delete library failed: ${e.javaClass.simpleName}")
                error = "Couldn't delete the library. Check your connection and try again. Nothing was deleted."
                step = DeleteStep.Confirm
            }
        }
    }

    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.surface) {
        Column(Modifier.fillMaxSize().statusBarsPadding().windowInsetsPadding(WindowInsets.navigationBars.union(WindowInsets.ime))) {
            if (step == DeleteStep.Review || step == DeleteStep.Confirm) {
                IconButton(onClick = onCancel, modifier = Modifier.padding(4.dp)) {
                    Icon(painterResource(R.drawable.ic_close), contentDescription = "Close")
                }
            } else Spacer(Modifier.height(56.dp))
            AnimatedContent(step, label = "delete step", modifier = Modifier.weight(1f)) { s ->
                Column(
                    Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 24.dp),
                    verticalArrangement = Arrangement.spacedBy(16.dp),
                ) {
                    when (s) {
                        DeleteStep.Review -> {
                            Hero(R.drawable.ic_warning, Lelvo.colors.red, "Delete “$title”?",
                                if (drive) "It goes to your Google Drive trash, which Google empties after 30 days." else "This can't be undone.")
                            summary?.takeIf { it.onlyInCloud > 0 }?.let { sm ->
                                Text(buildAnnotatedString {
                                    withStyle(SpanStyle(fontWeight = FontWeight.SemiBold)) {
                                        append("%,d ${if (sm.onlyInCloud == 1) "item exists" else "items exist"} only in this library. ".format(sm.onlyInCloud))
                                    }
                                    append(if (drive) "After 30 days they're gone." else "They'll be gone for good.")
                                }, color = Lelvo.colors.red)
                            }
                            val total = summary?.total?.let { "%,d".format(it) } ?: "…"
                            Text(if (drive) "All $total photos and videos in ${app.library.words.yourLibrary} move to the trash, with the library itself."
                                else "All $total photos and videos in ${app.library.words.yourLibrary} are deleted, with the library itself.")
                            val phone = summary?.onPhone?.let { "%,d".format(it) } ?: "…"
                            Text("The $phone photos on this phone stay, but they're no longer backed up.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        DeleteStep.Confirm -> {
                            Hero(R.drawable.ic_delete, Lelvo.colors.red, "Confirm the name", "So nothing is deleted by a stray tap.")
                            val focus = remember { FocusRequester() }
                            LaunchedEffect(Unit) { runCatching { focus.requestFocus() } }
                            OutlinedTextField(
                                value = typed, onValueChange = { typed = it },
                                label = { Text("Type $title to confirm") },
                                singleLine = true,
                                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false),
                                colors = if (matches) OutlinedTextFieldDefaults.colors(focusedBorderColor = Lelvo.colors.red, unfocusedBorderColor = Lelvo.colors.red,
                                    focusedLabelColor = Lelvo.colors.red) else OutlinedTextFieldDefaults.colors(),
                                modifier = Modifier.fillMaxWidth().focusRequester(focus).semantics { contentDescription = "Library name" },
                            )
                            error?.let { Text(it, color = Lelvo.colors.red, style = MaterialTheme.typography.bodySmall) }
                        }
                        DeleteStep.Deleting -> Column(Modifier.fillMaxWidth().padding(top = 80.dp), horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(16.dp)) {
                            CircularProgressIndicator()
                            Text("Deleting “$title”", style = MaterialTheme.typography.titleLarge)
                            Text("Keep Lelvo open. It only takes a moment.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        DeleteStep.Done -> {
                            Spacer(Modifier.height(48.dp))
                            Hero(R.drawable.ic_check_circle, Lelvo.colors.green, "Library deleted",
                                app.library.words.deletedConfirmation(title))
                        }
                    }
                }
            }
            Column(Modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                when (step) {
                    DeleteStep.Review -> {
                        RedButton("I understand, continue", enabled = summary != null) { step = DeleteStep.Confirm }
                        KeepButton(onCancel)
                    }
                    DeleteStep.Confirm -> {
                        RedButton("Delete this library", enabled = matches) { delete() }
                        KeepButton(onCancel)
                    }
                    DeleteStep.Deleting -> Unit
                    DeleteStep.Done -> {
                        Button(onClick = { onDeleted(true) }, modifier = Modifier.fillMaxWidth().height(52.dp)) { Text("Choose where to back up") }
                        OutlinedButton(onClick = { onDeleted(false) }, modifier = Modifier.fillMaxWidth().height(52.dp)) { Text("Close") }
                    }
                }
            }
        }
    }
}

@Composable
private fun Hero(icon: Int, tint: Color, title: String, detail: String) {
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Box(Modifier.size(56.dp).background(tint.copy(alpha = 0.14f), CircleShape), contentAlignment = Alignment.Center) {
            Icon(painterResource(icon), contentDescription = null, tint = tint, modifier = Modifier.size(28.dp))
        }
        Text(title, style = MaterialTheme.typography.headlineSmall)
        Text(detail, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Start)
    }
}

@Composable
private fun RedButton(label: String, enabled: Boolean, onClick: () -> Unit) {
    Button(
        onClick = onClick, enabled = enabled, modifier = Modifier.fillMaxWidth().height(52.dp),
        colors = ButtonDefaults.buttonColors(containerColor = Lelvo.colors.red, contentColor = Color.White),
    ) { Text(label) }
}

@Composable
private fun KeepButton(onClick: () -> Unit) {
    TextButton(onClick = onClick, modifier = Modifier.fillMaxWidth()) { Text("Keep my library") }
}

private enum class LockResult { Passed, Cancelled, Failed, NoLock }

/** The phone's screen lock (fingerprint, face or PIN), framework prompt only: no new library (AGENTS.md 7). */
private suspend fun confirmScreenLock(context: Context): LockResult {
    val keyguard = context.getSystemService(KeyguardManager::class.java)
    // No screen lock set: the typed name is the last lock, as on GitHub.
    if (keyguard?.isDeviceSecure != true) return LockResult.NoLock
    return suspendCancellableCoroutine { cont ->
        val builder = BiometricPrompt.Builder(context)
            .setTitle("Delete your library")
            .setSubtitle("Confirm it's you")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            builder.setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG or BiometricManager.Authenticators.DEVICE_CREDENTIAL)
        } else {
            @Suppress("DEPRECATION") builder.setDeviceCredentialAllowed(true)
        }
        val signal = CancellationSignal()
        cont.invokeOnCancellation { signal.cancel() }
        builder.build().authenticate(signal, context.mainExecutor, object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult?) {
                if (cont.isActive) cont.resume(LockResult.Passed)
            }
            override fun onAuthenticationError(errorCode: Int, errString: CharSequence?) {
                if (!cont.isActive) return
                val cancelled = errorCode == BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED || errorCode == BiometricPrompt.BIOMETRIC_ERROR_CANCELED
                cont.resume(if (cancelled) LockResult.Cancelled else LockResult.Failed)
            }
        })
    }
}
