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
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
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
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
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
import app.lelvo.android.ui.theme.tabular
import app.lelvo.data.PlusFeature
import app.lelvo.data.PlusOffer
import app.lelvo.data.PlusReleaseFlags
import app.lelvo.data.PlusStore

/** Full-screen Lelvo Plus screen opened from Settings. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PlusSettingsScreen(app: LelvoApp, onBack: () -> Unit) {
    val isPlus by app.plus.isPlus.collectAsState()
    val offers by app.plus.offers.collectAsState()
    var selectedPlanId by remember { mutableStateOf(PlusStore.YEARLY_ID) }

    LaunchedEffect(offers) {
        selectedPlanId = PlusStore.reconciledSelection(selectedPlanId, offers.map { it.productId })
    }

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
                StickyPlusCtaBar(app = app, selectedPlanId = selectedPlanId, applyNavBarPadding = true)
            }
        },
    ) { pad ->
        PlusPaywallBody(
            app = app,
            contextFeature = null,
            selectedPlanId = selectedPlanId,
            onSelectPlan = { selectedPlanId = it },
            autoDismissOnUnlock = false,
            onUnlocked = {},
            onClose = null,
            modifier = Modifier
                .fillMaxSize()
                .padding(pad)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 16.dp),
        )
    }
}

/** Contextual bottom sheet shown when a Plus action is tapped without an entitlement. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PlusPaywallSheet(
    app: LelvoApp,
    feature: PlusFeature? = null,
    onDismiss: () -> Unit,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val isPlus by app.plus.isPlus.collectAsState()
    val busy by app.plus.busy.collectAsState()
    val offers by app.plus.offers.collectAsState()
    var selectedPlanId by remember { mutableStateOf(PlusStore.YEARLY_ID) }

    LaunchedEffect(offers) {
        selectedPlanId = PlusStore.reconciledSelection(selectedPlanId, offers.map { it.productId })
    }

    ModalBottomSheet(
        onDismissRequest = { if (!busy) onDismiss() },
        sheetState = sheetState,
        containerColor = MaterialTheme.colorScheme.surface,
    ) {
        Column(modifier = Modifier.fillMaxWidth()) {
            PlusPaywallBody(
                app = app,
                contextFeature = feature,
                selectedPlanId = selectedPlanId,
                onSelectPlan = { selectedPlanId = it },
                autoDismissOnUnlock = true,
                onUnlocked = onDismiss,
                onClose = { if (!busy) onDismiss() },
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f, fill = false)
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 20.dp)
                    .padding(bottom = 16.dp),
            )
            if (!isPlus) {
                StickyPlusCtaBar(app = app, selectedPlanId = selectedPlanId, applyNavBarPadding = true)
            }
        }
    }
}

private data class PaywallBenefitRow(
    val iconRes: Int,
    val title: String,
    val detail: String,
    val highlight: Boolean,
)

private fun featureIconRes(feature: PlusFeature): Int = when (feature) {
    PlusFeature.MultiCopy -> R.drawable.ic_cloud_done
    PlusFeature.MultipleLibraries -> R.drawable.ic_library_add
    PlusFeature.LockedFolder -> R.drawable.ic_lock
    PlusFeature.FreeUpSpace -> R.drawable.ic_phone
    PlusFeature.SmartSearch -> R.drawable.ic_search
    PlusFeature.SmartCleanup -> R.drawable.ic_auto_awesome
    PlusFeature.MemoriesThemes -> R.drawable.ic_photo_library
    PlusFeature.FolderBackup -> R.drawable.ic_folder
    PlusFeature.EncryptedSharing -> R.drawable.ic_send
    PlusFeature.S3Storage -> R.drawable.ic_dns
    PlusFeature.SelectiveBackup -> R.drawable.ic_tune
    PlusFeature.People -> R.drawable.ic_account_circle
    PlusFeature.MetadataEditor -> R.drawable.ic_edit
    PlusFeature.OfflineTravel -> R.drawable.ic_favorite
}

@Composable
private fun PlusPaywallBody(
    app: LelvoApp,
    contextFeature: PlusFeature?,
    selectedPlanId: String,
    onSelectPlan: (String) -> Unit,
    autoDismissOnUnlock: Boolean,
    onUnlocked: () -> Unit,
    onClose: (() -> Unit)?,
    modifier: Modifier = Modifier,
) {
    val isPlus by app.plus.isPlus.collectAsState()
    val activeProductId by app.plus.activeProductId.collectAsState()
    val isAutoRenewing by app.plus.isAutoRenewing.collectAsState()
    val offers by app.plus.offers.collectAsState()
    val productsLoaded by app.plus.productsLoaded.collectAsState()
    val productsLoadFailed by app.plus.productsLoadFailed.collectAsState()
    val busy by app.plus.busy.collectAsState()
    val error by app.plus.errorMessage.collectAsState()
    val status by app.plus.statusMessage.collectAsState()
    var showWhyPaid by remember { mutableStateOf(false) }
    val context = LocalContext.current
    val palette = Lelvo.colors

    LaunchedEffect(Unit) {
        app.plus.clearMessages()
        app.plus.startConnection()
    }

    LaunchedEffect(isPlus, autoDismissOnUnlock) {
        if (isPlus && autoDismissOnUnlock) onUnlocked()
    }

    val benefitRows = remember(contextFeature, isPlus) {
        val rows = buildList {
            if (PlusReleaseFlags.MULTI_COPY) {
                add(
                    PaywallBenefitRow(
                        iconRes = R.drawable.ic_cloud_done,
                        title = "Second cloud copy",
                        detail = "Back up to two providers, verify every part and repair missing files",
                        highlight = !isPlus && contextFeature == PlusFeature.MultiCopy,
                    ),
                )
            }
            if (PlusReleaseFlags.S3_STORAGE || PlusReleaseFlags.WEBDAV_STORAGE) {
                add(
                    PaywallBenefitRow(
                        iconRes = R.drawable.ic_dns,
                        title = "More clouds & your own server",
                        detail = "Connect Cloudflare R2, Backblaze B2, AWS S3, MinIO, Nextcloud or WebDAV",
                        highlight = !isPlus && contextFeature == PlusFeature.S3Storage,
                    ),
                )
            }
            if (PlusReleaseFlags.FREE_UP_SPACE) {
                add(
                    PaywallBenefitRow(
                        iconRes = R.drawable.ic_phone,
                        title = "Free up space",
                        detail = "Verify backed-up photos and reclaim storage on this phone in one tap",
                        highlight = !isPlus && contextFeature == PlusFeature.FreeUpSpace,
                    ),
                )
            }
            if (PlusReleaseFlags.LOCKED_FOLDER) {
                add(
                    PaywallBenefitRow(
                        iconRes = R.drawable.ic_lock,
                        title = "Locked Folder & App Lock",
                        detail = "Hide private photos behind your screen lock, synced encrypted across devices",
                        highlight = !isPlus && contextFeature == PlusFeature.LockedFolder,
                    ),
                )
            }
            if (PlusReleaseFlags.MULTIPLE_LIBRARIES) {
                add(
                    PaywallBenefitRow(
                        iconRes = R.drawable.ic_library_add,
                        title = "Multiple libraries",
                        detail = "Keep personal, work or family libraries separate and switch anytime",
                        highlight = !isPlus && contextFeature == PlusFeature.MultipleLibraries,
                    ),
                )
            }
            if (PlusReleaseFlags.SMART_SEARCH) {
                add(
                    PaywallBenefitRow(
                        iconRes = featureIconRes(PlusFeature.SmartSearch),
                        title = PlusFeature.SmartSearch.benefitTitle,
                        detail = PlusFeature.SmartSearch.benefitDetail,
                        highlight = !isPlus && contextFeature == PlusFeature.SmartSearch,
                    ),
                )
            }
            if (PlusReleaseFlags.SMART_CLEANUP) {
                add(
                    PaywallBenefitRow(
                        iconRes = featureIconRes(PlusFeature.SmartCleanup),
                        title = PlusFeature.SmartCleanup.benefitTitle,
                        detail = PlusFeature.SmartCleanup.benefitDetail,
                        highlight = !isPlus && contextFeature == PlusFeature.SmartCleanup,
                    ),
                )
            }
            if (PlusReleaseFlags.PEOPLE) {
                add(
                    PaywallBenefitRow(
                        iconRes = featureIconRes(PlusFeature.People),
                        title = PlusFeature.People.benefitTitle,
                        detail = PlusFeature.People.benefitDetail,
                        highlight = !isPlus && contextFeature == PlusFeature.People,
                    ),
                )
            }
        }
        val ctxIdx = rows.indexOfFirst { it.highlight }
        if (ctxIdx > 0) listOf(rows[ctxIdx]) + rows.filterIndexed { i, _ -> i != ctxIdx } else rows
    }

    Column(
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(20.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        // Hero
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            if (onClose != null) {
                Box(modifier = Modifier.fillMaxWidth()) {
                    IconButton(
                        onClick = onClose,
                        enabled = !busy,
                        modifier = Modifier.align(Alignment.CenterEnd),
                    ) {
                        Icon(
                            painterResource(R.drawable.ic_close),
                            contentDescription = "Close",
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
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
                modifier = Modifier.semantics(mergeDescendants = true) {
                    contentDescription = "Lelvo Plus"
                },
            ) {
                Text(
                    "Lelvo",
                    style = MaterialTheme.typography.titleSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                PlusBadge()
            }
            Text(
                when {
                    isPlus -> "You have Lelvo Plus"
                    PlusReleaseFlags.isWave1Launch -> contextFeature?.headline ?: "Extra privacy and control for your library"
                    contextFeature != null -> contextFeature.headline
                    else -> "Extra safety and tools for your library"
                },
                style = MaterialTheme.typography.headlineSmall,
                fontWeight = FontWeight.Bold,
                textAlign = TextAlign.Center,
            )
            Text(
                when {
                    isPlus -> "Second Copy, Custom Storage, Free Up Space, Locked Folder, and Multiple Libraries are active on this phone."
                    contextFeature != null -> contextFeature.subtitle
                    else -> "Backup, restore and encryption are always free. Plus adds Second Copy, extra clouds & servers, Free Up Space, and Locked Folder."
                },
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = TextAlign.Center,
            )
            TextButton(onClick = { showWhyPaid = true }) {
                Text("Why Lelvo Plus is paid", color = palette.accent, fontWeight = FontWeight.Medium)
            }
        }
        if (showWhyPaid) {
            WhyPlusIsPaidDialog(onDismiss = { showWhyPaid = false })
        }

        if (isPlus) {
            val plan = app.plus.activePlanLabel()
            val planStatus = when {
                activeProductId != null && isAutoRenewing == true ->
                    "Renews automatically · Managed in Google Play."
                activeProductId != null && isAutoRenewing == false ->
                    "Cancelled · Active until the end of this billing period."
                activeProductId != null ->
                    "Managed through Google Play."
                BuildConfig.DEBUG && app.plus.debugUnlocked ->
                    "Unlocked locally for testing."
                else ->
                    "Active on this Google account."
            }
            Surface(
                shape = RoundedCornerShape(16.dp),
                color = palette.surfaceContainer,
                border = BorderStroke(0.75.dp, palette.hairline),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Row(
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
                                if (plan != null) "Lelvo Plus · $plan" else "Lelvo Plus",
                                style = MaterialTheme.typography.titleSmall,
                                fontWeight = FontWeight.SemiBold,
                            )
                            Text(
                                planStatus,
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                    if (activeProductId != null) {
                        HorizontalDivider(color = palette.hairline)
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable {
                                    runCatching {
                                        context.startActivity(
                                            Intent(Intent.ACTION_VIEW, Uri.parse(app.plus.manageSubscriptionUrl())),
                                        )
                                    }
                                }
                                .padding(vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                "Manage subscription",
                                style = MaterialTheme.typography.labelLarge,
                                color = palette.accent,
                                modifier = Modifier.weight(1f),
                            )
                            Icon(
                                painterResource(R.drawable.ic_chevron_right),
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.size(18.dp),
                            )
                        }
                    }
                }
            }
        }

        // Included benefits
        Column(
            modifier = Modifier.fillMaxWidth(),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            if (isPlus) {
                Text(
                    "Included in your plan",
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            benefitRows.forEach { row ->
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(14.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(
                        modifier = Modifier
                            .size(34.dp)
                            .clip(RoundedCornerShape(9.dp))
                            .background(if (row.highlight) palette.accent else palette.accentSoft),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            painterResource(row.iconRes),
                            contentDescription = null,
                            tint = if (row.highlight) MaterialTheme.colorScheme.onPrimary else palette.accent,
                            modifier = Modifier.size(18.dp),
                        )
                    }
                    Column(modifier = Modifier.weight(1f)) {
                        Text(row.title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                        Text(row.detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    if (isPlus) {
                        Icon(
                            painterResource(R.drawable.ic_check),
                            contentDescription = null,
                            tint = palette.green,
                            modifier = Modifier.size(16.dp),
                        )
                    }
                }
            }
        }

        // 2-row plan selector (Yearly + Monthly) with localized prices from Google Play
        if (!isPlus) {
            val yearly = offers.firstOrNull { it.productId == PlusStore.YEARLY_ID }
            val monthly = offers.firstOrNull { it.productId == PlusStore.MONTHLY_ID }
            val yearlyAvailable = yearly != null || !productsLoaded || offers.isEmpty()
            val monthlyAvailable = monthly != null || !productsLoaded || offers.isEmpty()
            val savingsPct = when {
                yearly != null && monthly != null ->
                    PlusStore.savingsPercent(yearly.priceAmountMicros, monthly.priceAmountMicros)
                BuildConfig.DEBUG && productsLoaded && offers.isEmpty() -> 44
                else -> null
            }
            val yearlyPerMonth = yearly?.let {
                PlusStore.formatMonthlyEquivalent(it.priceAmountMicros, it.priceCurrencyCode)
            }
            val yearlySubtitle = if (!yearlyAvailable) {
                "Currently unavailable"
            } else {
                buildYearlySubtitle(yearly, yearlyPerMonth)
            }
            val monthlySubtitle = if (monthlyAvailable) "Billed monthly" else "Currently unavailable"
            val fallbackMissing = if (productsLoadFailed) "—" else "…"

            Column(
                modifier = Modifier.fillMaxWidth(),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                PlanRow(
                    title = "Yearly",
                    badge = if (yearlyAvailable) savingsPct?.let { "Save $it%" } else null,
                    subtitle = yearlySubtitle,
                    price = when {
                        yearly != null -> yearly.formattedPrice
                        !yearlyAvailable -> "—"
                        BuildConfig.DEBUG && productsLoaded -> "$19.99"
                        else -> fallbackMissing
                    },
                    unit = "/year",
                    available = yearlyAvailable,
                    selected = selectedPlanId == PlusStore.YEARLY_ID && yearlyAvailable,
                    onClick = { onSelectPlan(PlusStore.YEARLY_ID) },
                )
                PlanRow(
                    title = "Monthly",
                    badge = null,
                    subtitle = monthlySubtitle,
                    price = when {
                        monthly != null -> monthly.formattedPrice
                        !monthlyAvailable -> "—"
                        BuildConfig.DEBUG && productsLoaded -> "$2.99"
                        else -> fallbackMissing
                    },
                    unit = "/mo",
                    available = monthlyAvailable,
                    selected = selectedPlanId == PlusStore.MONTHLY_ID && monthlyAvailable,
                    onClick = { onSelectPlan(PlusStore.MONTHLY_ID) },
                )
            }
        }

        if (error != null) {
            StatusBanner(error!!, palette.red)
        } else if (status != null) {
            StatusBanner(status!!, palette.green)
        } else if (!isPlus && productsLoadFailed) {
            StatusBanner(
                "Couldn't load prices from Google Play. Check your connection and try again.",
                palette.orange,
            )
        }

        // Quiet footer
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(
                "If Plus ends, your photos, extra libraries and private folder always stay viewable and exportable.",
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
                    if (enabled && autoDismissOnUnlock) onUnlocked()
                }
            }
        }
    }
}

private fun buildYearlySubtitle(yearly: PlusOffer?, perMonth: String?): String {
    if (yearly != null && yearly.hasFreeTrial) {
        val trialLabel = yearly.trialDurationText ?: "7 days"
        return if (perMonth != null) "$trialLabel free, then $perMonth/mo" else "$trialLabel free trial"
    }
    if (perMonth != null) return "$perMonth/mo, billed yearly"
    return "Billed yearly"
}

@Composable
private fun PlanRow(
    title: String,
    badge: String?,
    subtitle: String,
    price: String,
    unit: String,
    available: Boolean,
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
            .alpha(if (available) 1f else 0.55f)
            .clip(RoundedCornerShape(16.dp))
            .semantics { this.selected = selected }
            .clickable(enabled = available, role = Role.RadioButton, onClick = onClick),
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
                            fontWeight = FontWeight.SemiBold,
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
                Text(price, style = MaterialTheme.typography.titleMedium.tabular(), fontWeight = FontWeight.Bold)
                if (available) {
                    Text(unit, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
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
    applyNavBarPadding: Boolean = false,
) {
    val offers by app.plus.offers.collectAsState()
    val productsLoaded by app.plus.productsLoaded.collectAsState()
    val productsLoadFailed by app.plus.productsLoadFailed.collectAsState()
    val busy by app.plus.busy.collectAsState()
    val context = LocalContext.current
    val activity = context.findActivity()
    val yearly = offers.firstOrNull { it.productId == PlusStore.YEARLY_ID }
    val monthly = offers.firstOrNull { it.productId == PlusStore.MONTHLY_ID }
    // Never substitute a different SKU than the selected plan.
    val selectedOffer: PlusOffer? = when (selectedPlanId) {
        PlusStore.YEARLY_ID -> yearly
        PlusStore.MONTHLY_ID -> monthly
        else -> null
    }
    val canRetryLoad = productsLoadFailed && offers.isEmpty()
    val ctaEnabled = !busy && (selectedOffer != null || canRetryLoad)

    val ctaMain = when {
        busy -> "Working…"
        !productsLoaded && selectedOffer == null -> "Loading prices…"
        canRetryLoad -> "Try again"
        selectedPlanId == PlusStore.YEARLY_ID && yearly?.hasFreeTrial == true -> {
            val trialLabel = yearly.trialCtaLabel ?: "7-day"
            "Start $trialLabel free trial"
        }
        selectedPlanId == PlusStore.YEARLY_ID -> "Continue with Yearly"
        else -> "Continue with Monthly"
    }

    val ctaNote = when {
        canRetryLoad -> "Prices load from Google Play when you're online."
        selectedPlanId == PlusStore.YEARLY_ID -> {
            val price = yearly?.formattedPrice ?: if (BuildConfig.DEBUG && productsLoaded && offers.isEmpty()) "$19.99" else null
            if (yearly?.hasFreeTrial == true) {
                val trialLabel = yearly.trialDurationText ?: "7 days"
                if (price != null) "$trialLabel free, then $price/year · Renews automatically · Cancel anytime in Google Play"
                else "$trialLabel free · Renews automatically · Cancel anytime in Google Play"
            } else {
                if (price != null) "$price/year · Renews automatically · Cancel anytime in Google Play"
                else "Renews automatically · Cancel anytime in Google Play"
            }
        }
        else -> {
            val price = monthly?.formattedPrice ?: if (BuildConfig.DEBUG && productsLoaded && offers.isEmpty()) "$2.99" else null
            if (price != null) "$price/month · Renews automatically every month · Cancel anytime in Google Play"
            else "Renews automatically every month · Cancel anytime in Google Play"
        }
    }

    Surface(color = MaterialTheme.colorScheme.surface) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .then(if (applyNavBarPadding) Modifier.navigationBarsPadding() else Modifier),
        ) {
            if (showTopDivider) {
                HorizontalDivider(color = Lelvo.colors.hairline)
            }
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Button(
                    onClick = {
                        if (activity != null && selectedOffer != null) {
                            app.plus.launchPurchase(activity, selectedOffer)
                        } else if (canRetryLoad) {
                            app.plus.startConnection()
                        }
                    },
                    enabled = ctaEnabled,
                    shape = RoundedCornerShape(14.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = MaterialTheme.colorScheme.primary,
                        contentColor = MaterialTheme.colorScheme.onPrimary,
                    ),
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(min = 50.dp),
                ) {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        if (busy) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(18.dp),
                                strokeWidth = 2.dp,
                                color = MaterialTheme.colorScheme.onPrimary,
                            )
                        }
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

@Composable
private fun WhyPlusIsPaidDialog(onDismiss: () -> Unit) {
    androidx.compose.material3.AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Why Lelvo Plus is paid", fontWeight = FontWeight.Bold) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(
                    "Core backup stays free: backing up your library to Telegram or Google Drive with full end-to-end encryption, fast playback, and full restore is free. No ads, no tracking, and no Lelvo servers.",
                    style = MaterialTheme.typography.bodySmall,
                )
                Text(
                    "Features like Second Copy, bringing your own cloud or server (S3, WebDAV), Locked Folder, and privacy-first on-device AI/ML tools take continuous engineering and testing across iOS, macOS, and Android.",
                    style = MaterialTheme.typography.bodySmall,
                )
                Text(
                    "Because Lelvo never runs ads or sells data, Plus subscriptions fund long-term maintenance, bug fixes, and support so your photo backup stays dependable for years.",
                    style = MaterialTheme.typography.bodySmall,
                )
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) { Text("Done") }
        },
    )
}
