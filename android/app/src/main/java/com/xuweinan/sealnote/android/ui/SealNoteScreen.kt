package com.xuweinan.sealnote.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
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
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.FilterChip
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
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
    val context = LocalContext.current
    var onDiscard by remember { mutableStateOf<(() -> Unit)?>(null) }

    fun navigate(action: () -> Unit) {
        if (state.busy) return
        if (state.draft?.dirty == true) onDiscard = action else action()
    }

    LaunchedEffect(state.message) {
        state.message?.let { message ->
            snackbar.showSnackbar(context.getString(message))
            model.clearMessage()
        }
    }
    BackHandler(state.destination != Destination.NOTES || state.selection != null) {
        navigate {
            if (state.selection != null) model.closeEditor() else model.destination(Destination.NOTES)
        }
    }

    SealTheme {
        Scaffold(
            modifier = Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing).imePadding(),
            contentWindowInsets = WindowInsets(0, 0, 0, 0),
            containerColor = MaterialTheme.colorScheme.background,
            snackbarHost = { SnackbarHost(snackbar) },
        ) { padding ->
            BoxWithConstraints(Modifier.fillMaxSize().padding(padding)) {
                val wide = maxWidth >= 760.dp
                val item = (state.selection as? Selection.Existing)?.let { selected ->
                    vault.notes.firstOrNull { it.id == selected.id }
                }
                when {
                    state.loading -> LoadingPane()
                    location == null || state.loadFailed -> EmptyPane(stringResource(
                        if (state.loadFailed) R.string.local_load_failed else R.string.choose_location
                    )) {
                        val idle = !state.busy && !state.authorizing
                        TextButton(onClick = chooseFolder, enabled = idle) { Text(stringResource(R.string.choose_folder)) }
                        TextButton(onClick = connect, enabled = idle) { Text(stringResource(R.string.connect)) }
                        if (state.loadFailed)
                        TextButton(onClick = model::load) { Text(stringResource(R.string.retry)) }
                    }
                    state.destination == Destination.SETTINGS -> SettingsPane(
                        status = sync,
                        location = location.orEmpty(),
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
                                        candidate.versions.any { it.body?.contains(state.query.trim(), ignoreCase = true) == true })
                                }
                            }
                            NotesPane(
                                notes = notes,
                                state = state,
                                modifier = if (wide) Modifier.width(330.dp) else Modifier.weight(1f),
                                select = { note -> navigate { model.open(note) } },
                                create = { navigate(model::create) },
                                openDestination = { navigate { model.destination(it) } },
                                openMarkdown = { navigate { model.closeEditor(); openMarkdown() } },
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
                                        back = { navigate(model::closeEditor) },
                                        edit = model::edit,
                                        save = model::save,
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
            var name by remember { mutableStateOf("Seal Note") }
            AlertDialog(
                onDismissRequest = { if (!state.busy) model.cancelFolders() },
                title = { Text("Google Drive") },
                text = {
                    LazyColumn {
                        items(folders, key = { it.id }) { folder ->
                            TextButton(onClick = { model.openDrive(folder, "") }, enabled = !state.busy) {
                                Text(folder.name)
                            }
                        }
                        item {
                            OutlinedTextField(value = name, onValueChange = { name = it },
                                label = { Text(stringResource(R.string.folder_name)) }, singleLine = true)
                        }
                    }
                },
                confirmButton = {
                    TextButton(onClick = { model.openDrive(null, name) }, enabled = !state.busy && name.isNotBlank()) {
                        Text(stringResource(R.string.create_folder))
                    }
                },
                dismissButton = {
                    TextButton(onClick = model::cancelFolders, enabled = !state.busy) {
                        Text(stringResource(android.R.string.cancel))
                    }
                }
            )
        }
        onDiscard?.let { action ->
            AlertDialog(
                onDismissRequest = { onDiscard = null },
                title = { Text(stringResource(R.string.discard_title)) },
                confirmButton = {
                    TextButton(onClick = {
                        onDiscard = null
                        action()
                    }) { Text(stringResource(R.string.discard)) }
                },
                dismissButton = {
                    TextButton(onClick = { onDiscard = null }) { Text(stringResource(R.string.keep_editing)) }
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
    create: () -> Unit,
    openDestination: (Destination) -> Unit,
    openMarkdown: () -> Unit,
    setQuery: (String) -> Unit,
) {
    val inTrash = state.destination == Destination.TRASH
    Box(modifier.fillMaxSize()) {
        Column(Modifier.fillMaxSize()) {
            Row(
                Modifier.fillMaxWidth().padding(start = 20.dp, end = 10.dp, top = 14.dp, bottom = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Image(painterResource(R.drawable.seal_note), contentDescription = null, Modifier.size(36.dp))
                Text(
                    stringResource(R.string.app_name),
                    Modifier.weight(1f),
                    style = MaterialTheme.typography.headlineMedium,
                    maxLines = 1,
                )
                IconButton(enabled = !state.busy, onClick = { openDestination(Destination.SETTINGS) }) {
                    Icon(Icons.Default.Settings, contentDescription = stringResource(R.string.settings))
                }
            }
            Row(
                Modifier.padding(horizontal = 20.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                FilterChip(!inTrash, { openDestination(Destination.NOTES) }, { Text(stringResource(R.string.notes)) })
                FilterChip(inTrash, { openDestination(Destination.TRASH) }, { Text(stringResource(R.string.trash)) })
            }
            OutlinedTextField(
                value = state.query,
                onValueChange = setQuery,
                modifier = Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 8.dp),
                label = { Text(stringResource(R.string.search)) },
                singleLine = true,
                shape = RoundedCornerShape(16.dp),
                leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
                trailingIcon = if (state.query.isNotEmpty()) {
                    {
                        IconButton(onClick = { setQuery("") }) {
                            Icon(Icons.Default.Close, contentDescription = stringResource(R.string.clear_search))
                        }
                    }
                } else null,
            )
            if (!inTrash) {
                TextButton(onClick = openMarkdown, enabled = !state.busy, modifier = Modifier.padding(start = 13.dp)) {
                    Text(stringResource(R.string.open_markdown))
                }
            }
            if (notes.isEmpty()) {
                val title = when {
                    state.query.isNotBlank() -> R.string.no_results
                    inTrash -> R.string.trash_empty
                    else -> R.string.no_notes
                }
                EmptyPane(stringResource(title)) {
                    if (title == R.string.no_notes) {
                        Text(
                            stringResource(R.string.no_notes_hint),
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            style = MaterialTheme.typography.bodyMedium,
                        )
                    }
                }
            } else {
                LazyColumn(
                    modifier = Modifier.fillMaxWidth(),
                    contentPadding = PaddingValues(start = 20.dp, end = 20.dp, top = 6.dp, bottom = 96.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    items(notes, key = { it.id }) { note ->
                        val selected = (state.selection as? Selection.Existing)?.id == note.id
                        NoteCard(note, selected, !state.busy) { select(note) }
                    }
                }
            }
        }
        if (!inTrash && !state.busy) {
            ExtendedFloatingActionButton(
                text = { Text(stringResource(R.string.new_note)) },
                icon = { Icon(Icons.Default.Add, contentDescription = null) },
                onClick = create,
                modifier = Modifier.align(Alignment.BottomEnd).padding(20.dp),
            )
        }
    }
}

@Composable
private fun NoteCard(note: NoteItem, selected: Boolean, enabled: Boolean, open: () -> Unit) {
    val version = note.latest
    val title = version.title ?: stringResource(if (version.body == null) R.string.locked else R.string.untitled)
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        color = if (selected) MaterialTheme.colorScheme.primaryContainer else MaterialTheme.colorScheme.surface,
    ) {
        Column(
            Modifier.clickable(enabled = enabled, onClick = open).padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.titleMedium)
            val excerpt = version.body?.lineSequence()?.filter { it.isNotBlank() }?.drop(1)?.firstOrNull()
            if (!excerpt.isNullOrBlank()) {
                Text(excerpt, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyMedium)
            }
            val time = formatDate(version.revision.note.updatedAt, short = true)
            Text(
                if (note.conflicted) "$time · ${stringResource(R.string.conflict)}" else time,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                style = MaterialTheme.typography.labelMedium,
            )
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
internal fun PaneHeader(title: String, back: () -> Unit, actions: @Composable () -> Unit = {}) {
    Surface(color = MaterialTheme.colorScheme.surface) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 8.dp).height(60.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconButton(onClick = back) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = stringResource(R.string.back))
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
