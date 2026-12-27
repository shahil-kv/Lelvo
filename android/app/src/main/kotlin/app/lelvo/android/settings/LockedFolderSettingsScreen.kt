package app.lelvo.android.settings

import android.app.Activity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import app.lelvo.android.LelvoApp
import app.lelvo.android.R
import app.lelvo.android.collections.confirmLockIntent
import app.lelvo.data.PlusFeature

/**
 * Settings → Privacy → Locked Folder (mirrors iOS `LockedFolderSettingsView`).
 * Controls full-app lock and hiding the Locked Folder row from Collections.
 */
@Composable
internal fun LockedFolderSettingsScreen(
    app: LelvoApp,
    onOpenLockedFolder: () -> Unit,
    onBack: () -> Unit,
) {
    val context = LocalContext.current
    val isPlus by app.plus.isPlus.collectAsState()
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
            errorMessage = null
        }
    }

    SettingsPage("Locked Folder", onBack) {
        SectionHeader("Privacy")
        ToggleRow(
            title = "Lock Lelvo with screen lock",
            detail = "Require your phone lock when opening Lelvo and blur the app switcher.",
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
                    confirmEnableLock.launch(intent)
                }
            } else {
                appLockEnabled = false
                app.prefs.appLockEnabled = false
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

    if (showPaywall) {
        PlusPaywallSheet(
            app = app,
            feature = PlusFeature.LockedFolder,
            onDismiss = { showPaywall = false },
        )
    }
}
