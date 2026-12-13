package com.xuweinan.sealnote.android.data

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
        get() = body?.lineSequence()?.map { it.trim().trimStart('#').trim() }
            ?.firstOrNull { it.isNotEmpty() }?.take(80)
}

internal data class NoteItem(val id: String, val versions: List<NoteVersion>, val trashed: Boolean) {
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

    suspend fun switchTo(next: VaultFiles, commit: () -> Unit) = withContext(Dispatchers.IO) {
        mutex.withLock {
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

    suspend fun save(base: Revision?, body: String): String = access {
        require(body.toByteArray(UTF_8).size <= MAX_NOTE_BYTES)
        val key = if (base == null) keyForNewNote() else keys[base.fingerprint] ?: throw MissingKeyException()
        val now = Instant.now()
        val note = MarkdownNote(
            id = base?.note?.id ?: newId(),
            createdAt = base?.note?.createdAt ?: now,
            updatedAt = now,
            body = NoteCrypto.encrypt(body, key.material),
        )
        append(Revision(newId(), note, setOfNotNull(base?.id), key.fingerprint, false))
        publish()
        note.id
    }

    suspend fun moveToTrash(base: Revision, trashed: Boolean) = access {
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

    suspend fun importKey(text: String) = access {
        val key = VaultKeyFile.parse(text)
        if (key.fingerprint !in keys) {
            files.writeKey(key)
            keys[key.fingerprint] = key
            publish()
        }
    }

    suspend fun exportKey(fingerprint: String): String = access { keys.getValue(fingerprint).render() }

    suspend fun exportMarkdown(revisionId: String): String = access { revisions.getValue(revisionId).note.render() }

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

    private fun append(revision: Revision) {
        check(revision.id !in revisions)
        files.write(revision)
        revisions[revision.id] = revision
    }

    private fun keyForNewNote(): VaultKeyFile {
        keys.values.firstOrNull()?.let { return it }
        if (revisions.isNotEmpty()) throw MissingKeyException()
        val generated = VaultKeyFile.generate()
        files.writeKey(generated)
        keys[generated.fingerprint] = generated
        return generated
    }

    private fun publish() {
        val notes = noteHeads(revisions.values).map { (id, heads) ->
            NoteItem(id, heads.versions.map { revision ->
                val body = keys[revision.fingerprint]?.let { key ->
                    runCatching { NoteCrypto.decrypt(revision.note.body, key.material) }.getOrNull()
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
