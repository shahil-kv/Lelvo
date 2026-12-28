package app.lelvo.android.library

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.autofill.ContentType
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalAutofillManager
import androidx.compose.ui.semantics.contentType
import app.lelvo.android.shell.Messages
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.R
import app.lelvo.android.onboarding.OnboardingField
import app.lelvo.android.onboarding.OnboardingPage
import app.lelvo.android.onboarding.PrimaryButton
import app.lelvo.android.settings.PlusPaywallSheet
import app.lelvo.android.ui.PlusBadge
import app.lelvo.android.ui.theme.LaunchColor
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.core.backup.MultiCopyPlan
import app.lelvo.core.crypto.Passphrase
import app.lelvo.core.crypto.RecoveryKey
import app.lelvo.core.format.LibraryNames
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.StorageError
import app.lelvo.core.support.StorageWords
import app.lelvo.data.LibraryException
import app.lelvo.data.LibraryScanner
import app.lelvo.data.LibraryService
import app.lelvo.data.LibraryService.ChannelChoice
import app.lelvo.data.PlusFeature
import app.lelvo.data.PlusReleaseFlags
import app.lelvo.data.PlusStore
import app.lelvo.telegram.TelegramException
import java.io.File
import java.text.NumberFormat
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private fun Throwable.sentence(): String = when (this) {
    is LibraryException -> message.orEmpty()
    is StorageError -> userMessage
    is TelegramException -> friendly
    else -> "Something went wrong. Try again."
}

/**
 * The library half of iOS `OnboardingModel`: searching, choosing, renaming, creating and unlocking for either
 * Telegram or Google Drive. With no [library] it's the debug preview.
 */
@Stable
class LibrarySetup(
    private val library: LibraryService?,
    private val scope: CoroutineScope,
    private val scanner: LibraryScanner? = null,
    /** Links what the scan found to the photos on this phone (iOS `relinkRestoredItems` after the restore scan). */
    val relink: suspend () -> Unit = {},
    /** Runs before creating a new library (stops active backup and flushes pending notes; never wipes the old index yet). */
    private val beforeCreate: suspend () -> Unit = {},
    /** Runs after a new library is created on remote storage (saves outgoing choices, clears old index and reader caches). */
    private val afterCreate: suspend (previousLocationKey: String?) -> Unit = {},
    /** Runs before switching to an existing library (non-destructive preparation). */
    private val beforeChoose: suspend () -> Unit = {},
    /** Runs after selecting an existing library succeeds (saves outgoing choices, clears old index and reader caches). */
    private val afterChoose: suspend (previousLocationKey: String?) -> Unit = {},
    private val staging: File = File(System.getProperty("java.io.tmpdir", "/tmp"), "lelvo-staging"),
) {
    /** True when setting up or opening a Google Drive library; false for Telegram. */
    var forDrive by mutableStateOf(library?.usesTelegram == false)
    val words: StorageWords get() = StorageWords(if (forDrive) StorageKind.OwnCloud else StorageKind.Telegram)

    var channels by mutableStateOf<List<ChannelChoice>>(emptyList())
        private set
    var loading by mutableStateOf(false)
        private set
    var busy by mutableStateOf(false)
        private set
    var error by mutableStateOf<String?>(null)
    var selectedId by mutableStateOf<Long?>(null)
    var newName by mutableStateOf(LibraryNames.DEFAULT)
    var passphrase by mutableStateOf("")
    var confirm by mutableStateOf("")
    var acknowledged by mutableStateOf(false)

    /** Files found so far by the scan after unlocking. */
    var scanned by mutableIntStateOf(0)
        private set
    /** The scan is done (or wasn't needed, for a new library): the photos step is next. */
    var scanDone by mutableStateOf(false)
        private set
    /** What the scan found, at the start of the photos step's line (iOS `info`). */
    var found by mutableStateOf<String?>(null)
        private set
    /** True when the initial restore returned the first batch and older pages are still loading in the background. */
    var restoringMore by mutableStateOf(false)
        private set
    private var scanJob: Job? = null

    val libraries: List<ChannelChoice> get() = channels.filter { it.isLibrary }

    val needsHeaderUpgrade: Boolean get() = library?.needsHeaderUpgrade == true

    val newPassphraseProblem: String? get() = passphraseProblem(passphrase, confirm, acknowledged)

    private fun found(list: List<ChannelChoice>) {
        channels = list
        // "Lelvo Library 2" when "Lelvo Library" exists, unless the name was already changed by hand.
        if (newName.startsWith(LibraryNames.DEFAULT)) newName = LibraryNames.unused(LibraryNames.DEFAULT, list.map { it.title })
    }

    fun load() {
        if (loading) return
        val library = library ?: return
        loading = true
        busy = false
        scope.launch {
            if (forDrive) {
                try {
                    found(library.driveChoices())
                    error = null
                } catch (e: Exception) {
                    error = e.sentence()
                }
            } else {
                // Right after sign-in Telegram may still be syncing the chat list: retry before concluding there's no library.
                for (attempt in 0..2) {
                    try {
                        found(library.candidateChannels())
                        error = null
                        if (channels.any { it.isLibrary } || attempt == 2) break
                    } catch (e: Exception) {
                        error = e.sentence()
                    }
                    delay(2_000)
                }
            }
            loading = false
        }
    }

    private fun run(work: suspend () -> Unit) {
        if (busy) return
        busy = true
        error = null
        scope.launch {
            try { work() } catch (e: Exception) { error = e.sentence() } finally { busy = false }
        }
    }

    fun choose(c: ChannelChoice, then: () -> Unit) = run {
        val previousKey = library?.location?.key
        beforeChoose()
        val driveLib = c.drive
        if (library == null) {
            delay(600)
        } else if (driveLib != null) {
            library.useExistingDrive(driveLib)
        } else {
            library.useExisting(c.id)
        }
        afterChoose(previousKey)
        then()
    }

    fun rename(c: ChannelChoice, title: String) = run {
        val library = library
        if (library == null) {
            found(channels.map { if (it.id == c.id) it.copy(title = title.trim().take(128)) else it })
        } else {
            val driveLib = c.drive
            if (driveLib != null) {
                library.renameDrive(driveLib.folderId, title)
                found(library.driveChoices())
            } else {
                library.rename(c.id, title)
                found(library.candidateChannels())
            }
        }
    }

    fun create(then: (RecoveryKey) -> Unit) = run {
        val previousKey = library?.location?.key
        beforeCreate()
        val name = newName.trim().take(128).ifEmpty { LibraryNames.DEFAULT }
        val key = when {
            library == null -> RecoveryKey.random().also { delay(1_500) }
            forDrive -> library.createDriveLibrary(name, passphrase, staging)
            else -> library.createLibrary(name, passphrase)
        }
        afterCreate(previousKey)
        passphrase = ""; confirm = ""; acknowledged = false
        // A new library is empty: nothing to scan.
        scanDone = true
        found = null
        then(key)
    }

    fun unlock(then: () -> Unit) = run {
        if (library == null) { delay(1_000); throw LibraryException.wrongPassphrase }
        library.unlock(passphrase)
        passphrase = ""
        then()
    }

    fun resetPassphrase(recoveryKey: String, newPassphrase: String, then: () -> Unit) = run {
        if (library == null) { delay(1_000); throw LibraryException.wrongRecoveryKey }
        library.resetPassphrase(recoveryKey, newPassphrase)
        passphrase = ""
        then()
    }

    /** Reads the first batch of the library into the index so the timeline opens fast, then continues in the background. */
    fun scan() {
        if (scanDone || scanJob?.isActive == true) return
        error = null
        scanned = 0
        restoringMore = false
        scanJob = scope.launch {
            try {
                if (scanner != null) {
                    val result = scanner.scanInitial(onBackgroundBatch = { relink() }) { n -> scope.launch { scanned = n } }
                    relink()
                    restoringMore = result.continuingInBackground
                    val items = maxOf(result.summary.items, result.summary.messages)
                    found = when {
                        result.continuingInBackground ->
                            "Found ${NumberFormat.getIntegerInstance().format(items)}+ files so far. The rest of your library will finish restoring while you browse."
                        result.summary.items == 0 -> "Your library is empty: a fresh start."
                        else -> "Found ${NumberFormat.getIntegerInstance().format(result.summary.items)} ${if (result.summary.items == 1) "item" else "items"} in your library."
                    }
                } else {
                    for (i in 1..40) { delay(50); scanned = i * 31 }
                    found = "Found 1,240 items in your library."
                }
                scanDone = true
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = e.sentence()
            }
        }
    }

    companion object {
        /** Why the passphrase isn't ready yet (null = ready). Compared as it'll be used (NFC), like iOS. */
        fun passphraseProblem(passphrase: String, confirm: String, acknowledged: Boolean): String? {
            val p = java.text.Normalizer.normalize(Passphrase.normalized(passphrase), java.text.Normalizer.Form.NFC)
            val c = java.text.Normalizer.normalize(Passphrase.normalized(confirm), java.text.Normalizer.Form.NFC)
            if (p.trim() != p) return "Remove spaces at the start or end so typing it later always matches."
            if (p.isBlank() || p.codePointCount(0, p.length) < 10) return "Use at least 10 characters. A few random words work well."
            if (p != c) return "The passphrases don't match."
            if (!acknowledged) return "Confirm you understand that losing both the passphrase and the recovery key means losing your photos."
            return null
        }

        /** Debug preview: `found`, `found2`, `none`, `error`, `searching`, `scanning` or `photos`. */
        fun preview(kind: String, scope: CoroutineScope) = LibrarySetup(null, scope).apply {
            when (kind) {
                "found" -> found(listOf(ChannelChoice(1, "Lelvo Library", true, true)))
                "found2" -> found(listOf(ChannelChoice(1, "Lelvo Library", true, true), ChannelChoice(2, "Family photos", true, false)))
                "error" -> error = "Couldn't reach Telegram. Check your connection and try again."
                "searching" -> loading = true
                "photos" -> { found = "Found 1,240 items in your library."; scanDone = true }
            }
        }
    }
}

/** One clear decision: restore the library we found, or create one. Everything else is a secondary link (iOS `LibraryScreen`). */
@Composable
fun LibraryScreen(
    setup: LibrarySetup,
    onChosen: () -> Unit,
    onCreated: (RecoveryKey) -> Unit,
    onSignOut: () -> Unit,
    app: LelvoApp? = null,
) {
    var creating by rememberSaveable { mutableStateOf(false) }
    var renaming by remember { mutableStateOf<ChannelChoice?>(null) }
    var showPlusPaywall by remember { mutableStateOf(false) }
    val isPlus = if (app != null) app.plus.isPlus.collectAsState().value else false
    LaunchedEffect(Unit) { setup.load() }
    val libraries = setup.libraries
    val haptics = LocalHapticFeedback.current
    val needsPlusToCreate = app != null && PlusStore.OFFERED && PlusReleaseFlags.MULTIPLE_LIBRARIES &&
        !MultiCopyPlan.canCreateAdditionalLibrary(libraries.size, isPlus)

    when {
        creating -> NewLibraryPage(setup, onBack = { creating = false }, onCreated = { creating = false; onCreated(it) })
        setup.loading && libraries.isEmpty() -> Searching(setup.forDrive)
        setup.error != null && libraries.isEmpty() -> OnboardingPage(
            icon = R.drawable.ic_wifi_off,
            title = if (setup.forDrive) "Couldn't check your Google Drive" else "Couldn't check your channels",
            subtitle = "We need to look for an existing library before creating a new one.",
            error = setup.error,
            button = PrimaryButton("Try again", enabled = true) { setup.load() },
        ) { SecondaryLinks(setup, showCreate = false, needsPlusToCreate = false, onCreate = {}, onSignOut = onSignOut) }
        libraries.isNotEmpty() -> {
            val chosen = libraries.firstOrNull { it.id == setup.selectedId } ?: libraries[0]
            val foundSubtitle = if (libraries.size == 1) {
                "We found your library in ${setup.words.yourPlace}. Restore it to see everything you've backed up."
            } else {
                "We found ${libraries.size} libraries in ${setup.words.yourPlace}. Choose the one to use on this phone."
            }
            OnboardingPage(
                icon = R.drawable.ic_cloud_done, title = "Welcome back",
                subtitle = foundSubtitle,
                error = setup.error, busy = setup.busy,
                button = PrimaryButton("Restore “${chosen.title}”", enabled = true) { setup.choose(chosen, onChosen) },
            ) {
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    libraries.forEach { c ->
                        LibraryCard(
                            title = c.title, encrypted = c.encrypted, selected = c.id == chosen.id,
                            onRename = { renaming = c },
                            onClick = { haptics.performHapticFeedback(HapticFeedbackType.SegmentTick); setup.selectedId = c.id },
                        )
                    }
                    SecondaryLinks(
                        setup = setup,
                        showCreate = true,
                        needsPlusToCreate = needsPlusToCreate,
                        onCreate = {
                            if (needsPlusToCreate) showPlusPaywall = true else creating = true
                        },
                        onSignOut = onSignOut,
                    )
                }
            }
        }
        // First time: one library is made for you. Every new library is end-to-end encrypted.
        else -> {
            val autofillManager = LocalAutofillManager.current
            OnboardingPage(
                icon = R.drawable.ic_verified_user, title = "Your library",
                subtitle = setup.words.createLibraryDescription,
                error = setup.error, busy = setup.busy,
                button = PrimaryButton(
                    "Create my library", enabled = setup.newPassphraseProblem == null && setup.newName.isNotBlank(),
                    busyTitle = "Locking your library…",
                ) { setup.create { autofillManager?.commit(); onCreated(it) } },
            ) {
                Column(verticalArrangement = Arrangement.spacedBy(18.dp)) {
                    NameRow(setup)
                    PassphraseSetup(setup)
                    SecondaryLinks(setup, showCreate = false, needsPlusToCreate = false, onCreate = {}, onSignOut = onSignOut)
                }
            }
        }
    }

    renaming?.let { c -> RenameDialog(c.title, onDismiss = { renaming = null }, onSave = { setup.rename(c, it); renaming = null }) }
    if (showPlusPaywall && app != null) {
        PlusPaywallSheet(
            app = app,
            feature = PlusFeature.MultipleLibraries,
            onDismiss = { showPlusPaywall = false },
        )
    }
}

/** iOS shows a sheet over "Welcome back"; here it's a page of its own, and Back closes it. */
@Composable
internal fun NewLibraryPage(setup: LibrarySetup, onBack: () -> Unit, onCreated: (RecoveryKey) -> Unit) {
    BackHandler(enabled = !setup.busy, onBack = onBack)
    val autofillManager = LocalAutofillManager.current
    OnboardingPage(
        icon = R.drawable.ic_add_circle, title = "New library",
        subtitle = "A new, empty library is created next to your current one.",
        onBack = onBack, error = setup.error, busy = setup.busy,
        button = PrimaryButton(
            "Create library", enabled = setup.newPassphraseProblem == null && setup.newName.isNotBlank(),
            busyTitle = "Locking your library…",
        ) { setup.create { autofillManager?.commit(); onCreated(it) } },
    ) {
        Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
            OnboardingField("Library name", setup.newName, { setup.newName = it })
            PassphraseSetup(setup)
        }
    }
}

@Composable
private fun Searching(forDrive: Boolean) {
    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        Column(
            Modifier.fillMaxSize().padding(24.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(18.dp, Alignment.CenterVertically),
        ) {
            CircularProgressIndicator(Modifier.size(40.dp), color = MaterialTheme.colorScheme.onSurfaceVariant)
            Text("Looking for your library…", style = MaterialTheme.typography.titleLarge.copy(fontWeight = FontWeight.SemiBold))
            Text(
                StorageWords(if (forDrive) StorageKind.OwnCloud else StorageKind.Telegram).checkingPlace,
                style = MaterialTheme.typography.bodyLarge,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

/** The name is filled in for you; renaming is one tap away and can be done later too. */
@Composable
private fun NameRow(setup: LibrarySetup) {
    var editing by rememberSaveable { mutableStateOf(false) }
    if (editing) {
        OnboardingField("Library name", setup.newName, { setup.newName = it }, autofocus = true, onSubmit = { editing = false })
    } else Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(
            Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(Lelvo.colors.fill).padding(horizontal = 16.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(Modifier.weight(1f)) {
                Text("Name", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Text(setup.newName, style = MaterialTheme.typography.bodyLarge.copy(fontWeight = FontWeight.SemiBold), maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            TextButton(onClick = { editing = true }) { Text("Rename", color = Lelvo.colors.accent, fontWeight = FontWeight.SemiBold) }
        }
        Text("You can rename it any time in Settings.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun SecondaryLinks(
    setup: LibrarySetup,
    showCreate: Boolean,
    needsPlusToCreate: Boolean,
    onCreate: () -> Unit,
    onSignOut: () -> Unit,
) {
    Column(Modifier.padding(top = 4.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        if (showCreate) {
            LinkRow(
                icon = R.drawable.ic_add_circle,
                title = "Start a new library instead",
                enabled = !setup.busy,
                showPlusBadge = needsPlusToCreate,
                onClick = onCreate,
            )
        }
        LinkRow(
            icon = R.drawable.ic_account_circle,
            title = if (setup.forDrive) "Use a different Google account" else "Use a different Telegram account",
            enabled = !setup.busy,
            onClick = onSignOut,
        )
    }
}

@Composable
private fun LinkRow(
    icon: Int,
    title: String,
    enabled: Boolean,
    showPlusBadge: Boolean = false,
    onClick: () -> Unit,
) {
    val tint = if (enabled) Lelvo.colors.accent else MaterialTheme.colorScheme.onSurfaceVariant
    Row(
        Modifier.clip(RoundedCornerShape(8.dp)).clickable(enabled = enabled, role = Role.Button, onClick = onClick).padding(vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(painterResource(icon), null, Modifier.size(20.dp), tint = tint)
        Spacer(Modifier.width(8.dp))
        Text(title, style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Medium), color = tint)
        if (showPlusBadge) {
            Spacer(Modifier.width(8.dp))
            PlusBadge()
        }
    }
}

private val brandVioletTop = Color(0xFF6B2CF5)

/** A library as a selectable card: name, encrypted or not, and a rename button when selected (iOS `LibraryCard`). */
@Composable
fun LibraryCard(
    title: String,
    encrypted: Boolean,
    selected: Boolean = false,
    badge: String? = null,
    onRename: (() -> Unit)? = null,
    onClick: (() -> Unit)? = null,
) {
    val shape = RoundedCornerShape(20.dp)
    val accent = Lelvo.colors.accent
    Row(
        Modifier.fillMaxWidth().clip(shape)
            .background(if (selected) Lelvo.colors.fillStrong else Lelvo.colors.fill)
            .border(1.5.dp, if (selected) accent else Color.Transparent, shape)
            .then(if (onClick != null) Modifier.clickable(role = Role.RadioButton, onClick = onClick) else Modifier)
            .semantics(mergeDescendants = onRename == null) { this.selected = selected }
            .padding(16.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            Modifier.size(52.dp).clip(RoundedCornerShape(15.dp)).then(
                if (encrypted) {
                    Modifier.background(Brush.linearGradient(listOf(brandVioletTop, LaunchColor)))
                } else {
                    Modifier.background(Lelvo.colors.surfaceHigh)
                },
            ),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                painterResource(if (encrypted) R.drawable.ic_verified_user else R.drawable.ic_photo_library),
                null,
                Modifier.size(24.dp),
                tint = if (encrypted) Color.White else MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Spacer(Modifier.width(14.dp))
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(title, style = MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.SemiBold), maxLines = 1,
                    overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                if (badge != null) {
                    Spacer(Modifier.width(6.dp))
                    Text(badge, style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.Bold), color = accent,
                        modifier = Modifier.clip(CircleShape).background(accent.copy(alpha = 0.25f)).padding(horizontal = 7.dp, vertical = 2.dp))
                }
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(painterResource(R.drawable.ic_lock), null, Modifier.size(12.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                Spacer(Modifier.width(4.dp))
                Text(if (encrypted) "End-to-end encrypted" else "Standard · private channel",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        if (selected && onRename != null) {
            Box(
                Modifier.size(34.dp).clip(CircleShape).background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.1f))
                    .clickable(role = Role.Button, onClick = onRename).semantics { contentDescription = "Rename $title" },
                contentAlignment = Alignment.Center,
            ) { Icon(painterResource(R.drawable.ic_edit), null, Modifier.size(16.dp)) }
            Spacer(Modifier.width(10.dp))
        }
        Icon(
            painterResource(if (selected) R.drawable.ic_check_circle else R.drawable.ic_circle_outline), null, Modifier.size(24.dp),
            tint = if (selected) accent else MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@Composable
private fun RenameDialog(current: String, onDismiss: () -> Unit, onSave: (String) -> Unit) {
    var text by rememberSaveable { mutableStateOf(current) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Rename library") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text("Only the name changes. Your photos stay where they are.")
                OutlinedTextField(text, { text = it }, singleLine = true, label = { Text("Name") })
            }
        },
        confirmButton = { TextButton(onClick = { onSave(text) }, enabled = text.isNotBlank()) { Text("Save") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}

/**
 * Hidden username field paired with `ContentType.NewPassword` so Android Autofill / Google Password Manager
 * reliably offers to save the library's passphrase under the library name (matching iOS `PassphraseSetup`).
 */
@Composable
private fun HiddenLibraryUsername(account: String) {
    BasicTextField(
        value = account.trim().ifEmpty { LibraryNames.DEFAULT },
        onValueChange = {},
        readOnly = true,
        singleLine = true,
        modifier = Modifier
            .size(1.dp)
            .alpha(0.01f)
            .semantics { contentType = ContentType.Username },
    )
}

/** The passphrase for a new library, with the warning that has to be ticked (iOS `PassphraseSetup`). */
@Composable
fun PassphraseSetup(setup: LibrarySetup) {
    Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            HiddenLibraryUsername(setup.newName)
            OnboardingField("Passphrase (10+ characters)", setup.passphrase, { setup.passphrase = it }, secure = true, autofill = ContentType.NewPassword)
            OnboardingField("Repeat passphrase", setup.confirm, { setup.confirm = it }, secure = true, autofill = ContentType.NewPassword)
            val problem = LibrarySetup.passphraseProblem(setup.passphrase, setup.confirm, acknowledged = true)
            if (problem != null && setup.passphrase.isNotEmpty()) {
                Text(problem, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        RiskWarning(setup.acknowledged) { setup.acknowledged = it }
    }
}

/**
 * Three short lines and a tick that has to be tapped. A paragraph next to a switch read like terms and conditions on
 * iOS: people flipped the switch without reading it, and this is the one thing they must know.
 */
@Composable
private fun RiskWarning(acknowledged: Boolean, onChange: (Boolean) -> Unit) {
    val tint = if (acknowledged) Lelvo.colors.green else Lelvo.colors.orange
    val haptics = LocalHapticFeedback.current
    val shape = RoundedCornerShape(18.dp)
    Column(
        Modifier.fillMaxWidth().clip(shape).background(tint.copy(alpha = 0.1f)).border(1.dp, tint.copy(alpha = 0.35f), shape).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(painterResource(R.drawable.ic_verified_user), null, Modifier.size(20.dp), tint = tint)
            Spacer(Modifier.width(8.dp))
            Text("Only you can unlock your photos", style = MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.SemiBold))
        }
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Point(R.drawable.ic_key, tint, buildAnnotatedString { append("Your passphrase opens your library on every device.") })
            Point(R.drawable.ic_password, tint, buildAnnotatedString { append("Next you'll get a recovery key, for when you forget it.") })
            Point(R.drawable.ic_warning, tint, buildAnnotatedString {
                withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { append("Lose both, and your photos are gone for good.") }
                append(" Nobody can reset them. Not Lelvo, not your storage provider.")
            })
        }
        Row(
            Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp))
                .background(if (acknowledged) Lelvo.colors.green.copy(alpha = 0.14f) else MaterialTheme.colorScheme.onSurface.copy(alpha = 0.06f))
                .clickable(role = Role.Checkbox) {
                    haptics.performHapticFeedback(if (acknowledged) HapticFeedbackType.ToggleOff else HapticFeedbackType.ToggleOn)
                    onChange(!acknowledged)
                }
                .semantics { selected = acknowledged }
                .padding(12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                painterResource(if (acknowledged) R.drawable.ic_check_circle else R.drawable.ic_circle_outline), null, Modifier.size(26.dp),
                tint = if (acknowledged) Lelvo.colors.green else MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Spacer(Modifier.width(10.dp))
            Text(
                "I understand. I'll keep both safe.",
                style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.SemiBold),
                color = if (acknowledged) Lelvo.colors.green else MaterialTheme.colorScheme.onSurface,
            )
        }
    }
}

@Composable
private fun Point(icon: Int, tint: Color, text: androidx.compose.ui.text.AnnotatedString) {
    Row(Modifier.semantics(mergeDescendants = true) {}) {
        Icon(painterResource(icon), null, Modifier.padding(top = 2.dp).size(18.dp), tint = tint)
        Spacer(Modifier.width(10.dp))
        Text(text, style = MaterialTheme.typography.bodyMedium)
    }
}

/** Unlocks an encrypted library with its passphrase or recovery key (iOS `unlock`). Back chooses another library. */
@Composable
fun UnlockScreen(setup: LibrarySetup, onUnlocked: () -> Unit, onBack: () -> Unit) {
    var resetting by rememberSaveable { mutableStateOf(false) }
    if (resetting) {
        ResetPassphrasePage(
            setup = setup,
            onBack = { setup.error = null; resetting = false },
            onReset = { resetting = false; onUnlocked() },
        )
        return
    }
    BackHandler(enabled = !setup.busy, onBack = onBack)
    val submit = { if (setup.passphrase.isNotEmpty()) setup.unlock(onUnlocked) }
    OnboardingPage(
        icon = R.drawable.ic_verified_user, title = "Unlock your library",
        subtitle = "This library is end-to-end encrypted. Enter its passphrase, or reset it with your recovery key.",
        onBack = if (setup.busy) null else onBack, error = setup.error, busy = setup.busy,
        button = PrimaryButton("Unlock", enabled = setup.passphrase.isNotEmpty(), busyTitle = "Unlocking…") { submit() },
    ) {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            OnboardingField("Passphrase or recovery key", setup.passphrase, { setup.passphrase = it }, secure = true, autofill = ContentType.Password, autofocus = true, onSubmit = { submit() })
            LinkRow(R.drawable.ic_key, "Forgot passphrase?", !setup.busy) {
                setup.error = null
                resetting = true
            }
        }
    }
}

/**
 * Resets a forgotten passphrase using the library's 52-character recovery key (iOS `ResetPassphraseSheet`),
 * updating the library header and leaving the library unlocked on this phone.
 */
@Composable
private fun ResetPassphrasePage(setup: LibrarySetup, onBack: () -> Unit, onReset: () -> Unit) {
    BackHandler(enabled = !setup.busy, onBack = onBack)
    var recoveryKey by rememberSaveable { mutableStateOf("") }
    var newPassphrase by rememberSaveable { mutableStateOf("") }
    var confirm by rememberSaveable { mutableStateOf("") }
    val autofillManager = LocalAutofillManager.current
    val needsUpgrade = setup.needsHeaderUpgrade
    val problem = LibrarySetup.passphraseProblem(newPassphrase, confirm, acknowledged = true)
    val ready = !needsUpgrade && recoveryKey.trim().isNotEmpty() && problem == null

    val submit = {
        if (ready && !setup.busy) {
            setup.resetPassphrase(recoveryKey, newPassphrase) {
                autofillManager?.commit()
                Messages.show(Messages.Style.Success, "Passphrase reset", "Use the new one on your other devices.")
                onReset()
            }
        }
    }

    OnboardingPage(
        icon = R.drawable.ic_key,
        title = "Reset passphrase",
        subtitle = if (needsUpgrade) {
            "This older library doesn't have a recovery key yet. Open Lelvo on a device where it's already unlocked, then go to Settings → Passphrase & recovery to add one."
        } else {
            "Enter your recovery key and choose a new passphrase. Your photos stay where they are, and your recovery key keeps working."
        },
        onBack = if (setup.busy) null else onBack,
        error = setup.error,
        busy = setup.busy,
        button = if (needsUpgrade) null else PrimaryButton(
            "Reset passphrase & unlock",
            enabled = ready,
            busyTitle = "Updating passphrase…",
        ) { submit() },
    ) {
        if (!needsUpgrade) {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                HiddenLibraryUsername(LibraryNames.DEFAULT)
                OnboardingField("Recovery key (52 characters)", recoveryKey, { recoveryKey = it; setup.error = null }, secure = true, autofocus = true)
                OnboardingField("New passphrase (10+ characters)", newPassphrase, { newPassphrase = it; setup.error = null }, secure = true, autofill = ContentType.NewPassword)
                OnboardingField("Repeat new passphrase", confirm, { confirm = it; setup.error = null }, secure = true, autofill = ContentType.NewPassword, onSubmit = { submit() })
                if (problem != null && newPassphrase.isNotEmpty()) {
                    Text(problem, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
    }
}
