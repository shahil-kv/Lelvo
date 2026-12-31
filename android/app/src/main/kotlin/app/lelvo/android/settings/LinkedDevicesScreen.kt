package app.lelvo.android.settings

import android.text.format.DateUtils
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.R
import app.lelvo.android.library.LinkDeviceQrDialog
import app.lelvo.android.library.confirmDeviceLock
import app.lelvo.android.onboarding.PrimaryCapsuleButton
import app.lelvo.android.shell.Messages
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.android.ui.theme.LelvoRadius
import app.lelvo.android.ui.theme.LelvoSectionCard
import app.lelvo.android.ui.theme.LelvoSpacing
import app.lelvo.core.crypto.RecoveryKey
import app.lelvo.core.format.DeviceLog
import app.lelvo.core.onboarding.StorageKind
import kotlinx.coroutines.launch

/**
 * WhatsApp-style per-library Linked Devices screen on Android: pair another phone or Mac via our Lelvo-themed QR,
 * inspect all devices active on this library, and soft-sign-out remote devices (zero-server, E2E encrypted).
 */
@Composable
internal fun LinkedDevicesScreen(app: LelvoApp, onBack: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val library = app.library
    val service = app.linkedDevices
    val devices by service.devices.collectAsState()
    val refreshing by service.refreshing.collectAsState()

    var linkQrPayload by remember { mutableStateOf<String?>(null) }
    var showLinkUnavailable by remember { mutableStateOf(false) }
    var pendingRemoval by remember { mutableStateOf<DeviceLog.Device?>(null) }
    var removingId by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(Unit) {
        service.reloadForCurrentLibrary()
        service.refresh { app.scanner.scan(full = false) }
    }

    val shortId = library.location?.shortId
    val libraryLabel = if (!shortId.isNullOrEmpty()) "${library.currentTitle} · #$shortId" else library.currentTitle
    val refreshNote = if (library.location?.kind == StorageKind.Telegram) {
        "Each device checks in at most once a week in your Telegram library so your channel stays quiet. Names are end-to-end encrypted."
    } else {
        "Each device checks in at most once a day inside this library. Device names are end-to-end encrypted."
    }

    SettingsPage("Linked devices", onBack) {
        LelvoSectionCard(Modifier.padding(horizontal = LelvoSpacing.md, vertical = LelvoSpacing.sm)) {
            Column(
                Modifier.fillMaxWidth().padding(LelvoSpacing.md),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Icon(
                    painterResource(R.drawable.ic_qr_code),
                    null,
                    Modifier.size(34.dp),
                    tint = Lelvo.colors.accent,
                )
                Text(
                    libraryLabel,
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Text(
                    "Use this library on other devices",
                    style = MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.SemiBold),
                    textAlign = TextAlign.Center,
                )
                Text(
                    "Show a QR code to unlock this library on your iPhone, Mac, or Android phone in one second.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    textAlign = TextAlign.Center,
                )
                PrimaryCapsuleButton("Link a device") {
                    scope.launch {
                        val canShow = library.canShowPairingQr()
                        if (!canShow) {
                            showLinkUnavailable = true
                            return@launch
                        }
                        val ok = confirmDeviceLock(context, "Link another device", "Confirm it's you to show your linking QR")
                        if (!ok) return@launch
                        val payload = library.pairingQrPayload()
                        if (payload != null) linkQrPayload = payload else showLinkUnavailable = true
                    }
                }
            }
        }

        Row(
            Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                "Devices (${devices.size})",
                style = MaterialTheme.typography.labelLarge,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            if (refreshing) {
                CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 2.dp)
            }
        }

        LelvoSectionCard(Modifier.padding(horizontal = LelvoSpacing.md)) {
            Column(Modifier.fillMaxWidth()) {
                devices.forEach { device ->
                    val isCurrent = device.id == service.currentDeviceId
                    val isRemoving = removingId == device.id
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .clickable(enabled = !isCurrent && !isRemoving) { pendingRemoval = device }
                            .padding(horizontal = 16.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Box(
                            Modifier
                                .size(36.dp)
                                .clip(RoundedCornerShape(LelvoRadius.sm))
                                .background(
                                    if (isCurrent) Lelvo.colors.green.copy(alpha = 0.14f)
                                    else MaterialTheme.colorScheme.surfaceContainerHigh,
                                ),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                painterResource(R.drawable.ic_devices),
                                null,
                                Modifier.size(18.dp),
                                tint = if (isCurrent) Lelvo.colors.green else MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(
                                device.name,
                                style = MaterialTheme.typography.bodyLarge.copy(
                                    fontWeight = if (isCurrent) FontWeight.SemiBold else FontWeight.Normal,
                                ),
                            )
                            Text(
                                if (isCurrent) {
                                    "This device · Active now"
                                } else {
                                    "Last active ${relativeTime(device.lastActiveEpochSec)}"
                                },
                                style = MaterialTheme.typography.bodySmall,
                                color = if (isCurrent) Lelvo.colors.green else MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        if (isRemoving) {
                            CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                        } else if (!isCurrent) {
                            TextButton(onClick = { pendingRemoval = device }) {
                                Text("Sign out", color = MaterialTheme.colorScheme.error)
                            }
                        }
                    }
                }
            }
        }

        Text(
            refreshNote,
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(horizontal = 20.dp, vertical = 10.dp),
        )
    }

    linkQrPayload?.let { payload ->
        LinkDeviceQrDialog(
            payload = payload,
            libraryTitle = library.currentTitle,
            shortId = shortId,
            providerName = library.words.name,
            onDismiss = { linkQrPayload = null },
        )
    }

    if (showLinkUnavailable) {
        AlertDialog(
            onDismissRequest = { showLinkUnavailable = false },
            title = { Text("Unlock required") },
            text = {
                Text("Unlock this library on this phone first to show a linking QR code.")
            },
            confirmButton = { TextButton(onClick = { showLinkUnavailable = false }) { Text("OK") } },
        )
    }

    pendingRemoval?.let { target ->
        AlertDialog(
            onDismissRequest = { pendingRemoval = null },
            title = { Text("Sign out “${target.name}”?") },
            text = {
                Text("That device will lock itself the next time it syncs this library. If it was lost or stolen, also remove it in your ${library.words.name} account security settings.")
            },
            confirmButton = {
                TextButton(onClick = {
                    pendingRemoval = null
                    removingId = target.id
                    scope.launch {
                        try {
                            service.removeDevice(target)
                            Messages.show(Messages.Style.Success, "Signed out ${target.name}")
                        } catch (e: Exception) {
                            Messages.show(Messages.Style.Failure, "Couldn't sign out device", e.message ?: "Try again.")
                        } finally {
                            removingId = null
                        }
                    }
                }) { Text("Sign out device", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = {
                TextButton(onClick = { pendingRemoval = null }) { Text("Cancel") }
            },
        )
    }
}

private fun relativeTime(epochSec: Long): String {
    val nowMs = System.currentTimeMillis()
    val targetMs = epochSec * 1000L
    if (nowMs - targetMs < 120_000L) return "just now"
    return DateUtils.getRelativeTimeSpanString(targetMs, nowMs, DateUtils.MINUTE_IN_MILLIS).toString()
}
