package com.xuweinan.sealnote.android.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import android.content.ClipData
import android.content.ClipboardManager
import android.os.PersistableBundle
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.sp
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import com.xuweinan.sealnote.android.R
import com.xuweinan.sealnote.android.data.NoteItem
import com.xuweinan.sealnote.android.data.Revision

@Composable
internal fun EditorPane(
    selection: Selection,
    item: NoteItem?,
    draft: Draft?,
    busy: Boolean,
    back: () -> Unit,
    edit: (Draft, String) -> Unit,
    options: EditorOptions,
    fullScreen: Boolean,
    toggleFullScreen: (() -> Unit)?,
    trash: (Revision?, Boolean) -> Unit,
    resolve: (Revision, Set<String>) -> Unit,
    importKey: () -> Unit,
    export: (ExportFile) -> Unit,
) = key(selection) {
    var confirmDelete by rememberSaveable { mutableStateOf(false) }
    val version = item?.latest
    val liveDraft = version?.body?.let { Draft(version.revision, it, it) }
    val current = draft ?: liveDraft?.takeIf { !item.trashed && !item.conflicted }
    val text = current?.text ?: version?.body.orEmpty()
    val revision = current?.base ?: version?.revision
    val trashed = item?.trashed == true
    val context = LocalContext.current
    val copyText = {
        val clip = ClipData.newPlainText("Seal Note", text)
        clip.description.extras = PersistableBundle().apply {
            putBoolean("android.content.extra.IS_SENSITIVE", true)
        }
        context.getSystemService(ClipboardManager::class.java)?.setPrimaryClip(clip)
        Unit
    }
    val style = MaterialTheme.typography.bodyLarge.copy(fontSize = options.font.sp,
        lineHeight = (options.font * options.line / 10f).sp)

    Column(Modifier.fillMaxSize()) {
        PaneHeader("", back, close = true) {
            if (toggleFullScreen != null) {
                IconButton(onClick = toggleFullScreen, enabled = !busy) {
                    Icon(painterResource(if (fullScreen) R.drawable.collapse_editor else R.drawable.expand_editor),
                        stringResource(if (fullScreen) R.string.exit_full else R.string.enter_full))
                }
            }
            if (item?.conflicted != true) {
                IconButton(onClick = copyText, enabled = text.isNotEmpty()) {
                    Icon(painterResource(R.drawable.copy_body), stringResource(R.string.copy_body))
                }
                NoteMenu(
                    enabled = !busy,
                    trashed = trashed,
                    canCopy = text.isNotEmpty(),
                    copyText = copyText,
                    move = { confirmDelete = true },
                    export = if (revision == null || draft?.dirty == true) null
                        else { { export(ExportFile.Markdown(revision)) } },
                )
            }
        }
        when {
            current != null -> {
                val requester = remember { FocusRequester() }
                OutlinedTextField(
                    value = current.text,
                    onValueChange = { edit(current, it) },
                    readOnly = busy,
                    colors = androidx.compose.material3.OutlinedTextFieldDefaults.colors(
                        focusedBorderColor = androidx.compose.ui.graphics.Color.Transparent,
                        unfocusedBorderColor = androidx.compose.ui.graphics.Color.Transparent,
                    ),
                    placeholder = { Text(stringResource(R.string.editor_placeholder), style = style) },
                    modifier = Modifier.fillMaxSize().focusRequester(requester),
                    textStyle = style,
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
                )
                LaunchedEffect(Unit) {
                    if (selection == Selection.New) requester.requestFocus()
                }
            }
            item?.conflicted == true -> ConflictPane(item, busy, resolve, importKey)
            version?.body == null -> EmptyPane(stringResource(R.string.locked_hint)) {
                TextButton(onClick = importKey, enabled = !busy) { Text(stringResource(R.string.import_key)) }
            }
            else -> Column(
                Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(20.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp),
            ) {
                if (item?.trashed == true) {
                    Text(stringResource(R.string.trash_read_only), color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Button(onClick = { confirmDelete = true }, enabled = !busy) {
                        Text(stringResource(R.string.restore))
                    }
                }
                SelectionContainer { Text(version.body, style = style) }
            }
        }
    }
    if (confirmDelete) {
        ConfirmTrash(restore = trashed, persisted = revision != null, cancel = { confirmDelete = false }) {
            confirmDelete = false
            trash(revision, !trashed)
        }
    }
}

@Composable
internal fun ConfirmTrash(restore: Boolean, persisted: Boolean, cancel: () -> Unit, confirm: () -> Unit) {
    AlertDialog(
        onDismissRequest = cancel,
        title = { Text(stringResource(if (restore) R.string.restore else R.string.delete_note)) },
        text = { Text(stringResource(when {
            restore -> R.string.restore_hint
            persisted -> R.string.delete_hint
            else -> R.string.discard_title
        })) },
        confirmButton = {
            TextButton(onClick = confirm) {
                if (restore) Text(stringResource(R.string.restore_action))
                else Text(stringResource(R.string.delete), color = MaterialTheme.colorScheme.error)
            }
        },
        dismissButton = { TextButton(onClick = cancel) { Text(stringResource(R.string.cancel)) } },
    )
}

@Composable
private fun NoteMenu(
    enabled: Boolean, trashed: Boolean, canCopy: Boolean, copyText: () -> Unit,
    move: () -> Unit, export: (() -> Unit)?,
) {
    var expanded by remember { mutableStateOf(false) }
    androidx.compose.foundation.layout.Box {
        IconButton(onClick = { expanded = true }, enabled = enabled) {
            Icon(Icons.Default.MoreVert, contentDescription = stringResource(R.string.more))
        }
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            DropdownMenuItem(
                text = { Text(stringResource(R.string.copy_all)) },
                enabled = canCopy,
                onClick = {
                    expanded = false
                    copyText()
                },
            )
            if (export != null) DropdownMenuItem(
                text = { Text(stringResource(R.string.export_markdown)) },
                onClick = {
                    expanded = false
                    export()
                },
            )
            DropdownMenuItem(
                text = { Text(stringResource(if (trashed) R.string.restore else R.string.delete_note)) },
                onClick = {
                    expanded = false
                    move()
                },
            )
        }
    }
}

@Composable
private fun ConflictPane(
    item: NoteItem,
    busy: Boolean,
    resolve: (Revision, Set<String>) -> Unit,
    importKey: () -> Unit,
) {
    var chosen by remember(item.versions) { mutableStateOf<Revision?>(null) }
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(18.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Text(stringResource(R.string.conflict), style = MaterialTheme.typography.headlineMedium)
        Text(stringResource(R.string.conflict_hint), color = MaterialTheme.colorScheme.onSurfaceVariant)
        for ((index, version) in item.versions.withIndex()) {
            Surface(
                shape = MaterialTheme.shapes.large,
                color = MaterialTheme.colorScheme.surfaceContainer,
            ) {
                Column(
                    Modifier.fillMaxWidth().padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(stringResource(R.string.version_title, index + 1), style = MaterialTheme.typography.titleMedium)
                    Text(formatDate(version.revision.note.updatedAt), style = MaterialTheme.typography.bodySmall)
                    if (version.revision.trashed) Text(stringResource(R.string.trash_read_only))
                    if (version.body == null) {
                        Text(stringResource(R.string.locked_hint))
                        TextButton(onClick = importKey, enabled = !busy) { Text(stringResource(R.string.import_key)) }
                    } else {
                        SelectionContainer { Text(version.body) }
                    }
                    TextButton(enabled = !busy && version.body != null, onClick = { chosen = version.revision }) {
                        Text(stringResource(R.string.keep_version))
                    }
                }
            }
        }
    }
    chosen?.let { revision ->
        AlertDialog(
            onDismissRequest = { chosen = null },
            title = { Text(stringResource(R.string.confirm_version)) },
            text = { Text(stringResource(R.string.confirm_version_hint)) },
            confirmButton = {
                TextButton(onClick = {
                    chosen = null
                    resolve(revision, item.versions.mapTo(HashSet()) { it.revision.id })
                }) { Text(stringResource(R.string.keep_version)) }
            },
            dismissButton = { TextButton(onClick = { chosen = null }) { Text(stringResource(R.string.cancel)) } },
        )
    }
}
