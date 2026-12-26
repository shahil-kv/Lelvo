package app.lelvo.android.settings

import android.content.Intent
import androidx.compose.foundation.BorderStroke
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
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.data.ActiveShareLink
import kotlinx.coroutines.launch
import java.text.DateFormat
import java.util.Date

/**
 * Native Material 3 screen for managing active zero-knowledge encrypted share links (Step 7, Plus).
 */
@Composable
internal fun ShareLinksScreen(app: LelvoApp, onBack: () -> Unit) {
    val state by app.shareLinks.state.collectAsState()
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val palette = Lelvo.colors
    var linkToRevoke by remember { mutableStateOf<ActiveShareLink?>(null) }

    SettingsPage("Share Links", onBack) {
        if (state.activeLinks.isEmpty()) {
            SectionHeader("Active links")
            Footnote("No active share links yet. Select photos in your library to create a zero-knowledge link stored on your Google Drive.")
        } else {
            SectionHeader("Active links")
            for (link in state.activeLinks) {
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
                        ) {
                            Text(link.title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                            Text(
                                if (link.isExpired()) "Expired" else "${link.itemCount} ${if (link.itemCount == 1) "photo" else "photos"}",
                                style = MaterialTheme.typography.labelSmall,
                                color = if (link.isExpired()) palette.orange else MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        val sub = link.expiresAtSec?.let {
                            "Expires ${DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(it * 1000L))}"
                        } ?: if (link.allowDownload) "No expiry · Downloads on" else "No expiry · View only"
                        Text(sub, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)

                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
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
            Footnote(it)
        }

        SectionDivider()
        Footnote(
            "Encrypted share links live in your own Google Drive folder — never Telegram. Each link uses its own 256-bit key in the URL fragment, so neither Google nor Lelvo can open your photos.",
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
}
