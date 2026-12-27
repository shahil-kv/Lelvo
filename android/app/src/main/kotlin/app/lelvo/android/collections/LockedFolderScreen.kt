package app.lelvo.android.collections

import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.view.WindowManager
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.R
import app.lelvo.android.settings.PlusPaywallSheet
import app.lelvo.android.timeline.TimelineScreen
import app.lelvo.core.index.GalleryEntry
import app.lelvo.core.index.GalleryFilter
import app.lelvo.core.support.LockedFolderPolicy
import app.lelvo.data.PlusFeature

/**
 * Locked Folder: Plus gate, first-time setup, device lock, then the timeline with only locked items.
 * Uses KeyguardManager so we don't add a new dependency (iOS `LockedFolderGate`).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun LockedFolderScreen(
    app: LelvoApp,
    onOpen: (List<GalleryEntry>, Int) -> Unit,
    onBack: () -> Unit,
    onOpenPlus: () -> Unit,
) {
    val isPlus by app.plus.isPlus.collectAsState()
    var showPaywall by remember { mutableStateOf(false) }
    val unlocked by app.lockedFolder.unlockedThisSession.collectAsState()
    val setUp by app.lockedFolder.isSetUp.collectAsState()
    val synced by app.lockedFolder.syncedLockedIds.collectAsState()
    val pending by app.lockedFolder.pendingLocalIds.collectAsState()
    val hiddenCount = synced.size + pending.size
    var error by remember { mutableStateOf<String?>(null) }
    var didAutoPrompt by remember { mutableStateOf(false) }
    val context = LocalContext.current
    val unlock = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        if (result.resultCode == android.app.Activity.RESULT_OK) {
            app.lockedFolder.markSetUp()
            app.lockedFolder.markSessionUnlocked()
            app.lockedFolder.markAppUnlocked()
            error = null
        }
    }

    // Leaving Locked Folder re-locks so the next open requires authentication again.
    DisposableEffect(Unit) {
        onDispose { app.lockedFolder.lockSession() }
    }

    // Expiration Promise: existing Locked Folder items stay viewable, unlockable and exportable even if Plus ends.
    val canAccessExistingVault = LockedFolderPolicy.canAccessVault(
        isPlus = isPlus,
        isSetUp = setUp,
        lockedItemCount = hiddenCount,
    )

    // Second device: pull MetaLog lock notes so iPhone/Mac membership shows here.
    LaunchedEffect(canAccessExistingVault) {
        if (canAccessExistingVault) {
            app.lockedFolder.syncFromChannel(app.scanner, app.sync, app.store)
        }
    }

    // Auto-prompt screen lock once on open (matches Apple Photos Hidden behavior) without looping on cancel.
    LaunchedEffect(canAccessExistingVault, setUp, hiddenCount, unlocked) {
        if (canAccessExistingVault && (setUp || hiddenCount > 0) && !unlocked && !didAutoPrompt) {
            didAutoPrompt = true
            confirmLockIntent(context, "Unlock Locked Folder")?.let {
                app.lockedFolder.suppressNextBackgroundLock()
                unlock.launch(it)
            }
        }
    }

    // Block screenshots and blank the app-switcher thumbnail while unlocked.
    // Never clear FLAG_SECURE on exit when full App Lock is still active!
    val view = LocalView.current
    DisposableEffect(unlocked) {
        val window = view.context.findActivityWindow()
        if (unlocked && window != null) {
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
        onDispose {
            if (!LockedFolderPolicy.shouldKeepWindowSecure(appLockEnabled = app.prefs.appLockEnabled, lockedFolderUnlocked = false)) {
                window?.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
            }
        }
    }

    if (!canAccessExistingVault) {
        GateScaffold(showBadge = true, onBack = onBack) {
            Text("Locked Folder", style = MaterialTheme.typography.titleLarge)
            Text(
                "Hide private photos behind your screen lock. Included with Lelvo Plus.",
                style = MaterialTheme.typography.bodyMedium,
                textAlign = TextAlign.Center,
                modifier = Modifier.padding(top = 8.dp, bottom = 16.dp),
            )
            Button(onClick = { showPaywall = true }) { Text("See Lelvo Plus") }
        }
        if (showPaywall) {
            PlusPaywallSheet(
                app = app,
                feature = PlusFeature.LockedFolder,
                onDismiss = { showPaywall = false },
            )
        }
        return
    }

    if (!setUp && hiddenCount == 0) {
        GateScaffold(showBadge = false, onBack = onBack) {
            Text("Locked Folder", style = MaterialTheme.typography.titleLarge)
            Text(
                "Photos you move here stay hidden in Lelvo on every device signed into this library. Unlock with your screen lock. ${app.library.words.YourLibrary} still holds the files.",
                style = MaterialTheme.typography.bodyMedium,
                textAlign = TextAlign.Center,
                modifier = Modifier.padding(top = 8.dp, bottom = 16.dp),
            )
            Button(onClick = {
                error = null
                val intent = confirmLockIntent(context, "Set up Locked Folder")
                if (intent == null) {
                    error = "Set a screen lock in Android Settings to use Locked Folder."
                } else {
                    app.lockedFolder.suppressNextBackgroundLock()
                    unlock.launch(intent)
                }
            }) { Text("Set up Locked Folder") }
            error?.let {
                Text(it, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(top = 8.dp))
            }
        }
        return
    }

    if (!unlocked) {
        GateScaffold(showBadge = false, onBack = onBack) {
            Text("Locked Folder", style = MaterialTheme.typography.titleLarge)
            Text(
                if (hiddenCount == 0) "Nothing here yet. Unlock to add photos, or select photos in your library and move them here."
                else "Unlock to see your hidden photos.",
                style = MaterialTheme.typography.bodyMedium,
                textAlign = TextAlign.Center,
                modifier = Modifier.padding(top = 8.dp, bottom = 16.dp),
            )
            Button(onClick = {
                error = null
                val intent = confirmLockIntent(context, "Unlock Locked Folder")
                if (intent == null) {
                    error = "Set a screen lock in Android Settings to use Locked Folder."
                } else {
                    app.lockedFolder.suppressNextBackgroundLock()
                    unlock.launch(intent)
                }
            }) { Text("Unlock") }
            error?.let {
                Text(it, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(top = 8.dp))
            }
            if (!isPlus && hiddenCount > 0) {
                Text(
                    "Your locked photos stay accessible anytime. Renew Lelvo Plus to lock new photos.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.padding(top = 12.dp),
                )
            }
        }
        return
    }

    TimelineScreen(
        store = app.store, photos = app.photos, demo = app.demo, prefs = app.prefs,
        onOpen = onOpen,
        onSettings = {},
        collection = GalleryFilter.Locked, onBack = onBack,
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun GateScaffold(showBadge: Boolean, onBack: () -> Unit, content: @Composable () -> Unit) {
    BackHandler(onBack = onBack)
    Scaffold(topBar = {
        TopAppBar(
            title = {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text("Locked")
                    if (showBadge) app.lelvo.android.ui.PlusBadge()
                }
            },
            navigationIcon = {
                IconButton(onClick = onBack) { Icon(painterResource(R.drawable.ic_arrow_back), "Back") }
            },
        )
    }) { pad ->
        Column(
            Modifier.fillMaxSize().padding(pad).padding(24.dp),
            verticalArrangement = Arrangement.Center,
            horizontalAlignment = Alignment.CenterHorizontally,
        ) { content() }
    }
}

@Suppress("DEPRECATION")
internal fun confirmLockIntent(context: Context, title: String): Intent? {
    val km = context.getSystemService(KeyguardManager::class.java) ?: return null
    if (!km.isDeviceSecure) return null
    return km.createConfirmDeviceCredentialIntent(title, null)
}

private fun Context.findActivityWindow(): android.view.Window? {
    var ctx: Context? = this
    while (ctx is android.content.ContextWrapper) {
        if (ctx is android.app.Activity) return ctx.window
        ctx = ctx.baseContext
    }
    return null
}
