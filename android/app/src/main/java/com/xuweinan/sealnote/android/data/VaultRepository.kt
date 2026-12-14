package com.xuweinan.sealnote.android.data

import com.xuweinan.sealnote.android.sync.AppleDrive
import com.xuweinan.sealnote.android.sync.syncApple
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.nio.charset.StandardCharsets.UTF_8
import java.time.Instant

internal data class NoteVersion(val revision: Revision, val body: String?) {
    val title: String?
        get() = if (body == null) null else revision.displayTitle ?: body.lineSequence().map { it.trim().trimStart('#').trim() }
            .firstOrNull { it.isNotEmpty() }?.take(80)
}

internal data class NoteItem(val id: String, val versions: List<NoteVersion>, val trashed: Boolean, val sourceLabel: String? = null) {
    val latest get() = versions.first()
    val conflicted get() = versions.size > 1
}

internal data class VaultSnapshot(
    val notes: List<NoteItem> = emptyList(),
    val fingerprints: List<String> = emptyList(),
)

internal class MissingKeyException : Exception()

internal class VaultRepository(initial: VaultFiles?) {
    private var current = initial
    private val files get() = checkNotNull(current) { "Choose a storage location first" }
    private val mutex = Mutex()

    suspend fun switchTo(next: VaultFiles, requireEmpty: Boolean = false, commit: () -> Unit) = withContext(Dispatchers.IO) {
        mutex.withLock {
            if (requireEmpty) check(revisions.isEmpty())
            val existing = next.readRevisions()
            val storedKeys = next.readKeys()
            commit()
            current = next
            revisions.clear()
            keys.clear()
            revisions.putAll(existing.associateBy { it.id })
            keys.putAll(storedKeys.associateBy { it.fingerprint })
            publish()
            loaded = true
        }
    }
    private var loaded = false
    private val revisions = linkedMapOf<String, Revision>()
    private val keys = sortedMapOf<String, VaultKeyFile>()
    private val _snapshot = MutableStateFlow(VaultSnapshot())
    val snapshot = _snapshot.asStateFlow()

    suspend fun load() = access { Unit }

    suspend fun save(base: Revision?, body: String): Revision = access {
        require(body.toByteArray(UTF_8).size <= MAX_NOTE_BYTES)
        val plain = files.apple && base != null && !base.note.body.startsWith(ENCRYPTED_PREFIX)
        val key = when {
            plain -> null
            base == null -> keyForNewNote()
            else -> matchingKey(base) ?: throw MissingKeyException()
        }
        if (plain) require(!body.startsWith(ENCRYPTED_PREFIX))
        val now = Instant.now()
        val note = MarkdownNote(
            id = base?.note?.id ?: newId(),
            createdAt = base?.note?.createdAt ?: now,
            updatedAt = now,
            body = if (key == null) body else NoteCrypto.encrypt(body, key.material),
        )
        val persisted = append(Revision(newId(), note, setOfNotNull(base?.id), key?.fingerprint.orEmpty(), false))
        publish()
        persisted
    }

    suspend fun moveToTrash(base: Revision, trashed: Boolean) = access {
        check(noteHeads(revisions.values)[base.note.id]?.versions?.singleOrNull()?.id == base.id)
        check(base.trashed != trashed)
        append(base.copy(id = newId(), note = base.note.copy(updatedAt = Instant.now()),
            parents = setOf(base.id), trashed = trashed))
        publish()
    }

    suspend fun resolve(chosen: Revision, observedVersions: Set<String>) = access {
        val heads = noteHeads(revisions.values).getValue(chosen.note.id).versions
        check(heads.mapTo(HashSet()) { it.id } == observedVersions && chosen in heads && heads.size > 1)
        append(chosen.copy(id = newId(), note = chosen.note.copy(updatedAt = Instant.now()),
            parents = observedVersions))
        publish()
    }

    suspend fun unlocksAny(text: String): Boolean = access {
        val key = VaultKeyFile.parse(text)
        snapshot.value.notes.any { item ->
            item.versions.any { it.body == null && runCatching {
                NoteCrypto.decrypt(it.revision.note.body, key.material)
            }.isSuccess }
        }
    }

    suspend fun importKey(text: String) = access {
        val key = VaultKeyFile.parse(text)
        if (key.fingerprint !in keys) {
            files.writeKey(key)
            keys[key.fingerprint] = key
            publish()
        }
    }

    suspend fun exportKey(fingerprint: String): String = access { keys.getValue(fingerprint).render() }

    suspend fun exportMarkdown(revisionId: String): String = access {
        if (files.apple) checkNotNull(files.readApple()).markdown(revisionId)
        else revisions.getValue(revisionId).note.render()
    }

    suspend fun importMarkdown(text: String): String = access {
        val hasFrontmatter = text.removePrefix("\uFEFF").let { it.startsWith("---\n") || it.startsWith("---\r\n") }
        val parsed = if (hasFrontmatter) runCatching { MarkdownNote.parse(text).first }.getOrNull() else null
        val body = parsed?.body ?: text
        require(body.toByteArray(UTF_8).size <= MAX_NOTE_BYTES || body.startsWith(ENCRYPTED_PREFIX))
        val encrypted = if (body.startsWith(ENCRYPTED_PREFIX)) {
            val key = keys.values.firstOrNull { runCatching { NoteCrypto.decrypt(body, it.material) }.isSuccess }
                ?: throw MissingKeyException()
            body to key
        } else {
            val key = keyForNewNote()
            NoteCrypto.encrypt(body, key.material) to key
        }
        // Importing a file creates a separate note, even when its source still exists.
        val now = Instant.now()
        val note = MarkdownNote(newId(), parsed?.createdAt ?: now, now, encrypted.first)
        append(Revision(newId(), note, emptySet(), encrypted.second.fingerprint, false))
        publish()
        note.id
    }

    suspend fun revisions(): List<Revision> = access { revisions.values.toList() }

    suspend fun receive(downloads: List<Revision>) = access {
        var changed = false
        try {
            for (revision in downloads) {
                val existing = revisions[revision.id]
                if (existing == null) {
                    append(revision)
                    changed = true
                } else {
                    check(existing == revision) { "Revision identity collision" }
                }
            }
        } finally {
            if (changed) publish()
        }
    }

    suspend fun uploadId(revisionId: String): String? = access { files.uploadId(revisionId) }

    suspend fun rememberUploadId(revisionId: String, driveId: String) = access {
        files.rememberUploadId(revisionId, driveId)
    }

    // Serialize sync and edits. Reject a stale editor base instead of replacing a remote change.
    suspend fun synchronizeApple(drive: AppleDrive) = withContext(Dispatchers.IO) {
        mutex.withLock {
            val local = files.readApple()
            val storedKeys = files.readKeys()
            syncApple(drive, local, files.readState()) { state, incoming ->
                if (incoming != null) {
                    files.writeApple(incoming)
                    revisions.clear()
                    revisions.putAll(incoming.revisions.associateBy { it.id })
                    keys.clear()
                    keys.putAll(storedKeys.associateBy { it.fingerprint })
                    loaded = true
                    publish()
                }
                files.writeState(state)
            }
        }
    }

    private fun matchingKey(revision: Revision): VaultKeyFile? =
        keys[revision.fingerprint] ?: if (files.apple) keys.values.firstOrNull {
            runCatching { NoteCrypto.decrypt(revision.note.body, it.material) }.isSuccess
        } else null

    private fun append(revision: Revision): Revision {
        if (files.apple) {
            val next = (files.readApple() ?: AppleSnapshot.empty()).applying(revision)
            files.writeApple(next)
            revisions.clear()
            revisions.putAll(next.revisions.associateBy { it.id })
            return next.revisions.single { it.note.id == revision.note.id }
        }
        check(revision.id !in revisions)
        files.write(revision)
        revisions[revision.id] = revision
        return revision
    }

    private fun keyForNewNote(): VaultKeyFile {
        if (files.apple) {
            val encrypted = revisions.values.filter { it.note.body.startsWith(ENCRYPTED_PREFIX) }
            if (encrypted.isNotEmpty()) return encrypted.firstNotNullOfOrNull(::matchingKey) ?: throw MissingKeyException()
        }
        keys.values.firstOrNull()?.let { return it }
        if (!files.apple && revisions.isNotEmpty()) throw MissingKeyException()
        val generated = VaultKeyFile.generate()
        files.writeKey(generated)
        keys[generated.fingerprint] = generated
        return generated
    }

    private fun publish() {
        val notes = noteHeads(revisions.values).map { (id, heads) ->
            NoteItem(id, heads.versions.map { revision ->
                val body = when {
                    files.apple && !revision.note.body.startsWith(ENCRYPTED_PREFIX) -> revision.note.body
                    else -> {
                        val candidates = if (files.apple) keys.values else listOfNotNull(keys[revision.fingerprint])
                        candidates.firstNotNullOfOrNull { key ->
                            runCatching { NoteCrypto.decrypt(revision.note.body, key.material) }.getOrNull()
                        }
                    }
                }
                NoteVersion(revision, body)
            }, heads.trashed)
        }.sortedByDescending { it.latest.revision.note.updatedAt }
        _snapshot.value = VaultSnapshot(notes, keys.keys.toList())
    }

    private suspend fun <T> access(block: () -> T): T = withContext(Dispatchers.IO) {
        mutex.withLock {
            if (!loaded) {
                val existing = files.readRevisions()
                val storedKeys = files.readKeys()
                revisions.putAll(existing.associateBy { it.id })
                keys.putAll(storedKeys.associateBy { it.fingerprint })
                publish()
                loaded = true
            }
            block()
        }
    }
}
