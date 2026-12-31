package app.lelvo.android.backup

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.R
import app.lelvo.android.settings.PlusPaywallSheet
import app.lelvo.android.settings.S3SetupSheet
import app.lelvo.android.settings.WebDAVSetupSheet
import app.lelvo.data.PlusReleaseFlags
import app.lelvo.android.ui.PlusBadge
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.android.ui.theme.tabular
import app.lelvo.core.backup.CopyDestinationState
import app.lelvo.core.backup.MultiCopyPlan
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.StorageError
import app.lelvo.data.PlusFeature
import app.lelvo.data.storage.DriveSignInStep
import kotlinx.coroutines.launch
import java.text.DateFormat
import java.util.Date

/**
 * Destinations & Second Cloud Copy section embedded inside `BackupScreen`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MultiCopySection(app: LelvoApp, backedUpCount: Int) {
    val state by app.multiCopy.state.collectAsState()
    val isPlus by app.plus.isPlus.collectAsState()
    val palette = Lelvo.colors
    var showPaywall by remember { mutableStateOf(false) }
    var showAddSheet by remember { mutableStateOf(false) }
    var showAuditSheet by remember { mutableStateOf(false) }

    val activeLocationKey = app.library.location?.key
    LaunchedEffect(activeLocationKey) {
        if (state.primary?.id != activeLocationKey) {
            app.multiCopy.reloadForCurrentLibrary()
        }
    }

    val primary = state.primary
    val canAddSecondCopy = primary != null && MultiCopyPlan.supportsAutomaticSecondCopy(primary.location.kind)

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(
            "Destinations",
            style = MaterialTheme.typography.titleSmall,
            color = MaterialTheme.colorScheme.primary,
            modifier = Modifier.semantics { heading() },
        )

        Surface(
            shape = RoundedCornerShape(16.dp),
            color = palette.surfaceContainer,
            border = BorderStroke(0.75.dp, palette.hairline),
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column {
                if (primary != null) {
                    DestinationRow(
                        icon = iconForKind(primary.location.kind),
                        iconTint = palette.accent,
                        iconBg = palette.accentSoft,
                        title = primary.displayName,
                        subtitle = "Primary · ${"%,d".format(backedUpCount)} backed up",
                        badgeText = "Active",
                        badgeTint = palette.green,
                    )
                }

                val secondary = state.secondary
                if (secondary != null) {
                    if (primary != null) {
                        HorizontalDivider(modifier = Modifier.padding(start = 58.dp), thickness = 0.5.dp, color = palette.hairline)
                    }
                    val effective = MultiCopyPlan.effectiveState(secondary, isPlus)
                    val confirmed = minOf(state.verifiedSecondaryItemCount, backedUpCount)
                    val remaining = (backedUpCount - confirmed).coerceAtLeast(0)
                    val (badgeLabel, badgeTint) = when (effective) {
                        CopyDestinationState.PAUSED_BY_EXPIRATION -> "Paused" to palette.secondary
                        CopyDestinationState.NEEDS_RECONNECT -> "Reconnect" to palette.orange
                        CopyDestinationState.QUOTA_FULL -> "Full" to palette.red
                        CopyDestinationState.RATE_LIMITED -> "Slowing" to palette.orange
                        CopyDestinationState.ACTIVE, CopyDestinationState.SYNCING -> {
                            when {
                                state.isRepairing -> "Copying" to palette.accent
                                remaining == 0 -> "Synced" to palette.green
                                else -> "${"%,d".format(remaining)} left" to palette.orange
                            }
                        }
                    }

                    DestinationRow(
                        icon = iconForKind(secondary.location.kind),
                        iconTint = if (effective == CopyDestinationState.PAUSED_BY_EXPIRATION) palette.secondary else palette.accent,
                        iconBg = if (effective == CopyDestinationState.PAUSED_BY_EXPIRATION) palette.fill else palette.accentSoft,
                        title = secondary.displayName,
                        subtitle = "Second copy · ${"%,d".format(confirmed)} / ${"%,d".format(backedUpCount)}",
                        badgeText = badgeLabel,
                        badgeTint = badgeTint,
                        onClick = { showAuditSheet = true },
                    )

                    val progress = state.mirrorProgress
                    if (state.isRepairing && progress != null && progress.second > 0) {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(start = 58.dp, end = 14.dp, bottom = 10.dp),
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            LinearProgressIndicator(
                                progress = { (progress.first.toFloat() / progress.second.toFloat()).coerceIn(0f, 1f) },
                                modifier = Modifier.fillMaxWidth(),
                            )
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Text(
                                    "Copying ${"%,d".format(progress.first)} of ${"%,d".format(progress.second)}…",
                                    style = MaterialTheme.typography.bodySmall.tabular(),
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                                Text(
                                    "Pause",
                                    style = MaterialTheme.typography.labelMedium,
                                    color = palette.accent,
                                    fontWeight = FontWeight.SemiBold,
                                    modifier = Modifier.clickable { app.multiCopy.stopMirroring() },
                                )
                            }
                        }
                    }

                    if (effective == CopyDestinationState.PAUSED_BY_EXPIRATION) {
                        Text(
                            "Your second copy stays viewable and exportable. Renew Plus to resume mirroring.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier
                                .clickable { showPaywall = true }
                                .padding(horizontal = 14.dp, vertical = 8.dp),
                        )
                    }

                    HorizontalDivider(modifier = Modifier.padding(start = 58.dp), thickness = 0.5.dp, color = palette.hairline)

                    val report = state.lastAuditReport
                    val needsAttention = (report != null && report.repairActions.isNotEmpty()) ||
                        effective == CopyDestinationState.NEEDS_RECONNECT ||
                        effective == CopyDestinationState.QUOTA_FULL
                    val auditSubtitle = when {
                        state.isRepairing && progress != null && progress.second > 0 ->
                            "Copying ${"%,d".format(progress.first)} of ${"%,d".format(progress.second)}…"
                        effective == CopyDestinationState.NEEDS_RECONNECT -> "Google Drive needs reconnecting"
                        effective == CopyDestinationState.QUOTA_FULL -> "Google Drive storage is full"
                        report != null && report.isHealthy -> "Verified · 0 missing parts"
                        report != null -> {
                            val n = report.repairActions.size
                            "${"%,d".format(n)} ${if (n == 1) "item needs" else "items need"} copying"
                        }
                        state.lastCheckedAtMs != null ->
                            "Last checked ${DateFormat.getDateTimeInstance(DateFormat.SHORT, DateFormat.SHORT).format(Date(state.lastCheckedAtMs!!))}"
                        else -> "Check both copies and repair missing files"
                    }

                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { showAuditSheet = true }
                            .padding(horizontal = 14.dp, vertical = 12.dp),
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Box(
                            modifier = Modifier
                                .size(32.dp)
                                .clip(RoundedCornerShape(8.dp))
                                .background((if (needsAttention) palette.orange else palette.green).copy(alpha = 0.14f)),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                painterResource(if (needsAttention) R.drawable.ic_warning else R.drawable.ic_check),
                                contentDescription = null,
                                tint = if (needsAttention) palette.orange else palette.green,
                                modifier = Modifier.size(17.dp),
                            )
                        }
                        Column(modifier = Modifier.weight(1f)) {
                            Text("Verify copies", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                            Text(auditSubtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        if (state.isAuditing || state.isRepairing) {
                            CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                        }
                    }
                } else if (canAddSecondCopy) {
                    HorizontalDivider(modifier = Modifier.padding(start = 58.dp), thickness = 0.5.dp, color = palette.hairline)
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable {
                                if (isPlus) showAddSheet = true else showPaywall = true
                            }
                            .padding(horizontal = 14.dp, vertical = 12.dp),
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Box(
                            modifier = Modifier
                                .size(32.dp)
                                .clip(RoundedCornerShape(8.dp))
                                .background(palette.accentSoft),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                painterResource(R.drawable.ic_cloud_done),
                                contentDescription = null,
                                tint = palette.accent,
                                modifier = Modifier.size(17.dp),
                            )
                        }
                        Column(modifier = Modifier.weight(1f)) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Text("Add second copy", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                                if (!isPlus) PlusBadge()
                            }
                            Text(
                                "Keep a second encrypted copy in Google Drive",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                }
            }
        }

        Text(
            when {
                state.secondary != null && isPlus ->
                    "Free Up Space verifies both destinations before offering local removal."
                canAddSecondCopy ->
                    "Your primary library stays free. Add a second cloud copy for extra protection."
                else ->
                    "Automatic second-copy mirroring currently supports Telegram libraries to Google Drive."
            },
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(horizontal = 4.dp),
        )
    }

    if (showPaywall) {
        PlusPaywallSheet(app = app, feature = PlusFeature.MultiCopy, onDismiss = { showPaywall = false })
    }
    if (showAddSheet) {
        AddSecondCopySheet(app = app, onDismiss = { showAddSheet = false })
    }
    if (showAuditSheet) {
        IntegrityAuditSheet(app = app, onDismiss = { showAuditSheet = false })
    }
}

private fun iconForKind(kind: StorageKind): Int = when (kind) {
    StorageKind.Telegram -> R.drawable.ic_cloud_done
    StorageKind.OwnCloud -> R.drawable.ic_folder
    StorageKind.S3 -> R.drawable.ic_cloud
    StorageKind.WebDAV -> R.drawable.ic_dns
    StorageKind.LelvoCloud -> R.drawable.ic_cloud_done
}

@Composable
private fun DestinationRow(
    icon: Int,
    iconTint: Color,
    iconBg: Color,
    title: String,
    subtitle: String,
    badgeText: String,
    badgeTint: Color,
    onClick: (() -> Unit)? = null,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .then(if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier)
            .padding(horizontal = 14.dp, vertical = 12.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            modifier = Modifier
                .size(32.dp)
                .clip(RoundedCornerShape(8.dp))
                .background(iconBg),
            contentAlignment = Alignment.Center,
        ) {
            Icon(painterResource(icon), contentDescription = null, tint = iconTint, modifier = Modifier.size(17.dp))
        }
        Column(modifier = Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
            Text(subtitle, style = MaterialTheme.typography.bodySmall.tabular(), color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Text(
            badgeText,
            style = MaterialTheme.typography.labelSmall,
            fontWeight = FontWeight.SemiBold,
            color = badgeTint,
            modifier = Modifier
                .background(badgeTint.copy(alpha = 0.14f), RoundedCornerShape(999.dp))
                .padding(horizontal = 8.dp, vertical = 3.dp),
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun AddSecondCopySheet(app: LelvoApp, onDismiss: () -> Unit) {
    val state by app.multiCopy.state.collectAsState()
    val palette = Lelvo.colors
    val scope = rememberCoroutineScope()
    val libraryIsEncrypted = app.library.isEncrypted
    val primaryKind = state.primary?.location?.kind ?: StorageKind.Telegram

    val availableTargets = remember(primaryKind, app.drive.isAvailable) {
        val all = buildList {
            if (app.drive.isAvailable) add(StorageKind.OwnCloud)
            if (PlusReleaseFlags.S3_STORAGE) add(StorageKind.S3)
            if (PlusReleaseFlags.WEBDAV_STORAGE) add(StorageKind.WebDAV)
        }
        MultiCopyPlan.candidateSecondaryKinds(primaryKind, all)
    }
    var selectedTarget by remember(availableTargets) { mutableStateOf(availableTargets.firstOrNull()) }
    var serverSetupKind by remember { mutableStateOf<StorageKind?>(null) }

    if (serverSetupKind == StorageKind.S3) {
        S3SetupSheet(
            app = app,
            onConnected = {
                serverSetupKind = null
                scope.launch {
                    if (app.multiCopy.connectCustomSecondCopy(StorageKind.S3, startMirroring = true)) {
                        onDismiss()
                    }
                }
            },
            onDismiss = { serverSetupKind = null },
        )
        return
    }
    if (serverSetupKind == StorageKind.WebDAV) {
        WebDAVSetupSheet(
            app = app,
            onConnected = {
                serverSetupKind = null
                scope.launch {
                    if (app.multiCopy.connectCustomSecondCopy(StorageKind.WebDAV, startMirroring = true)) {
                        onDismiss()
                    }
                }
            },
            onDismiss = { serverSetupKind = null },
        )
        return
    }

    val consentLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.StartIntentSenderForResult(),
    ) { result ->
        scope.launch {
            if (app.drive.handleConsentResult(result.data)) {
                if (app.multiCopy.finishConnectGoogleDriveSecondCopy(startMirroring = true)) {
                    onDismiss()
                }
            }
        }
    }

    val activeTarget = selectedTarget ?: availableTargets.firstOrNull()
    val canConnect = libraryIsEncrypted && activeTarget != null && !state.isConnecting

    fun targetTitle(kind: StorageKind): String = when (kind) {
        StorageKind.OwnCloud -> "Google Drive"
        StorageKind.S3 -> "Cloud Storage (S3)"
        StorageKind.WebDAV -> "Personal Server (WebDAV)"
        StorageKind.Telegram -> "Telegram"
        StorageKind.LelvoCloud -> "Lelvo Cloud"
    }

    fun targetSubtitle(kind: StorageKind): String = when (kind) {
        StorageKind.OwnCloud -> "Encrypted folder inside your Google Drive"
        StorageKind.S3 -> if (app.s3.isConfigured) "Connected · ${app.s3.state.value.savedConfig?.cleanBucket.orEmpty()}" else "Cloudflare R2, Backblaze B2, S3, or MinIO"
        StorageKind.WebDAV -> if (app.webdav.isConfigured) "Connected · ${app.webdav.state.value.savedConfig?.displayHost.orEmpty()}" else "Nextcloud, Synology NAS, or HTTPS server"
        else -> ""
    }

    ModalBottomSheet(
        onDismissRequest = { if (!state.isConnecting) onDismiss() },
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = MaterialTheme.colorScheme.surfaceContainerLow,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .padding(horizontal = 20.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    "Add Second Copy",
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier.weight(1f),
                )
                IconButton(onClick = onDismiss, enabled = !state.isConnecting) {
                    Icon(painterResource(R.drawable.ic_close), contentDescription = "Close")
                }
            }

            Surface(
                shape = RoundedCornerShape(16.dp),
                color = MaterialTheme.colorScheme.surface,
                border = BorderStroke(0.75.dp, palette.hairline),
            ) {
                Column {
                    availableTargets.forEachIndexed { index, kind ->
                        val isSelected = kind == activeTarget
                        if (index > 0) {
                            HorizontalDivider(modifier = Modifier.padding(start = 58.dp), thickness = 0.5.dp, color = palette.hairline)
                        }
                        DestinationRow(
                            icon = iconForKind(kind),
                            iconTint = palette.accent,
                            iconBg = palette.accentSoft,
                            title = targetTitle(kind),
                            subtitle = targetSubtitle(kind),
                            badgeText = if (isSelected) "Selected" else "",
                            badgeTint = if (isSelected) palette.accent else Color.Transparent,
                            onClick = { selectedTarget = kind },
                        )
                    }
                }
            }

            Text(
                "Encrypted files copy automatically using your same passphrase and recovery key. Free up space waits until both clouds confirm every file.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 4.dp),
            )

            if (!libraryIsEncrypted) {
                Surface(
                    shape = RoundedCornerShape(14.dp),
                    color = palette.orange.copy(alpha = 0.12f),
                    border = BorderStroke(0.75.dp, palette.orange.copy(alpha = 0.35f)),
                ) {
                    Row(
                        modifier = Modifier.padding(14.dp),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalAlignment = Alignment.Top,
                    ) {
                        Icon(
                            painterResource(R.drawable.ic_lock),
                            contentDescription = null,
                            tint = palette.orange,
                            modifier = Modifier.size(18.dp),
                        )
                        Text(
                            "Second-copy backups are always end-to-end encrypted. Switch to an encrypted library to add a second copy.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                    }
                }
            }

            state.errorMessage?.let {
                Text(it, style = MaterialTheme.typography.bodySmall, color = palette.red)
            }

            val buttonLabel = when (activeTarget) {
                StorageKind.OwnCloud -> if (state.isConnecting) "Connecting Google Drive…" else "Connect Google Drive & Start Copying"
                StorageKind.S3 -> if (app.s3.isConfigured) "Connect S3 & Start Copying" else "Set up Cloud Storage (S3)"
                StorageKind.WebDAV -> if (app.webdav.isConfigured) "Connect Server & Start Copying" else "Set up Personal Server"
                else -> "Connect"
            }

            Button(
                onClick = {
                    when (activeTarget) {
                        StorageKind.OwnCloud -> {
                            scope.launch {
                                when (val step = app.multiCopy.beginConnectGoogleDriveSecondCopy()) {
                                    DriveSignInStep.SignedIn -> onDismiss()
                                    is DriveSignInStep.NeedsConsent -> {
                                        consentLauncher.launch(IntentSenderRequest.Builder(step.intentSender).build())
                                    }
                                    null -> Unit
                                }
                            }
                        }
                        StorageKind.S3 -> {
                            if (app.s3.isConfigured) {
                                scope.launch {
                                    if (app.multiCopy.connectCustomSecondCopy(StorageKind.S3, startMirroring = true)) onDismiss()
                                }
                            } else {
                                serverSetupKind = StorageKind.S3
                            }
                        }
                        StorageKind.WebDAV -> {
                            if (app.webdav.isConfigured) {
                                scope.launch {
                                    if (app.multiCopy.connectCustomSecondCopy(StorageKind.WebDAV, startMirroring = true)) onDismiss()
                                }
                            } else {
                                serverSetupKind = StorageKind.WebDAV
                            }
                        }
                        else -> Unit
                    }
                },
                enabled = canConnect,
                shape = RoundedCornerShape(14.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 50.dp),
            ) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    if (state.isConnecting) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(16.dp),
                            strokeWidth = 2.dp,
                            color = MaterialTheme.colorScheme.onPrimary,
                        )
                    }
                    Text(buttonLabel, fontWeight = FontWeight.SemiBold)
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun IntegrityAuditSheet(app: LelvoApp, onDismiss: () -> Unit) {
    val state by app.multiCopy.state.collectAsState()
    val palette = Lelvo.colors
    val scope = rememberCoroutineScope()
    var confirmDisconnect by remember { mutableStateOf(false) }

    val reconnectLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.StartIntentSenderForResult(),
    ) { result ->
        scope.launch {
            if (app.drive.handleConsentResult(result.data)) {
                app.multiCopy.markSecondaryReconnected()
                app.multiCopy.runIntegrityAudit()
            }
        }
    }

    LaunchedEffect(Unit) {
        if (state.lastAuditReport == null && !state.isRepairing) {
            app.multiCopy.runIntegrityAudit()
        }
    }

    val report = state.lastAuditReport
    val needsReconnect = state.secondary?.state == CopyDestinationState.NEEDS_RECONNECT
    val quotaFull = state.secondary?.state == CopyDestinationState.QUOTA_FULL
    val hasPrimaryAction = needsReconnect || (report != null && report.repairActions.isNotEmpty())

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .padding(horizontal = 20.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    "Verify Copies",
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier.weight(1f),
                )
                IconButton(onClick = onDismiss) {
                    Icon(painterResource(R.drawable.ic_close), contentDescription = "Close")
                }
            }

            if (needsReconnect) {
                Surface(
                    shape = RoundedCornerShape(14.dp),
                    color = palette.surfaceContainer,
                    border = BorderStroke(0.75.dp, palette.orange),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        Text("Reconnect Google Drive", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                        Text(
                            "Sign in again so Lelvo can verify and copy files to your second cloud.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Button(
                            onClick = {
                                scope.launch {
                                    runCatching { app.drive.authorizeInteractive() }
                                        .onSuccess { step ->
                                            when (step) {
                                                DriveSignInStep.SignedIn -> {
                                                    app.multiCopy.markSecondaryReconnected()
                                                    app.multiCopy.runIntegrityAudit()
                                                }
                                                is DriveSignInStep.NeedsConsent -> {
                                                    reconnectLauncher.launch(IntentSenderRequest.Builder(step.intentSender).build())
                                                }
                                            }
                                        }
                                        .onFailure { err ->
                                            val msg = (err as? StorageError)?.userMessage
                                                ?: "Couldn't reconnect Google Drive. Try again."
                                            app.multiCopy.reportReconnectError(msg)
                                        }
                                }
                            },
                            shape = RoundedCornerShape(12.dp),
                            modifier = Modifier.fillMaxWidth().heightIn(min = 44.dp),
                        ) {
                            Text("Reconnect Google Drive")
                        }
                    }
                }
            } else if (quotaFull) {
                Surface(
                    shape = RoundedCornerShape(14.dp),
                    color = palette.surfaceContainer,
                    border = BorderStroke(0.75.dp, palette.red),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text("Google Drive is full", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                        Text(
                            "Free up space in Google Drive, then verify again to resume copying.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }

            if (report != null) {
                Surface(
                    shape = RoundedCornerShape(14.dp),
                    color = palette.surfaceContainer,
                    border = BorderStroke(0.75.dp, if (report.isHealthy) palette.hairline else palette.orange),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        val n = report.repairActions.size
                        Text(
                            if (report.isHealthy) "Both copies verified"
                            else "${"%,d".format(n)} ${if (n == 1) "item needs" else "items need"} copying",
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Text(
                            "${"%,d".format(report.healthyItemCount)} of ${"%,d".format(report.checkedItemCount)} items confirmed on both clouds.",
                            style = MaterialTheme.typography.bodySmall.tabular(),
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        val progress = state.mirrorProgress
                        if (state.isRepairing && progress != null && progress.second > 0) {
                            LinearProgressIndicator(
                                progress = { (progress.first.toFloat() / progress.second.toFloat()).coerceIn(0f, 1f) },
                                modifier = Modifier.fillMaxWidth(),
                            )
                            OutlinedButton(
                                onClick = { app.multiCopy.stopMirroring() },
                                shape = RoundedCornerShape(12.dp),
                                modifier = Modifier.fillMaxWidth().heightIn(min = 44.dp),
                            ) {
                                Text("Pause copying (${"%,d".format(progress.first)} / ${"%,d".format(progress.second)})")
                            }
                        } else if (report.repairActions.isNotEmpty() && !needsReconnect) {
                            Button(
                                onClick = { scope.launch { app.multiCopy.repairMissingParts() } },
                                enabled = !state.isRepairing,
                                shape = RoundedCornerShape(12.dp),
                                modifier = Modifier.fillMaxWidth().heightIn(min = 44.dp),
                            ) {
                                Text("Copy & repair ${"%,d".format(n)} ${if (n == 1) "item" else "items"}")
                            }
                        }
                    }
                }
            } else if (state.isAuditing) {
                Surface(
                    shape = RoundedCornerShape(14.dp),
                    color = palette.surfaceContainer,
                    border = BorderStroke(0.75.dp, palette.hairline),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Row(
                        modifier = Modifier.padding(14.dp),
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                        Text("Checking both copies…", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }

            if (hasPrimaryAction) {
                OutlinedButton(
                    onClick = { scope.launch { app.multiCopy.runIntegrityAudit() } },
                    enabled = !state.isAuditing && !state.isRepairing,
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth().heightIn(min = 44.dp),
                ) {
                    Text(if (state.isAuditing) "Checking copies…" else "Check again")
                }
            } else {
                Button(
                    onClick = { scope.launch { app.multiCopy.runIntegrityAudit() } },
                    enabled = !state.isAuditing && !state.isRepairing,
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth().heightIn(min = 44.dp),
                ) {
                    Text(if (state.isAuditing) "Checking copies…" else "Verify copies")
                }
            }

            state.statusMessage?.let {
                Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            state.errorMessage?.let {
                Text(it, style = MaterialTheme.typography.bodySmall, color = palette.red)
            }

            Text(
                "Repair copies encrypted files directly between your clouds, even if the original photo is no longer on this phone.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )

            OutlinedButton(
                onClick = { confirmDisconnect = true },
                shape = RoundedCornerShape(12.dp),
                modifier = Modifier.fillMaxWidth().heightIn(min = 44.dp),
            ) {
                Text("Disconnect second copy", color = palette.red)
            }
        }
    }

    if (confirmDisconnect) {
        AlertDialog(
            onDismissRequest = { confirmDisconnect = false },
            title = { Text("Disconnect second copy?") },
            text = { Text("Files already stored in both clouds stay untouched. New backups will only upload to your primary destination.") },
            confirmButton = {
                TextButton(onClick = {
                    confirmDisconnect = false
                    app.multiCopy.disconnectSecondary()
                    onDismiss()
                }) {
                    Text("Disconnect", color = palette.red)
                }
            },
            dismissButton = {
                TextButton(onClick = { confirmDisconnect = false }) { Text("Cancel") }
            },
        )
    }
}
