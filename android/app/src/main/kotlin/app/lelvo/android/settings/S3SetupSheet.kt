package app.lelvo.android.settings

import androidx.compose.foundation.layout.Arrangement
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.core.storage.S3Config
import app.lelvo.core.storage.S3Credentials
import app.lelvo.core.storage.S3Preset
import kotlinx.coroutines.launch

/**
 * Native Material 3 sheet for connecting an S3-compatible BYO cloud (Cloudflare R2, Backblaze B2, AWS S3, Wasabi, MinIO).
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun S3SetupSheet(app: LelvoApp, onDismiss: () -> Unit) {
    val state by app.s3.state.collectAsState()
    val palette = Lelvo.colors
    val scope = rememberCoroutineScope()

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
    var verified by remember { mutableStateOf(false) }
    var confirmRemove by remember { mutableStateOf(false) }

    fun invalidateVerification() {
        verified = false
        app.s3.clearMessages()
    }

    LaunchedEffect(Unit) { app.s3.clearMessages() }

    val currentConfig = S3Config(preset, endpoint, region, bucket, prefix, usePathStyle)
    val currentCredentials = S3Credentials(accessKeyId, secretAccessKey)
    val hasPlainHttp = endpoint.trim().startsWith("http://", ignoreCase = true)
    val noAutoCorrect = KeyboardOptions(
        capitalization = KeyboardCapitalization.None,
        autoCorrectEnabled = false,
    )

    ModalBottomSheet(
        onDismissRequest = { if (!state.isTesting) onDismiss() },
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("S3-Compatible Cloud", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
                TextButton(onClick = onDismiss, enabled = !state.isTesting) { Text("Close") }
            }
            Text(
                if (hasPlainHttp) {
                    "Using plain HTTP. Files are still end-to-end encrypted on this phone, though HTTPS is recommended outside a local network."
                } else {
                    "Connect Cloudflare R2, Backblaze B2, Amazon S3, Wasabi, or MinIO. Files are encrypted on this phone before upload."
                },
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
                            invalidateVerification()
                        },
                        label = { Text(p.title) },
                    )
                }
            }

            OutlinedTextField(
                value = endpoint,
                onValueChange = { endpoint = it; invalidateVerification() },
                label = { Text("Endpoint URL") },
                placeholder = { Text(preset.endpointPlaceholder) },
                singleLine = true,
                enabled = !state.isTesting,
                keyboardOptions = noAutoCorrect.copy(keyboardType = KeyboardType.Uri),
                modifier = Modifier.fillMaxWidth(),
            )
            OutlinedTextField(
                value = bucket,
                onValueChange = { bucket = it; invalidateVerification() },
                label = { Text("Bucket name") },
                singleLine = true,
                enabled = !state.isTesting,
                keyboardOptions = noAutoCorrect,
                modifier = Modifier.fillMaxWidth(),
            )
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxWidth()) {
                OutlinedTextField(
                    value = region,
                    onValueChange = { region = it; invalidateVerification() },
                    label = { Text("Region") },
                    singleLine = true,
                    enabled = !state.isTesting,
                    keyboardOptions = noAutoCorrect,
                    modifier = Modifier.weight(1f),
                )
                OutlinedTextField(
                    value = prefix,
                    onValueChange = { prefix = it; invalidateVerification() },
                    label = { Text("Prefix") },
                    singleLine = true,
                    enabled = !state.isTesting,
                    keyboardOptions = noAutoCorrect,
                    modifier = Modifier.weight(1f),
                )
            }
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("Use path-style URLs", style = MaterialTheme.typography.bodyMedium)
                Switch(
                    checked = usePathStyle,
                    enabled = !state.isTesting,
                    onCheckedChange = { usePathStyle = it; invalidateVerification() },
                )
            }

            OutlinedTextField(
                value = accessKeyId,
                onValueChange = { accessKeyId = it; invalidateVerification() },
                label = { Text("Access Key ID") },
                singleLine = true,
                enabled = !state.isTesting,
                keyboardOptions = noAutoCorrect,
                modifier = Modifier.fillMaxWidth(),
            )
            OutlinedTextField(
                value = secretAccessKey,
                onValueChange = { secretAccessKey = it; invalidateVerification() },
                label = { Text("Secret Access Key") },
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

            state.statusMessage?.let {
                Text(it, style = MaterialTheme.typography.bodySmall, color = palette.green)
            }
            state.errorMessage?.let {
                Text(it, style = MaterialTheme.typography.bodySmall, color = palette.red)
            }

            OutlinedButton(
                onClick = {
                    scope.launch {
                        verified = app.s3.testConnection(currentConfig, currentCredentials)
                    }
                },
                enabled = !state.isTesting && currentConfig.isValid && currentCredentials.isValid,
                shape = RoundedCornerShape(12.dp),
                modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
            ) {
                if (state.isTesting) {
                    CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                    Spacer(Modifier.width(8.dp))
                    Text("Testing connection…")
                } else {
                    Text("Test connection")
                }
            }

            Button(
                onClick = {
                    app.s3.save(currentConfig, currentCredentials)
                    onDismiss()
                },
                enabled = verified && !state.isTesting,
                shape = RoundedCornerShape(12.dp),
                modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
            ) {
                Text("Save S3 Storage")
            }

            if (initialCfg != null) {
                OutlinedButton(
                    onClick = { confirmRemove = true },
                    enabled = !state.isTesting,
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
                ) {
                    Text("Remove saved S3 configuration", color = palette.red)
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
