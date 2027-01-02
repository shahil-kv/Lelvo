package app.lelvo.android.settings

import app.lelvo.data.PlusReleaseFlags
import app.lelvo.data.PlusStore
import androidx.compose.foundation.layout.Column
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.clickable
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.core.backup.BackgroundIssue
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import app.lelvo.android.R
import app.lelvo.android.backup.SaveAllScreen
import app.lelvo.android.backup.SecondCopyScreen
import app.lelvo.android.collections.LockedFolderScreen
import app.lelvo.android.collections.MemoriesSettingsScreen
import app.lelvo.android.viewer.ViewerScreen
import app.lelvo.android.shell.Messages
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.core.support.Feedback
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.StorageCapabilities
import app.lelvo.telegram.TelegramException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/** What Settings shows about the account and library; filled in by the caller. */
data class SettingsInfo(val account: String, val library: String)

/** The pages under Settings, newest last; Back closes the top one. */
private sealed interface Page {
    data object BackupOptions : Page
    data object Background : Page
    data object Albums : Page
    data object Memories : Page
    data object Plus : Page
    data object Storage : Page
    data object Insights : Page
    data object ShareLinks : Page
    data object DownloadCopy : Page
    data object SaveAll : Page
    data object Encryption : Page
    data object LockedFolderSettings : Page
    data object LockedFolder : Page
    data object Logs : Page
    data object HelpSupport : Page
    data class Feedback(val kind: app.lelvo.core.support.Feedback.Kind) : Page
    data object About : Page
    data object Acknowledgements : Page
}

/** Telegram's longest setting: the account is kept for 2 years without use. */
private const val MAX_TTL_DAYS = 730

/**
 * Settings (iOS `SettingsView`), as a plain Material list with section headers like Google Photos' settings; each
 * row with more behind it opens its own page. [real] is false in the demo, which has no Telegram account to change.
 */
@Composable
fun SettingsScreen(
    app: LelvoApp, real: Boolean, info: SettingsInfo, onClose: () -> Unit, onSignOut: () -> Unit,
    onCoreCheck: (() -> Unit)?, onBackgroundLab: (() -> Unit)?, onScrollLab: (() -> Unit)?,
    onLibrary: (() -> Unit)?, onBackupRulesChanged: (rules: Boolean) -> Unit,
    onTurnOnBackup: (() -> Unit)? = null,
    onChangeStorage: (() -> Unit)? = null,
    onLibraryDeleted: (chooseStorage: Boolean) -> Unit = {},
) {
    var pages by remember { mutableStateOf(emptyList<Page>()) }
    var deleting by remember { mutableStateOf(false) }
    var lockedViewer by remember { mutableStateOf<Pair<List<app.lelvo.core.index.GalleryEntry>, Int>?>(null) }
    val open = { p: Page -> pages = pages + p }
    val back = { pages = pages.dropLast(1) }

    Main(app, real, info, onClose, onSignOut, onCoreCheck, onBackgroundLab, onScrollLab, onLibrary, onBackupRulesChanged, onTurnOnBackup,
        onChangeStorage, onDelete = { deleting = true }, open, visible = pages.isEmpty() && !deleting)
    pages.forEachIndexed { i, page ->
        // Each page stays composed under the next, so Back returns to the same place.
        key(i, page) {
            Surface(Modifier.fillMaxSize()) {
                when (page) {
                    Page.BackupOptions -> BackupOptionsScreen(app, onAlbums = { open(Page.Albums) }, onRulesChanged = onBackupRulesChanged, onBack = back)
                    Page.Background -> BackgroundBackupScreen(app, onBack = back)
                    Page.Albums -> AlbumPickerScreen(app, onChanged = { onBackupRulesChanged(false) }, onBack = back)
                    Page.Memories -> MemoriesSettingsScreen(app, onBack = back)
                    Page.Plus -> PlusSettingsScreen(app, onBack = back)
                    Page.Storage -> StorageScreen(app, onBack = back)
                    Page.Insights -> LibraryInsightsScreen(app, onBack = back)
                    Page.ShareLinks -> ShareLinksScreen(app, onBack = back)
                    Page.DownloadCopy -> SecondCopyScreen(app, back)
                    Page.SaveAll -> SaveAllScreen(app, back)
                    Page.Encryption -> EncryptionScreen(app, onBack = back)
                    Page.LockedFolderSettings -> LockedFolderSettingsScreen(
                        app = app,
                        onOpenLockedFolder = { open(Page.LockedFolder) },
                        onBack = back,
                    )
                    Page.LockedFolder -> LockedFolderScreen(
                        app = app,
                        onOpen = { list, index -> lockedViewer = list to index },
                        onBack = back,
                        onOpenPlus = { open(Page.Plus) },
                    )
                    Page.Logs -> LogsScreen(onBack = back)
                    Page.HelpSupport -> HelpSupportScreen(
                        onFeedback = { open(Page.Feedback(it)) },
                        onLogs = { open(Page.Logs) },
                        onBack = back,
                    )
                    is Page.Feedback -> FeedbackScreen(page.kind, onLogs = { open(Page.Logs) }, onBack = back)
                    Page.About -> AboutScreen(
                        onFeedback = { open(Page.Feedback(it)) },
                        onLogs = { open(Page.Logs) },
                        onAcknowledgements = { open(Page.Acknowledgements) },
                        onBack = back,
                    )
                    Page.Acknowledgements -> AcknowledgementsScreen(onBack = back)
                }
            }
        }
    }
    lockedViewer?.let { (list, index) ->
        ViewerScreen(list, index, onClose = { lockedViewer = null })
    }
    if (deleting) DeleteLibraryScreen(app, onCancel = { deleting = false }, onDeleted = { choose -> deleting = false; onLibraryDeleted(choose) })
}

@Composable
private fun Main(
    app: LelvoApp, real: Boolean, info: SettingsInfo, onClose: () -> Unit, onSignOut: () -> Unit,
    onCoreCheck: (() -> Unit)?, onBackgroundLab: (() -> Unit)?, onScrollLab: (() -> Unit)?,
    onLibrary: (() -> Unit)?, onBackupRulesChanged: (rules: Boolean) -> Unit,
    onTurnOnBackup: (() -> Unit)?,
    onChangeStorage: (() -> Unit)?, onDelete: () -> Unit,
    open: (Page) -> Unit, visible: Boolean,
) {
    var confirmChange by remember { mutableStateOf(false) }
    val context = androidx.compose.ui.platform.LocalContext.current
    var confirmSignOut by remember { mutableStateOf(false) }
    var ttl by remember { mutableStateOf<Int?>(null) }
    var auto by remember { mutableStateOf(app.prefs.autoBackup) }
    val isPlus by app.plus.isPlus.collectAsState()
    val shareLinksState by app.shareLinks.state.collectAsState()
    // Read again on coming back, so a change in Backup options shows in the summary.
    val summary = remember(visible) { backupSummary(app.prefs) }
    val storage = if (visible) storageTotal(app) else "…"
    val words = app.library.words
    LaunchedEffect(real) { if (real && app.library.usesTelegram) ttl = app.telegram.accountTtlDays() }

    // Back: SettingsPage closes Settings; a page composed above it takes Back first.
    SettingsPage("Settings", onClose) {
        if (!real && onTurnOnBackup != null) {
            SettingsGroup(title = "Backup") {
                SettingRow("Turn on backup", "Choose where to keep your photos", icon = R.drawable.ic_cloud_upload, showChevron = true) {
                    onClose()
                    onTurnOnBackup()
                }
            }
        } else {
            AccountCard(
                name = info.account,
                storage = words.name.replaceFirstChar { it.uppercase() },
                library = info.library,
                drive = !app.library.usesTelegram,
                onClick = onLibrary,
            )
            // Only when Telegram would delete the account sooner than the maximum: a fix, not a status.
            if (app.library.usesTelegram) {
                ttl?.takeIf { it < MAX_TTL_DAYS }?.let { AccountKept(app, it) { ttl = MAX_TTL_DAYS } }
            }
        }

        if (real) {
            SettingsGroup(
                title = "Backup",
                footer = if (auto) "Lelvo backs up soon after you take photos, and when you open it."
                else "Nothing uploads on its own. Use Back up now on the Backup tab.",
            ) {
                ToggleRow("Automatic backup", null, auto, icon = R.drawable.ic_cloud_upload) {
                    auto = it; app.prefs.autoBackup = it; onBackupRulesChanged(false)
                }
                if (auto) {
                    RowDivider()
                    val backgroundIssue by androidx.compose.runtime.produceState(BackgroundIssue.None, real, visible) {
                        value = if (!real) BackgroundIssue.None
                        else withContext(Dispatchers.IO) { BackgroundStatus.issue(app, app.backup.readyCount()) }
                    }
                    SettingRow("Background backup", BackgroundStatus.label(backgroundIssue), icon = R.drawable.ic_sync, showChevron = true) {
                        open(Page.Background)
                    }
                }
                RowDivider()
                SettingRow("Backup options", summary, icon = R.drawable.ic_tune, showChevron = true) { open(Page.BackupOptions) }
            }

            SettingsGroup(title = "Privacy") {
                SettingRow(
                    "Encryption",
                    if (app.library.needsHeaderUpgrade) "End-to-end · add a recovery key" else "End-to-end",
                    icon = R.drawable.ic_lock,
                    showChevron = true,
                ) { open(Page.Encryption) }
                if (PlusStore.OFFERED) {
                    RowDivider()
                    SettingRow(
                        "Locked Folder",
                        if (app.prefs.appLockEnabled) "App Lock on" else "Privacy & App Lock",
                        icon = R.drawable.ic_lock,
                        showChevron = true,
                    ) { open(Page.LockedFolderSettings) }
                }
            }
        }

        SettingsGroup(title = "Photos") {
            SettingRow("Memories", icon = R.drawable.ic_photo_library, showChevron = true) { open(Page.Memories) }
            if (PlusStore.OFFERED) {
                RowDivider()
                val planLabel = app.plus.activePlanLabel()
                val plusDetail = when {
                    planLabel != null -> "$planLabel · Active"
                    isPlus -> "Active"
                    else -> "Extra tools for your library"
                }
                SettingRow("Lelvo Plus", plusDetail, icon = R.drawable.ic_verified, plus = !isPlus, showChevron = true) { open(Page.Plus) }
            }
            RowDivider()
            SettingRow("Storage on this phone", storage, icon = R.drawable.ic_storage, showChevron = true) { open(Page.Storage) }
        }

        var showS3Sheet by remember { mutableStateOf(false) }
        var showWebDAVSheet by remember { mutableStateOf(false) }
        val s3State by app.s3.state.collectAsState()
        val webdavState by app.webdav.state.collectAsState()

        if (real && PlusStore.OFFERED && (s3State.savedConfig != null || webdavState.savedConfig != null || isPlus)) {
            SettingsGroup(title = "Custom storage") {
                if (PlusReleaseFlags.S3_STORAGE) {
                    SettingRow(
                        "Cloud Storage (S3)",
                        s3State.savedConfig?.let { "${it.preset.title} · ${it.cleanBucket}" } ?: "Not configured",
                        icon = R.drawable.ic_cloud,
                        showChevron = true,
                    ) { showS3Sheet = true }
                }
                if (PlusReleaseFlags.WEBDAV_STORAGE) {
                    if (PlusReleaseFlags.S3_STORAGE) RowDivider()
                    SettingRow(
                        "Personal Server (WebDAV)",
                        webdavState.savedConfig?.let { "${it.preset.title} · ${it.displayHost}" } ?: "Not configured",
                        icon = R.drawable.ic_dns,
                        showChevron = true,
                    ) { showWebDAVSheet = true }
                }
            }
        }
        if (showS3Sheet) {
            S3SetupSheet(app = app, onDismiss = { showS3Sheet = false })
        }
        if (showWebDAVSheet) {
            WebDAVSetupSheet(app = app, onDismiss = { showWebDAVSheet = false })
        }

        if (real) {
            SettingsGroup(title = "Your data", footer = "Your library is never locked in.") {
                // Also under Backup → Tools; here so it's easy to find (owner, 2026-12-01).
                SettingRow("Save all to this phone", icon = R.drawable.ic_photo_library, showChevron = true) { open(Page.SaveAll) }
                if (PlusStore.OFFERED && PlusReleaseFlags.OFFLINE_TRAVEL_AND_INSIGHTS) {
                    RowDivider()
                    SettingRow("Library Insights", "Photos by year, size and offline travel", icon = R.drawable.ic_photo_library, showChevron = true) { open(Page.Insights) }
                }
                if (PlusStore.OFFERED && PlusReleaseFlags.ENCRYPTED_SHARING) {
                    val caps = StorageCapabilities.forKind(app.library.location?.kind ?: StorageKind.Telegram)
                    if (caps.supportsPublicShareLinks || app.drive.isAvailable || shareLinksState.activeLinks.isNotEmpty()) {
                        RowDivider()
                        SettingRow("Share links", icon = R.drawable.ic_cloud, plus = !isPlus, showChevron = true) { open(Page.ShareLinks) }
                    }
                }
                RowDivider()
                SettingRow("Download a copy", icon = R.drawable.ic_download, showChevron = true) { open(Page.DownloadCopy) }
            }
        }

        SettingsGroup {
            SettingRow("Help & support", icon = R.drawable.ic_help, showChevron = true) { open(Page.HelpSupport) }
            RowDivider()
            SettingRow("About", icon = R.drawable.ic_info_outline, showChevron = true) { open(Page.About) }
        }

        if (onCoreCheck != null || onBackgroundLab != null || onScrollLab != null) {
            SettingsGroup(title = "Developer") {
                var first = true
                if (onCoreCheck != null) {
                    SettingRow("Core check", "Proves Android reads your library like the iPhone", showChevron = true, onClick = onCoreCheck)
                    first = false
                }
                if (onBackgroundLab != null) {
                    if (!first) RowDivider()
                    SettingRow("Background lab", "Run each backup job and see why it stopped", showChevron = true, onClick = onBackgroundLab)
                    first = false
                }
                if (onScrollLab != null) {
                    if (!first) RowDivider()
                    SettingRow("Scroll library", "Load 10k or 40k fake items to measure scrolling", showChevron = true, onClick = onScrollLab)
                }
            }
        }

        if (real || onTurnOnBackup == null) {
            SettingsGroup(title = "Account") {
                if (onChangeStorage != null) {
                    SettingRow("Change storage", "Sign out, then choose where to back up", icon = R.drawable.ic_sync) { confirmChange = true }
                    RowDivider()
                }
                SettingRow("Sign out", icon = R.drawable.ic_logout) { confirmSignOut = true }
            }
        }
        if (real) {
            SettingsGroup(
                title = "Danger zone",
                destructive = true,
                footer = words.deleteSummary(info.library),
            ) {
                SettingRow("Delete library", icon = R.drawable.ic_delete, destructive = true, onClick = onDelete)
            }
        }
        SettingsFooter()
    }
    if (confirmChange && onChangeStorage != null) {
        AlertDialog(
            onDismissRequest = { confirmChange = false },
            title = { Text("Sign out of ${words.name}?") },
            text = { Text("${words.YourLibrary} stays as it is. Next, choose where to back up.") },
            confirmButton = { TextButton(onClick = { confirmChange = false; onChangeStorage() }) { Text("Sign out and choose") } },
            dismissButton = { TextButton(onClick = { confirmChange = false }) { Text("Cancel") } },
        )
    }
    if (confirmSignOut) {
        AlertDialog(
            onDismissRequest = { confirmSignOut = false },
            title = { Text("Sign out of Lelvo?") },
            text = {
                Text("This phone is signed out of ${words.name} and Lelvo's local data is removed. Your backup in ${words.name} isn't touched; sign in again to get it back.")
            },
            confirmButton = {
                TextButton(onClick = { confirmSignOut = false; onSignOut() }) { Text("Sign out", color = Lelvo.colors.red) }
            },
            dismissButton = { TextButton(onClick = { confirmSignOut = false }) { Text("Cancel") } },
        )
    }
}

/**
 * Telegram deletes an account after months without use, and the library with it (iOS shows the same). Green when
 * it's kept for the longest Telegram allows; otherwise a warning with a button that sets it.
 */
@Composable
private fun AccountKept(app: LelvoApp, days: Int, onChanged: () -> Unit) {
    val scope = rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }
    if (days >= MAX_TTL_DAYS) {
        ListItem(
            leadingContent = { androidx.compose.material3.Icon(painterResource(R.drawable.ic_verified_user), null, tint = Lelvo.colors.green) },
            headlineContent = { Text("Account kept for 2 years without use", color = Lelvo.colors.green) },
        )
        return
    }
    val span = if (days >= 365) "${days / 365} year" else "${days / 30} months"
    Column(Modifier.padding(horizontal = 16.dp, vertical = 4.dp)) {
        ListItem(
            leadingContent = { androidx.compose.material3.Icon(painterResource(R.drawable.ic_warning), null, tint = Lelvo.colors.orange) },
            headlineContent = {
                Text("Telegram deletes your account after $span of inactivity, and your library with it.",
                    style = MaterialTheme.typography.bodyMedium, color = Lelvo.colors.orange)
            },
        )
        TextButton(enabled = !busy, onClick = {
            busy = true
            scope.launch {
                try {
                    app.telegram.setAccountTtl(MAX_TTL_DAYS)
                    onChanged()
                    Messages.show(Messages.Style.Success, "Set to 2 years")
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    Messages.show(Messages.Style.Failure, "Something went wrong", (e as? TelegramException)?.friendly ?: "Try again.")
                } finally {
                    busy = false
                }
            }
        }) { Text("Change to 2 years (the maximum)") }
    }
}

/** The top of Settings: who is signed in and which library is open (iOS `AccountCard`). */
@Composable
private fun AccountCard(name: String, storage: String, library: String, drive: Boolean, onClick: (() -> Unit)?) {
    val shape = androidx.compose.foundation.shape.RoundedCornerShape(app.lelvo.android.ui.theme.LelvoRadius.lg)
    app.lelvo.android.ui.theme.LelvoSectionCard(
        modifier = Modifier.padding(horizontal = app.lelvo.android.ui.theme.LelvoSpacing.md, vertical = app.lelvo.android.ui.theme.LelvoSpacing.xs)
            .then(if (onClick != null) Modifier.clip(shape).clickable(onClick = onClick) else Modifier),
    ) {
        androidx.compose.foundation.layout.Row(Modifier.padding(16.dp), verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
            androidx.compose.foundation.layout.Box(
                Modifier.size(48.dp).background(if (drive) Lelvo.colors.green else androidx.compose.ui.graphics.Color(0xFF29A0DE), androidx.compose.foundation.shape.CircleShape),
                contentAlignment = androidx.compose.ui.Alignment.Center,
            ) {
                androidx.compose.material3.Icon(painterResource(if (drive) R.drawable.ic_cloud else R.drawable.ic_send), null,
                    tint = androidx.compose.ui.graphics.Color.White, modifier = Modifier.size(22.dp))
            }
            Column(Modifier.padding(start = 16.dp).weight(1f)) {
                Text(name.ifBlank { "—" }, style = MaterialTheme.typography.titleMedium, maxLines = 1)
                Text("$storage · $library", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
            }
            if (onClick != null) {
                androidx.compose.material3.Icon(
                    painterResource(R.drawable.ic_chevron_right),
                    contentDescription = "Manage libraries",
                    tint = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.6f),
                )
            }
        }
    }
}

@Composable
private fun HelpSupportScreen(
    onFeedback: (Feedback.Kind) -> Unit,
    onLogs: () -> Unit,
    onBack: () -> Unit,
) {
    val context = androidx.compose.ui.platform.LocalContext.current
    SettingsPage("Help & support", onBack) {
        SettingsGroup(title = "Guides") {
            SettingRow("Questions and answers", icon = R.drawable.ic_help, showChevron = true) { openLink(context, AppLinks.FAQ) }
        }
        SettingsGroup(title = "Community") {
            SettingRow("Discord community", icon = R.drawable.ic_social_discord, showChevron = true) { openLink(context, AppLinks.DISCORD) }
            RowDivider()
            SettingRow("WhatsApp community", icon = R.drawable.ic_social_whatsapp, showChevron = true) { openLink(context, AppLinks.WHATSAPP_COMMUNITY) }
            RowDivider()
            SettingRow("Telegram community", icon = R.drawable.ic_social_telegram, showChevron = true) { openLink(context, AppLinks.COMMUNITY) }
        }
        SettingsGroup(title = "Contact") {
            SettingRow("Report a problem", icon = R.drawable.ic_error, showChevron = true) { onFeedback(Feedback.Kind.Bug) }
            RowDivider()
            SettingRow("Suggest a feature", icon = R.drawable.ic_edit, showChevron = true) { onFeedback(Feedback.Kind.Idea) }
            RowDivider()
            SettingRow("Logs", icon = R.drawable.ic_description, showChevron = true) { onLogs() }
        }
    }
}

/** The end of Settings: monochrome community/social row, the mark and version (iOS `SettingsFooter`). */
@Composable
private fun SettingsFooter() {
    val context = androidx.compose.ui.platform.LocalContext.current
    val socials = listOf(
        Triple(R.drawable.ic_social_discord, "Discord", AppLinks.DISCORD),
        Triple(R.drawable.ic_social_telegram, "Telegram", AppLinks.COMMUNITY),
        Triple(R.drawable.ic_social_whatsapp, "WhatsApp", AppLinks.WHATSAPP_COMMUNITY),
        Triple(R.drawable.ic_social_instagram, "Instagram", AppLinks.INSTAGRAM),
        Triple(R.drawable.ic_social_x, "X", AppLinks.X_PROFILE),
        Triple(R.drawable.ic_social_github, "GitHub", AppLinks.REPOSITORY),
    )
    Column(
        Modifier.fillMaxWidth().padding(top = 24.dp, bottom = 28.dp),
        horizontalAlignment = androidx.compose.ui.Alignment.CenterHorizontally,
    ) {
        androidx.compose.foundation.layout.Row(
            horizontalArrangement = androidx.compose.foundation.layout.Arrangement.spacedBy(8.dp),
            verticalAlignment = androidx.compose.ui.Alignment.CenterVertically,
            modifier = Modifier.padding(bottom = 14.dp),
        ) {
            socials.forEach { (iconRes, label, url) ->
                androidx.compose.material3.IconButton(onClick = { openLink(context, url) }) {
                    androidx.compose.material3.Icon(
                        painterResource(iconRes),
                        contentDescription = label,
                        modifier = Modifier.size(20.dp),
                        tint = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.75f),
                    )
                }
            }
        }
        app.lelvo.android.brand.StaticMark()
        Text("Version $displayVersion · Free and open source", style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 6.dp))
    }
}
