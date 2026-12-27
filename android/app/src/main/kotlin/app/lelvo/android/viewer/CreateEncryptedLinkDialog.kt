package app.lelvo.android.viewer

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.settings.PlusPaywallSheet
import app.lelvo.core.index.GalleryEntry
import app.lelvo.core.storage.ShareExpiry
import app.lelvo.data.ActiveShareLink
import app.lelvo.data.PlusFeature
import app.lelvo.data.ShareLinkService
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@Composable
internal fun CreateEncryptedLinkDialog(
    entry: GalleryEntry,
    onDismiss: () -> Unit,
) {
    val context = LocalContext.current
    val app = context.applicationContext as LelvoApp
    val scope = rememberCoroutineScope()
    val state by app.shareLinks.state.collectAsState()
    val isPlus by app.plus.isPlus.collectAsState()

    var title by remember { mutableStateOf(entry.item?.filename ?: entry.asset?.filename ?: "Shared photo") }
    var expiry by remember { mutableStateOf(ShareExpiry.Days7) }
    var allowDownload by remember { mutableStateOf(true) }
    var created by remember { mutableStateOf<ActiveShareLink?>(null) }
    var localError by remember { mutableStateOf<String?>(null) }
    var showPaywall by remember { mutableStateOf(false) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(if (created == null) "Encrypted share link" else "Link ready") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                if (created != null) {
                    val link = created!!
                    Text(
                        "Encrypted on this phone with a unique key inside the link. Revoke anytime in Settings → Share links.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    Text(
                        link.urlString,
                        style = MaterialTheme.typography.bodySmall,
                        maxLines = 3,
                    )
                } else {
                    Text(
                        "Stored encrypted on your Google Drive (never Telegram). Only people with the link can decrypt it.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    OutlinedTextField(
                        value = title,
                        onValueChange = { title = it },
                        label = { Text("Title") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        listOf(
                            ShareExpiry.Hours24 to "24h",
                            ShareExpiry.Days7 to "7d",
                            ShareExpiry.Days30 to "30d",
                            ShareExpiry.Never to "Never",
                        ).forEach { (opt, label) ->
                            FilterChip(
                                selected = expiry == opt,
                                onClick = { expiry = opt },
                                label = { Text(label) },
                            )
                        }
                    }
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text("Allow downloads", style = MaterialTheme.typography.bodyMedium)
                        Switch(checked = allowDownload, onCheckedChange = { allowDownload = it })
                    }
                    (localError ?: state.errorMessage)?.let { err ->
                        Text(err, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
                    }
                }
            }
        },
        confirmButton = {
            if (created != null) {
                val url = created!!.urlString
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    TextButton(onClick = {
                        val cm = context.getSystemService(ClipboardManager::class.java)
                        cm.setPrimaryClip(ClipData.newPlainText("Encrypted link", url))
                        onDismiss()
                    }) { Text("Copy") }
                    TextButton(onClick = {
                        val intent = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, url)
                        }
                        context.startActivity(Intent.createChooser(intent, "Share encrypted link"))
                        onDismiss()
                    }) { Text("Share") }
                }
            } else {
                TextButton(
                    enabled = !state.isWorking,
                    onClick = {
                        if (!isPlus) {
                            showPaywall = true
                            return@TextButton
                        }
                        localError = null
                        scope.launch {
                            try {
                                val (bytes, detectedMime) = withContext(Dispatchers.IO) {
                                    val asset = entry.asset
                                    if (asset != null) {
                                        val uri = app.photos.uri(asset)
                                        val mime = context.contentResolver.getType(uri)
                                        val data = context.contentResolver.openInputStream(uri)?.use { it.readBytes() }
                                            ?: error("Couldn't read photo")
                                        data to mime
                                    } else {
                                        val item = entry.item ?: error("Photo unavailable")
                                        app.media.displayed(item).readBytes() to null
                                    }
                                }
                                val name = entry.item?.filename ?: entry.asset?.filename ?: "photo.jpg"
                                val mime = detectedMime ?: if (entry.isVideo) "video/mp4" else "image/jpeg"
                                val input = ShareLinkService.ShareInput(
                                    id = entry.id,
                                    name = name,
                                    mime = mime,
                                    width = entry.item?.width ?: 0,
                                    height = entry.item?.height ?: 0,
                                    data = bytes,
                                )
                                created = app.shareLinks.createLink(
                                    title = title.trim().ifEmpty { "Shared photo" },
                                    items = listOf(input),
                                    expiry = expiry,
                                    allowDownload = allowDownload,
                                )
                            } catch (e: Exception) {
                                localError = e.message ?: "Couldn't create share link."
                            }
                        }
                    },
                ) {
                    Text(if (state.isWorking) "Encrypting…" else "Create link")
                }
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text(if (created == null) "Cancel" else "Done")
            }
        },
    )
    if (showPaywall) {
        PlusPaywallSheet(app = app, feature = PlusFeature.EncryptedSharing, onDismiss = { showPaywall = false })
    }
}
