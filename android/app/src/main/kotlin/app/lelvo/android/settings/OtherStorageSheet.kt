package app.lelvo.android.settings

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.R
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.WebDAVConfig
import app.lelvo.core.storage.WebDAVCredentials
import app.lelvo.core.storage.WebDAVPreset
import kotlinx.coroutines.launch

/**
 * Clean 2-option Material 3 sheet opened from "Other cloud or server":
 * 1. Cloud Storage (S3) — Cloudflare R2, Backblaze B2, Amazon S3, Wasabi, MinIO
 * 2. Personal Server or NAS (WebDAV) — Nextcloud, Synology NAS, Hetzner Storage Box, custom HTTPS server
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun OtherStorageSheet(
    app: LelvoApp,
    onConnected: (StorageKind) -> Unit,
    onDismiss: () -> Unit,
) {
    var chosenKind by remember { mutableStateOf<StorageKind?>(null) }

    when (chosenKind) {
        StorageKind.S3 -> {
            S3SetupSheet(
                app = app,
                onConnected = { onConnected(StorageKind.S3) },
                onDismiss = { chosenKind = null },
            )
            return
        }
        StorageKind.WebDAV -> {
            WebDAVSetupSheet(
                app = app,
                onConnected = { onConnected(StorageKind.WebDAV) },
                onDismiss = { chosenKind = null },
            )
            return
        }
        else -> Unit
    }

    val palette = Lelvo.colors
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = MaterialTheme.colorScheme.surfaceContainerLow,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .padding(horizontal = 20.dp)
                .padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    "Other cloud or server",
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier.weight(1f),
                )
                IconButton(onClick = onDismiss) {
                    Icon(painterResource(R.drawable.ic_close), contentDescription = "Close")
                }
            }

            Surface(
                shape = RoundedCornerShape(16.dp),
                color = MaterialTheme.colorScheme.surface,
                border = BorderStroke(0.75.dp, palette.hairline),
            ) {
                Column {
                    ServerTypeRow(
                        icon = R.drawable.ic_cloud,
                        title = "Cloud Storage (S3)",
                        subtitle = "Cloudflare R2, Backblaze B2, Amazon S3, Wasabi, or MinIO",
                        onClick = { chosenKind = StorageKind.S3 },
                    )
                    HorizontalDivider(modifier = Modifier.padding(start = 68.dp), thickness = 0.5.dp, color = palette.hairline)
                    ServerTypeRow(
                        icon = R.drawable.ic_dns,
                        title = "Personal Server or NAS (WebDAV)",
                        subtitle = "Nextcloud, Synology NAS, Hetzner Storage Box, or custom HTTPS server",
                        onClick = { chosenKind = StorageKind.WebDAV },
                    )
                }
            }

            Text(
                "Every photo and video is end-to-end encrypted on this phone before upload. Your server only stores encrypted files.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 4.dp),
            )
        }
    }
}

@Composable
private fun ServerTypeRow(
    icon: Int,
    title: String,
    subtitle: String,
    onClick: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 14.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            modifier = Modifier
                .size(40.dp)
                .clip(RoundedCornerShape(10.dp))
                .background(Lelvo.colors.accentSoft),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                painterResource(icon),
                contentDescription = null,
                tint = Lelvo.colors.accent,
                modifier = Modifier.size(20.dp),
            )
        }
        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
            Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

/**
 * Native Material 3 sheet for connecting a personal server or NAS over standard WebDAV (RFC 4918).
 * Single sticky bottom CTA tests live via `PROPFIND Depth: 0`, highlights missing fields in red, and saves to Keystore.
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun WebDAVSetupSheet(
    app: LelvoApp,
    onConnected: (() -> Unit)? = null,
    onDismiss: () -> Unit,
) {
    val state by app.webdav.state.collectAsState()
    val palette = Lelvo.colors
    val scope = rememberCoroutineScope()
    val haptics = LocalHapticFeedback.current

    val initialCfg = state.savedConfig
    val initialCreds = remember { app.webdav.loadCredentials() }
    var preset by remember { mutableStateOf(initialCfg?.preset ?: WebDAVPreset.Nextcloud) }
    var serverURL by remember { mutableStateOf(initialCfg?.serverURL ?: "") }
    var folder by remember { mutableStateOf(initialCfg?.folder ?: "Lelvo") }
    var username by remember { mutableStateOf(initialCreds?.username ?: "") }
    var password by remember { mutableStateOf(initialCreds?.password ?: "") }
    var showValidation by remember { mutableStateOf(false) }
    var confirmRemove by remember { mutableStateOf(false) }

    LaunchedEffect(Unit) { app.webdav.clearMessages() }

    val currentConfig = WebDAVConfig(preset, serverURL, folder)
    val currentCredentials = WebDAVCredentials(username, password)
    val noAutoCorrect = KeyboardOptions(
        capitalization = KeyboardCapitalization.None,
        autoCorrectEnabled = false,
    )

    val urlError: String? = if (!showValidation) null else when {
        serverURL.trim().isEmpty() -> "Enter your server URL"
        currentConfig.isPlainHttp -> "Use https:// on Android (e.g. Nextcloud, Synology, or Tailscale HTTPS)"
        !currentConfig.isValid -> "Enter a valid https:// server address"
        else -> null
    }
    val usernameError: String? = if (showValidation && username.trim().isEmpty()) "Enter your username" else null
    val passwordError: String? = if (showValidation && password.isEmpty()) "Enter your password or App Password" else null

    val targetLabel = if (preset == WebDAVPreset.Custom) "Server" else preset.title
    val ctaLabel = if (onConnected != null) "Connect to $targetLabel" else "Save $targetLabel"

    ModalBottomSheet(
        onDismissRequest = { if (!state.isTesting) onDismiss() },
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = MaterialTheme.colorScheme.surface,
    ) {
        Column(modifier = Modifier.fillMaxWidth()) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f, fill = false)
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 20.dp)
                    .padding(bottom = 16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text("Personal Server (WebDAV)", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
                    TextButton(onClick = onDismiss, enabled = !state.isTesting) { Text("Close") }
                }
                Text(
                    preset.hint,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )

                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    for (p in WebDAVPreset.entries) {
                        FilterChip(
                            selected = preset == p,
                            enabled = !state.isTesting,
                            onClick = {
                                preset = p
                                app.webdav.clearMessages()
                            },
                            label = { Text(p.title) },
                        )
                    }
                }

                OutlinedTextField(
                    value = serverURL,
                    onValueChange = { serverURL = it; app.webdav.clearMessages() },
                    label = { Text("Server URL") },
                    placeholder = { Text(preset.urlPlaceholder) },
                    isError = urlError != null,
                    supportingText = urlError?.let { msg -> { Text(msg) } },
                    singleLine = true,
                    enabled = !state.isTesting,
                    keyboardOptions = noAutoCorrect.copy(keyboardType = KeyboardType.Uri),
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = folder,
                    onValueChange = { folder = it; app.webdav.clearMessages() },
                    label = { Text("Library folder") },
                    placeholder = { Text("Lelvo") },
                    singleLine = true,
                    enabled = !state.isTesting,
                    keyboardOptions = noAutoCorrect,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = username,
                    onValueChange = { username = it; app.webdav.clearMessages() },
                    label = { Text("Username") },
                    isError = usernameError != null,
                    supportingText = usernameError?.let { msg -> { Text(msg) } },
                    singleLine = true,
                    enabled = !state.isTesting,
                    keyboardOptions = noAutoCorrect,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = password,
                    onValueChange = { password = it; app.webdav.clearMessages() },
                    label = { Text("Password or App Password") },
                    isError = passwordError != null,
                    supportingText = passwordError?.let { msg -> { Text(msg) } },
                    visualTransformation = PasswordVisualTransformation(),
                    singleLine = true,
                    enabled = !state.isTesting,
                    keyboardOptions = noAutoCorrect.copy(keyboardType = KeyboardType.Password),
                    modifier = Modifier.fillMaxWidth(),
                )
                Text(
                    "Stored encrypted in Android Keystore. Never sent to Lelvo.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )

                state.errorMessage?.let {
                    Text(it, style = MaterialTheme.typography.bodySmall, color = palette.red)
                }

                if (state.savedConfig != null && onConnected == null) {
                    TextButton(
                        onClick = { confirmRemove = true },
                        enabled = !state.isTesting,
                        modifier = Modifier.align(Alignment.CenterHorizontally),
                    ) {
                        Text("Remove saved server", color = palette.red)
                    }
                }
            }

            HorizontalDivider(thickness = 0.5.dp, color = palette.hairline)
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(MaterialTheme.colorScheme.surface)
                    .navigationBarsPadding()
                    .padding(horizontal = 20.dp, vertical = 12.dp),
            ) {
                Button(
                    onClick = {
                        if (!currentConfig.isValid || currentConfig.isPlainHttp || !currentCredentials.isValid) {
                            showValidation = true
                            haptics.performHapticFeedback(HapticFeedbackType.Reject)
                            return@Button
                        }
                        showValidation = false
                        scope.launch {
                            val ok = app.webdav.testConnection(currentConfig, currentCredentials)
                            if (ok) {
                                app.webdav.save(currentConfig, currentCredentials)
                                haptics.performHapticFeedback(HapticFeedbackType.Confirm)
                                if (onConnected != null) onConnected() else onDismiss()
                            } else {
                                haptics.performHapticFeedback(HapticFeedbackType.Reject)
                            }
                        }
                    },
                    enabled = !state.isTesting,
                    shape = RoundedCornerShape(14.dp),
                    modifier = Modifier.fillMaxWidth().heightIn(min = 50.dp),
                ) {
                    if (state.isTesting) {
                        CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp, color = MaterialTheme.colorScheme.onPrimary)
                        Spacer(Modifier.width(8.dp))
                        Text("Connecting…")
                    } else {
                        Text(ctaLabel, fontWeight = FontWeight.SemiBold)
                    }
                }
            }
        }
    }

    if (confirmRemove) {
        AlertDialog(
            onDismissRequest = { confirmRemove = false },
            title = { Text("Remove server configuration?") },
            text = { Text("Your server login will be removed from this phone's Keystore. Files already on your server stay untouched.") },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirmRemove = false
                        app.webdav.clear()
                        onDismiss()
                    },
                ) {
                    Text("Remove", color = palette.red)
                }
            },
            dismissButton = {
                TextButton(onClick = { confirmRemove = false }) { Text("Cancel") }
            },
        )
    }
}
