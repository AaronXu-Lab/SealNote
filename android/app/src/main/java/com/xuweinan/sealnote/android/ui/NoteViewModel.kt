package com.xuweinan.sealnote.android.ui

import android.app.Application
import com.xuweinan.sealnote.android.data.Library
import com.xuweinan.sealnote.android.data.VaultSnapshot
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn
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
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

internal enum class Destination { NOTES, TRASH, SETTINGS }
internal enum class ImportKind { MARKDOWN, KEY }

internal sealed interface Selection {
    data object New : Selection
    data class Existing(val id: String) : Selection
}

internal data class EditorOptions(val font: Int, val line: Int, val privacy: Boolean, val theme: AppTheme)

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
    @get:StringRes val saveError: Int? = null,
    val authorizing: Boolean = false,
    val folders: List<DriveFolder>? = null,
    @get:StringRes val message: Int? = null,
)

internal class NoteViewModel(
    application: Application,
    private val savedState: SavedStateHandle,
) : AndroidViewModel(application) {
    private val app = application as SealNoteApplication
    private val preferences = app.getSharedPreferences("editor", Application.MODE_PRIVATE)
    private val _options = MutableStateFlow(EditorOptions(
        preferences.getInt("font", 14), preferences.getInt("line", 15),
        preferences.getBoolean("privacy", true),
        AppTheme.entries.firstOrNull { it.name == preferences.getString("theme", null) } ?: AppTheme.PINK,
    ))
    val options = _options.asStateFlow()

    fun setOptions(value: EditorOptions) {
        preferences.edit().putInt("font", value.font).putInt("line", value.line)
            .putBoolean("privacy", value.privacy).putString("theme", value.theme.name).apply()
        _options.value = value
    }

    val sync = app.sync
    val vault = combine(sync.location, app.folderVault.snapshot, app.repository(Library.DRIVE).snapshot) {
        selection, local, remote -> selection.combined(local, remote)
    }.stateIn(viewModelScope, SharingStarted.Eagerly, VaultSnapshot())

    private fun target(): Library {
        val selected = screen.value.selection as? Selection.Existing
        val source = selected?.let { Library.owner(it.id) } ?: checkNotNull(sync.location.value.destination)
        check(source in sync.location.value.available)
        return source
    }

    fun enable(source: Library, checked: Boolean) = operation(R.string.folder_failed) {
        sync.enable(source, checked)
    }
    private val _screen = MutableStateFlow(ScreenState())
    val screen = _screen.asStateFlow()

    init {
        load()
    }

    fun load() {
        viewModelScope.launch {
            update { copy(loading = true, loadFailed = false) }
            try {
                sync.load()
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

    private var timer: Job? = null
    private val writes = Mutex()

    fun edit(draft: Draft, text: String) {
        if (screen.value.busy) return
        update { copy(draft = (this.draft ?: draft).copy(text = text), saveError = null) }
        timer?.cancel()
        timer = viewModelScope.launch {
            delay(500)
            timer = null // A later keystroke must never cancel a write already in progress.
            persist()
        }
    }

    fun flushBackground() {
        if (screen.value.busy || screen.value.draft == null) return
        timer?.cancel()
        viewModelScope.launch { persist() }
    }

    // Re-read the latest draft under the lock. Typing during I/O keeps the same editor
    // and rebases the next save on the exact revision returned by the repository.
    private suspend fun persist(): Boolean = writes.withLock {
        val draft = screen.value.draft ?: return@withLock true
        if (!draft.dirty || (screen.value.selection == Selection.New && draft.text.isBlank())) return@withLock true
        if (draft.text.toByteArray(Charsets.UTF_8).size > MAX_NOTE_BYTES) {
            update { copy(saveError = R.string.note_too_large) }
            return@withLock false
        }
        try {
            val source = target()
            val written = app.repository(source).save(draft.base, draft.text)
            update { copy(draft = this.draft?.copy(base = written, original = draft.text), saveError = null) }
            if (source == Library.DRIVE) sync.scheduleAfterWrite()
            true
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            update { copy(saveError = if (error is MissingKeyException) R.string.import_matching_key else R.string.save_failed) }
            false
        }
    }

    fun keepEditing() = update { copy(saveError = null) }

    fun discard() {
        timer?.cancel()
        update { copy(selection = null, draft = null, saveError = null) }
    }

    fun navigate(action: () -> Unit) {
        if (screen.value.busy) return
        if (screen.value.draft == null) {
            action()
            return
        }
        timer?.cancel()
        operation(R.string.save_failed) {
            if (!persist()) return@operation
            val draft = screen.value.draft
            if (screen.value.selection == Selection.New && draft != null && draft.text.isBlank()) {
                draft.base?.let { move(it, true) }
            }
            action()
        }
    }

    private suspend fun move(revision: Revision, trashed: Boolean) {
        val source = target()
        app.repository(source).moveToTrash(revision, trashed)
        if (source == Library.DRIVE) sync.scheduleAfterWrite()
    }

    fun trash(revision: Revision?, trashed: Boolean) {
        timer?.cancel()
        operation(R.string.save_failed) {
            if (!persist()) return@operation
            val current = screen.value.draft?.base ?: revision
            if (current != null) move(current, trashed)
            closeEditor()
            if (current != null) message(if (trashed) R.string.note_trashed else R.string.note_restored)
        }
    }

    fun moveFromList(item: NoteItem) = operation(R.string.save_failed) {
        val source = Library.owner(item.id)
        check(source in sync.location.value.available && !item.conflicted)
        val active = (screen.value.selection as? Selection.Existing)?.id == item.id ||
            screen.value.draft?.base?.id == item.latest.revision.id && source == target()
        if (active) {
            timer?.cancel()
            if (!persist()) return@operation
        }
        val revision = if (active) screen.value.draft?.base ?: item.latest.revision else item.latest.revision
        app.repository(source).moveToTrash(revision, !item.trashed)
        if (source == Library.DRIVE) sync.scheduleAfterWrite()
        if (active) closeEditor()
        message(if (item.trashed) R.string.note_restored else R.string.note_trashed)
    }

    fun resolve(chosen: Revision, versions: Set<String>) = operation(R.string.resolve_failed) {
        val source = target()
        app.repository(source).resolve(chosen, versions)
        if (source == Library.DRIVE) sync.scheduleAfterWrite()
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
                // In Settings the default for new notes can differ from the library to unlock.
                val source = if (screen.value.selection != null) target() else
                    sync.location.value.available.firstOrNull { app.repository(it).unlocksAny(text) } ?: target()
                app.repository(source).importKey(text)
                message(R.string.key_imported)
            }
            ImportKind.MARKDOWN -> {
                val source = target()
                val id = source.key(app.repository(source).importMarkdown(text))
                _screen.value = _screen.value.copy(
                    destination = Destination.NOTES, selection = Selection.Existing(id), draft = null, query = "",
                )
                if (source == Library.DRIVE) sync.scheduleAfterWrite()
                message(R.string.note_imported)
            }
        }
    }

    fun prepareExport(request: ExportFile) {
        savedState["export_id"] = when (request) {
            is ExportFile.Key -> "key:" + request.fingerprint
            is ExportFile.Markdown -> "note:" + target().key(request.revision.id)
        }
    }

    fun finishExport(uri: Uri?) {
        val id = savedState.remove<String>("export_id") ?: return
        if (uri == null) return
        operation(R.string.export_failed) {
            val contents = if (id.startsWith("key:")) {
                val fingerprint = id.removePrefix("key:")
                val source = sync.location.value.available.first { fingerprint in app.repository(it).snapshot.value.fingerprints }
                app.repository(source).exportKey(fingerprint)
            } else {
                val key = id.removePrefix("note:")
                app.repository(Library.owner(key)).exportMarkdown(key.substringAfter(':'))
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
            if (folders.isEmpty()) {
                sync.connect(token)
                update { ScreenState(loading = false) }
            } else {
                accessToken = token
                update { copy(folders = folders) }
            }
        }
    }

    fun cancelFolders() {
        accessToken = null
        update { copy(folders = null) }
    }

    fun openDrive(folder: DriveFolder?) = operation(R.string.google_setup_failed) {
        val token = checkNotNull(accessToken)
        sync.connect(token, folder)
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
