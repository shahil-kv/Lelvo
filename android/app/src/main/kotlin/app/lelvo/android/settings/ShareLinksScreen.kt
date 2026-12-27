package app.lelvo.android.settings

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.ui.PlusBadge
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.data.ActiveShareLink
import app.lelvo.data.PlusFeature
import kotlinx.coroutines.launch
import java.text.DateFormat
import java.util.Date

/**
 * Native Material 3 screen for managing active zero-knowledge encrypted share links (Step 7, Plus).
 */
@Composable
internal fun ShareLinksScreen(app: LelvoApp, onBack: () -> Unit) {
    val state by app.shareLinks.state.collectAsState()
    val isPlus by app.plus.isPlus.collectAsState()
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val palette = Lelvo.colors
    var linkToRevoke by remember { mutableStateOf<ActiveShareLink?>(null) }
    var copiedLinkId by remember { mutableStateOf<String?>(null) }
    var showPaywall by remember { mutableStateOf(false) }

    LaunchedEffect(Unit) {
        app.shareLinks.clearError()
    }

    SettingsPage("Share Links", onBack) {
        if (!isPlus) {
            Surface(
                shape = RoundedCornerShape(14.dp),
                color = palette.surfaceContainer,
                border = BorderStroke(0.75.dp, palette.hairline),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 6.dp)
                    .clickable { showPaywall = true },
            ) {
                Row(
                    modifier = Modifier.padding(14.dp),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(
                            "Encrypted share links",
                            style = MaterialTheme.typography.titleSmall,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Text(
                            if (state.activeLinks.isEmpty()) {
                                "Share original-quality albums with Lelvo Plus."
                            } else {
                                "Renew Lelvo Plus to create new links. You can still revoke existing links anytime."
                            },
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    PlusBadge()
                }
            }
        }

        if (state.activeLinks.isEmpty()) {
            SectionHeader("Active links")
            Footnote("No active share links yet. Open a photo and choose Create encrypted link to share privately through your Google Drive.")
        } else {
            SectionHeader("Active links")
            for (link in state.activeLinks) {
                val expired = link.isExpired()
                Surface(
                    shape = RoundedCornerShape(14.dp),
                    color = palette.surfaceContainer,
                    border = BorderStroke(0.75.dp, palette.hairline),
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 6.dp),
                ) {
                    Column(
                        modifier = Modifier.padding(14.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                link.title,
                                style = MaterialTheme.typography.titleSmall,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f).padding(end = 8.dp),
                            )
                            Text(
                                if (expired) "Expired" else "${link.itemCount} ${if (link.itemCount == 1) "item" else "items"}",
                                style = MaterialTheme.typography.labelSmall,
                                color = if (expired) palette.orange else MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        val downloadLabel = if (link.allowDownload) "Downloads on" else "View only"
                        val expiresAtSec = link.expiresAtSec
                        val sub = when {
                            expired -> "Expired · Revoke to delete encrypted copies from Drive"
                            expiresAtSec != null ->
                                "Expires ${DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(expiresAtSec * 1000L))} · $downloadLabel"
                            else -> "No expiry · $downloadLabel"
                        }
                        Text(sub, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)

                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            OutlinedButton(
                                onClick = {
                                    val cm = context.getSystemService(ClipboardManager::class.java)
                                    cm.setPrimaryClip(ClipData.newPlainText("Encrypted link", link.urlString))
                                    copiedLinkId = link.id
                                },
                            ) {
                                Text(if (copiedLinkId == link.id) "Copied" else "Copy")
                            }
                            OutlinedButton(
                                onClick = {
                                    val send = Intent(Intent.ACTION_SEND).apply {
                                        type = "text/plain"
                                        putExtra(Intent.EXTRA_TEXT, link.urlString)
                                    }
                                    context.startActivity(Intent.createChooser(send, "Share encrypted link"))
                                },
                            ) {
                                Text("Share")
                            }
                            OutlinedButton(
                                onClick = { linkToRevoke = link },
                                enabled = !state.isWorking,
                            ) {
                                Text("Revoke", color = palette.red)
                            }
                        }
                    }
                }
            }
        }

        state.errorMessage?.let {
            Text(
                it,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.error,
                modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
            )
        }

        SectionDivider()
        Footnote(
            "Encrypted share links are stored in your Google Drive, never Telegram. Each link keeps its decryption key in the link itself, so neither Google nor Lelvo can view your photos.",
        )
    }

    linkToRevoke?.let { link ->
        AlertDialog(
            onDismissRequest = { linkToRevoke = null },
            title = { Text("Revoke share link?") },
            text = { Text("The encrypted copies created for this link will be deleted from Google Drive. Your original library photos stay untouched.") },
            confirmButton = {
                TextButton(
                    onClick = {
                        linkToRevoke = null
                        scope.launch { app.shareLinks.revoke(link) }
                    },
                ) {
                    Text("Revoke", color = palette.red)
                }
            },
            dismissButton = {
                TextButton(onClick = { linkToRevoke = null }) { Text("Cancel") }
            },
        )
    }

    if (showPaywall) {
        PlusPaywallSheet(app = app, feature = PlusFeature.EncryptedSharing, onDismiss = { showPaywall = false })
    }
}
