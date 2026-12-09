package com.xuweinan.sealnote.android.ui

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.widget.TextView
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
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
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.xuweinan.sealnote.android.R
import com.xuweinan.sealnote.android.data.NoteItem
import com.xuweinan.sealnote.android.data.Revision
import io.noties.markwon.AbstractMarkwonPlugin
import io.noties.markwon.Markwon
import io.noties.markwon.MarkwonConfiguration

@Composable
internal fun EditorPane(
    selection: Selection,
    item: NoteItem?,
    draft: Draft?,
    busy: Boolean,
    back: () -> Unit,
    edit: (Draft, String) -> Unit,
    save: (Draft) -> Unit,
    trash: (Revision, Boolean) -> Unit,
    resolve: (Revision, Set<String>) -> Unit,
    importKey: () -> Unit,
    export: (ExportFile) -> Unit,
) = key(selection) {
    var preview by rememberSaveable { mutableStateOf(false) }
    val version = item?.latest
    val liveDraft = version?.body?.let { Draft(version.revision, it, it) }
    val current = draft ?: liveDraft?.takeIf { !item.trashed && !item.conflicted }
    val title = when {
        selection == Selection.New -> stringResource(R.string.new_note)
        version?.body == null -> stringResource(R.string.locked)
        else -> version.title ?: stringResource(R.string.untitled)
    }

    Column(Modifier.fillMaxSize()) {
        PaneHeader(title, back) {
            if (current != null) {
                Button(
                    onClick = { save(current) },
                    enabled = !busy && current.dirty && (current.base != null || current.text.isNotBlank()),
                ) {
                    Text(stringResource(R.string.save))
                }
            }
            if (item != null && version != null && !item.conflicted) {
                NoteMenu(
                    enabled = !busy && draft?.dirty != true,
                    trashed = item.trashed,
                    move = { trash(version.revision, !item.trashed) },
                    export = { export(ExportFile.Markdown(version.revision)) },
                )
            }
        }
        when {
            current != null -> Column(Modifier.fillMaxSize().padding(horizontal = 18.dp, vertical = 10.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    FilterChip(!preview, { preview = false }, { Text(stringResource(R.string.edit)) })
                    FilterChip(preview, { preview = true }, { Text(stringResource(R.string.preview)) })
                }
                if (preview) {
                    Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(vertical = 14.dp)) {
                        MarkdownPreview(current.text)
                    }
                } else {
                    OutlinedTextField(
                        value = current.text,
                        onValueChange = { edit(current, it) },
                        readOnly = busy,
                        label = { Text(stringResource(R.string.content_label)) },
                        placeholder = { Text(stringResource(R.string.editor_placeholder)) },
                        modifier = Modifier.fillMaxWidth().weight(1f).padding(top = 8.dp, bottom = 6.dp),
                        textStyle = MaterialTheme.typography.bodyLarge,
                        keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
                    )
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
                    Button(onClick = { trash(version.revision, false) }, enabled = !busy) {
                        Text(stringResource(R.string.restore))
                    }
                }
                MarkdownPreview(version.body)
            }
        }
    }
}

@Composable
private fun NoteMenu(enabled: Boolean, trashed: Boolean, move: () -> Unit, export: () -> Unit) {
    var expanded by remember { mutableStateOf(false) }
    androidx.compose.foundation.layout.Box {
        IconButton(onClick = { expanded = true }, enabled = enabled) {
            Icon(Icons.Default.MoreVert, contentDescription = stringResource(R.string.more))
        }
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            DropdownMenuItem(
                text = { Text(stringResource(R.string.export_markdown)) },
                onClick = {
                    expanded = false
                    export()
                },
            )
            DropdownMenuItem(
                text = { Text(stringResource(if (trashed) R.string.restore else R.string.move_to_trash)) },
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
                        MarkdownPreview(version.body)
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

@Composable
private fun MarkdownPreview(text: String) {
    if (text.isBlank()) {
        Text(stringResource(R.string.preview_empty), color = MaterialTheme.colorScheme.onSurfaceVariant)
        return
    }

    val context = LocalContext.current
    val colors = MaterialTheme.colorScheme
    val markwon = remember(context) {
        Markwon.builder(context).usePlugin(object : AbstractMarkwonPlugin() {
            override fun configureConfiguration(builder: MarkwonConfiguration.Builder) {
                builder.linkResolver { view, link ->
                    val uri = Uri.parse(link)
                    if (uri.scheme == "http" || uri.scheme == "https") {
                        try {
                            view.context.startActivity(Intent(Intent.ACTION_VIEW, uri))
                        } catch (_: ActivityNotFoundException) {
                            // The device has no browser to open this link.
                        }
                    }
                }
            }
        }).build()
    }
    AndroidView(
        modifier = Modifier.fillMaxWidth(),
        factory = {
            TextView(it).apply {
                textSize = 16f
                setTextIsSelectable(true)
                setLineSpacing(0f, 1.20f)
            }
        },
        update = { view ->
            view.setTextColor(colors.onSurface.toArgb())
            view.setLinkTextColor(colors.primary.toArgb())
            markwon.setMarkdown(view, text)
        },
    )
}
