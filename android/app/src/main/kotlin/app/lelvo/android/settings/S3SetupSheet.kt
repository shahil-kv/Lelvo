package app.lelvo.android.settings

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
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

    LaunchedEffect(Unit) { app.s3.clearMessages() }

    val currentConfig = S3Config(preset, endpoint, region, bucket, prefix, usePathStyle)

    ModalBottomSheet(
        onDismissRequest = onDismiss,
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
            Text("S3-Compatible Cloud", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
            Text(
                "Connect Cloudflare R2, Backblaze B2, Amazon S3, Wasabi, or MinIO. Files are encrypted on this phone before upload.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )

            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                for (p in S3Preset.entries) {
                    FilterChip(
                        selected = preset == p,
                        onClick = {
                            preset = p
                            region = p.defaultRegion
                            usePathStyle = p.defaultUsePathStyle
                            verified = false
                        },
                        label = { Text(p.title) },
                    )
                }
            }

            OutlinedTextField(
                value = endpoint,
                onValueChange = { endpoint = it; verified = false },
                label = { Text("Endpoint URL") },
                placeholder = { Text(preset.endpointPlaceholder) },
                singleLine = true,
                modifier = Modifier.fillMaxWidth(),
            )
            OutlinedTextField(
                value = bucket,
                onValueChange = { bucket = it; verified = false },
                label = { Text("Bucket name") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth(),
            )
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxWidth()) {
                OutlinedTextField(
                    value = region,
                    onValueChange = { region = it; verified = false },
                    label = { Text("Region") },
                    singleLine = true,
                    modifier = Modifier.weight(1f),
                )
                OutlinedTextField(
                    value = prefix,
                    onValueChange = { prefix = it; verified = false },
                    label = { Text("Prefix") },
                    singleLine = true,
                    modifier = Modifier.weight(1f),
                )
            }
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("Use path-style URLs", style = MaterialTheme.typography.bodyMedium)
                Switch(checked = usePathStyle, onCheckedChange = { usePathStyle = it; verified = false })
            }

            OutlinedTextField(
                value = accessKeyId,
                onValueChange = { accessKeyId = it; verified = false },
                label = { Text("Access Key ID") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth(),
            )
            OutlinedTextField(
                value = secretAccessKey,
                onValueChange = { secretAccessKey = it; verified = false },
                label = { Text("Secret Access Key") },
                visualTransformation = PasswordVisualTransformation(),
                singleLine = true,
                modifier = Modifier.fillMaxWidth(),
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
                        verified = app.s3.testConnection(currentConfig, S3Credentials(accessKeyId, secretAccessKey))
                    }
                },
                enabled = !state.isTesting && currentConfig.isValid && accessKeyId.isNotBlank() && secretAccessKey.isNotBlank(),
                shape = RoundedCornerShape(12.dp),
                modifier = Modifier.fillMaxWidth().height(48.dp),
            ) {
                Text(if (state.isTesting) "Testing connection…" else "Test connection")
            }

            Button(
                onClick = {
                    app.s3.save(currentConfig, S3Credentials(accessKeyId, secretAccessKey))
                    onDismiss()
                },
                enabled = verified && !state.isTesting,
                shape = RoundedCornerShape(12.dp),
                modifier = Modifier.fillMaxWidth().height(48.dp),
            ) {
                Text("Save S3 Storage")
            }

            if (initialCfg != null) {
                OutlinedButton(
                    onClick = {
                        app.s3.clear()
                        onDismiss()
                    },
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth().height(48.dp),
                ) {
                    Text("Remove saved S3 configuration", color = palette.red)
                }
            }
        }
    }
}
