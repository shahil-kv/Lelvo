package app.lelvo.android.settings

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import app.lelvo.android.BuildConfig
import app.lelvo.android.LelvoApp
import app.lelvo.android.R
import app.lelvo.android.ui.PlusBadge
import app.lelvo.data.PlusFeature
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
                .padding(16.dp),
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
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = sheetState) {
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

    LaunchedEffect(Unit) {
        app.plus.clearMessages()
        app.plus.startConnection()
    }

    Column(modifier = modifier) {
        if (contextFeature != null) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("Lelvo Plus", style = MaterialTheme.typography.headlineSmall)
                PlusBadge()
            }
            Text(
                contextFeature.headline,
                style = MaterialTheme.typography.titleMedium,
                modifier = Modifier.padding(top = 8.dp),
            )
            Text(
                contextFeature.subtitle,
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(top = 4.dp, bottom = 16.dp),
            )
        } else {
            val plan = app.plus.activePlanLabel()
            Text(
                if (isPlus) {
                    if (plan != null) "Plus is on ($plan)" else "Plus is on"
                } else {
                    "Plus is off"
                },
                style = MaterialTheme.typography.titleMedium,
            )
            Text(
                "Locked folder, Smart search, Smart cleanup and more — on top of free backup and restore.",
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(top = 8.dp, bottom = 16.dp),
            )
        }

        FeatureLine(R.drawable.ic_lock, "Locked folder", "Hide photos behind your phone lock", highlighted = contextFeature == PlusFeature.LockedFolder)
        FeatureLine(R.drawable.ic_search, "Smart search", "Find by what’s in a photo — text, things and scenes", highlighted = contextFeature == PlusFeature.SmartSearch)
        FeatureLine(R.drawable.ic_auto_awesome, "Smart cleanup", "Similar shots, screenshots, large videos and more", highlighted = contextFeature == PlusFeature.SmartCleanup)
        FeatureLine(R.drawable.ic_auto_awesome, "Memories themes", "Pets, beaches, food and other theme stories", highlighted = contextFeature == PlusFeature.MemoriesThemes)
        FeatureLine(R.drawable.ic_folder, "Folder backup", "Keep a second copy on a drive you own", highlighted = contextFeature == PlusFeature.FolderBackup)

        if (error != null) {
            Text(
                error!!,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.error,
                modifier = Modifier.padding(top = 12.dp),
            )
        } else if (status != null) {
            Text(
                status!!,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(top = 12.dp),
            )
        }

        if (!isPlus) {
            Spacer(Modifier.height(16.dp))
            val yearly = offers.firstOrNull { it.productId == PlusStore.YEARLY_ID }
            val monthly = offers.firstOrNull { it.productId == PlusStore.MONTHLY_ID }
            val lifetime = offers.firstOrNull { it.productId == PlusStore.LIFETIME_ID }

            if (yearly != null) {
                Button(
                    onClick = { activity?.let { app.plus.launchPurchase(it, yearly) } },
                    enabled = !busy && activity != null,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(
                        if (yearly.hasFreeTrial) "Start 7-day free trial, then ${yearly.formattedPrice}/year"
                        else "${yearly.formattedPrice}/year",
                    )
                }
            } else {
                Button(
                    onClick = {},
                    enabled = false,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text("Loading Google Play prices…")
                }
            }

            if (monthly != null) {
                Spacer(Modifier.height(8.dp))
                OutlinedButton(
                    onClick = { activity?.let { app.plus.launchPurchase(it, monthly) } },
                    enabled = !busy && activity != null,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text("${monthly.formattedPrice}/month")
                }
            }

            if (lifetime != null) {
                Spacer(Modifier.height(8.dp))
                OutlinedButton(
                    onClick = { activity?.let { app.plus.launchPurchase(it, lifetime) } },
                    enabled = !busy && activity != null,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text("Founding lifetime · ${lifetime.formattedPrice}")
                }
            }
        }

        Spacer(Modifier.height(12.dp))
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceEvenly,
        ) {
            TextButton(onClick = { app.plus.restore() }, enabled = !busy) {
                Text("Restore purchases")
            }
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

        if (BuildConfig.DEBUG) {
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

        Text(
            "Backup, restore, encryption and Free Up Space stay free. If Plus ends, your photos and Locked folder stay viewable and exportable. Manage or cancel anytime in Google Play.",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(top = 12.dp),
        )
    }
}

@Composable
private fun FeatureLine(icon: Int, title: String, subtitle: String, highlighted: Boolean = false) {
    val bg = if (highlighted) MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.35f)
    else MaterialTheme.colorScheme.surface.copy(alpha = 0f)
    Row(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(bg)
            .padding(vertical = 8.dp, horizontal = if (highlighted) 10.dp else 0.dp),
        horizontalArrangement = Arrangement.spacedBy(14.dp),
        verticalAlignment = Alignment.Top,
    ) {
        Icon(painterResource(icon), null, tint = MaterialTheme.colorScheme.primary)
        Column {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(title, style = MaterialTheme.typography.titleSmall)
                PlusBadge()
            }
            Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

private tailrec fun Context.findActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findActivity()
    else -> null
}
