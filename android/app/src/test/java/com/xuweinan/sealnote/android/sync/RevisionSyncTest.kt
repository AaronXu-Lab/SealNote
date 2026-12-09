package com.xuweinan.sealnote.android.sync

import com.xuweinan.sealnote.android.data.MarkdownNote
import com.xuweinan.sealnote.android.data.NoteCrypto
import com.xuweinan.sealnote.android.data.Revision
import com.xuweinan.sealnote.android.data.newId
import com.xuweinan.sealnote.android.data.noteHeads
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException
import java.time.Instant

class RevisionSyncTest {
    private val account = DriveAccount("user-1", "test@example.com")
    private val key = ByteArray(32) { 5 }

    @Test
    fun offlineConcurrentEditsSurviveBothUploadOrdersAndResolutionSyncs() = runBlocking {
        val root = revision()
        val a = Device(root)
        val b = Device()
        val drive = Cloud(account)
        a.sync(drive)
        b.sync(drive)

        val editA = revision(root, "A")
        val editB = revision(root, "B")
        a.add(editA)
        b.add(editB)
        a.sync(drive)
        b.sync(drive)
        a.sync(drive)

        assertEquals(setOf(editA.id, editB.id), a.heads().versions.map { it.id }.toSet())
        assertEquals(a.heads(), b.heads())
        val resolved = revision(editA, "Merged").copy(parents = setOf(editA.id, editB.id))
        b.add(resolved)
        b.sync(drive)
        a.sync(drive)
        assertEquals(listOf(resolved), a.heads().versions)
        assertEquals(a.heads(), b.heads())
    }

    @Test
    fun trashVsOfflineEditKeepsTheActiveBranchVisible() = runBlocking {
        val root = revision()
        val trash = revision(root).copy(trashed = true)
        val edit = revision(root, "Changed on another device")
        val heads = noteHeads(listOf(root, trash, edit)).getValue(root.note.id)
        assertEquals(edit, heads.latest)
        assertTrue(heads.conflicted)
        assertFalse(heads.trashed)
        val resolvedTrash = revision(trash).copy(trashed = true, parents = setOf(trash.id, edit.id))
        assertTrue(noteHeads(listOf(root, trash, edit, resolvedTrash)).getValue(root.note.id).trashed)
    }

    @Test
    fun retriesReuseTheIdAfterAnUploadThatCommittedBeforeNetworkFailure() = runBlocking {
        val local = revision()
        val device = Device(local)
        val drive = Cloud(account).apply { dropAfterCreate = true }
        assertTrue(runCatching { device.sync(drive) }.exceptionOrNull() is IOException)
        assertEquals(1, drive.objects.size)
        val firstId = drive.objects.keys.single()

        drive.hideFromList = true
        device.sync(drive)
        assertEquals(setOf(firstId), drive.objects.keys)
        assertEquals(1, drive.generations)
        assertEquals(2, drive.creates)
    }

    @Test
    fun recreatesDeletedCloudDataWhenTheOldIdIsRetired() = runBlocking {
        val local = revision()
        val device = Device(local)
        val drive = Cloud(account)
        device.sync(drive)
        drive.objects.clear()
        device.sync(drive)
        assertEquals(listOf(local), drive.objects.values.toList())
        assertEquals(2, drive.generations)
    }

    @Test
    fun wrongAccountStopsBeforeAnyListOrWrite() = runBlocking {
        val device = Device(revision())
        val drive = Cloud(DriveAccount("user-2", "other@example.com"))
        assertTrue(runCatching { device.sync(drive) }.exceptionOrNull() is DifferentAccountException)
        assertEquals(0, drive.listCalls)
        assertEquals(0, drive.creates)
    }

    @Test
    fun downloadWithWrongRevisionIdentityCannotWriteToTheVault() = runBlocking {
        val device = Device()
        val drive = Cloud(account).apply {
            objects["bad"] = revision()
            overrideFileName = newId()
        }
        assertTrue(runCatching { device.sync(drive) }.isFailure)
        assertTrue(device.revisions().isEmpty())
    }

    private fun revision(base: Revision? = null, text: String = "First"): Revision {
        val now = Instant.parse("2026-12-09T14:00:00Z")
        val id = base?.note?.id ?: newId()
        return Revision(newId(), MarkdownNote(id, now, now, NoteCrypto.encrypt(text, key)),
            setOfNotNull(base?.id), NoteCrypto.fingerprint(key), false)
    }

    private inner class Device(vararg entries: Revision) : RevisionStore {
        private val records = entries.associateBy { it.id }.toMutableMap()
        private val uploadIds = mutableMapOf<String, String>()
        fun add(revision: Revision) { records[revision.id] = revision }
        fun heads() = noteHeads(records.values).values.single()
        suspend fun sync(drive: RevisionDrive) = RevisionSync(this).synchronize(drive, account, drive.account())
        override suspend fun revisions() = records.values.toList()
        override suspend fun receive(downloads: List<Revision>) = downloads.forEach(::add)
        override suspend fun uploadId(revisionId: String) = uploadIds[revisionId]
        override suspend fun rememberUploadId(revisionId: String, driveId: String) { uploadIds[revisionId] = driveId }
    }

    private class Cloud(private val owner: DriveAccount) : RevisionDrive {
        val objects = mutableMapOf<String, Revision>()
        private val usedIds = mutableSetOf<String>()
        var dropAfterCreate = false
        var hideFromList = false
        var overrideFileName: String? = null
        var generations = 0
        var creates = 0
        var listCalls = 0
        override suspend fun account() = owner
        override suspend fun list(): List<RemoteRevision> {
            listCalls++
            return if (hideFromList) emptyList() else objects.map { (id, revision) ->
                RemoteRevision(id, overrideFileName ?: revision.id)
            }
        }
        override suspend fun download(driveId: String): Revision =
            objects[driveId] ?: throw DriveException(404, emptySet())

        override suspend fun generateId() = "Drive" + (++generations)

        override suspend fun create(driveId: String, revision: Revision) {
            creates++
            if (!usedIds.add(driveId)) throw DriveException(409, emptySet())
            objects[driveId] = revision
            if (dropAfterCreate) {
                dropAfterCreate = false
                throw IOException("Connection lost after commit")
            }
        }
    }
}
