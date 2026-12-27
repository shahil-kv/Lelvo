package app.lelvo.android.viewer

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.AlertDialog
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
import app.lelvo.android.shell.Messages
import app.lelvo.data.PlusFeature
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.Locale

/**
 * Step 12 (Plus): EXIF Date & Location Editor dialog on Android.
 * Updates GPS coordinates on the local library index without re-encoding the photo.
 */
@Composable
internal fun EditMetadataDialog(
    entry: GalleryEntry,
    onDismiss: () -> Unit,
) {
    val context = LocalContext.current
    val app = context.applicationContext as LelvoApp
    val scope = rememberCoroutineScope()
    val isPlus by app.plus.isPlus.collectAsState()

    val initialLat = entry.item?.latitude
    val initialLon = entry.item?.longitude
    var includeLocation by remember { mutableStateOf(initialLat != null && initialLon != null) }
    var latText by remember { mutableStateOf(initialLat?.let { String.format(Locale.ROOT, "%.6f", it) } ?: "") }
    var lonText by remember { mutableStateOf(initialLon?.let { String.format(Locale.ROOT, "%.6f", it) } ?: "") }
    var error by remember { mutableStateOf<String?>(null) }
    var showPaywall by remember { mutableStateOf(false) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Edit location") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text("Include location", style = MaterialTheme.typography.bodyMedium)
                    Switch(checked = includeLocation, onCheckedChange = { includeLocation = it })
                }
                if (includeLocation) {
                    OutlinedTextField(
                        value = latText,
                        onValueChange = { latText = it },
                        label = { Text("Latitude (-90 to 90)") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    OutlinedTextField(
                        value = lonText,
                        onValueChange = { lonText = it },
                        label = { Text("Longitude (-180 to 180)") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
                error?.let {
                    Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
                }
            }
        },
        confirmButton = {
            TextButton(onClick = {
                if (!isPlus) {
                    showPaywall = true
                    return@TextButton
                }
                val lat: Double?
                val lon: Double?
                if (includeLocation) {
                    val parsedLat = latText.trim().toDoubleOrNull()
                    val parsedLon = lonText.trim().toDoubleOrNull()
                    if (parsedLat == null || parsedLon == null || parsedLat !in -90.0..90.0 || parsedLon !in -180.0..180.0) {
                        error = "Enter a valid latitude and longitude."
                        return@TextButton
                    }
                    lat = parsedLat
                    lon = parsedLon
                } else {
                    lat = null
                    lon = null
                }
                val item = entry.item
                if (item == null) {
                    error = "Back up this photo first to edit its library info."
                    return@TextButton
                }
                scope.launch {
                    withContext(Dispatchers.IO) {
                        app.store.upsert(listOf(item.copy(latitude = lat, longitude = lon)))
                    }
                    Messages.show(Messages.Style.Success, "Photo info updated")
                    onDismiss()
                }
            }) {
                Text("Save")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("Cancel") }
        },
    )
    if (showPaywall) {
        PlusPaywallSheet(app = app, feature = PlusFeature.MetadataEditor, onDismiss = { showPaywall = false })
    }
}
