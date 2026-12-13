package com.xuweinan.sealnote.android.ui

import android.app.Application
import com.xuweinan.sealnote.android.sync.DriveApi
import com.xuweinan.sealnote.android.sync.DriveFolder
import android.net.Uri
import androidx.annotation.StringRes
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.viewModelScope
import com.xuweinan.sealnote.android.R
import com.xuweinan.sealnote.android.SealNoteApplication
import com.xuweinan.sealnote.android.data.MAX_FILE_BYTES
import com.xuweinan.sealnote.android.data.MAX_KEY_FILE_BYTES
import com.xuweinan.sealnote.android.data.MAX_NOTE_BYTES
import com.xuweinan.sealnote.android.data.MissingKeyException
import com.xuweinan.sealnote.android.data.NoteItem
import com.xuweinan.sealnote.android.data.Revision
import com.xuweinan.sealnote.android.data.readBounded
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

internal enum class Destination { NOTES, TRASH, SETTINGS }
internal enum class ImportKind { MARKDOWN, KEY }

internal sealed interface Selection {
    data object New : Selection
    data class Existing(val id: String) : Selection
}

internal data class Draft(val base: Revision?, val original: String, val text: String) {
    val dirty get() = text != original
}

internal sealed interface ExportFile {
    data class Markdown(val revision: Revision) : ExportFile
    data class Key(val fingerprint: String) : ExportFile
}

internal data class ScreenState(
    val loading: Boolean = true,
    val loadFailed: Boolean = false,
    val destination: Destination = Destination.NOTES,
    val selection: Selection? = null,
    val draft: Draft? = null,
    val query: String = "",
    val busy: Boolean = false,
    val authorizing: Boolean = false,
    val folders: List<DriveFolder>? = null,
    @get:StringRes val message: Int? = null,
)

internal class NoteViewModel(
    application: Application,
    private val savedState: SavedStateHandle,
) : AndroidViewModel(application) {
    private val app = application as SealNoteApplication
    val vault = app.vault.snapshot
    val sync = app.sync
    private val _screen = MutableStateFlow(ScreenState())
    val screen = _screen.asStateFlow()

    init {
        if (sync.location.value != null) load() else update { copy(loading = false) }
    }

    fun load() {
        viewModelScope.launch {
            update { copy(loading = true, loadFailed = false) }
            try {
                app.vault.load()
                update { copy(loading = false) }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                update { copy(loading = false, loadFailed = true) }
            }
        }
    }

    fun destination(value: Destination) = update {
        copy(destination = value, selection = null, draft = null, query = "")
    }

    fun open(note: NoteItem) = update { copy(selection = Selection.Existing(note.id), draft = null) }

    fun create() = update {
        copy(
            destination = Destination.NOTES, selection = Selection.New, draft = Draft(null, "", ""), query = "",
        )
    }

    fun closeEditor() = update { copy(selection = null, draft = null) }

    fun setQuery(query: String) = update { copy(query = query) }

    fun edit(draft: Draft, text: String) = update { copy(draft = draft.copy(text = text)) }

    fun save(draft: Draft) {
        if (draft.text.toByteArray(Charsets.UTF_8).size > MAX_NOTE_BYTES) {
            message(R.string.note_too_large)
            return
        }
        operation(R.string.save_failed) {
            val id = app.vault.save(draft.base, draft.text)
            _screen.value = _screen.value.copy(selection = Selection.Existing(id), draft = null)
            sync.scheduleAfterWrite()
            message(if (sync.status.value.account != null) R.string.sync_queued else R.string.note_saved)
        }
    }

    fun trash(revision: Revision, trashed: Boolean) = operation(R.string.save_failed) {
        app.vault.moveToTrash(revision, trashed)
        closeEditor()
        sync.scheduleAfterWrite()
        message(if (trashed) R.string.note_trashed else R.string.note_restored)
    }

    fun resolve(chosen: Revision, versions: Set<String>) = operation(R.string.resolve_failed) {
        app.vault.resolve(chosen, versions)
        sync.scheduleAfterWrite()
        message(R.string.conflict_resolved)
    }

    fun import(uri: Uri, kind: ImportKind) = operation(
        if (kind == ImportKind.KEY) R.string.key_import_failed else R.string.note_import_failed,
    ) {
        val maxBytes = if (kind == ImportKind.KEY) MAX_KEY_FILE_BYTES else MAX_FILE_BYTES
        val text = withContext(Dispatchers.IO) {
            checkNotNull(app.contentResolver.openInputStream(uri)).use { it.readBounded(maxBytes) }
                .decodeToString(throwOnInvalidSequence = true)
        }
        when (kind) {
            ImportKind.KEY -> {
                app.vault.importKey(text)
                message(R.string.key_imported)
            }
            ImportKind.MARKDOWN -> {
                val id = app.vault.importMarkdown(text)
                _screen.value = _screen.value.copy(
                    destination = Destination.NOTES, selection = Selection.Existing(id), draft = null, query = "",
                )
                sync.scheduleAfterWrite()
                message(R.string.note_imported)
            }
        }
    }

    fun prepareExport(request: ExportFile) {
        savedState["export_id"] = when (request) {
            is ExportFile.Key -> "key:" + request.fingerprint
            is ExportFile.Markdown -> "note:" + request.revision.id
        }
    }

    fun finishExport(uri: Uri?) {
        val id = savedState.remove<String>("export_id") ?: return
        if (uri == null) return
        operation(R.string.export_failed) {
            val contents = if (id.startsWith("key:")) {
                app.vault.exportKey(id.removePrefix("key:"))
            } else {
                app.vault.exportMarkdown(id.removePrefix("note:"))
            }
            withContext(Dispatchers.IO) {
                checkNotNull(app.contentResolver.openOutputStream(uri, "wt")).use {
                    it.write(contents.toByteArray(Charsets.UTF_8))
                }
            }
            message(R.string.file_exported)
        }
    }

    fun setAuthorizing(value: Boolean) = update { copy(authorizing = value) }

    private var accessToken: String? = null

    fun selectTree(uri: Uri) = operation(R.string.folder_failed) {
        sync.selectTree(uri)
        update { ScreenState(loading = false) }
    }

    fun acceptAuthorization(token: String) {
        setAuthorizing(false)
        operation(R.string.google_setup_failed) {
            val folders = DriveApi(token).folders()
            accessToken = token
            update { copy(folders = folders) }
        }
    }

    fun cancelFolders() {
        accessToken = null
        update { copy(folders = null) }
    }

    fun openDrive(folder: DriveFolder?, name: String) = operation(R.string.google_setup_failed) {
        val token = checkNotNull(accessToken)
        val chosen = folder ?: DriveApi(token).createFolder(name.trim())
        sync.connect(token, chosen)
        accessToken = null
        update { ScreenState(loading = false) }
    }

    fun pauseSync() = operation(R.string.sync_pause_failed) { sync.pause() }

    fun clearMessage() = update { copy(message = null) }

    fun message(@StringRes value: Int) = update { copy(message = value) }

    private fun operation(@StringRes error: Int, action: suspend () -> Unit) {
        if (screen.value.busy) return
        update { copy(busy = true) }
        viewModelScope.launch {
            try {
                action()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: MissingKeyException) {
                message(R.string.import_matching_key)
            } catch (_: Exception) {
                message(error)
            } finally {
                update { copy(busy = false) }
            }
        }
    }

    private inline fun update(transform: ScreenState.() -> ScreenState) {
        _screen.value = _screen.value.transform()
    }
}
