package com.xuweinan.sealnote.android.ui

import android.os.Build
import androidx.compose.foundation.layout.Arrangement
import lab.aaron.ui.*
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Switch
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.background
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.layout.size
import androidx.compose.ui.semantics.Role
import androidx.compose.material3.Checkbox
import androidx.compose.material3.RadioButton
import com.xuweinan.sealnote.android.data.Library
import com.xuweinan.sealnote.android.data.LibrarySelection
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.xuweinan.sealnote.android.R
import com.xuweinan.sealnote.android.sync.SyncPhase
import com.xuweinan.sealnote.android.sync.SyncStatus

@Composable
internal fun SettingsPane(
    status: SyncStatus,
    options: EditorOptions,
    setOptions: (EditorOptions) -> Unit,
    trash: () -> Unit,
    importMarkdown: () -> Unit,
    location: LibrarySelection,
    enable: (Library, Boolean) -> Unit,
    prefer: (Library) -> Unit,
    chooseFolder: () -> Unit,
    fingerprints: List<String>,
    busy: Boolean,
    back: () -> Unit,
    connect: () -> Unit,
    syncNow: () -> Unit,
    pause: () -> Unit,
    importKey: () -> Unit,
    export: (ExportFile) -> Unit,
) {
    var keyToExport by rememberSaveable { mutableStateOf<String?>(null) }
    Column(Modifier.fillMaxSize()) {
        PaneHeader(stringResource(R.string.settings), back)
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            SettingsSection(stringResource(R.string.notes)) {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    TextButton(onClick = trash, enabled = !busy) { Text(stringResource(R.string.trash)) }
                    TextButton(onClick = importMarkdown, enabled = !busy) { Text(stringResource(R.string.open_markdown)) }
                }
            }
            val idle = !busy && status.phase != SyncPhase.RUNNING
            LocationOptions(location, idle, chooseFolder, connect, enable, prefer)
            SettingsSection(stringResource(R.string.drive_section)) {
                SupportingText(stringResource(R.string.drive_explanation))
                val account = status.account
                if (account != null && (status.enabled || status.phase != SyncPhase.OFF)) {
                    Text(account.email, style = MaterialTheme.typography.titleMedium)
                }
                val statusText = when (status.phase) {
                    SyncPhase.OFF -> if (account != null) stringResource(R.string.sync_paused_account, account.email)
                        else stringResource(R.string.sync_off)
                    SyncPhase.READY -> stringResource(R.string.sync_ready)
                    SyncPhase.QUEUED -> stringResource(R.string.sync_queued)
                    SyncPhase.RUNNING -> stringResource(R.string.sync_running)
                    SyncPhase.REAUTHORIZE -> stringResource(R.string.sync_needs_auth)
                    SyncPhase.NETWORK_ERROR -> stringResource(R.string.sync_network_error)
                    SyncPhase.ACCOUNT_MISMATCH -> stringResource(R.string.sync_mismatch)
                    SyncPhase.CONFLICT -> stringResource(R.string.sync_conflict)
                    SyncPhase.HISTORY_ERROR -> stringResource(R.string.history_error)
                    SyncPhase.ERROR -> stringResource(R.string.sync_error)
                }
                SupportingText(statusText)
                status.lastSync?.let { SupportingText(stringResource(R.string.sync_last, formatDate(it))) }
                if (status.phase == SyncPhase.RUNNING || (busy && !status.enabled)) {
                    LinearProgressIndicator(Modifier.fillMaxWidth())
                }
                if (account != null && (!status.enabled || status.phase == SyncPhase.REAUTHORIZE || status.phase == SyncPhase.ACCOUNT_MISMATCH)) {
                    val action = when {
                        account == null -> R.string.connect
                        status.enabled -> R.string.reauthorize
                        else -> R.string.resume_sync
                    }
                    Button(onClick = connect, enabled = idle) { Text(stringResource(action)) }
                } else if (account != null) {
                    Button(onClick = syncNow, enabled = idle && status.phase != SyncPhase.QUEUED) {
                        Text(stringResource(R.string.sync_now))
                    }
                }
                if (status.enabled) {
                    TextButton(onClick = pause, enabled = idle) { Text(stringResource(R.string.pause_sync)) }
                }
            }
            SettingsSection(stringResource(R.string.editor_settings)) {
                EditorPicker(stringResource(R.string.font_size), options.font, { it.toString() }) {
                    setOptions(options.copy(font = it))
                }
                EditorPicker(stringResource(R.string.line_height), options.line, { (it / 10.0).toString() }) {
                    setOptions(options.copy(line = it))
                }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(stringResource(R.string.privacy), Modifier.weight(1f))
                    Switch(checked = options.privacy, onCheckedChange = { setOptions(options.copy(privacy = it)) })
                }
            }
            SettingsSection(stringResource(R.string.theme_color)) {
                Column(Modifier.selectableGroup()) {
                    for (theme in AppTheme.entries) {
                        val selected = options.theme == theme
                        Row(Modifier.fillMaxWidth().selectable(
                            selected = selected, role = Role.RadioButton, onClick = { setOptions(options.copy(theme = theme)) }
                        ).padding(vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                            RadioButton(selected, onClick = null)
                            Text(stringResource(theme.title), Modifier.weight(1f).padding(start = 12.dp))
                            Box(Modifier.size(22.dp).background(theme.swatch, CircleShape))
                        }
                    }
                }
            }
            SettingsSection(stringResource(R.string.key_section)) {
                SupportingText(stringResource(R.string.key_explanation))
                if (fingerprints.isEmpty()) SupportingText(stringResource(R.string.key_first_note))
                fingerprints.forEach { fingerprint ->
                    HorizontalDivider()
                    Row(
                        Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(stringResource(R.string.key_label, fingerprint.take(8)))
                        TextButton(onClick = { keyToExport = fingerprint }, enabled = !busy) {
                            Text(stringResource(R.string.export_key))
                        }
                    }
                }
                OutlinedButton(onClick = importKey, enabled = !busy) { Text(stringResource(R.string.import_key)) }
            }
        }
    }

    keyToExport?.let { fingerprint ->
        AlertDialog(
            onDismissRequest = { keyToExport = null },
            title = { Text(stringResource(R.string.backup_key_title)) },
            text = { Text(stringResource(R.string.backup_key_hint)) },
            confirmButton = {
                TextButton(onClick = {
                    keyToExport = null
                    export(ExportFile.Key(fingerprint))
                }) { Text(stringResource(R.string.export_key)) }
            },
            dismissButton = {
                TextButton(onClick = { keyToExport = null }) { Text(stringResource(R.string.cancel)) }
            },
        )
    }
}

@Composable
private fun SettingsSection(title: String, content: @Composable ColumnScope.() -> Unit) {
    Surface(
        color = MaterialTheme.colorScheme.surface,
        shape = MaterialTheme.shapes.large,
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(title, style = MaterialTheme.typography.headlineMedium)
            content()
        }
    }
}

@Composable
private fun SupportingText(value: String) {
    Text(value, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
}

@Composable
internal fun LocationOptions(
    selection: LibrarySelection,
    enabled: Boolean,
    chooseFolder: () -> Unit,
    connect: () -> Unit,
    enable: (Library, Boolean) -> Unit,
    prefer: (Library) -> Unit,
) {
    val rows = Library.entries.map<Library, @Composable () -> Unit> { source ->
        @Composable {
            val local = source == Library.FOLDER
            val label = if (local) selection.folder else selection.drive
            val checked = selection.label(source) != null
            val title = if (local) stringResource(R.string.custom_folder) else "Google Drive"
            val description = when {
                source in selection.unavailable -> stringResource(R.string.local_load_failed)
                checked -> label
                else -> null
            }
            val configure = if (local) chooseFolder else connect
            val toggle: (Boolean) -> Unit = { value ->
                if (value && label == null) configure() else enable(source, value)
            }
            val action = stringResource(when {
                label != null -> R.string.change_folder
                local -> R.string.choose_folder
                else -> R.string.connect
            })
            if (Build.VERSION.SDK_INT >= 31) {
                AaronListRow(title, description = description, enabled = enabled, titleWrap = true,
                    selection = ListRowSelection(checked, title, toggle)) {
                    if (checked || label == null) {
                        AaronButton(action, configure, variant = ControlVariant.Light, size = ControlSize.Sm,
                            enabled = enabled)
                    }
                }
            } else {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Checkbox(checked, toggle, enabled = enabled)
                    Column(Modifier.weight(1f)) {
                        Text(title)
                        description?.let { SupportingText(it) }
                    }
                    if (checked || label == null) TextButton(onClick = configure, enabled = enabled) { Text(action) }
                }
            }
        }
    }
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        if (Build.VERSION.SDK_INT >= 31) {
            AaronListSection(items = rows, density = ListRowDensity.Compact)
        } else {
            Surface(shape = MaterialTheme.shapes.large) { Column { rows.forEach { it() } } }
        }
        if (selection.available.size > 1) {
            SettingsSection(stringResource(R.string.default_destination)) {
                if (Build.VERSION.SDK_INT >= 31) {
                    AaronSegmented(listOf(AaronOption("FOLDER", stringResource(R.string.custom_folder), enabled),
                        AaronOption("DRIVE", "Google Drive", enabled)), selection.destination?.name,
                        { prefer(Library.valueOf(it)) }, fill = true)
                } else {
                    for (source in selection.available) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            RadioButton(selection.destination == source, { prefer(source) }, enabled = enabled)
                            Text(if (source == Library.FOLDER) stringResource(R.string.custom_folder) else "Google Drive")
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun EditorPicker(label: String, selected: Int, format: (Int) -> String, select: (Int) -> Unit) {
    var show by rememberSaveable { mutableStateOf(false) }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(label, Modifier.weight(1f))
        Box {
            TextButton(onClick = { show = true }) { Text(format(selected)) }
            DropdownMenu(expanded = show, onDismissRequest = { show = false }) {
                for (value in 12..18) {
                    DropdownMenuItem(text = { Text(format(value)) }, onClick = {
                        select(value)
                        show = false
                    })
                }
            }
        }
    }
}
