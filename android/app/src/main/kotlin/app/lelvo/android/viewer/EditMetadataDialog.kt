package app.lelvo.android.viewer

import android.location.Geocoder
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberDatePickerState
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
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.settings.PlusPaywallSheet
import app.lelvo.android.shell.Messages
import app.lelvo.core.index.GalleryEntry
import app.lelvo.data.PlusFeature
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.time.Instant
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Locale

/**
 * Date & Location Editor dialog on Android (Phase 12, Plus).
 * Lets users pick a new date and search a place by name (via Android Geocoder) without typing raw coordinates.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun EditMetadataDialog(
    entry: GalleryEntry,
    onDismiss: () -> Unit,
) {
    val context = LocalContext.current
    val app = context.applicationContext as LelvoApp
    val scope = rememberCoroutineScope()
    val isPlus by app.plus.isPlus.collectAsState()

    val initialDateMs = entry.item?.createdAt ?: entry.date ?: System.currentTimeMillis()
    val initialLat = entry.item?.latitude
    val initialLon = entry.item?.longitude
    var dateMs by remember { mutableStateOf(initialDateMs) }
    var showDatePicker by remember { mutableStateOf(false) }
    var includeLocation by remember { mutableStateOf(initialLat != null && initialLon != null) }
    var placeQuery by remember { mutableStateOf("") }
    var searchingPlace by remember { mutableStateOf(false) }
    var matchedPlace by remember { mutableStateOf<String?>(null) }
    var latText by remember { mutableStateOf(initialLat?.let { String.format(Locale.ROOT, "%.6f", it) } ?: "") }
    var lonText by remember { mutableStateOf(initialLon?.let { String.format(Locale.ROOT, "%.6f", it) } ?: "") }
    var saving by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var showPaywall by remember { mutableStateOf(false) }

    val formattedDate = remember(dateMs) {
        DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM)
            .format(Instant.ofEpochMilli(dateMs).atZone(ZoneId.systemDefault()))
    }

    AlertDialog(
        onDismissRequest = { if (!saving) onDismiss() },
        title = { Text("Edit info") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column {
                        Text("Date", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        Text(formattedDate, style = MaterialTheme.typography.bodyMedium)
                    }
                    OutlinedButton(enabled = !saving, onClick = { showDatePicker = true }) {
                        Text("Change")
                    }
                }
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text("Include location", style = MaterialTheme.typography.bodyMedium)
                    Switch(checked = includeLocation, enabled = !saving, onCheckedChange = { includeLocation = it; error = null })
                }
                if (includeLocation) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        OutlinedTextField(
                            value = placeQuery,
                            onValueChange = { placeQuery = it },
                            label = { Text("Search a city or place") },
                            singleLine = true,
                            modifier = Modifier.weight(1f),
                        )
                        TextButton(
                            enabled = !searchingPlace && placeQuery.isNotBlank() && Geocoder.isPresent(),
                            onClick = {
                                searchingPlace = true
                                error = null
                                scope.launch {
                                    val found = withContext(Dispatchers.IO) {
                                        @Suppress("DEPRECATION")
                                        runCatching {
                                            Geocoder(context, Locale.getDefault())
                                                .getFromLocationName(placeQuery.trim(), 1)
                                                ?.firstOrNull()
                                        }.getOrNull()
                                    }
                                    searchingPlace = false
                                    if (found != null) {
                                        latText = String.format(Locale.ROOT, "%.6f", found.latitude)
                                        lonText = String.format(Locale.ROOT, "%.6f", found.longitude)
                                        matchedPlace = listOfNotNull(found.featureName, found.locality, found.countryName)
                                            .distinct()
                                            .joinToString(", ")
                                    } else {
                                        error = "Couldn't find that place. Try a city name or enter coordinates."
                                    }
                                }
                            },
                        ) {
                            Text(if (searchingPlace) "…" else "Find")
                        }
                    }
                    matchedPlace?.let { place ->
                        Text(place, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.primary)
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                        OutlinedTextField(
                            value = latText,
                            onValueChange = { latText = it; error = null },
                            label = { Text("Latitude") },
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                            singleLine = true,
                            modifier = Modifier.weight(1f),
                        )
                        OutlinedTextField(
                            value = lonText,
                            onValueChange = { lonText = it; error = null },
                            label = { Text("Longitude") },
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                            singleLine = true,
                            modifier = Modifier.weight(1f),
                        )
                    }
                }
                Text(
                    "Updates the date and location in your local library index.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                error?.let {
                    Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
                }
            }
        },
        confirmButton = {
            TextButton(
                enabled = !saving,
                onClick = {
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
                            error = "Choose a place or enter a valid latitude and longitude."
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
                    saving = true
                    scope.launch {
                        try {
                            withContext(Dispatchers.IO) {
                                app.store.upsert(listOf(item.copy(createdAt = dateMs, latitude = lat, longitude = lon)))
                            }
                            Messages.show(Messages.Style.Success, "Photo info updated")
                            onDismiss()
                        } catch (e: Exception) {
                            error = e.message ?: "Couldn't save photo info."
                        } finally {
                            saving = false
                        }
                    }
                },
            ) {
                Text(if (saving) "Saving…" else "Save")
            }
        },
        dismissButton = {
            TextButton(enabled = !saving, onClick = onDismiss) { Text("Cancel") }
        },
    )

    if (showDatePicker) {
        val state = rememberDatePickerState(
            initialSelectedDateMillis = Instant.ofEpochMilli(dateMs)
                .atZone(ZoneId.systemDefault())
                .toLocalDate()
                .atStartOfDay(ZoneOffset.UTC)
                .toInstant()
                .toEpochMilli(),
        )
        DatePickerDialog(
            onDismissRequest = { showDatePicker = false },
            confirmButton = {
                TextButton(onClick = {
                    state.selectedDateMillis?.let { utc ->
                        val localDate = Instant.ofEpochMilli(utc).atZone(ZoneOffset.UTC).toLocalDate()
                        val oldTime = Instant.ofEpochMilli(dateMs).atZone(ZoneId.systemDefault()).toLocalTime()
                        dateMs = localDate.atTime(oldTime).atZone(ZoneId.systemDefault()).toInstant().toEpochMilli()
                    }
                    showDatePicker = false
                }) { Text("OK") }
            },
            dismissButton = {
                TextButton(onClick = { showDatePicker = false }) { Text("Cancel") }
            },
        ) { DatePicker(state) }
    }

    if (showPaywall) {
        PlusPaywallSheet(app = app, feature = PlusFeature.MetadataEditor, onDismiss = { showPaywall = false })
    }
}
