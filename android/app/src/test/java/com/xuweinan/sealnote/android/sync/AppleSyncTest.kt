package com.xuweinan.sealnote.android.sync

import com.xuweinan.sealnote.android.data.*
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test
import java.time.Instant

class AppleSyncTest {
    private val fixture = checkNotNull(javaClass.getResourceAsStream("/mac.snvault")).use { it.readBytes() }
    private val mac = AppleSnapshot.decode(fixture)
    private val first = AppleRevision("mac", AppleRevision.genesis, mac.digest)
    private fun change(snapshot: AppleSnapshot, trash: Boolean, body: String): AppleSnapshot {
        val old = snapshot.revisions.single()
        return snapshot.applying(old.copy(note = old.note.copy(body = body, updatedAt = Instant.EPOCH),
            parents = setOf(old.id), trashed = trash))
    }

    @Test fun swiftFixturePreservesTitleCaseAttachmentsAndTrash() {
        assertEquals("0b2081a7cf4a55e700c19cc7973d74bb1cc94730af84134f7fb1c2bf680e9825", mac.digest)
        assertEquals("Mac → Android", mac.revisions.single().note.body)
        val trash = change(mac, true, "Android → Mac")
        assertTrue(trash.files.keys.any { it.startsWith("trash/attachments/ABCD") })
        val edited = change(AppleSnapshot.decode(trash.encode()), false, "Android → Mac")
        assertTrue(edited.files.getValue("测试🍎.md").decodeToString().contains("title: \"跨平台\""))
        assertEquals(mac.files.keys, edited.files.keys)
        assertEquals(edited.digest, AppleSnapshot.decode(edited.encode()).digest)
        assertTrue(runCatching { edited.applying(mac.revisions.single()) }.isFailure)
    }

    @Test fun newEncryptedNoteRoundTrips() {
        val key = NoteCrypto.randomKey()
        val note = MarkdownNote(newId(), Instant.EPOCH, Instant.EPOCH, NoteCrypto.encrypt("secret", key))
        val next = mac.applying(Revision(newId(), note, emptySet(), NoteCrypto.fingerprint(key), false))
        assertEquals("secret", NoteCrypto.decrypt(AppleSnapshot.decode(next.encode()).revisions.last().note.body, key))
        assertArrayEquals(mac.files["测试🍎.md"], next.files["测试🍎.md"])
        java.io.File("build/interop").apply { mkdirs() }.resolve("android.snvault").writeBytes(next.encode())
        java.io.File("build/interop/digest").writeText(next.digest)
    }

    @Test fun markerDuplicateMissingAndBranch() {
        val marker = first.copy(snapshot = false)
        assertEquals(first, AppleRevision.parse("mac", first.name))
        assertEquals(listOf(first), AppleRevision.history(listOf(marker, first, marker)))
        assertThrows(MissingHistory::class.java) { AppleRevision.history(listOf(marker)) }
        assertThrows(MissingHistory::class.java) { AppleRevision.history(listOf(first.copy(parent = first.id))) }
        assertThrows(VaultConflict::class.java) { AppleRevision.history(listOf(first, first.copy(digest = first.id))) }
    }

    private inner class FakeDrive : AppleDrive {
        val history = mutableListOf(first)
        var bytes = fixture
        override suspend fun historyFiles() = history.toList()
        override suspend fun fetch(fileId: String) = bytes
        override suspend fun upload(revision: AppleRevision, data: ByteArray) {
            history.add(revision)
            bytes = data
        }
    }

    @Test fun syncInBothDirectionsAndRecoverLostUploadResponse() = runBlocking {
        val drive = FakeDrive()
        var state = AppleState()
        var local: AppleSnapshot? = null
        fun save(next: AppleState, incoming: AppleSnapshot?) {
            state = next
            if (incoming != null) local = incoming
        }
        syncApple(drive, local, state, ::save)
        assertEquals(mac.digest, local?.digest)
        local = change(mac, false, "changed")
        syncApple(drive, local, state, ::save)
        assertEquals(local.digest, AppleSnapshot.decode(drive.bytes).digest)
        val lost = AppleState(first.id, state.base)
        local = change(local, true, "changed")
        syncApple(drive, local, lost, ::save)
        assertEquals(3, drive.history.size)
        assertEquals(lost.pending, drive.history.last().parent)
        assertTrue(AppleSnapshot.decode(drive.bytes).revisions.single().trashed)
    }

    @Test fun corruptionAndConcurrentEditsDoNotOverwriteAnything() = runBlocking {
        val drive = FakeDrive()
        val changed = change(mac, false, "new")
        drive.history.add(AppleRevision("other", first.id, changed.digest))
        suspend fun attempt(local: AppleSnapshot?) = runCatching {
            syncApple(drive, local, AppleState(first.id)) { _, _ -> fail("unexpected write") }
        }.exceptionOrNull()
        assertTrue(attempt(mac) is IllegalArgumentException)
        assertTrue(attempt(change(mac, false, "other")) is VaultConflict)
        assertEquals(2, drive.history.size)
    }
}
