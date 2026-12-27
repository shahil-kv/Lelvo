package app.lelvo.android.viewer

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.settings.PlusPaywallSheet
import app.lelvo.core.index.GalleryEntry
import app.lelvo.core.storage.ShareExpiry
import app.lelvo.core.storage.ShareLink
import app.lelvo.data.ActiveShareLink
import app.lelvo.data.PlusFeature
import app.lelvo.data.ShareLinkService
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream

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
    val driveReady = app.drive.isAvailable

    var title by remember { mutableStateOf(entry.item?.filename ?: entry.asset?.filename ?: "Shared photo") }
    var expiry by remember { mutableStateOf(ShareExpiry.Days7) }
    var allowDownload by remember { mutableStateOf(true) }
    var created by remember { mutableStateOf<ActiveShareLink?>(null) }
    var localError by remember { mutableStateOf<String?>(null) }
    var preparing by remember { mutableStateOf(false) }
    var copied by remember { mutableStateOf(false) }
    var showPaywall by remember { mutableStateOf(false) }

    val busy = preparing || state.isWorking

    LaunchedEffect(Unit) {
        app.shareLinks.clearError()
    }

    AlertDialog(
        onDismissRequest = { if (!busy) onDismiss() },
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
                    SelectionContainer {
                        Text(
                            link.urlString,
                            style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                            maxLines = 3,
                        )
                    }
                } else if (!driveReady) {
                    Text(
                        "Connect Google Drive in Settings first. Encrypted share links are stored in your Google Drive, never Telegram.",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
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
                        enabled = !busy,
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
                                enabled = !busy,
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
                        Switch(checked = allowDownload, onCheckedChange = { allowDownload = it }, enabled = !busy)
                    }
                    if (busy) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                            Text(
                                if (preparing) "Preparing…" else "Encrypting and uploading…",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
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
                        copied = true
                    }) { Text(if (copied) "Copied" else "Copy") }
                    TextButton(onClick = {
                        val intent = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, url)
                        }
                        context.startActivity(Intent.createChooser(intent, "Share encrypted link"))
                        onDismiss()
                    }) { Text("Share") }
                }
            } else if (driveReady) {
                TextButton(
                    enabled = !busy,
                    onClick = {
                        if (!isPlus) {
                            showPaywall = true
                            return@TextButton
                        }
                        if (app.lockedFolder.hidesFromTimeline(entry)) {
                            localError = "Locked Folder items can't be shared by link."
                            return@TextButton
                        }
                        localError = null
                        preparing = true
                        scope.launch {
                            try {
                                val (bytes, detectedMime, previewBytes) = withContext(Dispatchers.IO) {
                                    val asset = entry.asset
                                    val (raw, mimeHint) = if (asset != null) {
                                        val uri = app.photos.uri(asset)
                                        val length = context.contentResolver.openAssetFileDescriptor(uri, "r")?.use { it.length } ?: -1L
                                        if (length > ShareLink.MAX_ITEM_BYTES) {
                                            throw IllegalArgumentException(
                                                "Files over 100 MB can't be shared by encrypted link yet. Share the file directly instead.",
                                            )
                                        }
                                        val mime = context.contentResolver.getType(uri)
                                        val data = context.contentResolver.openInputStream(uri)?.use { it.readBytes() }
                                            ?: error("Couldn't read photo")
                                        data to mime
                                    } else {
                                        val item = entry.item ?: error("Photo unavailable")
                                        if (item.fileSize > ShareLink.MAX_ITEM_BYTES) {
                                            throw IllegalArgumentException(
                                                "Files over 100 MB can't be shared by encrypted link yet. Share the file directly instead.",
                                            )
                                        }
                                        val file = app.media.displayed(item)
                                        if (file.length() > ShareLink.MAX_ITEM_BYTES) {
                                            throw IllegalArgumentException(
                                                "Files over 100 MB can't be shared by encrypted link yet. Share the file directly instead.",
                                            )
                                        }
                                        file.readBytes() to null
                                    }
                                    val resolvedMime = mimeHint ?: if (entry.isVideo) "video/mp4" else "image/jpeg"
                                    val preview = if (!entry.isVideo && !ShareLink.isWebDisplayableImage(resolvedMime)) {
                                        makeJpegPreview(raw)
                                    } else {
                                        null
                                    }
                                    Triple(raw, resolvedMime, preview)
                                }
                                preparing = false
                                val name = entry.item?.filename ?: entry.asset?.filename ?: "photo.jpg"
                                val input = ShareLinkService.ShareInput(
                                    id = entry.id,
                                    name = name,
                                    mime = detectedMime,
                                    width = entry.item?.width ?: 0,
                                    height = entry.item?.height ?: 0,
                                    data = bytes,
                                    previewData = previewBytes,
                                )
                                created = app.shareLinks.createLink(
                                    title = title.trim().ifEmpty { "Shared photo" },
                                    items = listOf(input),
                                    expiry = expiry,
                                    allowDownload = allowDownload,
                                )
                            } catch (e: Exception) {
                                preparing = false
                                localError = e.message ?: "Couldn't create share link."
                            }
                        }
                    },
                ) {
                    Text(if (busy) "Working…" else "Create link")
                }
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss, enabled = !busy) {
                Text(if (created == null) "Cancel" else "Done")
            }
        },
    )
    if (showPaywall) {
        PlusPaywallSheet(app = app, feature = PlusFeature.EncryptedSharing, onDismiss = { showPaywall = false })
    }
}

private fun makeJpegPreview(raw: ByteArray): ByteArray? = runCatching {
    val bmp = BitmapFactory.decodeByteArray(raw, 0, raw.size) ?: return null
    try {
        val maxSide = 2048
        val scaled = if (bmp.width > maxSide || bmp.height > maxSide) {
            val ratio = maxSide.toFloat() / maxOf(bmp.width, bmp.height).toFloat()
            Bitmap.createScaledBitmap(bmp, (bmp.width * ratio).toInt().coerceAtLeast(1), (bmp.height * ratio).toInt().coerceAtLeast(1), true)
        } else {
            bmp
        }
        try {
            ByteArrayOutputStream().use { out ->
                if (scaled.compress(Bitmap.CompressFormat.JPEG, 88, out)) out.toByteArray() else null
            }
        } finally {
            if (scaled !== bmp) scaled.recycle()
        }
    } finally {
        bmp.recycle()
    }
}.getOrNull()
