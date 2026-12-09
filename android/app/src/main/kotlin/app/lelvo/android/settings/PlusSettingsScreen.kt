package app.lelvo.android.settings

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.lelvo.android.BuildConfig
import app.lelvo.android.LelvoApp
import app.lelvo.android.R
import app.lelvo.android.ui.PlusBadge
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.data.PlusFeature
import app.lelvo.data.PlusOffer
import app.lelvo.data.PlusStore

/** Full-screen Lelvo Plus screen opened from Settings. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PlusSettingsScreen(app: LelvoApp, onBack: () -> Unit) {
    val isPlus by app.plus.isPlus.collectAsState()
    var selectedPlanId by remember { mutableStateOf(PlusStore.YEARLY_ID) }

    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text("Lelvo Plus")
                        PlusBadge()
                    }
                },
                navigationIcon = {
                    IconButton(onClick = onBack) { Icon(painterResource(R.drawable.ic_arrow_back), "Back") }
                },
            )
        },
        bottomBar = {
            if (!isPlus) {
                StickyPlusCtaBar(app = app, selectedPlanId = selectedPlanId)
            }
        },
    ) { pad ->
        PlusPaywallBody(
            app = app,
            contextFeature = null,
            selectedPlanId = selectedPlanId,
            onSelectPlan = { selectedPlanId = it },
            onUnlocked = {},
            includeInlineCta = false,
            modifier = Modifier
                .fillMaxSize()
                .padding(pad)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 14.dp),
        )
    }
}

/** Calm contextual bottom sheet shown when a Plus action is tapped without an entitlement. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PlusPaywallSheet(
    app: LelvoApp,
    feature: PlusFeature? = null,
    onDismiss: () -> Unit,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    var selectedPlanId by remember { mutableStateOf(PlusStore.YEARLY_ID) }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = MaterialTheme.colorScheme.surface,
    ) {
        PlusPaywallBody(
            app = app,
            contextFeature = feature,
            selectedPlanId = selectedPlanId,
            onSelectPlan = { selectedPlanId = it },
            onUnlocked = onDismiss,
            includeInlineCta = true,
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp)
                .padding(bottom = 24.dp),
        )
    }
}

@Composable
private fun PlusPaywallBody(
    app: LelvoApp,
    contextFeature: PlusFeature?,
    selectedPlanId: String,
    onSelectPlan: (String) -> Unit,
    onUnlocked: () -> Unit,
    includeInlineCta: Boolean,
    modifier: Modifier = Modifier,
) {
    val isPlus by app.plus.isPlus.collectAsState()
    val offers by app.plus.offers.collectAsState()
    val busy by app.plus.busy.collectAsState()
    val error by app.plus.errorMessage.collectAsState()
    val status by app.plus.statusMessage.collectAsState()
    val context = LocalContext.current
    val palette = Lelvo.colors

    LaunchedEffect(Unit) {
        app.plus.clearMessages()
        app.plus.startConnection()
    }

    LaunchedEffect(isPlus) {
        if (isPlus && contextFeature != null) onUnlocked()
    }

    Column(
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        // Eyebrow + bold headline
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            if (contextFeature != null) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(7.dp),
                ) {
                    Text(
                        "Lelvo Plus",
                        style = MaterialTheme.typography.titleSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    PlusBadge()
                }
            }
            Text(
                contextFeature?.headline ?: "Own your photos,\nkeep every extra tool.",
                style = MaterialTheme.typography.headlineSmall,
                fontWeight = FontWeight.Bold,
            )
            if (contextFeature != null) {
                Text(
                    contextFeature.subtitle,
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }

        if (isPlus) {
            val plan = app.plus.activePlanLabel()
            Surface(
                shape = RoundedCornerShape(16.dp),
                color = palette.surfaceContainer,
                border = BorderStroke(0.75.dp, palette.hairline),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Row(
                    modifier = Modifier.padding(14.dp),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(
                        painterResource(R.drawable.ic_check_circle),
                        contentDescription = null,
                        tint = palette.green,
                        modifier = Modifier.size(24.dp),
                    )
                    Column {
                        Text(
                            if (plan != null) "Lelvo Plus is active · $plan" else "Lelvo Plus is active",
                            style = MaterialTheme.typography.titleSmall,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Text(
                            "Every Plus tool is unlocked on this phone.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
        } else {
            // Dynamic value pill (updates live with selected plan)
            val pillText = when (selectedPlanId) {
                PlusStore.YEARLY_ID -> "Price of one good meal a year · funds dev & store fees"
                PlusStore.MONTHLY_ID -> "Independent & ad-free · cancel anytime"
                else -> "Pay once, own Plus forever · backs the roadmap"
            }
            Box(
                modifier = Modifier.fillMaxWidth(),
                contentAlignment = Alignment.Center,
            ) {
                Surface(
                    shape = RoundedCornerShape(999.dp),
                    color = palette.surfaceContainer,
                    border = BorderStroke(0.75.dp, palette.hairline),
                ) {
                    Text(
                        pillText,
                        style = MaterialTheme.typography.labelMedium,
                        fontWeight = FontWeight.SemiBold,
                        textAlign = TextAlign.Center,
                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp),
                    )
                }
            }

            // 2-column Yearly & Monthly cards + full-width Founding Lifetime card
            val yearly = offers.firstOrNull { it.productId == PlusStore.YEARLY_ID }
            val monthly = offers.firstOrNull { it.productId == PlusStore.MONTHLY_ID }
            val lifetime = offers.firstOrNull { it.productId == PlusStore.LIFETIME_ID }

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(IntrinsicSize.Max)
                    .padding(top = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                GridPlanCard(
                    name = "Yearly",
                    subtitle = "Best value · billed yearly",
                    price = yearly?.formattedPrice ?: if (BuildConfig.DEBUG) "$19.99" else "…",
                    unit = "/year",
                    floatingBadge = "SAVE 44%",
                    selected = selectedPlanId == PlusStore.YEARLY_ID,
                    onClick = { onSelectPlan(PlusStore.YEARLY_ID) },
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxHeight(),
                )
                GridPlanCard(
                    name = "Monthly",
                    subtitle = "Flexible, cancel anytime",
                    price = monthly?.formattedPrice ?: if (BuildConfig.DEBUG) "$2.99" else "…",
                    unit = "/mo",
                    floatingBadge = null,
                    selected = selectedPlanId == PlusStore.MONTHLY_ID,
                    onClick = { onSelectPlan(PlusStore.MONTHLY_ID) },
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxHeight(),
                )
            }

            LifetimePlanCard(
                price = lifetime?.formattedPrice ?: if (BuildConfig.DEBUG) "$49" else "…",
                selected = selectedPlanId == PlusStore.LIFETIME_ID,
                onClick = { onSelectPlan(PlusStore.LIFETIME_ID) },
            )

            // Restore & Redeem inline
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.Center,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                TextButton(onClick = { app.plus.restore() }, enabled = !busy) {
                    Text("Restore Purchase", fontWeight = FontWeight.SemiBold)
                }
                Text("·", color = MaterialTheme.colorScheme.onSurfaceVariant)
                TextButton(
                    onClick = {
                        runCatching {
                            context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(PlusStore.REDEEM_CODE_URL)))
                        }
                    },
                    enabled = !busy,
                ) {
                    Text("Redeem Code", fontWeight = FontWeight.SemiBold)
                }
            }
        }

        if (error != null) {
            StatusBanner(error!!, palette.red)
        } else if (status != null) {
            StatusBanner(status!!, palette.green)
        }

        // What's in Lelvo Plus checklist
        Text(
            "What’s in Lelvo Plus",
            style = MaterialTheme.typography.titleSmall,
            fontWeight = FontWeight.Bold,
        )
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            FeatureCheckRow("Multi-Copy Backup", "Keep verified copies on two clouds with 1-tap repair", highlighted = contextFeature == PlusFeature.MultiCopy)
            FeatureCheckRow("Multiple Libraries", "Separate Personal, Work and Family libraries cleanly", highlighted = contextFeature == PlusFeature.MultipleLibraries)
            FeatureCheckRow("Locked Folder", "Hide private photos behind your phone lock, synced encrypted", highlighted = contextFeature == PlusFeature.LockedFolder)
            FeatureCheckRow("Smart Search", "Find receipts, text and scenes privately on this device", highlighted = contextFeature == PlusFeature.SmartSearch)
            FeatureCheckRow("Smart Cleanup", "Similar bursts, screenshots, large videos and blurry shots", highlighted = contextFeature == PlusFeature.SmartCleanup)
            FeatureCheckRow("Memories Themes & Folder Backup", "Theme stories plus a decrypted second copy on your drive", highlighted = contextFeature == PlusFeature.MemoriesThemes || contextFeature == PlusFeature.FolderBackup)
        }

        // Transparent indie card
        Surface(
            shape = RoundedCornerShape(16.dp),
            color = palette.surfaceContainer,
            border = BorderStroke(0.75.dp, palette.hairline),
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column(
                modifier = Modifier.padding(14.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text("Why Lelvo Plus exists", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
                Text(
                    "Built independently with no ads, no tracking, and no cloud markups. Plus covers Apple & Google developer fees, test devices, and the time to keep core backup, restore, and encryption free.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }

        if (includeInlineCta && !isPlus) {
            StickyPlusCtaBar(app = app, selectedPlanId = selectedPlanId, showTopDivider = false)
        }

        if (BuildConfig.DEBUG) {
            Surface(
                shape = RoundedCornerShape(12.dp),
                color = palette.surfaceContainer,
                border = BorderStroke(0.75.dp, palette.hairline),
                modifier = Modifier.fillMaxWidth(),
            ) {
                ToggleRow(
                    "Debug: unlock Plus",
                    "Local testing toggle (removed in Release builds).",
                    app.plus.debugUnlocked,
                    icon = R.drawable.ic_lock,
                ) { enabled ->
                    app.plus.debugUnlocked = enabled
                    if (enabled) onUnlocked()
                }
            }
        }
    }
}

@Composable
private fun StickyPlusCtaBar(
    app: LelvoApp,
    selectedPlanId: String,
    showTopDivider: Boolean = true,
) {
    val offers by app.plus.offers.collectAsState()
    val busy by app.plus.busy.collectAsState()
    val context = LocalContext.current
    val activity = context.findActivity()
    val yearly = offers.firstOrNull { it.productId == PlusStore.YEARLY_ID }
    val monthly = offers.firstOrNull { it.productId == PlusStore.MONTHLY_ID }
    val lifetime = offers.firstOrNull { it.productId == PlusStore.LIFETIME_ID }
    val selectedOffer: PlusOffer? = when (selectedPlanId) {
        PlusStore.YEARLY_ID -> yearly ?: offers.firstOrNull()
        PlusStore.MONTHLY_ID -> monthly ?: offers.firstOrNull()
        PlusStore.LIFETIME_ID -> lifetime ?: offers.firstOrNull()
        else -> yearly ?: offers.firstOrNull()
    }

    val ctaMain = when {
        selectedOffer == null -> "Loading Google Play prices…"
        selectedPlanId == PlusStore.YEARLY_ID && yearly?.hasFreeTrial != false -> "Start 7-Day Free Trial"
        selectedPlanId == PlusStore.YEARLY_ID -> "Continue with Yearly"
        selectedPlanId == PlusStore.MONTHLY_ID -> "Continue with Monthly"
        else -> "Unlock Founding Lifetime"
    }
    val ctaSub = when (selectedPlanId) {
        PlusStore.YEARLY_ID -> "then ${yearly?.formattedPrice ?: "$19.99"} per year"
        PlusStore.MONTHLY_ID -> "${monthly?.formattedPrice ?: "$2.99"} per month · cancel anytime"
        else -> "${lifetime?.formattedPrice ?: "$49"} one-time · no subscription"
    }
    val ctaNote = when (selectedPlanId) {
        PlusStore.YEARLY_ID -> "✓ No payment today · Photos stay yours even if Plus ends"
        PlusStore.MONTHLY_ID -> "✓ Cancel anytime in Google Play · Photos stay yours even if Plus ends"
        else -> "✓ Pay once, keep forever · Photos stay yours even if Plus ends"
    }

    Surface(color = MaterialTheme.colorScheme.surface) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = if (showTopDivider) 20.dp else 0.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            if (showTopDivider) {
                HorizontalDivider(color = Lelvo.colors.hairline, modifier = Modifier.padding(bottom = 2.dp))
            }
            Button(
                onClick = {
                    if (activity != null && selectedOffer != null) {
                        app.plus.launchPurchase(activity, selectedOffer)
                    }
                },
                enabled = !busy && activity != null && selectedOffer != null,
                shape = RoundedCornerShape(14.dp),
                colors = ButtonDefaults.buttonColors(
                    containerColor = MaterialTheme.colorScheme.primary,
                    contentColor = MaterialTheme.colorScheme.onPrimary,
                ),
                modifier = Modifier.fillMaxWidth(),
            ) {
                if (busy) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(18.dp),
                        strokeWidth = 2.dp,
                        color = MaterialTheme.colorScheme.onPrimary,
                    )
                } else {
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        modifier = Modifier.padding(vertical = 4.dp),
                    ) {
                        Text(ctaMain, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
                        Text(ctaSub, style = MaterialTheme.typography.labelSmall)
                    }
                }
            }
            Text(
                ctaNote,
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = TextAlign.Center,
            )
        }
    }
}

@Composable
private fun GridPlanCard(
    name: String,
    subtitle: String,
    price: String,
    unit: String,
    floatingBadge: String?,
    selected: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = Lelvo.colors
    Box(modifier = modifier) {
        Surface(
            shape = RoundedCornerShape(16.dp),
            color = if (selected) palette.accentSoft else palette.surfaceContainer,
            border = BorderStroke(
                width = if (selected) 1.75.dp else 0.75.dp,
                color = if (selected) palette.accent else palette.hairline,
            ),
            modifier = Modifier
                .fillMaxSize()
                .clip(RoundedCornerShape(16.dp))
                .semantics { this.selected = selected }
                .clickable(role = Role.RadioButton, onClick = onClick),
        ) {
            Column(
                modifier = Modifier.padding(horizontal = 14.dp, vertical = 14.dp),
                verticalArrangement = Arrangement.SpaceBetween,
            ) {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(name, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
                        RadioCircle(selected)
                    }
                    Text(
                        subtitle,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Spacer(Modifier.height(10.dp))
                Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(price, fontSize = 21.sp, fontWeight = FontWeight.ExtraBold)
                    Text(unit, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
        if (floatingBadge != null) {
            Text(
                floatingBadge,
                fontSize = 10.sp,
                fontWeight = FontWeight.ExtraBold,
                color = MaterialTheme.colorScheme.onPrimary,
                modifier = Modifier
                    .align(Alignment.TopStart)
                    .offset(x = 12.dp, y = (-9).dp)
                    .background(palette.accent, RoundedCornerShape(999.dp))
                    .padding(horizontal = 8.dp, vertical = 2.dp),
            )
        }
    }
}

@Composable
private fun LifetimePlanCard(
    price: String,
    selected: Boolean,
    onClick: () -> Unit,
) {
    val palette = Lelvo.colors
    Surface(
        shape = RoundedCornerShape(16.dp),
        color = if (selected) palette.accentSoft else palette.surfaceContainer,
        border = BorderStroke(
            width = if (selected) 1.75.dp else 0.75.dp,
            color = if (selected) palette.accent else palette.hairline,
        ),
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .semantics { this.selected = selected }
            .clickable(role = Role.RadioButton, onClick = onClick),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 14.dp, vertical = 13.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text("Founding Lifetime", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
                Text(
                    "One-time purchase · No subscription",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Text(price, fontSize = 18.sp, fontWeight = FontWeight.ExtraBold)
            RadioCircle(selected)
        }
    }
}

@Composable
private fun RadioCircle(selected: Boolean) {
    val palette = Lelvo.colors
    Box(
        modifier = Modifier
            .size(20.dp)
            .clip(CircleShape)
            .background(if (selected) palette.accent else palette.hairline.copy(alpha = 0.35f)),
        contentAlignment = Alignment.Center,
    ) {
        if (selected) {
            Icon(
                painterResource(R.drawable.ic_check),
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onPrimary,
                modifier = Modifier.size(13.dp),
            )
        }
    }
}

@Composable
private fun FeatureCheckRow(title: String, subtitle: String, highlighted: Boolean = false) {
    val palette = Lelvo.colors
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(if (highlighted) palette.accentSoft else Color.Transparent)
            .padding(horizontal = if (highlighted) 10.dp else 0.dp, vertical = if (highlighted) 8.dp else 0.dp),
        horizontalArrangement = Arrangement.spacedBy(11.dp),
        verticalAlignment = Alignment.Top,
    ) {
        Icon(
            painterResource(R.drawable.ic_check_circle),
            contentDescription = null,
            tint = if (highlighted) palette.accent else MaterialTheme.colorScheme.onSurface,
            modifier = Modifier
                .padding(top = 2.dp)
                .size(18.dp),
        )
        Column(modifier = Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
            Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun StatusBanner(message: String, tint: Color) {
    Surface(
        shape = RoundedCornerShape(10.dp),
        color = tint.copy(alpha = 0.12f),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Text(
            message,
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurface,
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
        )
    }
}

private tailrec fun Context.findActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findActivity()
    else -> null
}
