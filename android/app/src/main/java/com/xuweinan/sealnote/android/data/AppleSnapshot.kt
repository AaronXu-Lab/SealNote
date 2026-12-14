package com.xuweinan.sealnote.android.data

import com.dd.plist.BinaryPropertyListParser
import com.dd.plist.BinaryPropertyListWriter
import com.dd.plist.NSData
import com.dd.plist.NSDictionary
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest
import java.text.Normalizer
import java.time.Instant
import java.time.temporal.ChronoUnit

internal const val MAX_SNAPSHOT = 64 * 1024 * 1024
private const val INDEX = "notes.json"
private const val DESCRIPTOR = ".meta/vault.json"

internal fun sha256(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes)
internal fun ByteArray.hex() = joinToString("") { "%02x".format(it) }
private fun String.canonical() = Normalizer.normalize(this, Normalizer.Form.NFC)
private fun String.pathKey() = canonical().lowercase()
private fun ByteArray.json() = JSONObject(decodeToString(throwOnInvalidSequence = true))
private fun Instant.iso() = truncatedTo(ChronoUnit.SECONDS).toString()
private fun String.safe() = isNotEmpty() && this != "." && this != ".." && '/' !in this && '\u0000' !in this

/** Same immutable file set as GoogleDriveSnapshot.swift. Never extract remote paths to disk. */
internal class AppleSnapshot private constructor(internal val files: Map<String, ByteArray>) {
    private val paths = files.keys.associateBy { it.pathKey() }
    private val index = files.getValue(INDEX).json()
    private val entries = index.getJSONArray("entries")
    private val descriptor = files.getValue(DESCRIPTOR).json()
    val vaultId = descriptor.getString("vaultId")
    val revisions: List<Revision>
    val digest by lazy {
        val hash = MessageDigest.getInstance("SHA-256")
        // Swift compares canonically equivalent strings by Unicode scalar, not UTF-16 order.
        for (path in files.keys.sortedWith { a, b -> comparePaths(a.canonical(), b.canonical()) }) {
            hash.update(path.toByteArray())
            hash.update(0.toByte())
            hash.update(sha256(files.getValue(path)))
        }
        hash.digest().hex()
    }

    init {
        require(paths.size == files.size && files.keys.all(::allowed))
        require(files.values.sumOf { it.size.toLong() } <= MAX_SNAPSHOT)
        require(index.getInt("version") == 1 && index.getString("type") == "note_index")
        index.getString("app")
        require(vaultId.isNotBlank() && descriptor.getInt("schemaVersion") == 1)
        Instant.parse(descriptor.getString("createdAt"))
        revisions = List(entries.length()) { i ->
            val entry = entries.getJSONObject(i)
            val path = paths.getValue(entry.path().pathKey())
            val data = files.getValue(path)
            val (note, fields) = MarkdownNote.parse(data.decodeToString(throwOnInvalidSequence = true))
            require(fields["note_id"] == entry.getString("note_id"))
            val encrypted = note.body.startsWith(ENCRYPTED_PREFIX)
            require(entry.getString("mode") == if (encrypted) "encrypted" else "plain")
            val id = sha256((path + "\u0000" + sha256(data).hex()).toByteArray()).hex()
            Revision(id, note, emptySet(), "", path.startsWith("trash/"),
                fields["title"]?.takeIf { it.isNotBlank() })
        }
        require(revisions.distinctBy { it.note.id }.size == revisions.size)
        for ((path, data) in files) if (path.endsWith("/manifest.json")) {
            val manifest = data.json()
            val directory = path.substringBeforeLast('/')
            require(manifest.getString("noteId") == directory.substringAfterLast('/'))
            val attachments = manifest.optJSONArray("attachments") ?: continue
            for (i in 0 until attachments.length()) {
                val name = attachments.getJSONObject(i).getString("fileName")
                require(name.safe() && "$directory/$name".pathKey() in paths)
            }
        }
    }

    fun markdown(revisionId: String): String {
        val pos = revisions.indexOfFirst { it.id == revisionId }
        require(pos >= 0)
        val path = paths.getValue(entries.getJSONObject(pos).path().pathKey())
        return files.getValue(path).decodeToString()
    }

    fun encode(): ByteArray {
        val contents = NSDictionary()
        files.forEach { (path, data) -> contents.put(path, NSData(data)) }
        val root = NSDictionary()
        root.put("files", contents)
        return BinaryPropertyListWriter.writeToArray(root).also { require(it.size <= MAX_SNAPSHOT) }
    }

    /** Patch only the affected entry. Preserve Apple titles, unknown fields, attachments and conflicts. */
    fun applying(change: Revision): AppleSnapshot {
        val result = files.toMutableMap()
        val updated = files.getValue(INDEX).json()
        val list = updated.getJSONArray("entries")
        val position = revisions.indexOfFirst { it.note.id == change.note.id }
        val entry = if (position < 0) {
            check(change.parents.isEmpty())
            JSONObject().put("note_id", change.note.id).put("file_name", change.note.id + ".md")
                .also { list.put(it) }
        } else list.getJSONObject(position)
        val id = entry.getString("note_id")
        val old = revisions.getOrNull(position)
        val note = change.note.copy(id = id,
            createdAt = change.note.createdAt.truncatedTo(ChronoUnit.MILLIS),
            updatedAt = change.note.updatedAt.truncatedTo(ChronoUnit.MILLIS))
        val rendered = if (old == null) note.render() else {
            check(change.parents == setOf(old.id)) { "Note has changed since editing began" }
            val path = paths.getValue(entry.path().pathKey())
            val original = checkNotNull(result.remove(path)).decodeToString()
            val header = original.substringBefore("\n---")
            val time = Regex("(?m)^updated_at:.*$")
            require(time.containsMatchIn(header))
            val body = if (note.body.isEmpty()) "" else "\n" + note.body
            time.replace(header, "updated_at: \"${note.updatedAt}\"") + "\n---\n" + body
        }
        if (old?.trashed != change.trashed) {
            val from = (if (change.trashed) "" else "trash/") + "attachments/$id/"
            val to = (if (change.trashed) "trash/" else "") + "attachments/$id/"
            for (path in files.keys.filter { it.startsWith(from) }) {
                val target = to + path.removePrefix(from)
                check(target.pathKey() !in paths)
                result[target] = checkNotNull(result.remove(path))
            }
            if (change.trashed) {
                entry.put("deleted_at", note.updatedAt.iso())
                    .put("purge_after", note.updatedAt.plus(30, ChronoUnit.DAYS).iso())
                    .put("original_location", "notes")
            } else {
                for (key in listOf("deleted_at", "purge_after", "original_location")) entry.remove(key)
            }
        }
        entry.put("location", if (change.trashed) "trash" else "notes")
        entry.put("mode", if (note.body.startsWith(ENCRYPTED_PREFIX)) "encrypted" else "plain")
        if (result.keys.any { it.pathKey() == entry.path().pathKey() }) entry.put("file_name", newId() + ".md")
        check(result.put(entry.path(), rendered.toByteArray()) == null)
        result[INDEX] = updated.toString().toByteArray()
        return AppleSnapshot(result)
    }

    private fun JSONObject.path(): String {
        val name = getString("file_name")
        require(name.safe() && name.endsWith(".md"))
        return when (getString("location")) {
            "notes" -> name
            "trash" -> "trash/$name"
            else -> error("Invalid location")
        }
    }

    companion object {
        fun empty() = AppleSnapshot(mapOf(
            INDEX to JSONObject().put("version", 1).put("app", "Seal Note")
                .put("type", "note_index").put("entries", JSONArray()).toString().toByteArray(),
            DESCRIPTOR to JSONObject().put("vaultId", newId()).put("createdAt", Instant.now().iso())
                .put("schemaVersion", 1).toString().toByteArray(),
        ))

        fun decode(data: ByteArray): AppleSnapshot {
            require(data.size in 40..MAX_SNAPSHOT && data.decodeToString(0, 8) == "bplist00")
            val root = BinaryPropertyListParser.parse(data) as NSDictionary
            val contents = root.objectForKey("files") as NSDictionary
            return AppleSnapshot(contents.allKeys().associateWith { (contents.objectForKey(it) as NSData).bytes() })
        }

        private fun allowed(path: String): Boolean {
            val parts = path.split('/')
            if (!parts.all { it.safe() }) return false
            if (path == INDEX || path == DESCRIPTOR) return true
            return when (parts.size) {
                1 -> path.endsWith(".md")
                2 -> parts.first() in listOf("trash", "conflicts") && path.endsWith(".md")
                3 -> parts.first() == "attachments"
                4 -> parts.first() == "trash" && parts[1] == "attachments"
                else -> false
            }
        }

        private fun comparePaths(a: String, b: String): Int {
            var i = 0
            while (i < minOf(a.length, b.length)) {
                val code = a.codePointAt(i)
                val diff = code - b.codePointAt(i)
                if (diff != 0) return diff
                i += Character.charCount(code)
            }
            return a.length - b.length
        }
    }
}
