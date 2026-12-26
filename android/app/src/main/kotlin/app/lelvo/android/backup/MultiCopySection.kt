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
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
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
import app.lelvo.android.ui.PlusBadge
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.core.backup.CopyDestinationState
import app.lelvo.core.backup.MultiCopyPlan
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.data.PlusFeature
import app.lelvo.data.storage.DriveSignInStep
import kotlinx.coroutines.launch
import java.text.DateFormat
import java.util.Date

/**
 * Step 1: Destinations & 3-2-1 Multi-Copy section embedded inside `BackupScreen`.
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
                val primary = state.primary
                if (primary != null) {
                    DestinationRow(
                        icon = if (primary.location.kind == StorageKind.Telegram) R.drawable.ic_cloud_done else R.drawable.ic_folder,
                        iconTint = palette.accent,
                        iconBg = palette.accentSoft,
                        title = primary.displayName,
                        subtitle = "Primary · ${"%,d".format(backedUpCount)} backed up",
                        badgeText = "Active",
                        badgeTint = palette.green,
                    )
                    HorizontalDivider(modifier = Modifier.padding(start = 58.dp), thickness = 0.5.dp, color = palette.hairline)
                }

                val secondary = state.secondary
                if (secondary != null) {
                    val effective = MultiCopyPlan.effectiveState(secondary, isPlus)
                    val confirmed = minOf(state.confirmedSecondaryIds.size, backedUpCount)
                    val remaining = (backedUpCount - confirmed).coerceAtLeast(0)
                    val (badgeLabel, badgeTint) = when (effective) {
                        CopyDestinationState.PAUSED_BY_EXPIRATION -> "Paused" to palette.secondary
                        CopyDestinationState.NEEDS_RECONNECT -> "Reconnect" to palette.orange
                        CopyDestinationState.QUOTA_FULL -> "Full" to palette.red
                        CopyDestinationState.RATE_LIMITED -> "Slowing" to palette.orange
                        CopyDestinationState.ACTIVE, CopyDestinationState.SYNCING -> {
                            if (remaining == 0) "Synced" to palette.green
                            else "${"%,d".format(remaining)} left" to palette.orange
                        }
                    }

                    DestinationRow(
                        icon = if (secondary.location.kind == StorageKind.OwnCloud) R.drawable.ic_folder else R.drawable.ic_cloud_done,
                        iconTint = if (effective == CopyDestinationState.PAUSED_BY_EXPIRATION) palette.secondary else palette.accent,
                        iconBg = if (effective == CopyDestinationState.PAUSED_BY_EXPIRATION) palette.fill else palette.accentSoft,
                        title = secondary.displayName,
                        subtitle = "Second copy · ${"%,d".format(confirmed)} / ${"%,d".format(backedUpCount)}",
                        badgeText = badgeLabel,
                        badgeTint = badgeTint,
                    )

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
                    val needsRepair = report != null && report.repairActions.isNotEmpty()
                    val auditSubtitle = when {
                        report != null && report.isHealthy -> "Verified · 0 missing parts"
                        report != null -> "${"%,d".format(report.repairActions.size)} items need repair"
                        state.lastCheckedAtMs != null ->
                            "Last checked ${DateFormat.getDateTimeInstance(DateFormat.SHORT, DateFormat.SHORT).format(Date(state.lastCheckedAtMs!!))}"
                        else -> "Verify both copies and repair missing parts"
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
                                .background((if (needsRepair) palette.orange else palette.green).copy(alpha = 0.14f)),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                painterResource(if (needsRepair) R.drawable.ic_warning else R.drawable.ic_check),
                                contentDescription = null,
                                tint = if (needsRepair) palette.orange else palette.green,
                                modifier = Modifier.size(17.dp),
                            )
                        }
                        Column(modifier = Modifier.weight(1f)) {
                            Text("Integrity check", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                            Text(auditSubtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        if (state.isAuditing || state.isRepairing) {
                            CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                        }
                    }
                } else {
                    val primaryKind = state.primary?.location?.kind ?: StorageKind.Telegram
                    val sub = if (primaryKind == StorageKind.Telegram) {
                        "Mirror to Google Drive for 3-2-1 safety"
                    } else {
                        "Mirror to Telegram for 3-2-1 safety"
                    }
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
                                PlusBadge()
                            }
                            Text(sub, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
        }

        Text(
            if (state.secondary != null && isPlus) {
                "Free Up Space waits until both destinations verify every part."
            } else {
                "Your first library on Telegram or Google Drive stays free."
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

@Composable
private fun DestinationRow(
    icon: Int,
    iconTint: Color,
    iconBg: Color,
    title: String,
    subtitle: String,
    badgeText: String,
    badgeTint: Color,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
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
            Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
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
    val primaryIsTelegram = state.primary?.location?.kind == StorageKind.Telegram

    val consentLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.StartIntentSenderForResult(),
    ) { result ->
        scope.launch {
            if (app.drive.handleConsentResult(result.data)) {
                if (app.multiCopy.finishConnectGoogleDriveSecondCopy()) {
                    onDismiss()
                }
            }
        }
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp)
                .padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Text("Add Second Copy", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)

            if (primaryIsTelegram) {
                Surface(
                    shape = RoundedCornerShape(14.dp),
                    color = palette.surfaceContainer,
                    border = BorderStroke(0.75.dp, palette.hairline),
                ) {
                    DestinationRow(
                        icon = R.drawable.ic_folder,
                        iconTint = palette.accent,
                        iconBg = palette.accentSoft,
                        title = "Google Drive",
                        subtitle = "Uses drive.file — Lelvo only sees its own encrypted folder.",
                        badgeText = if (app.drive.isAvailable) "Ready" else "Unavailable",
                        badgeTint = if (app.drive.isAvailable) palette.green else palette.secondary,
                    )
                }
            } else {
                Surface(
                    shape = RoundedCornerShape(14.dp),
                    color = palette.surfaceContainer,
                    border = BorderStroke(0.75.dp, palette.hairline),
                ) {
                    Text(
                        "Second-copy mirroring to Google Drive is available when your primary library is on Telegram.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(14.dp),
                    )
                }
            }

            Surface(
                shape = RoundedCornerShape(14.dp),
                color = palette.surfaceContainer,
                border = BorderStroke(0.75.dp, palette.hairline),
            ) {
                Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text("How 2-copy protection works", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                    Text("• Same encryption key: one recovery key unlocks either cloud.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Text("• Protected means both confirmed: Free Up Space waits for both.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Text("• Independent recovery: if one account is lost, restore from the other.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }

            state.errorMessage?.let {
                Text(it, style = MaterialTheme.typography.bodySmall, color = palette.red)
            }

            if (primaryIsTelegram) {
                Button(
                    onClick = {
                        scope.launch {
                            when (val step = app.multiCopy.beginConnectGoogleDriveSecondCopy()) {
                                DriveSignInStep.SignedIn -> onDismiss()
                                is DriveSignInStep.NeedsConsent -> {
                                    consentLauncher.launch(IntentSenderRequest.Builder(step.intentSender).build())
                                }
                                null -> Unit
                            }
                        }
                    },
                    enabled = !state.isConnecting && app.drive.isAvailable,
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(48.dp),
                ) {
                    Text(if (state.isConnecting) "Connecting Google Drive…" else "Connect Google Drive & Start Mirroring")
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
        if (state.lastAuditReport == null) {
            app.multiCopy.runIntegrityAudit()
        }
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp)
                .padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Text("Integrity Check", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)

            if (state.secondary?.state == CopyDestinationState.NEEDS_RECONNECT) {
                Button(
                    onClick = {
                        scope.launch {
                            when (val step = app.drive.authorizeInteractive()) {
                                DriveSignInStep.SignedIn -> {
                                    app.multiCopy.markSecondaryReconnected()
                                    app.multiCopy.runIntegrityAudit()
                                }
                                is DriveSignInStep.NeedsConsent -> {
                                    reconnectLauncher.launch(IntentSenderRequest.Builder(step.intentSender).build())
                                }
                            }
                        }
                    },
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text("Reconnect Google Drive")
                }
            }

            val report = state.lastAuditReport
            if (report != null) {
                Surface(
                    shape = RoundedCornerShape(14.dp),
                    color = palette.surfaceContainer,
                    border = BorderStroke(0.75.dp, if (report.isHealthy) palette.hairline else palette.orange),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        Text(
                            if (report.isHealthy) "Both copies verified" else "${"%,d".format(report.repairActions.size)} items need repair",
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Text(
                            "${"%,d".format(report.healthyItemCount)} of ${"%,d".format(report.checkedItemCount)} items confirmed on both clouds.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        val progress = state.mirrorProgress
                        if (state.isRepairing && progress != null) {
                            OutlinedButton(
                                onClick = { app.multiCopy.stopMirroring() },
                                shape = RoundedCornerShape(12.dp),
                                modifier = Modifier.fillMaxWidth(),
                            ) {
                                Text("Pause mirroring (${progress.first} / ${progress.second})")
                            }
                        } else if (report.repairActions.isNotEmpty()) {
                            Button(
                                onClick = { scope.launch { app.multiCopy.repairMissingParts() } },
                                enabled = !state.isRepairing,
                                shape = RoundedCornerShape(12.dp),
                                modifier = Modifier.fillMaxWidth(),
                            ) {
                                Text("Repair ${"%,d".format(report.repairActions.size)} items from healthy copy")
                            }
                        }
                    }
                }
            }

            Button(
                onClick = { scope.launch { app.multiCopy.runIntegrityAudit() } },
                enabled = !state.isAuditing && !state.isRepairing,
                shape = RoundedCornerShape(12.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text(if (state.isAuditing) "Checking copies…" else "Run integrity check")
            }

            state.statusMessage?.let {
                Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            state.errorMessage?.let {
                Text(it, style = MaterialTheme.typography.bodySmall, color = palette.red)
            }

            Text(
                "Repair copies encrypted chunks directly between your clouds — it works even if the original photo is no longer on this phone.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )

            OutlinedButton(
                onClick = { confirmDisconnect = true },
                shape = RoundedCornerShape(12.dp),
                modifier = Modifier.fillMaxWidth(),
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
