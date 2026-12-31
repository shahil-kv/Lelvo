package app.lelvo.android.settings

import android.content.ClipboardManager
import android.content.Context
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
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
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
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.core.storage.S3ClipboardParser
import app.lelvo.core.storage.S3Config
import app.lelvo.core.storage.S3Credentials
import app.lelvo.core.storage.S3Preset
import kotlinx.coroutines.launch

/**
 * Native Material 3 sheet for connecting an S3-compatible BYO cloud (Cloudflare R2, Backblaze B2, AWS S3, Wasabi, MinIO).
 * Features 1-tap clipboard key parsing, collapsed Advanced options, inline red required-field validation,
 * and one sticky bottom CTA that tests live, saves to Keystore, and continues.
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun S3SetupSheet(
    app: LelvoApp,
    onConnected: (() -> Unit)? = null,
    onDismiss: () -> Unit,
) {
    val state by app.s3.state.collectAsState()
    val palette = Lelvo.colors
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val haptics = LocalHapticFeedback.current

    val initialCfg = state.savedConfig
    val initialCreds = remember { app.s3.loadCredentials() }
    var preset by remember { mutableStateOf(initialCfg?.preset ?: S3Preset.CloudflareR2) }
    var endpoint by remember { mutableStateOf(initialCfg?.endpoint ?: "") }
    var region by remember { mutableStateOf(initialCfg?.region ?: S3Preset.CloudflareR2.defaultRegion) }
    var bucket by remember { mutableStateOf(initialCfg?.bucket ?: "") }
    var prefix by remember { mutableStateOf(initialCfg?.prefix ?: "lelvo/") }
    var usePathStyle by remember { mutableStateOf(initialCfg?.usePathStyle ?: true) }
    var accessKeyId by remember { mutableStateOf(initialCreds?.accessKeyId ?: "") }
    var secretAccessKey by remember { mutableStateOf(initialCreds?.secretAccessKey ?: "") }
    var showAdvanced by remember { mutableStateOf(false) }
    var showValidation by remember { mutableStateOf(false) }
    var pasteNote by remember { mutableStateOf<String?>(null) }
    var confirmRemove by remember { mutableStateOf(false) }

    LaunchedEffect(Unit) { app.s3.clearMessages() }

    val currentConfig = S3Config(preset, endpoint, region, bucket, prefix, usePathStyle)
    val currentCredentials = S3Credentials(accessKeyId, secretAccessKey)
    val noAutoCorrect = KeyboardOptions(
        capitalization = KeyboardCapitalization.None,
        autoCorrectEnabled = false,
    )

    val endpointError: String? = if (!showValidation) null else when {
        endpoint.trim().isEmpty() -> "Enter your endpoint URL"
        endpoint.trim().startsWith("http://", ignoreCase = true) -> "Use https:// on Android"
        !currentConfig.isValid && bucket.trim().isNotEmpty() -> "Enter a valid https:// endpoint URL"
        else -> null
    }
    val bucketError: String? = if (showValidation && bucket.trim().isEmpty()) "Enter your bucket name" else null
    val regionError: String? = if (showValidation && preset != S3Preset.CloudflareR2 && region.trim().isEmpty()) "Enter a region" else null
    val accessKeyError: String? = if (showValidation && accessKeyId.trim().isEmpty()) "Enter your Access Key ID" else null
    val secretKeyError: String? = if (showValidation && secretAccessKey.trim().isEmpty()) "Enter your Secret Access Key" else null

    val ctaLabel = if (onConnected != null) "Connect to ${preset.title}" else "Save ${preset.title}"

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
                    Text("Cloud Storage (S3)", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
                    TextButton(onClick = onDismiss, enabled = !state.isTesting) { Text("Close") }
                }
                Text(
                    pasteNote ?: "Every file is end-to-end encrypted on this phone before upload. Your bucket only stores encrypted files.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )

                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    for (p in S3Preset.entries) {
                        FilterChip(
                            selected = preset == p,
                            enabled = !state.isTesting,
                            onClick = {
                                preset = p
                                region = p.defaultRegion
                                usePathStyle = p.defaultUsePathStyle
                                app.s3.clearMessages()
                            },
                            label = { Text(p.title) },
                        )
                    }
                }

                OutlinedButton(
                    onClick = {
                        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                        val raw = cm?.primaryClip?.getItemAt(0)?.coerceToText(context)?.toString().orEmpty()
                        val parsed = S3ClipboardParser.parse(raw)
                        if (!parsed.hasAnyField) {
                            pasteNote = "Nothing S3-shaped found in your clipboard."
                            haptics.performHapticFeedback(HapticFeedbackType.Reject)
                            return@OutlinedButton
                        }
                        val filled = mutableListOf<String>()
                        parsed.preset?.let { preset = it; region = it.defaultRegion; usePathStyle = it.defaultUsePathStyle }
                        parsed.endpoint?.let { endpoint = it; filled += "endpoint" }
                        parsed.bucket?.let { bucket = it; filled += "bucket" }
                        parsed.region?.let { region = it }
                        parsed.accessKeyId?.let { accessKeyId = it; filled += "access key" }
                        parsed.secretAccessKey?.let { secretAccessKey = it; filled += "secret key" }
                        pasteNote = "Filled ${filled.joinToString(", ")}."
                        app.s3.clearMessages()
                        haptics.performHapticFeedback(HapticFeedbackType.Confirm)
                    },
                    enabled = !state.isTesting,
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text("Paste keys from clipboard")
                }

                OutlinedTextField(
                    value = endpoint,
                    onValueChange = { endpoint = it; app.s3.clearMessages() },
                    label = { Text("Endpoint URL") },
                    placeholder = { Text(preset.endpointPlaceholder) },
                    isError = endpointError != null,
                    supportingText = endpointError?.let { msg -> { Text(msg) } },
                    singleLine = true,
                    enabled = !state.isTesting,
                    keyboardOptions = noAutoCorrect.copy(keyboardType = KeyboardType.Uri),
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = bucket,
                    onValueChange = { bucket = it; app.s3.clearMessages() },
                    label = { Text("Bucket name") },
                    isError = bucketError != null,
                    supportingText = bucketError?.let { msg -> { Text(msg) } },
                    singleLine = true,
                    enabled = !state.isTesting,
                    keyboardOptions = noAutoCorrect,
                    modifier = Modifier.fillMaxWidth(),
                )
                if (preset != S3Preset.CloudflareR2) {
                    OutlinedTextField(
                        value = region,
                        onValueChange = { region = it; app.s3.clearMessages() },
                        label = { Text("Region") },
                        isError = regionError != null,
                        supportingText = regionError?.let { msg -> { Text(msg) } },
                        singleLine = true,
                        enabled = !state.isTesting,
                        keyboardOptions = noAutoCorrect,
                        modifier = Modifier.fillMaxWidth(),
                    )
                }

                OutlinedTextField(
                    value = accessKeyId,
                    onValueChange = { accessKeyId = it; app.s3.clearMessages() },
                    label = { Text("Access Key ID") },
                    isError = accessKeyError != null,
                    supportingText = accessKeyError?.let { msg -> { Text(msg) } },
                    singleLine = true,
                    enabled = !state.isTesting,
                    keyboardOptions = noAutoCorrect,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = secretAccessKey,
                    onValueChange = { secretAccessKey = it; app.s3.clearMessages() },
                    label = { Text("Secret Access Key") },
                    isError = secretKeyError != null,
                    supportingText = secretKeyError?.let { msg -> { Text(msg) } },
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

                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable { showAdvanced = !showAdvanced }
                        .padding(vertical = 4.dp),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        if (showAdvanced) "Hide advanced options" else "Advanced options",
                        style = MaterialTheme.typography.labelLarge,
                        color = MaterialTheme.colorScheme.primary,
                    )
                }
                if (showAdvanced) {
                    if (preset == S3Preset.CloudflareR2) {
                        OutlinedTextField(
                            value = region,
                            onValueChange = { region = it; app.s3.clearMessages() },
                            label = { Text("Region") },
                            singleLine = true,
                            enabled = !state.isTesting,
                            keyboardOptions = noAutoCorrect,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                    OutlinedTextField(
                        value = prefix,
                        onValueChange = { prefix = it; app.s3.clearMessages() },
                        label = { Text("Folder prefix") },
                        singleLine = true,
                        enabled = !state.isTesting,
                        keyboardOptions = noAutoCorrect,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text("Use path-style URLs", style = MaterialTheme.typography.bodyMedium)
                        Switch(
                            checked = usePathStyle,
                            enabled = !state.isTesting,
                            onCheckedChange = { usePathStyle = it; app.s3.clearMessages() },
                        )
                    }
                }

                state.errorMessage?.let {
                    Text(it, style = MaterialTheme.typography.bodySmall, color = palette.red)
                }

                if (state.savedConfig != null && onConnected == null) {
                    TextButton(
                        onClick = { confirmRemove = true },
                        enabled = !state.isTesting,
                        modifier = Modifier.align(Alignment.CenterHorizontally),
                    ) {
                        Text("Remove saved S3 configuration", color = palette.red)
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
                        if (!currentConfig.isValid || !currentConfig.isHttps || !currentCredentials.isValid) {
                            showValidation = true
                            haptics.performHapticFeedback(HapticFeedbackType.Reject)
                            return@Button
                        }
                        showValidation = false
                        scope.launch {
                            val ok = app.s3.testConnection(currentConfig, currentCredentials)
                            if (ok) {
                                app.s3.save(currentConfig, currentCredentials)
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
            title = { Text("Remove S3 configuration?") },
            text = { Text("Your S3 credentials will be removed from this phone's Keystore. Files already in your bucket stay untouched.") },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirmRemove = false
                        app.s3.clear()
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
