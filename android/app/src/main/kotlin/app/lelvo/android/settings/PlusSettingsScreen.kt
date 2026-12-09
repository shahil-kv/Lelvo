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
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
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
import app.lelvo.android.BuildConfig
import app.lelvo.android.LelvoApp
import app.lelvo.android.R
import app.lelvo.android.brand.StaticMark
import app.lelvo.android.ui.PlusBadge
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.data.PlusFeature
import app.lelvo.data.PlusOffer
import app.lelvo.data.PlusStore

/** Full-screen Lelvo Plus screen opened from Settings. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PlusSettingsScreen(app: LelvoApp, onBack: () -> Unit) {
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
    ) { pad ->
        PlusPaywallBody(
            app = app,
            contextFeature = null,
            onUnlocked = {},
            modifier = Modifier
                .fillMaxSize()
                .padding(pad)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 16.dp),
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
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = MaterialTheme.colorScheme.surface,
    ) {
        PlusPaywallBody(
            app = app,
            contextFeature = feature,
            onUnlocked = onDismiss,
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp)
                .padding(bottom = 28.dp),
        )
    }
}

@Composable
private fun PlusPaywallBody(
    app: LelvoApp,
    contextFeature: PlusFeature?,
    onUnlocked: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val isPlus by app.plus.isPlus.collectAsState()
    val offers by app.plus.offers.collectAsState()
    val busy by app.plus.busy.collectAsState()
    val error by app.plus.errorMessage.collectAsState()
    val status by app.plus.statusMessage.collectAsState()
    val context = LocalContext.current
    val activity = context.findActivity()
    val palette = Lelvo.colors
    var selectedPlanId by remember { mutableStateOf(PlusStore.YEARLY_ID) }

    LaunchedEffect(Unit) {
        app.plus.clearMessages()
        app.plus.startConnection()
    }

    LaunchedEffect(isPlus) {
        if (isPlus && contextFeature != null) onUnlocked()
    }

    Column(
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        // Brand hero
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Surface(
                    shape = RoundedCornerShape(12.dp),
                    color = palette.accentSoft,
                    border = BorderStroke(0.75.dp, palette.hairline),
                ) {
                    Box(
                        modifier = Modifier.size(48.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        StaticMark(width = 30.dp)
                    }
                }
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text(
                            "Lelvo Plus",
                            style = MaterialTheme.typography.titleLarge,
                            fontWeight = FontWeight.Bold,
                        )
                        PlusBadge()
                    }
                    if (isPlus) {
                        val plan = app.plus.activePlanLabel()
                        ActiveStatusPill(if (plan != null) "Active · $plan" else "Active")
                    } else {
                        Text(
                            "Extra safety and tools on top of free backup",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }

            if (contextFeature != null) {
                Column(
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                    modifier = Modifier.padding(top = 4.dp),
                ) {
                    Text(
                        contextFeature.headline,
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold,
                    )
                    Text(
                        contextFeature.subtitle,
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        }

        // Grouped feature card
        Surface(
            shape = RoundedCornerShape(16.dp),
            color = palette.surfaceContainer,
            border = BorderStroke(0.75.dp, palette.hairline),
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column {
                FeatureLine(
                    R.drawable.ic_cloud_done,
                    "Multi-copy backup",
                    "Keep verified copies on two clouds with auto-repair",
                    highlighted = contextFeature == PlusFeature.MultiCopy,
                )
                CardRowDivider()
                FeatureLine(
                    R.drawable.ic_folder,
                    "Multiple libraries",
                    "Separate Personal, Work and Family libraries",
                    highlighted = contextFeature == PlusFeature.MultipleLibraries,
                )
                CardRowDivider()
                FeatureLine(
                    R.drawable.ic_lock,
                    "Locked folder",
                    "Hide private photos behind your phone lock",
                    highlighted = contextFeature == PlusFeature.LockedFolder,
                )
                CardRowDivider()
                FeatureLine(
                    R.drawable.ic_auto_awesome,
                    "Smart cleanup",
                    "Review bursts, blurry shots, screenshots and large videos",
                    highlighted = contextFeature == PlusFeature.SmartCleanup,
                )
                CardRowDivider()
                FeatureLine(
                    R.drawable.ic_search,
                    "Smart search",
                    "Find text inside receipts, screenshots and scenes",
                    highlighted = contextFeature == PlusFeature.SmartSearch,
                )
                CardRowDivider()
                FeatureLine(
                    R.drawable.ic_auto_awesome,
                    "Memories themes",
                    "Automatic stories for pets, beaches, food and trips",
                    highlighted = contextFeature == PlusFeature.MemoriesThemes,
                )
                CardRowDivider()
                FeatureLine(
                    R.drawable.ic_folder,
                    "Folder backup",
                    "Mirror your library onto a local folder you own",
                    highlighted = contextFeature == PlusFeature.FolderBackup,
                )
            }
        }

        if (error != null) {
            StatusBanner(error!!, palette.red)
        } else if (status != null) {
            StatusBanner(status!!, palette.green)
        }

        // Selectable plan cards + single prominent CTA
        if (!isPlus) {
            val yearly = offers.firstOrNull { it.productId == PlusStore.YEARLY_ID }
            val monthly = offers.firstOrNull { it.productId == PlusStore.MONTHLY_ID }
            val lifetime = offers.firstOrNull { it.productId == PlusStore.LIFETIME_ID }
            val selectedOffer: PlusOffer? = when (selectedPlanId) {
                PlusStore.YEARLY_ID -> yearly ?: offers.firstOrNull()
                PlusStore.MONTHLY_ID -> monthly ?: offers.firstOrNull()
                PlusStore.LIFETIME_ID -> lifetime ?: offers.firstOrNull()
                else -> yearly ?: offers.firstOrNull()
            }

            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    "Choose a plan",
                    style = MaterialTheme.typography.labelLarge,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )

                PlanCard(
                    title = "Yearly",
                    badge = if (yearly?.hasFreeTrial != false) "7-day free trial" else "Best value",
                    subtitle = "Best value · Billed yearly",
                    price = yearly?.let { "${it.formattedPrice}/yr" } ?: "…",
                    selected = selectedPlanId == PlusStore.YEARLY_ID,
                    onClick = { selectedPlanId = PlusStore.YEARLY_ID },
                )
                PlanCard(
                    title = "Monthly",
                    badge = null,
                    subtitle = "Flexible monthly billing",
                    price = monthly?.let { "${it.formattedPrice}/mo" } ?: "…",
                    selected = selectedPlanId == PlusStore.MONTHLY_ID,
                    onClick = { selectedPlanId = PlusStore.MONTHLY_ID },
                )
                PlanCard(
                    title = "Founding lifetime",
                    badge = "One-time",
                    subtitle = "Pay once, keep Plus forever",
                    price = lifetime?.formattedPrice ?: "…",
                    selected = selectedPlanId == PlusStore.LIFETIME_ID,
                    onClick = { selectedPlanId = PlusStore.LIFETIME_ID },
                )

                Spacer(Modifier.height(4.dp))

                Button(
                    onClick = {
                        if (activity != null && selectedOffer != null) {
                            app.plus.launchPurchase(activity, selectedOffer)
                        }
                    },
                    enabled = !busy && activity != null && selectedOffer != null,
                    shape = RoundedCornerShape(12.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = MaterialTheme.colorScheme.primary,
                        contentColor = MaterialTheme.colorScheme.onPrimary,
                    ),
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(50.dp),
                ) {
                    if (busy) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(18.dp),
                            strokeWidth = 2.dp,
                            color = MaterialTheme.colorScheme.onPrimary,
                        )
                    } else {
                        val cta = when {
                            selectedOffer == null -> "Loading Google Play prices…"
                            selectedPlanId == PlusStore.YEARLY_ID && yearly?.hasFreeTrial != false -> "Start 7-day free trial"
                            selectedPlanId == PlusStore.YEARLY_ID -> "Continue with Yearly"
                            selectedPlanId == PlusStore.MONTHLY_ID -> "Continue with Monthly"
                            else -> "Unlock Founding Lifetime"
                        }
                        Text(cta, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                    }
                }

                val caption = when (selectedPlanId) {
                    PlusStore.YEARLY_ID -> yearly?.let { "Then ${it.formattedPrice}/year. Cancel anytime in Google Play." }
                    PlusStore.MONTHLY_ID -> monthly?.let { "${it.formattedPrice}/month. Cancel anytime in Google Play." }
                    PlusStore.LIFETIME_ID -> lifetime?.let { "One-time purchase of ${it.formattedPrice}. No recurring charges." }
                    else -> null
                }
                if (caption != null) {
                    Text(
                        caption,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        textAlign = TextAlign.Center,
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
            }
        }

        // Secondary actions
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.Center,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            TextButton(onClick = { app.plus.restore() }, enabled = !busy) {
                Text("Restore purchases")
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
                Text("Redeem code")
            }
        }

        // Trust & expiration promise
        Surface(
            shape = RoundedCornerShape(12.dp),
            color = palette.surfaceLow,
            border = BorderStroke(0.75.dp, palette.hairline),
            modifier = Modifier.fillMaxWidth(),
        ) {
            Row(
                modifier = Modifier.padding(12.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalAlignment = Alignment.Top,
            ) {
                Icon(
                    painterResource(R.drawable.ic_cloud_done),
                    contentDescription = null,
                    tint = palette.green,
                    modifier = Modifier.size(18.dp),
                )
                Text(
                    "Backup, restore, encryption and Free Up Space stay free. If Plus ends, your photos, extra libraries and Locked folder stay viewable and exportable. Manage or cancel anytime in Google Play.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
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
private fun ActiveStatusPill(text: String) {
    val green = Lelvo.colors.green
    Row(
        modifier = Modifier
            .background(green.copy(alpha = 0.14f), RoundedCornerShape(999.dp))
            .padding(horizontal = 9.dp, vertical = 3.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        Icon(
            painterResource(R.drawable.ic_check),
            contentDescription = null,
            tint = green,
            modifier = Modifier.size(13.dp),
        )
        Text(
            text,
            style = MaterialTheme.typography.labelSmall,
            fontWeight = FontWeight.SemiBold,
            color = green,
        )
    }
}

@Composable
private fun CardRowDivider() {
    HorizontalDivider(
        modifier = Modifier.padding(start = 58.dp),
        thickness = 0.5.dp,
        color = Lelvo.colors.hairline,
    )
}

@Composable
private fun FeatureLine(icon: Int, title: String, subtitle: String, highlighted: Boolean = false) {
    val palette = Lelvo.colors
    Row(
        Modifier
            .fillMaxWidth()
            .background(if (highlighted) palette.accentSoft else Color.Transparent)
            .padding(horizontal = 14.dp, vertical = 11.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            modifier = Modifier
                .size(32.dp)
                .clip(RoundedCornerShape(8.dp))
                .background(if (highlighted) palette.accent else palette.accentSoft),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                painterResource(icon),
                contentDescription = null,
                tint = if (highlighted) MaterialTheme.colorScheme.onPrimary else palette.accent,
                modifier = Modifier.size(17.dp),
            )
        }
        Column(modifier = Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
            Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun PlanCard(
    title: String,
    badge: String?,
    subtitle: String,
    price: String,
    selected: Boolean,
    onClick: () -> Unit,
) {
    val palette = Lelvo.colors
    Surface(
        shape = RoundedCornerShape(12.dp),
        color = if (selected) palette.accentSoft else palette.surfaceContainer,
        border = BorderStroke(
            width = if (selected) 1.5.dp else 0.75.dp,
            color = if (selected) palette.accent else palette.hairline,
        ),
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .semantics { this.selected = selected }
            .clickable(role = Role.RadioButton, onClick = onClick),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Box(
                modifier = Modifier
                    .size(20.dp)
                    .clip(CircleShape)
                    .background(if (selected) palette.accent else Color.Transparent)
                    .let { base ->
                        if (selected) base
                        else base.background(palette.hairline.copy(alpha = 0.35f), CircleShape)
                    },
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

            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Text(title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                    if (badge != null) {
                        Text(
                            badge,
                            style = MaterialTheme.typography.labelSmall,
                            fontWeight = FontWeight.SemiBold,
                            color = palette.accent,
                            modifier = Modifier
                                .background(
                                    if (selected) MaterialTheme.colorScheme.surface.copy(alpha = 0.7f) else palette.accentSoft,
                                    RoundedCornerShape(999.dp),
                                )
                                .padding(horizontal = 6.dp, vertical = 2.dp),
                        )
                    }
                }
                Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }

            Text(
                price,
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.SemiBold,
            )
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
