package app.lelvo.android.settings

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.text.format.Formatter
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import app.lelvo.android.BuildConfig
import app.lelvo.android.R
import app.lelvo.android.shell.Messages
import app.lelvo.core.support.AppLog
import app.lelvo.core.support.Feedback
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

/** The iPhone app's links (iOS `AppLinks`), the same addresses. */
internal object AppLinks {
    const val REPOSITORY = "https://github.com/shahil-kv/Lelvo"
    const val FAQ = "https://github.com/shahil-kv/Lelvo/blob/main/docs/FAQ.md"
    const val PRIVACY = "https://lelvo.app/privacy"
    const val TERMS = "https://lelvo.app/terms"
    const val LICENSE = "https://www.gnu.org/licenses/gpl-3.0.html"
    const val DEVELOPER_NAME = "Shahil"
    const val DEVELOPER_EMAIL = "support@lelvo.app"
    /** The Lelvo group on Telegram: bugs, ideas and help, read by the founder. */
    const val COMMUNITY = "https://t.me/lelvo_chat"
    /** The Lelvo community on WhatsApp. */
    const val WHATSAPP_COMMUNITY = "https://chat.whatsapp.com/D9CeS2TPXwQ5HZU4QgffXi"
    const val DISCORD = "https://discord.gg/dGbG776T6P"
    /** Official Instagram page (tracking params stripped). */
    const val INSTAGRAM = "https://www.instagram.com/lelvo.app"
    /** Founder's X profile (tracking params stripped). */
    const val X_PROFILE = "https://x.com/shahileee"
    /**
     * The template pinned at the top of each topic. A message link opens its topic in Telegram, scrolled to the
     * template, just above where the user pastes. If those pinned messages are ever deleted, these need new numbers.
     */
    const val COMMUNITY_BUGS = "https://t.me/lelvo_chat/16"
    const val COMMUNITY_IDEAS = "https://t.me/lelvo_chat/18"
}

/** "0.1.0 (12)": the version and the build number, as About shows them (iOS `displayVersion`). */
internal val displayVersion: String get() = "${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})"

internal fun openLink(context: Context, url: String) {
    try {
        context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    } catch (_: ActivityNotFoundException) {
        Messages.show(Messages.Style.Failure, "No app can open this link", url)
    }
}

private fun copy(context: Context, label: String, text: String) {
    context.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText(label, text))
}

/**
 * Logs (iOS `LogsView`): what Lelvo wrote, newest at the bottom, kept for [AppLog.RETENTION_DAYS] days. Secrets are
 * removed as each line is written, so what shows here is what a share sends. Sharing always exports all retained days
 * in one tap, matching iOS.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun LogsScreen(onBack: () -> Unit) {
    BackHandler(onBack = onBack)
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var days by remember { mutableStateOf<List<AppLog.LogDay>>(emptyList()) }
    var selectedDay by remember { mutableStateOf<String?>(null) }
    var initialized by remember { mutableStateOf(false) }
    var lines by remember { mutableStateOf<List<String>?>(null) }
    var menuOpen by remember { mutableStateOf(false) }
    var exporting by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        val found = withContext(Dispatchers.IO) { AppLog.availableDays() }
        days = found
        selectedDay = found.firstOrNull()?.dateString
        initialized = true
    }
    LaunchedEffect(initialized, selectedDay) {
        if (!initialized) return@LaunchedEffect
        val day = selectedDay
        lines = withContext(Dispatchers.IO) {
            AppLog.contents(day = day).lines().filter { it.isNotBlank() }
        }
    }
    val list = rememberLazyListState()
    LaunchedEffect(lines) { lines?.let { if (it.isNotEmpty()) list.scrollToItem(it.lastIndex) } }
    val hasLogs = days.isNotEmpty() || !lines.isNullOrEmpty()
    val selectedLabel = remember(days, selectedDay) {
        val picked = selectedDay?.let { d -> days.firstOrNull { it.dateString == d } }
        if (picked != null) {
            "${picked.dateString} · ${Formatter.formatShortFileSize(context, picked.bytes)}"
        } else {
            val total = days.sumOf { it.bytes }
            val unit = if (days.size == 1) "day" else "days"
            "All (${days.size} $unit) · ${Formatter.formatShortFileSize(context, total)}"
        }
    }
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Logs") },
                navigationIcon = { IconButton(onClick = onBack) { Icon(painterResource(R.drawable.ic_arrow_back), contentDescription = "Back") } },
                actions = {
                    IconButton(
                        enabled = !exporting && hasLogs,
                        onClick = {
                            if (exporting) return@IconButton
                            exporting = true
                            scope.launch {
                                try {
                                    shareLogs(context)
                                } finally {
                                    exporting = false
                                }
                            }
                        },
                    ) {
                        Icon(painterResource(R.drawable.ic_send), contentDescription = "Share all logs")
                    }
                    IconButton(
                        enabled = hasLogs,
                        onClick = {
                            AppLog.clear()
                            days = emptyList()
                            selectedDay = null
                            lines = emptyList()
                            Messages.show(Messages.Style.Success, "Logs cleared")
                        },
                    ) { Icon(painterResource(R.drawable.ic_delete), contentDescription = "Clear logs") }
                },
            )
        },
    ) { padding ->
        Column(Modifier.fillMaxSize().padding(padding)) {
            Surface(tonalElevation = 1.dp, modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    if (days.isNotEmpty()) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Box {
                                FilterChip(
                                    selected = true,
                                    onClick = { menuOpen = true },
                                    label = {
                                        Text(selectedLabel, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                    },
                                    trailingIcon = {
                                        Icon(
                                            painterResource(R.drawable.ic_expand_more),
                                            contentDescription = "Select log day",
                                            modifier = Modifier.size(18.dp),
                                        )
                                    },
                                )
                                DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }) {
                                    days.forEach { day ->
                                        val size = Formatter.formatShortFileSize(context, day.bytes)
                                        DropdownMenuItem(
                                            text = { Text("${day.dateString} ($size)") },
                                            trailingIcon = if (selectedDay == day.dateString) {
                                                { Icon(painterResource(R.drawable.ic_check), contentDescription = null, modifier = Modifier.size(18.dp)) }
                                            } else null,
                                            onClick = {
                                                selectedDay = day.dateString
                                                menuOpen = false
                                            },
                                        )
                                    }
                                    if (days.size > 1) {
                                        HorizontalDivider()
                                        DropdownMenuItem(
                                            text = { Text("All (${days.size} days)") },
                                            trailingIcon = if (selectedDay == null) {
                                                { Icon(painterResource(R.drawable.ic_check), contentDescription = null, modifier = Modifier.size(18.dp)) }
                                            } else null,
                                            onClick = {
                                                selectedDay = null
                                                menuOpen = false
                                            },
                                        )
                                    }
                                }
                            }
                            Spacer(Modifier.weight(1f))
                            Text(
                                "Kept for ${AppLog.RETENTION_DAYS} days",
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                            )
                        }
                    }
                    Text(
                        Feedback.LOG_PRIVACY_NOTE,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
            HorizontalDivider()
            SelectionContainer(Modifier.fillMaxSize()) {
                LazyColumn(state = list, modifier = Modifier.fillMaxSize()) {
                    val shown = lines
                    if (shown != null && shown.isEmpty()) item { Footnote("No log entries yet.") }
                    if (shown != null) itemsIndexed(shown, key = { i, _ -> i }) { _, line ->
                        Text(
                            line, style = MaterialTheme.typography.bodySmall, fontFamily = FontFamily.Monospace,
                            modifier = Modifier.padding(horizontal = 16.dp, vertical = 1.dp),
                        )
                    }
                }
            }
        }
    }
}

/** The log as a file in the share folder (the only folder the FileProvider exposes), to the share sheet. */
private suspend fun shareLogs(context: Context) {
    val file = withContext(Dispatchers.IO) {
        File(context.cacheDir, "Share").apply { mkdirs() }.let { AppLog.export(File(it, "Lelvo-log.txt")) }
    } ?: run { Messages.show(Messages.Style.Failure, "Couldn't share the logs", "Try again."); return }
    val uri = FileProvider.getUriForFile(context, "${context.packageName}.share", file)
    val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_STREAM, uri)
        .putExtra(Intent.EXTRA_SUBJECT, "Lelvo logs").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    context.startActivity(Intent.createChooser(send, "Share logs").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
}

/** Bug email with the redacted log attached when the mail app accepts ACTION_SEND. */
private suspend fun emailBugWithLog(context: Context, onNoMail: () -> Unit) {
    val draft = Feedback.draft(Feedback.Kind.Bug, "Lelvo", AppLinks.DEVELOPER_NAME, feedbackEnvironment)
    val subject = Feedback.subject(Feedback.Kind.Bug, "Lelvo")
    val file = withContext(Dispatchers.IO) {
        File(context.cacheDir, "Share").apply { mkdirs() }.let { AppLog.export(File(it, "Lelvo-log.txt")) }
    }
    if (file == null) {
        try {
            context.startActivity(
                Intent(Intent.ACTION_SENDTO, Uri.parse(Feedback.mailUrl(AppLinks.DEVELOPER_EMAIL, subject, draft)))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        } catch (_: ActivityNotFoundException) {
            onNoMail()
        }
        return
    }
    val uri = FileProvider.getUriForFile(context, "${context.packageName}.share", file)
    val send = Intent(Intent.ACTION_SEND).setType("text/plain")
        .putExtra(Intent.EXTRA_EMAIL, arrayOf(AppLinks.DEVELOPER_EMAIL))
        .putExtra(Intent.EXTRA_SUBJECT, subject)
        .putExtra(Intent.EXTRA_TEXT, draft)
        .putExtra(Intent.EXTRA_STREAM, uri)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    try {
        context.startActivity(Intent.createChooser(send, "Email ${AppLinks.DEVELOPER_NAME}").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    } catch (_: ActivityNotFoundException) {
        onNoMail()
    }
}

private val feedbackEnvironment: Feedback.Environment
    get() = Feedback.Environment(
        app = "Android", version = displayVersion,
        device = listOf(Build.MANUFACTURER.replaceFirstChar { it.uppercase() }, Build.MODEL).distinct().joinToString(" "),
        os = "Android ${Build.VERSION.RELEASE}",
    )

/**
 * Report a problem / Suggest a feature (iOS `FeedbackView`): what helps, then an email to the developer or a GitHub
 * issue. Both open with the app version and phone filled in; the user sends it themselves.
 */
@Composable
internal fun FeedbackScreen(kind: Feedback.Kind, onLogs: () -> Unit, onBack: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val bug = kind == Feedback.Kind.Bug
    fun copyAddress(noMailApp: Boolean = false) {
        copy(context, "Email address", AppLinks.DEVELOPER_EMAIL)
        Messages.show(Messages.Style.Info, if (noMailApp) "No mail app is set up. The address is copied." else "Address copied")
    }
    SettingsPage(if (bug) "Report a problem" else "Suggest a feature", onBack) {
        Text(
            "You're writing to ${AppLinks.DEVELOPER_NAME}, the one person who builds Lelvo. I read every message myself, so " +
                "a reply can take a little while, but I'll get back to you as soon as I can.",
            modifier = Modifier.padding(16.dp),
        )
        SectionDivider()
        SectionHeader(if (bug) "What helps me fix it" else "What helps")
        if (bug) {
            SettingRow("What you were doing, and what you expected", icon = R.drawable.ic_info_outline)
            SettingRow("What happened instead", icon = R.drawable.ic_error)
            SettingRow("A screen recording or screenshots", icon = R.drawable.ic_image)
            SettingRow("Your log file (attached when you email or share)", icon = R.drawable.ic_description)
            SettingRow("Preview or share logs yourself", icon = R.drawable.ic_description, onClick = onLogs)
            Footnote("${Feedback.LOG_HELP_NOTE} ${Feedback.LOG_PRIVACY_NOTE}")
        } else {
            SettingRow("What you'd like Lelvo to do", icon = R.drawable.ic_auto_awesome)
            SettingRow("Why it would help you", icon = R.drawable.ic_favorite_border)
            SettingRow("A screenshot or sketch, if it helps", icon = R.drawable.ic_image)
        }
        SectionDivider()
        SectionHeader("Send it")
        SettingRow(
            "Post in the Lelvo group",
            if (bug) "Copies your report, opens Bugs in Telegram, and shares the log to attach."
            else "Opens Feature ideas in Telegram with your idea copied. Paste it there.",
            icon = R.drawable.ic_chat,
        ) {
            copy(context, if (bug) "Bug report" else "Feature idea", Feedback.groupPost(kind, "Lelvo", feedbackEnvironment))
            if (bug) {
                Messages.show(Messages.Style.Info, "Report copied", "Paste it in the group, then attach the log file.")
                scope.launch { shareLogs(context) }
            } else {
                Messages.show(Messages.Style.Info, "Idea copied", "Paste it in the group and send.")
            }
            openLink(context, if (bug) AppLinks.COMMUNITY_BUGS else AppLinks.COMMUNITY_IDEAS)
        }
        SettingRow(
            "Email ${AppLinks.DEVELOPER_NAME}",
            if (bug) "${AppLinks.DEVELOPER_EMAIL}. Includes the log when your mail app accepts attachments."
            else AppLinks.DEVELOPER_EMAIL,
            icon = R.drawable.ic_mail,
        ) {
            if (bug) scope.launch { emailBugWithLog(context, onNoMail = { copyAddress(noMailApp = true) }) }
            else {
                val url = Feedback.mailUrl(
                    AppLinks.DEVELOPER_EMAIL, Feedback.subject(kind, "Lelvo"),
                    Feedback.draft(kind, "Lelvo", AppLinks.DEVELOPER_NAME, feedbackEnvironment),
                )
                try {
                    context.startActivity(Intent(Intent.ACTION_SENDTO, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                } catch (_: ActivityNotFoundException) {
                    copyAddress(noMailApp = true)
                }
            }
        }
        Footnote(
            "Both come with your app version and phone model filled in, nothing else. Everyone in the group can read what " +
                "you post there. By email only ${AppLinks.DEVELOPER_NAME} reads it, and sees your email address.",
        )
    }
}

/** About (iOS `AboutView`). */
@Composable
internal fun AboutScreen(
    onFeedback: (Feedback.Kind) -> Unit,
    onLogs: () -> Unit,
    onAcknowledgements: () -> Unit,
    onBack: () -> Unit,
) {
    val context = LocalContext.current
    SettingsPage("About", onBack) {
        SettingRow("Version", displayVersion)
        Text(
            "Lelvo backs up your photos to your own private storage, end-to-end encrypted. No servers, no analytics, no ads.",
            modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
        )
        SectionDivider()
        SectionHeader("Legal and diagnostics")
        SettingRow("Privacy policy", icon = R.drawable.ic_lock) { openLink(context, AppLinks.PRIVACY) }
        SettingRow("Terms of use", icon = R.drawable.ic_description) { openLink(context, AppLinks.TERMS) }
        SettingRow("Logs", icon = R.drawable.ic_description, showChevron = true, onClick = onLogs)
        SectionDivider()
        SectionHeader("Free and open source")
        Text(
            "Lelvo is free software: you can redistribute it and modify it under the terms of the GNU General Public " +
                "License, version 3. It comes with no warranty.",
            modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
        )
        SettingRow("Source code", icon = R.drawable.ic_code) { openLink(context, AppLinks.REPOSITORY) }
        SettingRow("GNU General Public License v3.0", icon = R.drawable.ic_description) { openLink(context, AppLinks.LICENSE) }
        SettingRow("Acknowledgements", icon = R.drawable.ic_favorite_border, onClick = onAcknowledgements)
        SectionDivider()
        SectionHeader("Telegram")
        Footnote("Lelvo uses the Telegram API. It isn't made, endorsed or supported by Telegram.")
        SectionHeader("Google Drive")
        Footnote("Lelvo uses the Google Drive API with access only to files it creates. It isn't made, endorsed or supported by Google.")
    }
}

/** Third-party code inside the Android app and its licences (NOTICE.md lists the same). */
private val ACKNOWLEDGEMENTS = listOf(
    Triple("TDLib", "Telegram's client library: sign-in, uploads, downloads. Boost Software License 1.0.", "https://github.com/tdlib/td/blob/master/LICENSE_1_0.txt"),
    Triple("OpenSSL", "Cryptography inside TDLib. Apache License 2.0.", "https://www.openssl.org/source/license.html"),
    Triple("argon2kt", "Passphrase key derivation (Argon2id). MIT License.", "https://github.com/lambdapioneer/argon2kt/blob/main/LICENSE"),
    Triple("Argon2 reference implementation", "Inside argon2kt. CC0 1.0 or Apache License 2.0.", "https://github.com/P-H-C/phc-winner-argon2/blob/master/LICENSE"),
    Triple("Android Jetpack", "Compose, Material 3, Room, WorkManager, Media3 (ExoPlayer, Transformer) and AndroidX. Apache License 2.0.", "https://www.apache.org/licenses/LICENSE-2.0"),
    Triple("Kotlin and kotlinx", "The language, coroutines and serialization. Apache License 2.0.", "https://www.apache.org/licenses/LICENSE-2.0"),
    Triple("Coil", "Loading thumbnails and photos. Apache License 2.0.", "https://github.com/coil-kt/coil/blob/main/LICENSE.txt"),
    Triple("Telephoto", "Zooming into photos. Apache License 2.0.", "https://github.com/saket/telephoto/blob/trunk/LICENSE.txt"),
    Triple("ThumbHash", "Placeholder previews, © 2023 Evan Wallace. MIT License.", "https://github.com/evanw/thumbhash/blob/main/LICENSE.md"),
    Triple("MapLibre Native", "Map view for photo places. BSD 2-Clause License.", "https://github.com/maplibre/maplibre-native/blob/main/LICENSE.md"),
    Triple("Google ML Kit", "On-device image labelling for search and Memories. Google APIs Terms of Service.", "https://developers.google.com/ml-kit/terms"),
    Triple("Google Play services Auth", "Google Drive sign-in (drive.file scope only). Google APIs Terms of Service.", "https://developers.google.com/terms"),
)

@Composable
internal fun AcknowledgementsScreen(onBack: () -> Unit) {
    val context = LocalContext.current
    SettingsPage("Acknowledgements", onBack) {
        ACKNOWLEDGEMENTS.forEach { (name, detail, url) -> SettingRow(name, detail) { openLink(context, url) } }
        Footnote("Tap a name to read its licence.")
    }
}
