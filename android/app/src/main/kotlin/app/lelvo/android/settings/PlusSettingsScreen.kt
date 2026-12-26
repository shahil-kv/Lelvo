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
    val isPlus by app.plus.isPlus.collectAsState()
    var selectedPlanId by remember { mutableStateOf(PlusStore.YEARLY_ID) }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Lelvo Plus") },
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

private data class BenefitRowModel(
    val icon: Int,
    val title: String,
    val detail: String,
    val feature: PlusFeature,
)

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

    val benefits = remember(contextFeature) {
        val base = listOf(
            BenefitRowModel(R.drawable.ic_cloud_done, "Two-cloud backup & repair", "Telegram + Google Drive with 1-tap repair", PlusFeature.MultiCopy),
            BenefitRowModel(R.drawable.ic_lock, "Locked folder & App Lock", "Hide private photos behind your phone lock, synced encrypted", PlusFeature.LockedFolder),
            BenefitRowModel(R.drawable.ic_search, "Smart search & OCR", "Find receipts, text and scenes on your phone", PlusFeature.SmartSearch),
            BenefitRowModel(R.drawable.ic_auto_awesome, "Smart cleanup & libraries", "Bursts, large videos and separate Personal/Work vaults", PlusFeature.SmartCleanup),
        )
        if (contextFeature == null) base
        else {
            val match = base.firstOrNull { it.feature == contextFeature }
            if (match == null) base else listOf(match) + base.filterNot { it == match }
        }
    }

    Column(
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(20.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        // Calm centered hero
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Surface(
                shape = RoundedCornerShape(14.dp),
                color = palette.accentSoft,
                border = BorderStroke(0.75.dp, palette.hairline),
            ) {
                Box(modifier = Modifier.size(52.dp), contentAlignment = Alignment.Center) {
                    StaticMark(width = 32.dp)
                }
            }
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    "Lelvo Plus",
                    style = MaterialTheme.typography.titleSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                PlusBadge()
            }
            Text(
                contextFeature?.headline ?: "Your photos, twice as safe.",
                style = MaterialTheme.typography.headlineSmall,
                fontWeight = FontWeight.Bold,
                textAlign = TextAlign.Center,
            )
            Text(
                contextFeature?.subtitle ?: "Every extra tool — on top of free backup, restore and encryption.",
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = TextAlign.Center,
            )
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
                            "All Plus tools are unlocked on this phone.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
        }

        // Value first — 4 airy rows, zero extra boxes
        Column(
            modifier = Modifier.fillMaxWidth(),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            benefits.forEach { item ->
                val isContext = contextFeature == item.feature
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(14.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(
                        modifier = Modifier
                            .size(34.dp)
                            .clip(RoundedCornerShape(9.dp))
                            .background(if (isContext) palette.accent else palette.accentSoft),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            painterResource(item.icon),
                            contentDescription = null,
                            tint = if (isContext) MaterialTheme.colorScheme.onPrimary else palette.accent,
                            modifier = Modifier.size(18.dp),
                        )
                    }
                    Column(modifier = Modifier.weight(1f)) {
                        Text(item.title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                        Text(item.detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
        }

        // Clean 3-row plan selector with everyday psychology anchors
        if (!isPlus) {
            val yearly = offers.firstOrNull { it.productId == PlusStore.YEARLY_ID }
            val monthly = offers.firstOrNull { it.productId == PlusStore.MONTHLY_ID }
            val lifetime = offers.firstOrNull { it.productId == PlusStore.LIFETIME_ID }

            Column(
                modifier = Modifier.fillMaxWidth(),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                PlanRow(
                    title = "Yearly",
                    badge = "SAVE 44%",
                    subtitle = "Less than a meal a year · $1.67/mo",
                    price = yearly?.formattedPrice ?: if (BuildConfig.DEBUG) "$19.99" else "…",
                    unit = "/year",
                    selected = selectedPlanId == PlusStore.YEARLY_ID,
                    onClick = { onSelectPlan(PlusStore.YEARLY_ID) },
                )
                PlanRow(
                    title = "Monthly",
                    badge = null,
                    subtitle = "Less than a coffee a month",
                    price = monthly?.formattedPrice ?: if (BuildConfig.DEBUG) "$2.99" else "…",
                    unit = "/mo",
                    selected = selectedPlanId == PlusStore.MONTHLY_ID,
                    onClick = { onSelectPlan(PlusStore.MONTHLY_ID) },
                )
                PlanRow(
                    title = "Founding Lifetime",
                    badge = null,
                    subtitle = "Pay once, yours forever",
                    price = lifetime?.formattedPrice ?: if (BuildConfig.DEBUG) "$49" else "…",
                    unit = "once",
                    selected = selectedPlanId == PlusStore.LIFETIME_ID,
                    onClick = { onSelectPlan(PlusStore.LIFETIME_ID) },
                )
            }
        }

        if (error != null) {
            StatusBanner(error!!, palette.red)
        } else if (status != null) {
            StatusBanner(status!!, palette.green)
        }

        if (includeInlineCta && !isPlus) {
            StickyPlusCtaBar(app = app, selectedPlanId = selectedPlanId, showTopDivider = false)
        }

        // Quiet footer below the fold
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(
                "Independent, private and ad-free. If Plus ends, your photos, extra libraries and Locked folder always stay viewable and exportable.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = TextAlign.Center,
            )
            Row(
                horizontalArrangement = Arrangement.Center,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                TextButton(onClick = { app.plus.restore() }, enabled = !busy) {
                    Text("Restore purchases", color = MaterialTheme.colorScheme.onSurfaceVariant)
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
                    Text("Redeem code", color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            Row(
                horizontalArrangement = Arrangement.Center,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                TextButton(
                    onClick = {
                        runCatching {
                            context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(AppLinks.TERMS)))
                        }
                    },
                ) {
                    Text(
                        "Terms of use",
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Text("·", color = MaterialTheme.colorScheme.onSurfaceVariant)
                TextButton(
                    onClick = {
                        runCatching {
                            context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(AppLinks.PRIVACY)))
                        }
                    },
                ) {
                    Text(
                        "Privacy policy",
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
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
private fun PlanRow(
    title: String,
    badge: String?,
    subtitle: String,
    price: String,
    unit: String,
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
            modifier = Modifier.padding(horizontal = 15.dp, vertical = 14.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Box(
                modifier = Modifier
                    .size(21.dp)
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

            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(7.dp),
                ) {
                    Text(title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
                    if (badge != null) {
                        Text(
                            badge,
                            style = MaterialTheme.typography.labelSmall,
                            fontWeight = FontWeight.ExtraBold,
                            color = MaterialTheme.colorScheme.onPrimary,
                            modifier = Modifier
                                .background(palette.accent, RoundedCornerShape(999.dp))
                                .padding(horizontal = 7.dp, vertical = 2.dp),
                        )
                    }
                }
                Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }

            Column(horizontalAlignment = Alignment.End) {
                Text(price, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                Text(unit, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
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

    val ctaMain = when (selectedPlanId) {
        PlusStore.YEARLY_ID -> if (yearly?.hasFreeTrial != false) "Start 7-Day Free Trial" else "Continue with Yearly"
        PlusStore.MONTHLY_ID -> "Continue with Monthly"
        else -> "Unlock Founding Lifetime"
    }
    val ctaNote = when (selectedPlanId) {
        PlusStore.YEARLY_ID -> "No payment today · Then ${yearly?.formattedPrice ?: "$19.99"}/year · Cancel anytime"
        PlusStore.MONTHLY_ID -> "${monthly?.formattedPrice ?: "$2.99"}/month · Cancel anytime in Google Play"
        else -> "One-time ${lifetime?.formattedPrice ?: "$49"} · No subscription · Keep forever"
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
                    } else {
                        app.plus.startConnection()
                    }
                },
                enabled = !busy,
                shape = RoundedCornerShape(14.dp),
                colors = ButtonDefaults.buttonColors(
                    containerColor = MaterialTheme.colorScheme.primary,
                    contentColor = MaterialTheme.colorScheme.onPrimary,
                ),
                modifier = Modifier
                    .fillMaxWidth()
                    .height(52.dp),
            ) {
                if (busy) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(18.dp),
                        strokeWidth = 2.dp,
                        color = MaterialTheme.colorScheme.onPrimary,
                    )
                } else {
                    Text(ctaMain, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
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
