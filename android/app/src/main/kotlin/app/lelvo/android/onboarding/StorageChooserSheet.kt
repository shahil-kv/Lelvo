package app.lelvo.android.onboarding

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withLink
import androidx.compose.ui.unit.dp
import app.lelvo.android.R
import app.lelvo.android.settings.AppLinks
import app.lelvo.android.settings.openLink
import app.lelvo.android.ui.PlusBadge
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.core.onboarding.OnboardingCopy
import app.lelvo.core.onboarding.StorageCardCopy
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.data.PlusReleaseFlags
import app.lelvo.data.PlusStore

/**
 * Shown at the top of the Photos timeline when no storage provider is connected yet.
 * Tapping the button opens [StorageChooserSheet].
 */
@Composable
fun TurnOnBackupCard(
    copy: OnboardingCopy,
    onTurnOn: () -> Unit,
    modifier: Modifier = Modifier,
    onDismiss: (() -> Unit)? = null,
) {
    Surface(
        shape = RoundedCornerShape(20.dp),
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        modifier = modifier.fillMaxWidth(),
    ) {
        Row(
            Modifier.padding(start = 16.dp, end = if (onDismiss != null) 8.dp else 16.dp, top = 14.dp, bottom = 14.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Box(
                Modifier
                    .size(40.dp)
                    .clip(CircleShape)
                    .background(Lelvo.colors.accentSoft),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    painterResource(R.drawable.ic_cloud_upload),
                    contentDescription = null,
                    modifier = Modifier.size(22.dp),
                    tint = Lelvo.colors.accent,
                )
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(copy.backupCardTitle, style = MaterialTheme.typography.titleSmall)
                Text(
                    copy.backupCardBody,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Button(onClick = onTurnOn) {
                Text(copy.backupCardButton)
            }
            if (onDismiss != null) {
                IconButton(onClick = onDismiss, modifier = Modifier.size(32.dp)) {
                    Icon(
                        painterResource(R.drawable.ic_close),
                        contentDescription = "Dismiss",
                        modifier = Modifier.size(18.dp),
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        }
    }
}

/**
 * Material 3 bottom sheet listing only the storage kinds enabled in this build, each with an `(i)` info dialog
 * explaining how it works and its honest trade-offs.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun StorageChooserSheet(
    copy: OnboardingCopy,
    driveAvailable: Boolean = false,
    isPlus: Boolean = false,
    onSelect: (StorageKind) -> Unit,
    onDismiss: () -> Unit,
    onSelectS3: (() -> Unit)? = null,
    onSelectOther: (() -> Unit)? = null,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    var infoKind by remember { mutableStateOf<StorageKind?>(null) }
    // Show Google Drive first (when available), then Telegram.
    val visibleCards = copy.storageCards
        .filter { it.kind == StorageKind.Telegram || (it.kind == StorageKind.OwnCloud && driveAvailable) }
        .sortedBy { if (it.kind == StorageKind.OwnCloud) 0 else 1 }
    var selectedKind by remember(visibleCards) { mutableStateOf(visibleCards.firstOrNull()?.kind) }
    val activeCard = visibleCards.firstOrNull { it.kind == selectedKind } ?: visibleCards.firstOrNull()
    val otherHandler = onSelectOther ?: onSelectS3
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = MaterialTheme.colorScheme.surfaceContainerLow,
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .padding(horizontal = 24.dp)
                .padding(bottom = 28.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Icon(
                painterResource(R.drawable.ic_lock),
                contentDescription = null,
                modifier = Modifier.size(36.dp),
                tint = Lelvo.colors.accent,
            )
            Text(
                copy.chooserTitle,
                style = MaterialTheme.typography.headlineSmall.copy(fontWeight = FontWeight.Bold),
                textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                modifier = Modifier.semantics { heading() },
            )
            Text(
                copy.chooserSubtitle,
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = androidx.compose.ui.text.style.TextAlign.Center,
            )
            Spacer(Modifier.height(6.dp))
            for (card in visibleCards) {
                StorageOptionRow(
                    card = card,
                    selected = card.kind == activeCard?.kind,
                    onClick = { selectedKind = card.kind },
                    onInfo = { infoKind = card.kind },
                )
            }
            if (PlusStore.OFFERED && (PlusReleaseFlags.S3_STORAGE || PlusReleaseFlags.WEBDAV_STORAGE) && otherHandler != null) {
                Surface(
                    shape = RoundedCornerShape(16.dp),
                    color = MaterialTheme.colorScheme.surface,
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(16.dp))
                        .clickable { otherHandler() },
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 14.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Box(
                            modifier = Modifier
                                .size(40.dp)
                                .clip(RoundedCornerShape(10.dp))
                                .background(Lelvo.colors.accentSoft),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                painterResource(R.drawable.ic_dns),
                                contentDescription = null,
                                tint = Lelvo.colors.accent,
                                modifier = Modifier.size(20.dp),
                            )
                        }
                        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Text("Other cloud or server", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                                if (!isPlus) PlusBadge()
                            }
                            Text(
                                "Cloudflare R2, Backblaze B2, S3, Nextcloud, or NAS",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                }
            }
            val hasDrive = visibleCards.any { it.kind == StorageKind.OwnCloud }
            if (activeCard != null) {
                Spacer(Modifier.height(6.dp))
                Button(
                    onClick = { onSelect(activeCard.kind) },
                    modifier = Modifier.fillMaxWidth().height(52.dp),
                    shape = RoundedCornerShape(14.dp),
                ) {
                    Text("Continue with ${activeCard.chooserTitle}", style = MaterialTheme.typography.titleSmall)
                }
                val context = LocalContext.current
                val accent = Lelvo.colors.accent
                val legalNotice = remember(accent) {
                    val linkStyle = TextLinkStyles(style = SpanStyle(color = accent, fontWeight = FontWeight.SemiBold))
                    buildAnnotatedString {
                        append("By continuing, you agree to the ")
                        withLink(LinkAnnotation.Clickable("terms", linkStyle) { openLink(context, AppLinks.TERMS) }) {
                            append("Terms\u00A0of\u00A0use")
                        }
                        append(" and ")
                        withLink(LinkAnnotation.Clickable("privacy", linkStyle) { openLink(context, AppLinks.PRIVACY) }) {
                            append("Privacy\u00A0policy")
                        }
                        append(".")
                    }
                }
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Text(
                        legalNotice,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                    )
                    Text(
                        if (hasDrive) "Not affiliated with or endorsed by Telegram or Google."
                        else "Not affiliated with or endorsed by Telegram.",
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.75f),
                        textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                    )
                }
            }
        }
    }
    infoKind?.let { kind ->
        StorageProviderInfoDialog(
            kind = kind,
            hasDrive = visibleCards.any { it.kind == StorageKind.OwnCloud },
            onDismiss = { infoKind = null },
        )
    }
}

@Composable
private fun StorageProviderInfoDialog(kind: StorageKind, hasDrive: Boolean, onDismiss: () -> Unit) {
    val isDrive = kind == StorageKind.OwnCloud
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(if (isDrive) "About Google Drive" else "About Telegram") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                if (isDrive) {
                    InfoPoint(R.drawable.ic_cloud, "Private Lelvo folder", "Files are encrypted on this phone and saved in a Lelvo folder in your Google Drive. Lelvo only sees files it created.")
                    InfoPoint(R.drawable.ic_warning, "Uses your Drive quota", "Backups count toward your Google Drive storage plan.")
                    InfoPoint(R.drawable.ic_key, "Keep your recovery key", "Without your passphrase or recovery key, an encrypted library cannot be opened.")
                    InfoPoint(R.drawable.ic_cloud_done, "Single-account reliance", "Storing photos in one cloud account still depends on that account. You can keep a local second copy in Backup settings.")
                } else {
                    InfoPoint(R.drawable.ic_lock, "Encrypted on this phone", "Photos and videos are encrypted before upload and stored in a private channel in your own Telegram account.")
                    InfoPoint(R.drawable.ic_warning, "Account and channel access", "If you delete the channel or lose access to your Telegram account, Lelvo cannot recover those files.")
                    InfoPoint(R.drawable.ic_key, "Keep your recovery key", "Without your passphrase or recovery key, an encrypted library cannot be opened.")
                    InfoPoint(R.drawable.ic_info_outline, "Telegram speed limits", "Free Telegram accounts have slower upload and download speeds and occasional rate limits.")
                    if (hasDrive) {
                        InfoPoint(R.drawable.ic_cloud_done, "Second copy available", "You can also back up to Google Drive, or keep a local second copy in Backup settings.")
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Done") } },
    )
}

@Composable
private fun InfoPoint(icon: Int, title: String, body: String) {
    Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.Top) {
        Icon(
            painterResource(icon),
            contentDescription = null,
            tint = Lelvo.colors.accent,
            modifier = Modifier.padding(top = 2.dp).size(18.dp),
        )
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, style = MaterialTheme.typography.titleSmall)
            Text(body, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
internal fun StorageOptionRow(
    card: StorageCardCopy,
    selected: Boolean? = null,
    onClick: (() -> Unit)? = null,
    onInfo: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val border = when (selected) {
        true -> androidx.compose.foundation.BorderStroke(1.5.dp, Lelvo.colors.accent)
        false -> androidx.compose.foundation.BorderStroke(0.75.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.6f))
        null -> null
    }
    Surface(
        shape = RoundedCornerShape(20.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = border,
        modifier = modifier.fillMaxWidth().clip(RoundedCornerShape(20.dp)),
    ) {
        Column(Modifier.fillMaxWidth()) {
            val topModifier = if (onClick != null) {
                Modifier
                    .fillMaxWidth()
                    .clickable(onClick = onClick)
                    .semantics(mergeDescendants = true) { role = Role.Button }
            } else {
                Modifier
                    .fillMaxWidth()
                    .semantics(mergeDescendants = true) {}
            }
            Row(
                topModifier.padding(horizontal = 16.dp, vertical = 16.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                Box(
                    Modifier
                        .size(44.dp)
                        .clip(RoundedCornerShape(14.dp))
                        .background(Lelvo.colors.accentSoft),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        painterResource(storageIcon(card.kind)),
                        contentDescription = null,
                        modifier = Modifier.size(22.dp),
                        tint = Lelvo.colors.accent,
                    )
                }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text(
                            if (onClick != null) card.chooserTitle else card.title,
                            style = MaterialTheme.typography.titleMedium,
                        )
                        Surface(
                            shape = CircleShape,
                            color = Lelvo.colors.fill,
                        ) {
                            Text(
                                card.badge,
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp),
                            )
                        }
                    }
                    Text(
                        card.detail,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                if (selected != null) {
                    Icon(
                        painterResource(R.drawable.ic_check_circle),
                        contentDescription = if (selected) "Selected" else null,
                        tint = if (selected) Lelvo.colors.accent else MaterialTheme.colorScheme.outlineVariant,
                        modifier = Modifier.size(22.dp),
                    )
                }
            }
            if (onInfo != null) {
                androidx.compose.material3.HorizontalDivider(
                    modifier = Modifier.padding(horizontal = 16.dp),
                    color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f),
                )
                Row(
                    Modifier
                        .fillMaxWidth()
                        .clickable(onClick = onInfo)
                        .padding(horizontal = 16.dp, vertical = 13.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Icon(
                        painterResource(R.drawable.ic_info_outline),
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.size(18.dp),
                    )
                    Text(
                        "How ${card.chooserTitle} works",
                        style = MaterialTheme.typography.labelLarge,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.weight(1f),
                    )
                    Icon(
                        painterResource(R.drawable.ic_chevron_right),
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.outlineVariant,
                        modifier = Modifier.size(18.dp),
                    )
                }
            }
        }
    }
}

internal fun storageIcon(kind: StorageKind): Int = when (kind) {
    StorageKind.Telegram -> R.drawable.ic_send
    StorageKind.OwnCloud -> R.drawable.ic_cloud
    StorageKind.S3 -> R.drawable.ic_cloud
    StorageKind.WebDAV -> R.drawable.ic_cloud_done
    StorageKind.LelvoCloud -> R.drawable.ic_cloud_done
}
