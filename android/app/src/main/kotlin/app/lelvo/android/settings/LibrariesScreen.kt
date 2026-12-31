package app.lelvo.android.settings

import androidx.activity.compose.BackHandler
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
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.autofill.ContentType
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import app.lelvo.android.ui.PlusBadge
import app.lelvo.core.backup.MultiCopyPlan
import app.lelvo.data.PlusFeature
import app.lelvo.data.PlusReleaseFlags
import app.lelvo.data.PlusStore
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentType
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.R
import app.lelvo.android.library.confirmDeviceLock
import app.lelvo.android.library.launchRecoveryQrScanner
import app.lelvo.core.crypto.RecoveryKey
import app.lelvo.android.library.LibrarySetup
import app.lelvo.android.library.NewLibraryPage
import app.lelvo.android.shell.Messages
import app.lelvo.android.ui.theme.LaunchColor
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.core.storage.StorageError
import app.lelvo.data.LibraryException
import app.lelvo.data.LibraryService.ChannelChoice
import app.lelvo.telegram.TelegramException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

private fun Throwable.sentence(): String = when (this) {
    is LibraryException -> message.orEmpty()
    is StorageError -> userMessage
    is TelegramException -> friendly
    else -> "Something went wrong. Try again."
}

/**
 * Settings → Library (iOS `LibrarySettingsView`): the libraries in this Telegram account, the current one first.
 * Tap another to switch, rename any, read the current one again, or make a new one. A plain Material list like
 * Google Photos' settings; dialogs where iOS uses sheets.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun LibrariesScreen(app: LelvoApp, onClose: () -> Unit) {
    val scope = rememberCoroutineScope()
    var channels by remember { mutableStateOf<List<ChannelChoice>?>(null) }
    var loadError by remember { mutableStateOf<String?>(null) }
    var reload by remember { mutableIntStateOf(0) }
    var busy by remember { mutableStateOf<String?>(null) }
    var switching by remember { mutableStateOf<ChannelChoice?>(null) }
    var renaming by remember { mutableStateOf<ChannelChoice?>(null) }
    var creating by remember { mutableStateOf<LibrarySetup?>(null) }
    var showPlusPaywall by remember { mutableStateOf(false) }
    val isPlus by app.plus.isPlus.collectAsState()
    val currentLocation = app.library.location
    val words = app.library.words
    val isDrive = currentLocation is app.lelvo.core.storage.LibraryLocation.Drive
    val isS3 = currentLocation is app.lelvo.core.storage.LibraryLocation.S3
    val isWebDAV = currentLocation is app.lelvo.core.storage.LibraryLocation.WebDAV
    val isCustom = isS3 || isWebDAV

    LaunchedEffect(reload) {
        if (isCustom) {
            channels = emptyList()
            loadError = null
            return@LaunchedEffect
        }
        loadError = null
        channels = runCatching {
            if (isDrive) app.library.driveChoices() else app.library.candidateChannels()
        }.getOrElse {
            if (it is CancellationException) throw it
            loadError = it.sentence()
            channels ?: emptyList()
        }
    }

    creating?.let { setup ->
        NewLibraryPage(setup, onBack = { creating = null }, onCreated = { key ->
            creating = null
            app.model.createdLibrary(key)
        })
        return
    }

    BackHandler(enabled = busy == null, onBack = onClose)
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Library") },
                navigationIcon = { IconButton(onClick = onClose, enabled = busy == null) { Icon(painterResource(R.drawable.ic_arrow_back), "Back") } },
            )
        },
    ) { padding ->
        Column(Modifier.fillMaxSize().padding(padding).verticalScroll(rememberScrollState()).navigationBarsPadding()) {
            // Always takes its line, so the list doesn't jump when work starts.
            Box(Modifier.fillMaxWidth().height(4.dp)) { if (busy != null) LinearProgressIndicator(Modifier.fillMaxWidth()) }
            Text(
                "Your photos live in one library at a time. Tap another to switch; nothing is deleted from either.",
                style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(16.dp),
            )
            fun isCurrentChoice(c: ChannelChoice): Boolean = when (currentLocation) {
                is app.lelvo.core.storage.LibraryLocation.Telegram -> c.drive == null && c.id == currentLocation.chatId
                is app.lelvo.core.storage.LibraryLocation.Drive -> c.drive?.libraryId == currentLocation.libraryId
                is app.lelvo.core.storage.LibraryLocation.S3 -> false
                is app.lelvo.core.storage.LibraryLocation.WebDAV -> false
                null -> false
            }
            val libraries = channels?.filter { it.isLibrary }?.sortedWith(compareBy({ !isCurrentChoice(it) }, { it.title.lowercase() }))
            if (libraries == null) {
                Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                    Text("Looking for your libraries…", Modifier.padding(start = 12.dp), color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            } else if (loadError != null && libraries.isEmpty() && !isCustom) {
                Surface(
                    shape = RoundedCornerShape(16.dp),
                    color = Lelvo.colors.surfaceContainer,
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
                ) {
                    Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Icon(painterResource(R.drawable.ic_wifi_off), null, Modifier.size(18.dp), tint = Lelvo.colors.orange)
                            Spacer(Modifier.width(8.dp))
                            Text("Couldn't load your libraries", style = MaterialTheme.typography.titleSmall)
                        }
                        Text(loadError.orEmpty(), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        OutlinedButton(onClick = { channels = null; reload++ }) { Text("Try again") }
                    }
                }
            }
            if (currentLocation is app.lelvo.core.storage.LibraryLocation.S3) {
                val bucketLabel = if (currentLocation.prefix.isBlank()) currentLocation.bucket else "${currentLocation.bucket}/${currentLocation.prefix}"
                ListItem(
                    leadingContent = { LibraryTile(encrypted = true) },
                    headlineContent = { Text(bucketLabel) },
                    supportingContent = { Text("In use · Cloud storage (S3) · end-to-end encrypted", color = MaterialTheme.colorScheme.onSurfaceVariant) },
                    trailingContent = { Icon(painterResource(R.drawable.ic_check_circle), "In use", tint = Lelvo.colors.accent) },
                )
            } else if (currentLocation is app.lelvo.core.storage.LibraryLocation.WebDAV) {
                val serverLabel = currentLocation.folder.ifBlank { currentLocation.endpoint }
                ListItem(
                    leadingContent = { LibraryTile(encrypted = true) },
                    headlineContent = { Text(serverLabel) },
                    supportingContent = { Text("In use · Personal server (WebDAV) · end-to-end encrypted", color = MaterialTheme.colorScheme.onSurfaceVariant) },
                    trailingContent = { Icon(painterResource(R.drawable.ic_check_circle), "In use", tint = Lelvo.colors.accent) },
                )
            } else {
                libraries?.forEach { c ->
                    val isCurrent = isCurrentChoice(c)
                    val fmt = java.time.format.DateTimeFormatter.ofPattern("MMM yyyy").withZone(java.time.ZoneId.systemDefault())
                    val createdLabel = c.createdAt?.let(fmt::format)
                    val updatedLabel = c.modifiedAt?.let(fmt::format)
                    val details = buildList {
                        add(
                            when {
                                isCurrent -> "In use · end-to-end encrypted"
                                c.encrypted -> "End-to-end encrypted"
                                else -> "Standard. Open it in Lelvo on iPhone or Mac."
                            },
                        )
                        if (createdLabel != null) add("Created $createdLabel")
                        if (updatedLabel != null && updatedLabel != createdLabel) add("Updated $updatedLabel")
                        if (libraries.size > 1) add("#${c.shortId}")
                        if (c.hasSavedKey) add("Key saved")
                    }.joinToString(" · ")
                    ListItem(
                        leadingContent = { LibraryTile(c.encrypted) },
                        headlineContent = { Text(c.title) },
                        supportingContent = {
                            Text(details, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        },
                        trailingContent = {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                if (isCurrent) Icon(painterResource(R.drawable.ic_check_circle), "In use", tint = Lelvo.colors.accent)
                                IconButton(onClick = { renaming = c }, enabled = busy == null) { Icon(painterResource(R.drawable.ic_edit), "Rename ${c.title}") }
                            }
                        },
                        modifier = Modifier.clickable(enabled = busy == null && !isCurrent && c.encrypted) { switching = c },
                    )
                }
            }
            HorizontalDivider(Modifier.padding(top = 8.dp), color = Lelvo.colors.separator)
            ListItem(
                leadingContent = { Icon(painterResource(R.drawable.ic_sync), null) },
                headlineContent = { Text("Re-scan the current library") },
                supportingContent = { Text("Reads it from ${words.name} again", color = MaterialTheme.colorScheme.onSurfaceVariant) },
                modifier = Modifier.clickable(enabled = busy == null && currentLocation != null) {
                    busy = "Re-scanning…"
                    scope.launch {
                        try {
                            val s = app.model.rescan()
                            Messages.show(Messages.Style.Success, "Library re-scanned",
                                "${s.items} ${if (s.items == 1) "item" else "items"} found" + (if (s.incomplete > 0) ", ${s.incomplete} incomplete" else "") +
                                    (if (s.orphans > 0) ", ${s.orphans} duplicate ${if (s.orphans == 1) "upload" else "uploads"}" else "") + ".")
                        } catch (e: CancellationException) {
                            throw e
                        } catch (e: Exception) {
                            Messages.show(Messages.Style.Failure, "Couldn't re-scan", e.sentence())
                        } finally {
                            busy = null
                        }
                    }
                },
            )
            if (!isCustom) {
                val existingCount = maxOf(libraries?.size ?: 0, if (currentLocation != null) 1 else 0)
                val needsPlusToCreate = PlusStore.OFFERED && PlusReleaseFlags.MULTIPLE_LIBRARIES &&
                    !MultiCopyPlan.canCreateAdditionalLibrary(existingCount, isPlus)
                ListItem(
                    leadingContent = { Icon(painterResource(R.drawable.ic_add_circle), null) },
                    headlineContent = {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text("New library")
                            if (needsPlusToCreate) PlusBadge()
                        }
                    },
                    supportingContent = { Text("Empty and end-to-end encrypted. Your current library stays as it is.", color = MaterialTheme.colorScheme.onSurfaceVariant) },
                    modifier = Modifier.clickable(enabled = busy == null) {
                        if (needsPlusToCreate) {
                            showPlusPaywall = true
                        } else {
                            creating = LibrarySetup(
                                library = app.library,
                                scope = scope,
                                beforeCreate = {
                                    app.model.prepareForLibraryChange()
                                },
                                afterCreate = { previousKey ->
                                    // Only save outgoing choices and wipe the local index once remote creation succeeds.
                                    kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                                        previousKey?.let { app.choices.save(it, app.store) }
                                        app.store.deleteAll()
                                    }
                                    app.reader.forgetCaches()
                                },
                                staging = java.io.File(app.noBackupFilesDir, "staging"),
                            ).also { it.forDrive = isDrive; it.load() }
                        }
                    },
                )
                if (needsPlusToCreate && (libraries?.size ?: 0) > 1) {
                    Text(
                        "All your existing libraries stay accessible anytime. Lelvo Plus lets you create additional libraries.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                    )
                }
            }
        }
    }

    if (showPlusPaywall) {
        PlusPaywallSheet(
            app = app,
            feature = PlusFeature.MultipleLibraries,
            onDismiss = { showPlusPaywall = false },
        )
    }
    switching?.let { c ->
        SwitchDialog(
            c = c,
            storageName = words.name,
            loadSavedKey = if (c.hasSavedKey) ({ app.library.loadSavedRecoveryKey(c.location.key) }) else null,
            onDismiss = { switching = null },
        ) { secret, scannedKey, fail ->
            busy = "Switching to ${c.title}…"
            scope.launch {
                try {
                    val driveLib = c.drive
                    if (driveLib != null) {
                        app.model.switchDriveLibrary(driveLib, secret)
                    } else {
                        app.model.switchLibrary(c.id, secret)
                    }
                    if (scannedKey != null && !app.library.hasSavedRecoveryKey) {
                        app.library.saveRecoveryKeyWithCloud(scannedKey)
                    }
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    // Wrong passphrase or unreachable: still on the library this phone was using, keys and all.
                    busy = null
                    fail(e.sentence())
                    return@launch
                }
                switching = null
                reload++
                busy = "Loading ${c.title}…"
                try {
                    val s = app.model.rescan()
                    Messages.show(Messages.Style.Success, "Switched to ${c.title}", if (s.items == 1) "1 item" else "${s.items} items")
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    Messages.show(Messages.Style.Failure, "Switched to ${c.title}", "Couldn't read it yet. ${e.sentence()}")
                } finally {
                    busy = null
                }
            }
        }
    }

    renaming?.let { c ->
        RenameDialog(c.title, onDismiss = { renaming = null }) { title ->
            renaming = null
            busy = "Renaming…"
            scope.launch {
                try {
                    val driveLib = c.drive
                    if (driveLib != null) app.library.renameDrive(driveLib.folderId, title)
                    else app.library.rename(c.id, title)
                    reload++
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    Messages.show(Messages.Style.Failure, "Couldn't rename", e.sentence())
                } finally {
                    busy = null
                }
            }
        }
    }
}

@Composable
private fun LibraryTile(encrypted: Boolean) {
    Box(
        Modifier.size(40.dp).clip(RoundedCornerShape(11.dp)).then(
            if (encrypted) {
                Modifier.background(Brush.linearGradient(listOf(Color(0xFF6B2CF5), LaunchColor)))
            } else {
                Modifier.background(Lelvo.colors.surfaceHigh)
            },
        ),
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            painterResource(if (encrypted) R.drawable.ic_verified_user else R.drawable.ic_photo_library),
            null,
            Modifier.size(20.dp),
            tint = if (encrypted) Color.White else MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

/** Asks for the other library's passphrase, QR, or saved recovery key before leaving the current library. */
@Composable
private fun SwitchDialog(
    c: ChannelChoice,
    storageName: String,
    loadSavedKey: (suspend () -> RecoveryKey?)?,
    onDismiss: () -> Unit,
    onSwitch: (String, RecoveryKey?, (String) -> Unit) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var secret by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    var working by remember { mutableStateOf(false) }
    val useSavedKey = loadSavedKey != null && secret.isEmpty()
    val go = {
        if (!working) {
            if (useSavedKey) {
                working = true; error = null
                scope.launch {
                    val ok = confirmDeviceLock(context, "Switch to “${c.title}”", "Confirm it's you to use your saved recovery key")
                    if (!ok) {
                        working = false
                        return@launch
                    }
                    val saved = loadSavedKey()
                    if (saved == null) {
                        error = "Couldn't read your saved recovery key. Enter your passphrase or scan a recovery QR."
                        working = false
                        return@launch
                    }
                    onSwitch(saved.text, null) { error = it; working = false }
                }
            } else if (secret.isNotEmpty()) {
                working = true; error = null
                onSwitch(secret, null) { error = it; working = false }
            }
        }
    }
    AlertDialog(
        onDismissRequest = { if (!working) onDismiss() },
        title = { Text("Switch to “${c.title}”?") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text("Lelvo loads this library from $storageName and links this phone's photos to it. Backups then go here.")
                OutlinedTextField(
                    secret, { secret = it; error = null }, singleLine = true, enabled = !working,
                    label = { Text(if (loadSavedKey != null) "Or enter passphrase" else "Passphrase or recovery key") },
                    isError = error != null,
                    supportingText = error?.let { { Text(it) } },
                    visualTransformation = PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                    modifier = Modifier.semantics { contentType = ContentType.Password },
                )
                TextButton(
                    enabled = !working,
                    onClick = {
                        error = null
                        launchRecoveryQrScanner(
                            context = context,
                            expectedShortId = c.shortId,
                            onScanned = { payload ->
                                working = true; error = null
                                onSwitch(payload.unlockSecret, payload.recoveryKey) { error = it; working = false }
                            },
                            onError = { error = it },
                        )
                    },
                ) {
                    Icon(painterResource(R.drawable.ic_qr_code), null, Modifier.size(18.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("Scan recovery QR")
                }
            }
        },
        confirmButton = {
            TextButton(onClick = { go() }, enabled = (useSavedKey || secret.isNotEmpty()) && !working) {
                Text(if (working) "Switching…" else if (useSavedKey) "Switch with screen lock" else "Switch")
            }
        },
        dismissButton = { TextButton(onClick = onDismiss, enabled = !working) { Text("Cancel") } },
    )
}

@Composable
private fun RenameDialog(current: String, onDismiss: () -> Unit, onSave: (String) -> Unit) {
    var text by remember { mutableStateOf(current) }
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
