package com.xuweinan.sealnote.android.ui

import androidx.activity.compose.BackHandler
import android.os.Build
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import com.xuweinan.sealnote.android.data.ENCRYPTED_PREFIX
import androidx.compose.material3.FilledIconButton
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.foundation.BorderStroke
import lab.aaron.ui.*
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.xuweinan.sealnote.android.R
import com.xuweinan.sealnote.android.data.NoteItem
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

@Composable
internal fun SealNoteScreen(
    model: NoteViewModel,
    connect: () -> Unit,
    chooseFolder: () -> Unit,
    openMarkdown: () -> Unit,
    openKey: () -> Unit,
    export: (ExportFile) -> Unit,
) {
    val state by model.screen.collectAsStateWithLifecycle()
    val location by model.sync.location.collectAsStateWithLifecycle()
    val vault by model.vault.collectAsStateWithLifecycle()
    val sync by model.sync.status.collectAsStateWithLifecycle()
    val snackbar = remember { SnackbarHostState() }
    val notice = state.message?.let { stringResource(it) }
    val options by model.options.collectAsStateWithLifecycle()

    LaunchedEffect(notice) {
        notice?.let { message ->
            snackbar.showSnackbar(message)
            model.clearMessage()
        }
    }
    BackHandler(state.destination != Destination.NOTES || state.selection != null) {
        model.navigate {
            if (state.selection != null) model.closeEditor() else model.destination(Destination.NOTES)
        }
    }

    SealTheme(options.theme) {
        Scaffold(
            modifier = Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).windowInsetsPadding(WindowInsets.safeDrawing).imePadding(),
            contentWindowInsets = WindowInsets(0, 0, 0, 0),
            containerColor = MaterialTheme.colorScheme.background,
            snackbarHost = { SnackbarHost(snackbar) },
        ) { padding ->
            BoxWithConstraints(Modifier.fillMaxSize().padding(padding)) {
                val tablet = maxWidth >= 760.dp
                var full by remember(state.selection) { mutableStateOf(false) }
                val wide = tablet && !full
                val item = (state.selection as? Selection.Existing)?.let { selected ->
                    vault.notes.firstOrNull { it.id == selected.id }
                }
                when {
                    state.loading -> LoadingPane()
                    location.available.isEmpty() || state.loadFailed -> EmptyPane(stringResource(
                        if (state.loadFailed) R.string.local_load_failed else R.string.choose_location
                    )) {
                        val idle = !state.busy && !state.authorizing
                        LocationOptions(location, idle, chooseFolder, connect, model::enable, model.sync::prefer)
                        if (state.loadFailed || location.unavailable.isNotEmpty())
                            TextButton(onClick = model::load) { Text(stringResource(R.string.retry)) }
                    }
                    state.destination == Destination.SETTINGS -> SettingsPane(
                        status = sync,
                        options = options,
                        setOptions = model::setOptions,
                        trash = { model.destination(Destination.TRASH) },
                        importMarkdown = openMarkdown,
                        location = location,
                        enable = model::enable,
                        prefer = model.sync::prefer,
                        chooseFolder = chooseFolder,
                        fingerprints = vault.fingerprints,
                        busy = state.busy || state.authorizing,
                        back = { model.destination(Destination.NOTES) },
                        connect = connect,
                        syncNow = model.sync::syncNow,
                        pause = model::pauseSync,
                        importKey = openKey,
                        export = export,
                    )
                    else -> Row(Modifier.fillMaxSize()) {
                        if (wide || state.selection == null) {
                            val inTrash = state.destination == Destination.TRASH
                            val notes = remember(vault.notes, inTrash, state.query) {
                                vault.notes.filter { candidate ->
                                    candidate.trashed == inTrash && (state.query.isBlank() ||
                                        candidate.versions.any {
                                            it.title?.contains(state.query.trim(), ignoreCase = true) == true ||
                                                it.body?.contains(state.query.trim(), ignoreCase = true) == true
                                        })
                                }
                            }
                            NotesPane(
                                notes = notes,
                                state = state,
                                modifier = if (wide) Modifier.width(330.dp) else Modifier.weight(1f),
                                move = model::moveFromList,
                                select = { note -> model.navigate { model.open(note) } },
                                create = { model.navigate(model::create) },
                                openDestination = { model.navigate { model.destination(it) } },
                                setQuery = model::setQuery,
                            )
                        }
                        if (wide) {
                            Box(Modifier.width(1.dp).fillMaxSize().background(MaterialTheme.colorScheme.outlineVariant))
                        }
                        if (wide || state.selection != null) {
                            Box(Modifier.weight(1f).fillMaxSize()) {
                                val selection = state.selection
                                if (selection == null) {
                                    EmptyPane(stringResource(R.string.select_note))
                                } else {
                                    EditorPane(
                                        selection = selection,
                                        item = item,
                                        draft = state.draft,
                                        busy = state.busy,
                                        back = { model.navigate(model::closeEditor) },
                                        edit = model::edit,
                                        options = options,
                                        fullScreen = full,
                                        toggleFullScreen = if (tablet) { { full = !full } } else null,
                                        trash = model::trash,
                                        resolve = model::resolve,
                                        importKey = openKey,
                                        export = export,
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
        state.folders?.let { folders ->
            AlertDialog(
                onDismissRequest = { if (!state.busy) model.cancelFolders() },
                title = { Text("Google Drive") },
                text = {
                    LazyColumn {
                        items(folders, key = { it.id }) { folder ->
                            TextButton(onClick = { model.openDrive(folder) }, enabled = !state.busy) {
                                Text(stringResource(R.string.legacy_drive, folder.name))
                            }
                        }
                    }
                },
                confirmButton = {
                    TextButton(onClick = { model.openDrive(null) }, enabled = !state.busy) {
                        Text(stringResource(R.string.shared_drive))
                    }
                },
                dismissButton = {
                    TextButton(onClick = model::cancelFolders, enabled = !state.busy) {
                        Text(stringResource(android.R.string.cancel))
                    }
                }
            )
        }
        state.saveError?.let { error ->
            var discard by remember { mutableStateOf(false) }
            AlertDialog(
                onDismissRequest = model::keepEditing,
                title = { Text(stringResource(if (discard) R.string.discard_title else error)) },
                confirmButton = {
                    if (discard) TextButton(onClick = model::discard) { Text(stringResource(R.string.discard)) }
                    else TextButton(onClick = model::keepEditing) { Text(stringResource(R.string.keep_editing)) }
                },
                dismissButton = {
                    TextButton(onClick = { discard = !discard }) {
                        Text(stringResource(if (discard) R.string.cancel else R.string.discard))
                    }
                },
            )
        }
    }
}

@Composable
private fun NotesPane(
    notes: List<NoteItem>,
    state: ScreenState,
    modifier: Modifier,
    select: (NoteItem) -> Unit,
    move: (NoteItem) -> Unit,
    create: () -> Unit,
    openDestination: (Destination) -> Unit,
    setQuery: (String) -> Unit,
) {
    val inTrash = state.destination == Destination.TRASH
    var pendingMove by remember(inTrash) { mutableStateOf<NoteItem?>(null) }
    pendingMove?.let { note ->
        ConfirmTrash(restore = note.trashed, persisted = true, cancel = { pendingMove = null }) {
            pendingMove = null
            move(note)
        }
    }
    Box(modifier.fillMaxSize()) {
        Column(Modifier.fillMaxSize()) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                IconButton(enabled = !state.busy, onClick = { openDestination(if (inTrash) Destination.NOTES else Destination.SETTINGS) }) {
                    if (inTrash) Icon(Icons.AutoMirrored.Filled.ArrowBack, stringResource(R.string.back))
                    else Icon(Icons.Default.Settings, stringResource(R.string.settings))
                }
                Text(stringResource(if (inTrash) R.string.trash else R.string.app_name),
                    Modifier.weight(1f), textAlign = TextAlign.Center,
                    style = MaterialTheme.typography.headlineMedium, maxLines = 1)
                if (inTrash) Box(Modifier.size(48.dp)) else {
                    FilledIconButton(onClick = create, enabled = !state.busy) {
                        Icon(Icons.Default.Edit, stringResource(R.string.new_note), Modifier.size(20.dp))
                    }
                }
            }
            val search = stringResource(if (inTrash) R.string.search_trash else R.string.search)
            val searchModifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)
            val clear: (@Composable () -> Unit)? = if (state.query.isEmpty()) null else {
                {
                    IconButton(onClick = { setQuery("") }) {
                        Icon(Icons.Default.Close, stringResource(R.string.clear_search))
                    }
                }
            }
            if (Build.VERSION.SDK_INT >= 31) {
                AaronInput(state.query, setQuery, search, searchModifier, placeholder = search,
                    variant = FieldVariant.Filled, showLabel = false, leading = {
                        Icon(Icons.Default.Search, null, Modifier.size(20.dp))
                    }, trailing = clear)
            } else {
                OutlinedTextField(state.query, setQuery, searchModifier, placeholder = { Text(search) },
                    singleLine = true, shape = RoundedCornerShape(28.dp),
                    leadingIcon = { Icon(Icons.Default.Search, null) }, trailingIcon = clear)
            }
            if (notes.isEmpty()) {
                val title = when {
                    state.query.isNotBlank() -> R.string.no_results
                    inTrash -> R.string.trash_empty
                    else -> R.string.no_notes
                }
                EmptyPane(stringResource(title)) {
                    Text(
                        stringResource(when (title) {
                            R.string.no_results -> R.string.no_results_hint
                            R.string.trash_empty -> R.string.trash_hint
                            else -> R.string.no_notes_hint
                        }),
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        style = MaterialTheme.typography.bodyMedium,
                    )
                }
            } else {
                LazyColumn(
                    modifier = Modifier.fillMaxWidth(),
                    contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 6.dp, bottom = 24.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    items(notes, key = { it.id }) { note ->
                        val selected = (state.selection as? Selection.Existing)?.id == note.id
                        NoteCard(note, selected, !state.busy, move = { pendingMove = note }) { select(note) }
                    }
                }
            }
        }

    }
}

@Composable
private fun NoteCard(note: NoteItem, selected: Boolean, enabled: Boolean, move: () -> Unit, open: () -> Unit) {
    val version = note.latest
    val title = version.title ?: stringResource(if (version.body == null) R.string.locked else R.string.untitled)
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(14.dp),
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        color = if (selected) MaterialTheme.colorScheme.primaryContainer else MaterialTheme.colorScheme.surface,
    ) {
        Column(
            Modifier.clickable(enabled = enabled, onClick = open).padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            val time = formatDate(version.revision.note.updatedAt, short = true)
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(if (note.conflicted) "$time · ${stringResource(R.string.conflict)}" else time,
                    modifier = Modifier.weight(1f), color = MaterialTheme.colorScheme.onSurfaceVariant,
                    style = MaterialTheme.typography.labelMedium)
                if (!note.conflicted) Box {
                    var expanded by remember { mutableStateOf(false) }
                    IconButton(onClick = { expanded = true }, enabled = enabled) {
                        Icon(Icons.Default.MoreVert, stringResource(R.string.card_actions, title))
                    }
                    DropdownMenu(expanded, onDismissRequest = { expanded = false }) {
                        if (!note.trashed && version.body != null) DropdownMenuItem(
                            text = { Text(stringResource(R.string.edit_note)) },
                            onClick = {
                                expanded = false
                                open()
                            },
                        )
                        DropdownMenuItem(
                            text = { Text(stringResource(if (note.trashed) R.string.restore else R.string.delete_note)) },
                            onClick = {
                                expanded = false
                                move()
                            },
                        )
                    }
                }
            }
            Text(title, maxLines = 2, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.titleMedium)
            if (version.revision.note.body.startsWith(ENCRYPTED_PREFIX)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Icon(Icons.Default.Lock, null, Modifier.size(14.dp))
                    Text(stringResource(if (version.body == null) R.string.locked_hint else R.string.encrypted_hint),
                        color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
                }
            } else {
                val excerpt = version.body?.lineSequence()?.filter { it.isNotBlank() }?.drop(1)?.take(8)?.joinToString("\n")
                if (!excerpt.isNullOrBlank()) {
                    Text(excerpt, maxLines = 7, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyMedium)
                }
            }
            note.sourceLabel?.let {
                Text(it, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.primary,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

@Composable
internal fun EmptyPane(title: String, actions: @Composable ColumnScope.() -> Unit = {}) {
    Box(Modifier.fillMaxSize().padding(24.dp), contentAlignment = Alignment.Center) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(title, style = MaterialTheme.typography.titleMedium)
            actions()
        }
    }
}

@Composable
private fun LoadingPane() {
    EmptyPane(stringResource(R.string.loading)) {
        CircularProgressIndicator(Modifier.size(28.dp))
    }
}

@Composable
internal fun PaneHeader(title: String, back: () -> Unit, close: Boolean = false, actions: @Composable () -> Unit = {}) {
    Surface(color = MaterialTheme.colorScheme.surface) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 8.dp).height(60.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconButton(onClick = back) {
                if (close) Icon(Icons.Default.Close, stringResource(R.string.close))
                else Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = stringResource(R.string.back))
            }
            Text(title, Modifier.weight(1f).padding(horizontal = 4.dp), maxLines = 1,
                overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.titleLarge)
            actions()
        }
    }
    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
}

internal fun formatDate(value: Instant, short: Boolean = false): String {
    val style = if (short) DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM)
        else DateTimeFormatter.ofLocalizedDateTime(FormatStyle.MEDIUM, FormatStyle.SHORT)
    return style.withZone(ZoneId.systemDefault()).format(value)
}
