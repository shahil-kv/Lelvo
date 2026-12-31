package app.lelvo.android.onboarding

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.BottomSheetDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.lelvo.android.R
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.core.onboarding.ComparisonCell
import app.lelvo.core.onboarding.FeatureIcon
import app.lelvo.core.onboarding.FeatureTileCopy
import app.lelvo.core.onboarding.OnboardingCopy
import app.lelvo.core.onboarding.OnboardingFaq
import app.lelvo.core.onboarding.StorageKind

/** Material 3 sheet container and card colours that stay legible in both light and dark themes. */
@Composable
private fun sheetContainerColor(): Color = MaterialTheme.colorScheme.surfaceContainerLow

@Composable
private fun sheetCardColor(): Color = MaterialTheme.colorScheme.surfaceContainerHighest

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun IndependenceSheet(copy: OnboardingCopy, onDismiss: () -> Unit) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = sheetContainerColor(),
        dragHandle = { BottomSheetDefaults.DragHandle() },
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(horizontal = 24.dp)
                .padding(bottom = 28.dp),
        ) {
            SheetHeroBlock(
                icon = R.drawable.ic_lock,
                badgeColor = Lelvo.colors.accent,
                title = copy.independenceTitle,
                body = copy.independenceBody,
            )
            Spacer(Modifier.height(20.dp))
            SheetSectionTitle(copy.independenceSectionTitle)
            Surface(
                shape = RoundedCornerShape(16.dp),
                color = sheetCardColor(),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column {
                    copy.independenceProviders.forEachIndexed { index, provider ->
                        if (index > 0) {
                            HorizontalDivider(
                                color = MaterialTheme.colorScheme.outlineVariant,
                                thickness = 0.5.dp,
                            )
                        }
                        Row(
                            Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 14.dp, vertical = 12.dp),
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                            verticalAlignment = Alignment.Top,
                        ) {
                            Box(
                                Modifier
                                    .size(30.dp)
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(MaterialTheme.colorScheme.onSurfaceVariant),
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(
                                    painterResource(
                                        when (provider.kind) {
                                            StorageKind.Telegram -> R.drawable.ic_cloud_upload
                                            StorageKind.OwnCloud -> R.drawable.ic_cloud
                                            StorageKind.S3 -> R.drawable.ic_cloud
                                            StorageKind.WebDAV -> R.drawable.ic_cloud_done
                                            StorageKind.LelvoCloud -> R.drawable.ic_cloud_done
                                        },
                                    ),
                                    contentDescription = null,
                                    modifier = Modifier.size(17.dp),
                                    tint = MaterialTheme.colorScheme.surface,
                                )
                            }
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                Text(
                                    provider.name,
                                    style = MaterialTheme.typography.bodyLarge.copy(
                                        fontSize = 15.sp,
                                        fontWeight = FontWeight.SemiBold,
                                    ),
                                    color = MaterialTheme.colorScheme.onSurface,
                                )
                                Text(
                                    provider.detail,
                                    style = MaterialTheme.typography.bodySmall.copy(
                                        fontSize = 13.sp,
                                        lineHeight = 18.sp,
                                    ),
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun FullComparisonSheet(copy: OnboardingCopy, onDismiss: () -> Unit) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = sheetContainerColor(),
        dragHandle = { BottomSheetDefaults.DragHandle() },
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(horizontal = 24.dp)
                .padding(bottom = 28.dp),
        ) {
            Text(
                copy.fullCompareTitle,
                style = MaterialTheme.typography.headlineSmall.copy(fontWeight = FontWeight.Bold),
                color = MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.semantics { heading() },
            )
            Spacer(Modifier.height(12.dp))
            Row(
                Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Spacer(Modifier.weight(1f))
                Text(
                    copy.compareLelvoColumn,
                    style = MaterialTheme.typography.labelSmall.copy(fontSize = 12.sp, fontWeight = FontWeight.SemiBold),
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.width(52.dp),
                )
                Text(
                    copy.compareOthersColumn,
                    style = MaterialTheme.typography.labelSmall.copy(fontSize = 12.sp, fontWeight = FontWeight.SemiBold),
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.width(84.dp),
                )
            }
            copy.fullCompareGroups.forEach { group ->
                Spacer(Modifier.height(16.dp))
                SheetSectionTitle(group.title)
                Surface(
                    shape = RoundedCornerShape(16.dp),
                    color = sheetCardColor(),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Column {
                        group.rows.forEachIndexed { index, row ->
                            if (index > 0) {
                                HorizontalDivider(
                                    color = MaterialTheme.colorScheme.outlineVariant,
                                    thickness = 0.5.dp,
                                )
                            }
                            Row(
                                Modifier
                                    .fillMaxWidth()
                                    .padding(horizontal = 12.dp, vertical = 11.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Column(Modifier.weight(1f)) {
                                    Text(
                                        row.title,
                                        style = MaterialTheme.typography.bodyMedium.copy(fontSize = 15.sp),
                                        color = MaterialTheme.colorScheme.onSurface,
                                    )
                                    val detail = row.detail
                                    if (detail != null) {
                                        Text(
                                            detail,
                                            style = MaterialTheme.typography.bodySmall.copy(fontSize = 12.sp, lineHeight = 16.sp),
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                            modifier = Modifier.padding(top = 2.dp),
                                        )
                                    }
                                }
                                Box(Modifier.width(52.dp), contentAlignment = Alignment.Center) {
                                    if (row.lelvoSupported) {
                                        Icon(
                                            painterResource(R.drawable.ic_check),
                                            contentDescription = "Yes",
                                            modifier = Modifier.size(18.dp),
                                            tint = Lelvo.colors.accent,
                                        )
                                    } else {
                                        Text(
                                            "No",
                                            style = MaterialTheme.typography.bodySmall.copy(fontSize = 13.sp),
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        )
                                    }
                                }
                                Box(Modifier.width(84.dp), contentAlignment = Alignment.Center) {
                                    when (val others = row.others) {
                                        ComparisonCell.Check -> Icon(
                                            painterResource(R.drawable.ic_check),
                                            contentDescription = "Yes",
                                            modifier = Modifier.size(18.dp),
                                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                        )
                                        is ComparisonCell.Label -> Text(
                                            others.text,
                                            style = MaterialTheme.typography.bodySmall.copy(fontSize = 13.sp),
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                            textAlign = TextAlign.Center,
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun FeatureDetailSheet(
    tile: FeatureTileCopy,
    copy: OnboardingCopy,
    onSeeAll: () -> Unit,
    onDismiss: () -> Unit,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = sheetContainerColor(),
        dragHandle = { BottomSheetDefaults.DragHandle() },
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(horizontal = 24.dp)
                .padding(bottom = 28.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            SheetHeroBlock(
                icon = featureIconDrawable(tile.icon),
                badgeColor = featureIconColor(tile.icon),
                title = tile.detailTitle,
                body = tile.detailBody,
            )
            Spacer(Modifier.height(16.dp))
            AccentChevronLink(
                label = copy.featuresLinkLabel,
                onClick = onSeeAll,
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun EverythingSheet(copy: OnboardingCopy, onDismiss: () -> Unit) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = sheetContainerColor(),
        dragHandle = { BottomSheetDefaults.DragHandle() },
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(horizontal = 24.dp)
                .padding(bottom = 28.dp),
        ) {
            Text(
                copy.everythingTitle,
                style = MaterialTheme.typography.headlineSmall.copy(fontWeight = FontWeight.Bold),
                color = MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.semantics { heading() },
            )
            copy.everythingGroups.forEach { group ->
                Spacer(Modifier.height(16.dp))
                SheetSectionTitle(group.title)
                Surface(
                    shape = RoundedCornerShape(16.dp),
                    color = sheetCardColor(),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Column {
                        group.items.forEachIndexed { index, item ->
                            if (index > 0) {
                                HorizontalDivider(
                                    color = MaterialTheme.colorScheme.outlineVariant,
                                    thickness = 0.5.dp,
                                )
                            }
                            Row(
                                Modifier
                                    .fillMaxWidth()
                                    .padding(horizontal = 12.dp, vertical = 11.dp),
                                horizontalArrangement = Arrangement.spacedBy(12.dp),
                                verticalAlignment = Alignment.Top,
                            ) {
                                Box(
                                    Modifier
                                        .size(30.dp)
                                        .clip(RoundedCornerShape(8.dp))
                                        .background(featureIconColor(item.icon)),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Icon(
                                        painterResource(featureIconDrawable(item.icon)),
                                        contentDescription = null,
                                        modifier = Modifier.size(17.dp),
                                        tint = Color.White,
                                    )
                                }
                                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                    Text(
                                        item.title,
                                        style = MaterialTheme.typography.bodyMedium.copy(
                                            fontSize = 15.sp,
                                            fontWeight = FontWeight.Medium,
                                        ),
                                        color = MaterialTheme.colorScheme.onSurface,
                                    )
                                    Text(
                                        item.detail,
                                        style = MaterialTheme.typography.bodySmall.copy(
                                            fontSize = 13.sp,
                                            lineHeight = 18.sp,
                                        ),
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            }
                        }
                    }
                }
            }
            if (copy.everythingFootnote.isNotBlank()) {
                Spacer(Modifier.height(12.dp))
                Text(
                    copy.everythingFootnote,
                    style = MaterialTheme.typography.bodySmall.copy(fontSize = 12.sp),
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 4.dp),
                )
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun QuestionsSheet(copy: OnboardingCopy, onDismiss: () -> Unit) {
    var open by rememberSaveable { mutableIntStateOf(-1) }
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = sheetContainerColor(),
        dragHandle = { BottomSheetDefaults.DragHandle() },
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(horizontal = 24.dp)
                .padding(bottom = 28.dp),
        ) {
            Text(
                copy.privacyQuestionsTitle,
                style = MaterialTheme.typography.headlineSmall.copy(fontWeight = FontWeight.Bold),
                color = MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.semantics { heading() },
            )
            Spacer(Modifier.height(6.dp))
            Text(
                copy.privacyQuestionsSubtitle,
                style = MaterialTheme.typography.bodyMedium.copy(fontSize = 15.sp, lineHeight = 20.sp),
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Spacer(Modifier.height(16.dp))
            Surface(
                shape = RoundedCornerShape(16.dp),
                color = sheetCardColor(),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column {
                    copy.faqs.forEachIndexed { index, faq ->
                        if (index > 0) {
                            HorizontalDivider(
                                color = MaterialTheme.colorScheme.outlineVariant,
                                thickness = 0.5.dp,
                            )
                        }
                        ExpandableFaqRow(
                            faq = faq,
                            isOpen = open == index,
                            onToggle = { open = if (open == index) -1 else index },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun ExpandableFaqRow(faq: OnboardingFaq, isOpen: Boolean, onToggle: () -> Unit) {
    val chevronRotation by animateFloatAsState(if (isOpen) 180f else 0f, label = "faqChevron")
    Column(Modifier.fillMaxWidth()) {
        Row(
            Modifier
                .fillMaxWidth()
                .clickable(onClick = onToggle)
                .semantics(mergeDescendants = true) {
                    role = Role.Button
                    stateDescription = if (isOpen) "Expanded" else "Collapsed"
                }
                .padding(horizontal = 14.dp, vertical = 13.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                faq.question,
                style = MaterialTheme.typography.bodyMedium.copy(
                    fontSize = 15.sp,
                    fontWeight = FontWeight.Medium,
                    lineHeight = 20.sp,
                ),
                color = MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.weight(1f),
            )
            Spacer(Modifier.width(8.dp))
            Icon(
                painterResource(R.drawable.ic_expand_more),
                contentDescription = null,
                modifier = Modifier
                    .size(22.dp)
                    .graphicsLayer { rotationZ = chevronRotation },
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        AnimatedVisibility(
            visible = isOpen,
            enter = fadeIn() + expandVertically(),
            exit = fadeOut() + shrinkVertically(),
        ) {
            Text(
                faq.answer,
                style = MaterialTheme.typography.bodyMedium.copy(
                    fontSize = 14.sp,
                    lineHeight = 20.sp,
                ),
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier
                    .padding(horizontal = 14.dp)
                    .padding(bottom = 14.dp),
            )
        }
    }
}

@Composable
private fun SheetHeroBlock(
    icon: Int,
    badgeColor: Color,
    title: String,
    body: String,
) {
    Column(
        Modifier.fillMaxWidth(),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Box(
            Modifier
                .size(64.dp)
                .clip(RoundedCornerShape(16.dp))
                .background(badgeColor),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                painterResource(icon),
                contentDescription = null,
                modifier = Modifier.size(34.dp),
                tint = Color.White,
            )
        }
        Spacer(Modifier.height(14.dp))
        Text(
            title,
            style = MaterialTheme.typography.headlineSmall.copy(
                fontSize = 26.sp,
                lineHeight = 30.sp,
                fontWeight = FontWeight.Bold,
            ),
            color = MaterialTheme.colorScheme.onSurface,
            textAlign = TextAlign.Center,
            modifier = Modifier.semantics { heading() },
        )
        Spacer(Modifier.height(8.dp))
        Text(
            body,
            style = MaterialTheme.typography.bodyLarge.copy(
                fontSize = 16.sp,
                lineHeight = 22.sp,
            ),
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            textAlign = TextAlign.Center,
        )
    }
}

@Composable
private fun SheetSectionTitle(title: String) {
    Text(
        title,
        style = MaterialTheme.typography.labelLarge.copy(
            fontSize = 13.sp,
            fontWeight = FontWeight.SemiBold,
        ),
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier
            .padding(horizontal = 4.dp)
            .padding(bottom = 6.dp)
            .semantics { heading() },
    )
}

@Composable
internal fun AccentChevronLink(
    label: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Row(
        modifier
            .clip(RoundedCornerShape(8.dp))
            .clickable(onClick = onClick)
            .semantics(mergeDescendants = true) { role = Role.Button }
            .padding(vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            label,
            style = MaterialTheme.typography.bodyMedium.copy(
                fontSize = 15.sp,
                fontWeight = FontWeight.Medium,
            ),
            color = Lelvo.colors.accent,
        )
        Spacer(Modifier.width(2.dp))
        Icon(
            painterResource(R.drawable.ic_chevron_right),
            contentDescription = null,
            modifier = Modifier.size(18.dp),
            tint = Lelvo.colors.accent,
        )
    }
}

internal fun featureIconDrawable(icon: FeatureIcon): Int = when (icon) {
    FeatureIcon.CloudUpload -> R.drawable.ic_cloud_upload
    FeatureIcon.Storage -> R.drawable.ic_storage
    FeatureIcon.Duplicates -> R.drawable.ic_content_copy
    FeatureIcon.Restore -> R.drawable.ic_restore
    FeatureIcon.Play -> R.drawable.ic_play
    FeatureIcon.Search -> R.drawable.ic_search
    FeatureIcon.Memories -> R.drawable.ic_auto_awesome
    FeatureIcon.Map -> R.drawable.ic_map
    FeatureIcon.AutoBackup -> R.drawable.ic_backup
    FeatureIcon.SecondCopy -> R.drawable.ic_folder
    FeatureIcon.Trash -> R.drawable.ic_delete
    FeatureIcon.Albums -> R.drawable.ic_collections
    FeatureIcon.Lock -> R.drawable.ic_lock
    FeatureIcon.Key -> R.drawable.ic_key
    FeatureIcon.OpenSource -> R.drawable.ic_code
    FeatureIcon.Devices -> R.drawable.ic_phone
    FeatureIcon.Import -> R.drawable.ic_download
}

@Composable
internal fun featureIconColor(icon: FeatureIcon): Color = when (icon) {
    FeatureIcon.CloudUpload, FeatureIcon.Restore, FeatureIcon.AutoBackup, FeatureIcon.Devices, FeatureIcon.Import -> Color(0xFF0A84FF)
    FeatureIcon.Storage, FeatureIcon.Duplicates, FeatureIcon.Trash -> Color(0xFF30A46C)
    FeatureIcon.Play, FeatureIcon.Albums -> Color(0xFFFF375F)
    FeatureIcon.Search -> Color(0xFF5E5CE6)
    FeatureIcon.Memories -> Color(0xFFFF9F0A)
    FeatureIcon.Map -> Color(0xFF2C6E49)
    FeatureIcon.Lock, FeatureIcon.Key, FeatureIcon.OpenSource -> Lelvo.colors.accent
    FeatureIcon.SecondCopy -> Color(0xFF636366)
}
