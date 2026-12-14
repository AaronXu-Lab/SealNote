package com.xuweinan.sealnote.android.data

import java.time.Instant
import java.util.UUID

internal const val ENCRYPTED_PREFIX = "snenc:v1:"
internal const val MAX_NOTE_BYTES = 512 * 1024
internal const val MAX_FILE_BYTES = 1024 * 1024
internal const val MAX_KEY_FILE_BYTES = 16 * 1024

internal fun newId(): String = UUID.randomUUID().toString()
private fun isId(value: String): Boolean = runCatching {
    UUID.fromString(value).toString().equals(value, ignoreCase = true)
}.getOrDefault(false)

internal data class MarkdownNote(
    val id: String,
    val createdAt: Instant,
    val updatedAt: Instant,
    val body: String,
) {
    fun render(extraFields: Map<String, String> = emptyMap()): String = buildString {
        appendLine("---")
        appendLine("note_id: \"$id\"")
        appendLine("created_at: \"$createdAt\"")
        appendLine("updated_at: \"$updatedAt\"")
        extraFields.forEach { (key, value) -> appendLine("$key: \"$value\"") }
        appendLine("---")
        if (body.isNotEmpty()) {
            appendLine()
            append(body)
        }
    }

    companion object {
        fun parse(text: String): Pair<MarkdownNote, Map<String, String>> {
            val input = text.removePrefix("\uFEFF")
            val firstNewline = input.indexOf('\n')
            require(firstNewline >= 0 && input.substring(0, firstNewline).trimEnd('\r') == "---")
            val end = Regex("(?m)^---\\r?(?:\\n|\\z)").find(input, firstNewline + 1)
                ?: error("Missing frontmatter terminator")
            val fields = input.substring(firstNewline + 1, end.range.first).lineSequence()
                .filter { ':' in it }
                .associate { it.substringBefore(':').trim() to it.substringAfter(':').trim().removeSurrounding("\"") }
            val body = input.substring(end.range.last + 1).let {
                if (it.startsWith("\r\n")) it.drop(2) else it.removePrefix("\n")
            }
            val id = fields.getValue("note_id").lowercase()
            require(isId(id))
            return MarkdownNote(
                id, Instant.parse(fields.getValue("created_at")), Instant.parse(fields.getValue("updated_at")), body,
            ) to fields
        }
    }
}

/** Every edit, trash action or conflict resolution adds a new revision for the same note. */
internal data class Revision(
    val id: String,
    val note: MarkdownNote,
    val parents: Set<String>,
    val fingerprint: String,
    val trashed: Boolean,
    val displayTitle: String? = null,
) {
    fun render(): String = note.render(
        mapOf(
            "sealnote_android" to "1",
            "revision_id" to id,
            "parents" to parents.sorted().joinToString(","),
            "key_fingerprint" to fingerprint,
            "trashed" to trashed.toString(),
        )
    )

    companion object {
        fun parse(text: String): Revision {
            val (note, fields) = MarkdownNote.parse(text)
            require(fields["sealnote_android"] == "1")
            val id = fields.getValue("revision_id")
            val parentField = fields.getValue("parents")
            val parents = if (parentField.isEmpty()) emptySet() else parentField.split(',').toSet()
            val fingerprint = fields.getValue("key_fingerprint")
            require(isId(id) && parents.all(::isId) && id !in parents)
            require(fingerprint.matches(Regex("[0-9a-f]{64}")) && note.body.startsWith(ENCRYPTED_PREFIX))
            return Revision(id, note, parents, fingerprint, fields.getValue("trashed").toBooleanStrict())
        }
    }
}

internal data class NoteHeads(val versions: List<Revision>) {
    val latest: Revision get() = versions.first()
    val trashed: Boolean get() = versions.all { it.trashed }
    val conflicted: Boolean get() = versions.size > 1
}

internal fun noteHeads(revisions: Collection<Revision>): Map<String, NoteHeads> =
    revisions.groupBy { it.note.id }.mapNotNull { (noteId, versions) ->
        val parents = versions.flatMapTo(HashSet()) { it.parents }
        val heads = versions.filterNot { it.id in parents }
            .sortedWith(compareBy<Revision> { it.trashed }.thenByDescending { it.note.updatedAt }.thenBy { it.id })
        if (heads.isEmpty()) null else noteId to NoteHeads(heads)
    }.toMap()
