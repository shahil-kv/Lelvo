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
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.lelvo.android.R
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.core.onboarding.OnboardingCopy
import app.lelvo.core.onboarding.StorageCardCopy
import app.lelvo.core.onboarding.StorageKind

/**
 * Shown at the top of the Photos timeline when no storage provider is connected yet.
 * Tapping the button opens [StorageChooserSheet].
 */
@Composable
fun TurnOnBackupCard(
    copy: OnboardingCopy,
    onTurnOn: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Surface(
        shape = RoundedCornerShape(20.dp),
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        border = androidx.compose.foundation.BorderStroke(0.5.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.6f)),
        modifier = modifier.fillMaxWidth(),
    ) {
        Row(
            Modifier.padding(horizontal = 16.dp, vertical = 14.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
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
        }
    }
}

/**
 * Material 3 bottom sheet listing only the storage kinds enabled in this build.
 * Selecting one starts that provider's sign-in and library setup.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun StorageChooserSheet(
    copy: OnboardingCopy,
    driveAvailable: Boolean = false,
    onSelect: (StorageKind) -> Unit,
    onDismiss: () -> Unit,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val visibleCards = copy.storageCards.filter {
        it.kind == StorageKind.Telegram || (it.kind == StorageKind.OwnCloud && driveAvailable)
    }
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
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(
                copy.chooserTitle,
                style = MaterialTheme.typography.headlineSmall.copy(fontWeight = FontWeight.Bold),
                modifier = Modifier.semantics { heading() },
            )
            Text(
                copy.chooserSubtitle,
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Spacer(Modifier.height(4.dp))
            for (card in visibleCards) {
                StorageOptionRow(card = card, onClick = { onSelect(card.kind) })
            }
            if (visibleCards.any { it.kind == StorageKind.OwnCloud }) {
                Text(
                    copy.driveSetup.footnote,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

@Composable
internal fun StorageOptionRow(
    card: StorageCardCopy,
    onClick: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val rowModifier = if (onClick != null) {
        modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(20.dp))
            .clickable(onClick = onClick)
            .semantics(mergeDescendants = true) { role = Role.Button }
    } else {
        modifier
            .fillMaxWidth()
            .semantics(mergeDescendants = true) {}
    }
    Surface(
        shape = RoundedCornerShape(20.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        modifier = rowModifier,
    ) {
        Row(
            Modifier.padding(16.dp),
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
        }
    }
}

internal fun storageIcon(kind: StorageKind): Int = when (kind) {
    StorageKind.Telegram -> R.drawable.ic_send
    StorageKind.OwnCloud -> R.drawable.ic_cloud
    StorageKind.LelvoCloud -> R.drawable.ic_cloud_done
}
