package com.xuweinan.sealnote.android.ui

import androidx.compose.foundation.layout.Arrangement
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
    location: String,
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
            Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            SettingsSection(stringResource(R.string.choose_location)) {
                Text(location)
                val settled = !busy && (status.account == null || status.phase == SyncPhase.READY)
                OutlinedButton(onClick = chooseFolder, enabled = settled) { Text(stringResource(R.string.choose_folder)) }
                if (status.enabled && status.phase == SyncPhase.READY) {
                    TextButton(onClick = connect, enabled = settled) { Text(stringResource(R.string.drive_folder)) }
                }
            }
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
                    SyncPhase.ERROR -> stringResource(R.string.sync_error)
                }
                SupportingText(statusText)
                status.lastSync?.let { SupportingText(stringResource(R.string.sync_last, formatDate(it))) }
                if (status.phase == SyncPhase.RUNNING || (busy && !status.enabled)) {
                    LinearProgressIndicator(Modifier.fillMaxWidth())
                }
                val idle = !busy && status.phase != SyncPhase.RUNNING
                if (!status.enabled || status.phase == SyncPhase.REAUTHORIZE || status.phase == SyncPhase.ACCOUNT_MISMATCH) {
                    val action = when {
                        account == null -> R.string.connect
                        status.enabled -> R.string.reauthorize
                        else -> R.string.resume_sync
                    }
                    Button(onClick = connect, enabled = idle) { Text(stringResource(action)) }
                } else {
                    Button(onClick = syncNow, enabled = idle && status.phase != SyncPhase.QUEUED) {
                        Text(stringResource(R.string.sync_now))
                    }
                }
                if (status.enabled) {
                    TextButton(onClick = pause, enabled = idle) { Text(stringResource(R.string.pause_sync)) }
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
