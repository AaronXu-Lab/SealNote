package com.xuweinan.sealnote.android.data

import org.junit.Assert.*
import org.junit.Test

class LibrarySelectionTest {
    @Test fun checkedDoesNotMeanConfigured() {
        val initial = LibrarySelection()
        assertTrue(initial.folderChecked)
        assertFalse(initial.driveChecked)
        assertNull(initial.destination)
        assertEquals(Library.DRIVE, initial.copy(drive = "Google Drive", driveChecked = true).destination)
    }

    @Test fun sameIdInTwoLibrariesStaysDistinctAndDefaultDoesNotFilter() {
        val both = LibrarySelection("Notes", "Google Drive", driveChecked = true)
        assertEquals(Library.FOLDER, both.destination)
        val remoteDefault = both.copy(preferred = Library.DRIVE)
        assertEquals(Library.DRIVE, remoteDefault.destination)
        assertEquals(Library.FOLDER, remoteDefault.copy(unavailable = setOf(Library.DRIVE)).destination)
        assertEquals(Library.DRIVE, both.copy(folderChecked = false).destination)
        val now = java.time.Instant.EPOCH
        val key = ByteArray(32)
        val revision = Revision(newId(), MarkdownNote("id", now, now, NoteCrypto.encrypt("body", key)),
            emptySet(), NoteCrypto.fingerprint(key), false)
        val snapshot = VaultSnapshot(listOf(NoteItem("id", listOf(NoteVersion(revision, "body")), false)))
        val notes = remoteDefault.combined(snapshot, snapshot).notes
        assertEquals(2, notes.size)
        assertEquals(setOf("Notes", "Google Drive"), notes.map { it.sourceLabel }.toSet())
        assertEquals(setOf(Library.FOLDER.key("id"), Library.DRIVE.key("id")), notes.map { it.id }.toSet())
        assertEquals("id", notes.last().latest.revision.note.id)
        assertEquals(Library.DRIVE, Library.owner(Library.DRIVE.key("id")))
    }
}
