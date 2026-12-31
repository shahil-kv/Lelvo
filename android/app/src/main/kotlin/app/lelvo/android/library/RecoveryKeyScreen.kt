package app.lelvo.android.library

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import android.os.PersistableBundle
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import kotlinx.coroutines.launch
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import app.lelvo.android.R
import app.lelvo.android.onboarding.PrimaryCapsuleButton
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.android.ui.theme.LelvoRadius
import app.lelvo.android.ui.theme.LelvoSectionCard
import app.lelvo.android.ui.theme.LelvoSpacing
import app.lelvo.core.crypto.RecoveryKey

/**
 * Shows a new recovery key once (iOS `RecoveryKeyView`). Nothing in Lelvo or Telegram keeps a readable copy, so the
 * user has to save it now; Back does nothing, so it can't be skipped by accident.
 */
@Composable
fun RecoveryKeyScreen(
    key: RecoveryKey,
    initiallySaved: Boolean = false,
    cloudBackupSupported: Boolean = false,
    doneTitle: String? = null,
    onSaveOnDevice: (suspend () -> Boolean)? = null,
    onDone: () -> Unit,
) {
    BackHandler(enabled = !initiallySaved) {}
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    // Prevent screenshots and Recents snapshots while the recovery key is on screen.
    androidx.compose.runtime.DisposableEffect(context) {
        val window = (context as? android.app.Activity)?.window
        window?.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
        onDispose { window?.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
    }
    val haptics = LocalHapticFeedback.current
    var copied by rememberSaveable { mutableStateOf(false) }
    var savedOnDevice by rememberSaveable { mutableStateOf(initiallySaved) }
    var saveFailed by rememberSaveable { mutableStateOf(false) }
    var confirmingCopy by rememberSaveable { mutableStateOf(false) }
    // Groups of four, in rows of four: easy to copy onto paper without losing your place.
    val groups = key.groups
    val secondary = MaterialTheme.colorScheme.onSurfaceVariant
    val primaryLabel = doneTitle ?: if (initiallySaved) "Done" else if (savedOnDevice) "Continue" else "I've saved it"

    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        Column(Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding()) {
            Column(
                Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).padding(20.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(20.dp),
            ) {
                Column(Modifier.widthIn(max = 560.dp).padding(top = 8.dp), horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Box(
                        Modifier.size(60.dp).clip(RoundedCornerShape(LelvoRadius.lg))
                            .background(Lelvo.colors.accentSoft),
                        contentAlignment = Alignment.Center,
                    ) { Icon(painterResource(R.drawable.ic_key), null, Modifier.size(28.dp), tint = Lelvo.colors.accent) }
                    Text("Your recovery key", style = MaterialTheme.typography.headlineSmall.copy(fontWeight = FontWeight.Bold),
                        modifier = Modifier.semantics { heading() })
                    Text("The only way back into your photos if you forget your passphrase. Keep it in a password manager or on paper.",
                        style = MaterialTheme.typography.bodyMedium, color = secondary, textAlign = TextAlign.Center)
                }
                LelvoSectionCard(Modifier.widthIn(max = 560.dp)) {
                    Column(
                        Modifier.fillMaxWidth().padding(LelvoSpacing.md),
                        verticalArrangement = Arrangement.spacedBy(LelvoSpacing.sm),
                    ) {
                        SelectionContainer(Modifier.clearAndSetSemantics { contentDescription = "Recovery key: " + groups.joinToString(" ") }) {
                            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                groups.chunked(4).forEach { row ->
                                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                        for (i in 0 until 4) {
                                            val g = row.getOrNull(i)
                                            if (g == null) Spacer(Modifier.weight(1f)) else Text(
                                                g, textAlign = TextAlign.Center,
                                                style = MaterialTheme.typography.bodyLarge.copy(fontFamily = FontFamily.Monospace, fontWeight = FontWeight.SemiBold),
                                                modifier = Modifier.weight(1f)
                                                    .clip(RoundedCornerShape(LelvoRadius.sm))
                                                    .background(MaterialTheme.colorScheme.surfaceContainerHigh)
                                                    .padding(vertical = 10.dp),
                                            )
                                        }
                                    }
                                }
                            }
                        }
                        Row(
                            Modifier.fillMaxWidth()
                                .clip(RoundedCornerShape(LelvoRadius.md))
                                .background(if (copied) Lelvo.colors.green.copy(alpha = 0.12f) else MaterialTheme.colorScheme.surfaceContainerHigh)
                                .clickable(role = Role.Button) {
                                    copySecret(context, key.text)
                                    copied = true
                                    haptics.performHapticFeedback(HapticFeedbackType.Confirm)
                                    // Outlives this screen: the key is usually pasted after "I've saved it".
                                    android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({ clearIfStill(context.applicationContext, key.text) }, 120_000)
                                }
                                .padding(vertical = 11.dp),
                            horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically,
                        ) {
                            val tint = if (copied) Lelvo.colors.green else MaterialTheme.colorScheme.onSurface
                            Icon(painterResource(if (copied) R.drawable.ic_check_circle else R.drawable.ic_content_copy), null, Modifier.size(18.dp), tint = tint)
                            Spacer(Modifier.width(8.dp))
                            Text(if (copied) "Copied" else "Copy recovery key", style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.SemiBold), color = tint)
                        }
                        if (onSaveOnDevice != null || initiallySaved) {
                            Row(
                                Modifier.fillMaxWidth()
                                    .clip(RoundedCornerShape(LelvoRadius.md))
                                    .background(if (savedOnDevice) Lelvo.colors.green.copy(alpha = 0.12f) else Lelvo.colors.accentSoft)
                                    .clickable(enabled = !savedOnDevice && onSaveOnDevice != null, role = Role.Button) {
                                        saveFailed = false
                                        scope.launch {
                                            if (onSaveOnDevice?.invoke() == true) {
                                                savedOnDevice = true
                                                haptics.performHapticFeedback(HapticFeedbackType.Confirm)
                                            } else {
                                                saveFailed = true
                                            }
                                        }
                                    }
                                    .padding(vertical = 11.dp),
                                horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically,
                            ) {
                                val tint = if (savedOnDevice) Lelvo.colors.green else Lelvo.colors.accent
                                Icon(painterResource(if (savedOnDevice) R.drawable.ic_check_circle else R.drawable.ic_lock), null, Modifier.size(18.dp), tint = tint)
                                Spacer(Modifier.width(8.dp))
                                Text(
                                    if (savedOnDevice) {
                                        if (cloudBackupSupported) "Saved in Google Backup" else "Saved on this phone"
                                    } else {
                                        if (cloudBackupSupported) "Save to Google Backup" else "Save on this phone"
                                    },
                                    style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.SemiBold),
                                    color = tint,
                                )
                            }
                            Text(
                                if (saveFailed) "Couldn't save on this phone. Copy the recovery key above instead."
                                else if (cloudBackupSupported) "End-to-end encrypted by your Android lock screen so it restores automatically on a new Android phone."
                                else "Optional: keeps an encrypted copy locked behind your screen lock so you can view it in Settings to unlock another device.",
                                style = MaterialTheme.typography.bodySmall,
                                color = if (saveFailed) MaterialTheme.colorScheme.error else secondary,
                                textAlign = TextAlign.Center,
                                modifier = Modifier.fillMaxWidth(),
                            )
                        }
                    }
                }
                Row(
                    Modifier.widthIn(max = 560.dp).fillMaxWidth()
                        .clip(RoundedCornerShape(LelvoRadius.md))
                        .background(Lelvo.colors.orange.copy(alpha = 0.08f))
                        .padding(LelvoSpacing.sm)
                        .semantics(mergeDescendants = true) {},
                ) {
                    Icon(painterResource(R.drawable.ic_warning), null, Modifier.padding(top = 2.dp).size(18.dp), tint = Lelvo.colors.orange)
                    Spacer(Modifier.width(10.dp))
                    Text(buildAnnotatedString {
                        withStyle(SpanStyle(color = Lelvo.colors.orange, fontWeight = FontWeight.SemiBold)) { append("Lose both and your photos are gone. ") }
                        append("Nobody can recover them. Not Lelvo, not your storage provider.")
                    }, style = MaterialTheme.typography.bodyMedium)
                }
            }
            Box(Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.background).padding(20.dp), contentAlignment = Alignment.Center) {
                PrimaryCapsuleButton(primaryLabel) {
                    if (savedOnDevice || initiallySaved) onDone() else confirmingCopy = true
                }
            }
        }
    }

    if (confirmingCopy) {
        ConfirmRecoveryKeyDialog(
            key = key,
            canSaveOnDevice = !savedOnDevice && onSaveOnDevice != null,
            onSaveOnDevice = {
                saveFailed = false
                scope.launch {
                    if (onSaveOnDevice?.invoke() == true) {
                        savedOnDevice = true
                        confirmingCopy = false
                        haptics.performHapticFeedback(HapticFeedbackType.Confirm)
                        onDone()
                    } else {
                        saveFailed = true
                        confirmingCopy = false
                    }
                }
            },
            onDismiss = { confirmingCopy = false },
            onConfirmed = {
                confirmingCopy = false
                haptics.performHapticFeedback(HapticFeedbackType.Confirm)
                onDone()
            },
        )
    }
}

@Composable
private fun ConfirmRecoveryKeyDialog(
    key: RecoveryKey,
    canSaveOnDevice: Boolean,
    onSaveOnDevice: () -> Unit,
    onDismiss: () -> Unit,
    onConfirmed: () -> Unit,
) {
    val firstIndex = RecoveryKey.CONFIRMATION_INDICES[0]
    val lastIndex = RecoveryKey.CONFIRMATION_INDICES[1]
    var first by rememberSaveable { mutableStateOf("") }
    var last by rememberSaveable { mutableStateOf("") }
    val firstOk = key.matchesGroup(first, firstIndex)
    val lastOk = key.matchesGroup(last, lastIndex)
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Confirm recovery key") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(
                    "Enter the first and last 4-character groups from your saved recovery key to make sure you have a working copy.",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                OutlinedTextField(
                    value = first,
                    onValueChange = { first = it },
                    singleLine = true,
                    label = { Text("Group ${firstIndex + 1} (first 4 characters)") },
                    isError = first.trim().length >= 4 && !firstOk,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = last,
                    onValueChange = { last = it },
                    singleLine = true,
                    label = { Text("Group ${lastIndex + 1} (last 4 characters)") },
                    isError = last.trim().length >= 4 && !lastOk,
                    modifier = Modifier.fillMaxWidth(),
                )
                if (canSaveOnDevice) {
                    TextButton(onClick = onSaveOnDevice, modifier = Modifier.fillMaxWidth()) {
                        Text("Save on this phone instead", color = Lelvo.colors.accent)
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onConfirmed, enabled = firstOk && lastOk) { Text("Confirm & continue") }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("Go back") }
        },
    )
}

/** Copies without showing it in the clipboard preview or keyboard suggestions (Android 13+ reads the sensitive flag). */
private fun copySecret(context: Context, text: String) {
    val clip = ClipData.newPlainText("Recovery key", text)
    clip.description.extras = PersistableBundle().apply {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
        else putBoolean("android.content.extra.IS_SENSITIVE", true)
    }
    context.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
}

/** Like iOS's two-minute expiry: clears the clipboard only if the key is still what's on it. */
private fun clearIfStill(context: Context, text: String) {
    val cm = context.getSystemService(ClipboardManager::class.java)
    val current = runCatching { cm.primaryClip?.getItemAt(0)?.text?.toString() }.getOrNull()
    if (current == text) runCatching { cm.clearPrimaryClip() }
}
