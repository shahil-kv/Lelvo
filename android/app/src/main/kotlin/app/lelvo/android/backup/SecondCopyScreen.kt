package app.lelvo.android.backup

import android.text.format.DateUtils
import android.text.format.Formatter
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.R
import app.lelvo.android.settings.PlusPaywallSheet
import app.lelvo.android.ui.PlusBadge
import app.lelvo.data.PlusFeature

/** Keep a second copy in a folder (the Mac's `MacSecondCopyView`): a USB drive, an SD card or a NAS. Lelvo Plus (#16E). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SecondCopyScreen(app: LelvoApp, onBack: () -> Unit, modifier: Modifier = Modifier) {
    BackHandler(onBack = onBack)
    val context = LocalContext.current
    val service = app.secondCopy
    val s by service.state.collectAsState()
    val isPlus by app.plus.isPlus.collectAsState()
    var openPlus by remember { mutableStateOf(false) }
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        if (!isPlus) { openPlus = true; return@rememberLauncherForActivityResult }
        service.choose(uri); service.syncNow()
    }
    if (s.running) androidx.compose.runtime.DisposableEffect(Unit) {
        val window = (context as? android.app.Activity)?.window
        KeepScreenOnHold.set(window, "secondCopy", true)
        onDispose { KeepScreenOnHold.set(window, "secondCopy", false) }
    }
    Scaffold(modifier, topBar = {
        TopAppBar(title = {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Second copy")
                PlusBadge()
            }
        },
            navigationIcon = { IconButton(onClick = onBack) { Icon(painterResource(R.drawable.ic_arrow_back), "Back") } })
    }) { padding ->
        Column(Modifier.fillMaxSize().padding(padding).verticalScroll(rememberScrollState())) {
            Note("Keep a second copy of your whole library in a folder you choose, such as a USB drive, an SD card or a network drive. Files go into Year/Month folders as they are, decrypted. Nothing is ever deleted from the folder. Folder backup is included with Lelvo Plus.")
            if (!isPlus && s.folderName == null) {
                Button(onClick = { openPlus = true }, modifier = Modifier.fillMaxWidth().padding(16.dp)) {
                    Text("Unlock folder backup")
                }
            } else {
                val name = s.folderName
                if (name == null) {
                    Button(onClick = { pick.launch(null) }, modifier = Modifier.fillMaxWidth().padding(16.dp)) { Text("Choose a folder") }
                } else {
                    ValueRow("Folder", name)
                    ValueRow("Files in the folder", "%,d".format(s.inFolder))
                    if (s.bytesLeft > 0) ValueRow("Still to copy", Formatter.formatShortFileSize(context, s.bytesLeft))
                    if (s.removedFromLibrary > 0) ValueRow("No longer in your library (kept)", "%,d".format(s.removedFromLibrary))
                    s.lastRunAt?.let { ValueRow("Last copied", DateUtils.getRelativeTimeSpanString(it).toString()) }
                    Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (s.running) {
                            if (s.total > 0) {
                                LinearProgressIndicator(progress = { s.done.toFloat() / s.total }, modifier = Modifier.fillMaxWidth())
                                Text("Copying ${minOf(s.done + 1, s.total)} of ${s.total}…", style = MaterialTheme.typography.bodySmall)
                            } else LinearProgressIndicator(Modifier.fillMaxWidth())
                            OutlinedButton(onClick = { service.cancel() }, modifier = Modifier.fillMaxWidth()) { Text("Stop") }
                        } else {
                            Button(onClick = { if (isPlus) service.syncNow() else openPlus = true }, modifier = Modifier.fillMaxWidth()) { Text("Copy now") }
                            OutlinedButton(onClick = { pick.launch(null) }, modifier = Modifier.fillMaxWidth()) { Text("Choose another folder") }
                            TextButton(onClick = { service.turnOff() }, modifier = Modifier.fillMaxWidth()) {
                                Text("Turn off second copy", color = MaterialTheme.colorScheme.error)
                            }
                        }
                    }
                    s.message?.let { Note(it) }
                    Note("Turning it off keeps the files in the folder. Keep Lelvo open while it copies.")
                }
            }
        }
    }
    if (openPlus) {
        PlusPaywallSheet(app = app, feature = PlusFeature.FolderBackup, onDismiss = { openPlus = false })
    }
}
