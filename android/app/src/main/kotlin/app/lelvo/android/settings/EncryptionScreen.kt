package app.lelvo.android.settings

import android.app.KeyguardManager
import android.content.Context
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.ui.platform.LocalContext
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume
import app.lelvo.android.R
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.android.ui.theme.LelvoSectionCard
import app.lelvo.android.ui.theme.LelvoSpacing
import app.lelvo.android.ui.theme.LelvoStatusPill
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.autofill.ContentType
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalAutofillManager
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.contentType
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.library.LibrarySetup
import app.lelvo.android.library.RecoveryKeyScreen
import app.lelvo.android.shell.Messages
import app.lelvo.core.crypto.Passphrase
import app.lelvo.core.crypto.RecoveryKey
import app.lelvo.core.storage.StorageError
import app.lelvo.data.LibraryException
import app.lelvo.data.PlusReleaseFlags
import app.lelvo.data.PlusStore
import app.lelvo.telegram.TelegramException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

private enum class Change { RecoveryKey, Passphrase }

/**
 * Passphrase and recovery key (iOS `EncryptionSettingsView`): make a new recovery key, change the passphrase, or add
 * a recovery key to a library from before recovery keys (which upgrades its header; the photos in Telegram stay
 * exactly as they are). Dialogs where iOS uses sheets; the new key shows full screen, once.
 */
@Composable
internal fun EncryptionScreen(app: LelvoApp, onBack: () -> Unit) {
    val library = app.library
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var needsUpgrade by remember { mutableStateOf(library.needsHeaderUpgrade) }
    var hasSavedKey by remember { mutableStateOf(library.hasSavedRecoveryKey) }
    var change by rememberSaveable { mutableStateOf<Change?>(null) }
    var confirmRemoveSaved by rememberSaveable { mutableStateOf(false) }
    var showDrill by rememberSaveable { mutableStateOf(false) }
    // Keep the recovery key in memory only (never rememberSaveable / savedInstanceState Bundle).
    var shownKeyText by remember { mutableStateOf<String?>(null) }
    var shownKeyAlreadySaved by remember { mutableStateOf(false) }
    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current.lifecycle
    androidx.compose.runtime.DisposableEffect(lifecycle, shownKeyAlreadySaved) {
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            // Re-lock a revealed saved recovery key when the app goes to background.
            if (event == androidx.lifecycle.Lifecycle.Event.ON_STOP && shownKeyAlreadySaved) {
                shownKeyText = null
                shownKeyAlreadySaved = false
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    // What storage has now, not a copy saved earlier: decides between "Add" and "New recovery key".
    LaunchedEffect(Unit) {
        if (runCatching { library.refreshHeader() }.isSuccess) needsUpgrade = library.needsHeaderUpgrade
        hasSavedKey = library.hasSavedRecoveryKey
    }

    shownKeyText?.let(RecoveryKey::parse)?.let { key ->
        RecoveryKeyScreen(
            key = key,
            initiallySaved = shownKeyAlreadySaved,
            onSaveOnDevice = if (shownKeyAlreadySaved) null else ({ library.saveRecoveryKey(key) }),
        ) {
            shownKeyText = null
            shownKeyAlreadySaved = false
            needsUpgrade = library.needsHeaderUpgrade
            hasSavedKey = library.hasSavedRecoveryKey
        }
        return
    }
    SettingsPage("Passphrase & recovery", onBack) {
        LelvoSectionCard(Modifier.padding(horizontal = LelvoSpacing.md, vertical = LelvoSpacing.sm)) {
            Column(
                Modifier.padding(LelvoSpacing.md),
                verticalArrangement = Arrangement.spacedBy(LelvoSpacing.xs),
            ) {
                LelvoStatusPill(
                    text = if (needsUpgrade) "Recovery key missing" else "End-to-end encrypted",
                    iconRes = if (needsUpgrade) R.drawable.ic_warning else R.drawable.ic_lock,
                    tint = if (needsUpgrade) Lelvo.colors.orange else Lelvo.colors.green,
                )
                Text(
                    if (needsUpgrade) {
                        "This library has no recovery key yet: if you forget its passphrase, your photos can't be opened. Add one now. Your photos in ${app.library.words.name} stay exactly as they are."
                    } else {
                        "Your photos are encrypted on your devices before upload. Your passphrase or recovery key unlocks them on a new device."
                    },
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        SettingRow(if (needsUpgrade) "Add a recovery key" else "New recovery key",
            if (needsUpgrade) null else "Your old recovery key stops working", icon = R.drawable.ic_key) { change = Change.RecoveryKey }
        SettingRow("Change passphrase", if (needsUpgrade) "Your library also gets a recovery key" else "Your recovery key keeps working", icon = R.drawable.ic_lock) {
            change = Change.Passphrase
        }
        if (PlusStore.OFFERED && PlusReleaseFlags.RECOVERY_KEY_DRILL) {
            SettingRow("Test recovery key or passphrase", "Prove your key unlocks this library locally", icon = R.drawable.ic_verified) {
                showDrill = true
            }
        }
        if (!needsUpgrade && hasSavedKey) {
            SettingRow("View recovery key", "Saved on this phone · locked behind your screen lock", icon = R.drawable.ic_key) {
                scope.launch {
                    val ok = confirmRecoveryView(context)
                    if (!ok) return@launch
                    val saved = library.savedRecoveryKey()
                    if (saved != null) {
                        shownKeyAlreadySaved = true
                        shownKeyText = saved.text
                    } else {
                        hasSavedKey = false
                        Messages.show(Messages.Style.Failure, "Recovery key not found", "Couldn't read the saved recovery key.")
                    }
                }
            }
            SettingRow("Remove saved recovery key", "Your recovery key still works if you kept another copy", icon = R.drawable.ic_delete) {
                confirmRemoveSaved = true
            }
        }
    }

    if (showDrill) {
        val haptics = LocalHapticFeedback.current
        var secret by remember { mutableStateOf("") }
        var checking by remember { mutableStateOf(false) }
        var result by remember { mutableStateOf<Boolean?>(null) }
        AlertDialog(
            onDismissRequest = { if (!checking) showDrill = false },
            title = { Text("Recovery Key Drill") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text("Enter your passphrase or recovery key to confirm it unlocks this library. Checked locally; never logged.")
                    OutlinedTextField(
                        value = secret,
                        onValueChange = { secret = it; result = null },
                        label = { Text("Passphrase or recovery key") },
                        visualTransformation = PasswordVisualTransformation(),
                        keyboardOptions = KeyboardOptions(
                            keyboardType = KeyboardType.Password,
                            autoCorrectEnabled = false,
                        ),
                        singleLine = true,
                    )
                    when (result) {
                        true -> Text("Verified — this key unlocks your library.", color = Lelvo.colors.green)
                        false -> Text("Doesn't match this library. Check spelling and try again.", color = Lelvo.colors.red)
                        null -> Unit
                    }
                }
            },
            confirmButton = {
                TextButton(
                    enabled = !checking && secret.isNotBlank(),
                    onClick = {
                        val candidate = secret
                        checking = true
                        scope.launch {
                            val ok = library.verifySecret(candidate)
                            checking = false
                            result = ok
                            haptics.performHapticFeedback(if (ok) HapticFeedbackType.Confirm else HapticFeedbackType.Reject)
                            if (ok) secret = ""
                        }
                    },
                ) {
                    Text(if (checking) "Verifying…" else "Verify")
                }
            },
            dismissButton = {
                TextButton(enabled = !checking, onClick = { showDrill = false }) { Text("Close") }
            },
        )
    }

    if (confirmRemoveSaved) {
        AlertDialog(
            onDismissRequest = { confirmRemoveSaved = false },
            title = { Text("Remove saved recovery key?") },
            text = { Text("Your recovery key still works, but you'll need your own copy if you forget your passphrase.") },
            confirmButton = {
                TextButton(onClick = {
                    library.deleteSavedRecoveryKey()
                    hasSavedKey = false
                    confirmRemoveSaved = false
                    Messages.show(Messages.Style.Success, "Removed saved recovery key")
                }) { Text("Remove") }
            },
            dismissButton = { TextButton(onClick = { confirmRemoveSaved = false }) { Text("Cancel") } },
        )
    }

    when (change) {
        Change.RecoveryKey -> SecretDialog(
            title = if (needsUpgrade) "Add a recovery key" else "New recovery key",
            note = if (needsUpgrade) "Enter your passphrase to add a recovery key." else "Enter your passphrase. Your old recovery key will stop working.",
            fields = listOf("Passphrase" to ContentType.Password),
            problem = { null },
            onDismiss = { change = null },
        ) { values -> library.newRecoveryKey(values[0]).also { shownKeyText = it.text } }
        Change.Passphrase -> {
            val autofillManager = LocalAutofillManager.current
            SecretDialog(
                title = "Change passphrase",
                note = if (needsUpgrade) "Your library also gets a recovery key." else "Your recovery key keeps working.",
                fields = listOf(
                    "Current passphrase or recovery key" to ContentType.Password,
                    "New passphrase (10+ characters)" to ContentType.NewPassword,
                    "Repeat new passphrase" to ContentType.NewPassword,
                ),
                problem = { v ->
                    if (v[1].isEmpty()) {
                        null
                    } else {
                        val normNew = java.text.Normalizer.normalize(Passphrase.normalized(v[1]), java.text.Normalizer.Form.NFC)
                        val normCur = java.text.Normalizer.normalize(Passphrase.normalized(v[0]), java.text.Normalizer.Form.NFC)
                        if (v[0].isNotEmpty() && normNew == normCur) {
                            "Choose a different passphrase from your current one."
                        } else {
                            LibrarySetup.passphraseProblem(v[1], v[2], acknowledged = true)
                        }
                    }
                },
                onDismiss = { change = null },
            ) { values ->
                val key = library.changePassphrase(values[0], values[1])
                autofillManager?.commit()
                if (key != null) shownKeyText = key.text else Messages.show(Messages.Style.Success, "Passphrase changed", "Use the new one on your other devices.")
            }
        }
        null -> {}
    }
}

/**
 * A dialog of secret fields whose action runs once every field is filled and [problem] has nothing to say. Argon2id
 * takes a few seconds, so the dialog stays open, saying it's working, until the action ends; an error stays in it.
 */
@Composable
private fun SecretDialog(
    title: String, note: String, fields: List<Pair<String, ContentType>>, problem: (List<String>) -> String?,
    onDismiss: () -> Unit, action: suspend (List<String>) -> Unit,
) {
    val scope = rememberCoroutineScope()
    var values by remember { mutableStateOf(List(fields.size) { "" }) }
    var reveal by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var working by remember { mutableStateOf(false) }
    val hint = problem(values)
    val ready = values.all { it.isNotEmpty() } && hint == null && !working
    AlertDialog(
        onDismissRequest = { if (!working) onDismiss() },
        title = { Text(title) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(note)
                fields.forEachIndexed { i, (label, type) ->
                    val last = i == fields.lastIndex
                    OutlinedTextField(
                        values[i], { v -> values = values.toMutableList().also { it[i] = v }; error = null },
                        singleLine = true, enabled = !working, label = { Text(label) },
                        isError = last && error != null,
                        trailingIcon = if (i == 0) {
                            { TextButton(onClick = { reveal = !reveal }) { Text(if (reveal) "Hide" else "Show") } }
                        } else null,
                        visualTransformation = if (reveal) VisualTransformation.None else PasswordVisualTransformation(),
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, autoCorrectEnabled = false),
                        modifier = Modifier.semantics { contentType = type },
                    )
                }
                (error ?: hint)?.let { msg ->
                    Text(
                        msg,
                        style = MaterialTheme.typography.bodySmall,
                        color = if (error != null) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        },
        confirmButton = {
            TextButton(enabled = ready, onClick = {
                working = true
                scope.launch {
                    try {
                        action(values)
                        onDismiss()
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        error = when (e) {
                            is LibraryException -> e.message
                            is StorageError -> e.userMessage
                            is TelegramException -> e.friendly
                            else -> "Something went wrong. Try again."
                        }
                    } finally {
                        working = false
                    }
                }
            }) { Text(if (working) "Working…" else "Continue") }
        },
        dismissButton = { TextButton(onClick = onDismiss, enabled = !working) { Text("Cancel") } },
    )
}

/** Confirms screen lock (fingerprint, face or PIN) before showing the saved recovery key. Fails closed if no lock is set. */
private suspend fun confirmRecoveryView(context: Context): Boolean {
    val keyguard = context.getSystemService(KeyguardManager::class.java)
    if (keyguard?.isDeviceSecure != true) return false
    return suspendCancellableCoroutine { cont ->
        val builder = BiometricPrompt.Builder(context)
            .setTitle("View recovery key")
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
                if (cont.isActive) cont.resume(true)
            }
            override fun onAuthenticationError(errorCode: Int, errString: CharSequence?) {
                if (cont.isActive) cont.resume(false)
            }
        })
    }
}
