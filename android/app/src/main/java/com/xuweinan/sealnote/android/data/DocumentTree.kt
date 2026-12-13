package com.xuweinan.sealnote.android.data

import android.content.ContentResolver
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import java.io.IOException

/** Immutable encrypted revisions live in the selected tree. Keys stay in Android Keystore. */
internal class DocumentTree(private val resolver: ContentResolver, private val tree: Uri) {
    private val rootId = DocumentsContract.getTreeDocumentId(tree)
    private val root = DocumentsContract.buildDocumentUriUsingTree(tree, rootId)
    private val revisionName = Regex("[0-9a-f-]{36}\\.md")

    fun read(): List<Revision> {
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, rootId)
        val columns = arrayOf(Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME)
        val documents = checkNotNull(resolver.query(children, columns, null, null, null)).use { cursor ->
            check(!cursor.extras.getBoolean(DocumentsContract.EXTRA_LOADING))
            buildList {
                while (cursor.moveToNext()) {
                    val name = cursor.getString(1)
                    if (name == ".DS_Store") continue
                    check(revisionName.matches(name)) { "Choose an empty directory or a Seal Note Android directory" }
                    add(name to DocumentsContract.buildDocumentUriUsingTree(tree, cursor.getString(0)))
                }
            }
        }
        return documents.map { (name, uri) ->
            readRevision(uri).also { check(name == it.id + ".md") }
        }
    }

    private fun readRevision(uri: Uri): Revision {
        val bytes = checkNotNull(resolver.openInputStream(uri)).use { it.readBounded(MAX_FILE_BYTES) }
        return Revision.parse(bytes.decodeToString(throwOnInvalidSequence = true))
    }

    fun write(revision: Revision) {
        val name = revision.id + ".md"
        val uri = DocumentsContract.createDocument(resolver, root, "text/markdown", name)
            ?: throw IOException("Cannot create Markdown document")
        try {
            checkNotNull(resolver.openOutputStream(uri, "wt")).use { it.write(revision.render().toByteArray()) }
            check(readRevision(uri) == revision)
        } catch (error: Exception) {
            runCatching { DocumentsContract.deleteDocument(resolver, uri) }
            throw error
        }
    }
}
