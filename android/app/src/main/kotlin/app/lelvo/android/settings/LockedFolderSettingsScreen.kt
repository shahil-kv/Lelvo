package app.lelvo.android.settings

import android.app.Activity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.R
import app.lelvo.android.collections.confirmLockIntent
import app.lelvo.core.support.LockedFolderPolicy
import app.lelvo.data.PlusFeature

/**
 * Settings → Privacy → Locked Folder (mirrors iOS `LockedFolderSettingsView`).
 * Controls auto-lock timeout, full-app lock, and hiding the Locked Folder row from Collections.
 */
@Composable
internal fun LockedFolderSettingsScreen(
    app: LelvoApp,
    onOpenLockedFolder: () -> Unit,
    onBack: () -> Unit,
) {
    val context = LocalContext.current
    val isPlus by app.plus.isPlus.collectAsState()
    var autoLockMs by remember { mutableIntStateOf(app.lockedFolder.autoLockMs()) }
    var showAutoLockPicker by remember { mutableStateOf(false) }
    var appLockEnabled by remember { mutableStateOf(app.prefs.appLockEnabled) }
    var hideEntry by remember { mutableStateOf(app.prefs.hideLockedFolderEntry) }
    var errorMessage by remember { mutableStateOf<String?>(null) }
    var showPaywall by remember { mutableStateOf(false) }

    val confirmEnableLock = rememberLauncherForActivityResult(
        ActivityResultContracts.StartActivityForResult(),
    ) { result ->
        if (result.resultCode == Activity.RESULT_OK) {
            appLockEnabled = true
            app.prefs.appLockEnabled = true
            app.lockedFolder.setAppLockEnabled(true)
            errorMessage = null
        }
    }

    SettingsPage("Locked Folder", onBack) {
        SectionHeader("Auto-lock")
        SettingRow(
            title = "Auto-lock",
            value = LockedFolderPolicy.autoLockLabel(autoLockMs),
            icon = R.drawable.ic_lock,
            showChevron = true,
            onClick = { showAutoLockPicker = true },
        )
        Footnote("After Lelvo has been in the background this long, Locked Folder and App Lock ask for your screen lock again.")

        SectionDivider()
        SectionHeader("Privacy")
        ToggleRow(
            title = "Lock Lelvo with screen lock",
            detail = "Require your phone lock when opening Lelvo and block screenshots.",
            on = appLockEnabled,
            icon = R.drawable.ic_lock,
        ) { enabled ->
            errorMessage = null
            if (enabled && !isPlus) {
                showPaywall = true
                return@ToggleRow
            }
            if (enabled) {
                val intent = confirmLockIntent(context, "Turn on App Lock")
                if (intent == null) {
                    errorMessage = "Set a screen lock in Android Settings before enabling App Lock."
                } else {
                    app.lockedFolder.suppressNextBackgroundLock()
                    confirmEnableLock.launch(intent)
                }
            } else {
                appLockEnabled = false
                app.prefs.appLockEnabled = false
                app.lockedFolder.setAppLockEnabled(false)
            }
        }
        errorMessage?.let { Footnote(it) }

        ToggleRow(
            title = "Hide Locked Folder in Collections",
            detail = "Keep Locked Folder reachable from Settings instead of Collections.",
            on = hideEntry,
            icon = R.drawable.ic_lock,
        ) { enabled ->
            if (enabled && !isPlus) {
                showPaywall = true
            } else {
                hideEntry = enabled
                app.prefs.hideLockedFolderEntry = enabled
            }
        }

        SectionDivider()
        SettingRow(
            title = "Open Locked Folder",
            value = "View or unlock your hidden photos",
            icon = R.drawable.ic_lock,
            showChevron = true,
            onClick = onOpenLockedFolder,
        )
        Footnote("Existing locked items always stay viewable and exportable even if Plus ends.")
    }

    if (showAutoLockPicker) {
        AlertDialog(
            onDismissRequest = { showAutoLockPicker = false },
            title = { Text("Auto-lock") },
            text = {
                Column {
                    LockedFolderPolicy.AUTO_LOCK_OPTIONS_MS.forEach { ms ->
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable(role = Role.RadioButton) {
                                    autoLockMs = ms
                                    app.lockedFolder.setAutoLockMs(ms)
                                    showAutoLockPicker = false
                                }
                                .padding(vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            RadioButton(selected = ms == autoLockMs, onClick = null)
                            Text(
                                text = LockedFolderPolicy.autoLockLabel(ms),
                                style = MaterialTheme.typography.bodyLarge,
                                modifier = Modifier.padding(start = 12.dp),
                            )
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = { showAutoLockPicker = false }) { Text("Close") }
            },
        )
    }

    if (showPaywall) {
        PlusPaywallSheet(
            app = app,
            feature = PlusFeature.LockedFolder,
            onDismiss = { showPaywall = false },
        )
    }
}
