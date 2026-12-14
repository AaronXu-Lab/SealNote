package com.xuweinan.sealnote.android

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.xuweinan.sealnote.android.data.ENCRYPTED_PREFIX
import com.xuweinan.sealnote.android.data.MissingKeyException
import com.xuweinan.sealnote.android.data.VaultFiles
import com.xuweinan.sealnote.android.data.VaultRepository
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import com.xuweinan.sealnote.android.sync.AppleDrive
import com.xuweinan.sealnote.android.sync.AppleRevision
import com.xuweinan.sealnote.android.sync.VaultConflict

@RunWith(AndroidJUnit4::class)
class VaultPersistenceTest {
    @Test
    fun sharedVaultSurvivesRestartUnlockEditTrashRestoreAndConflict() = runBlocking {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val root = File(context.cacheDir, "snapshot-test-" + System.nanoTime())
        fun repo(name: String) = VaultRepository(VaultFiles(File(root, name), apple = true))
        val remote = object : AppleDrive {
            val history = mutableListOf<AppleRevision>()
            lateinit var data: ByteArray
            override suspend fun historyFiles() = history.toList()
            override suspend fun fetch(fileId: String) = data
            override suspend fun upload(revision: AppleRevision, data: ByteArray) {
                history.add(revision)
                this.data = data
            }
        }
        try {
            val first = repo("one")
            first.save(null, "private")
            first.synchronizeApple(remote)
            val key = first.exportKey(first.snapshot.value.fingerprints.single())
            val other = repo("two")
            other.synchronizeApple(remote)
            assertNull(other.snapshot.value.notes.single().latest.body)
            other.importKey(key)
            assertEquals("private", other.snapshot.value.notes.single().latest.body)
            val stale = first.revisions().single()
            other.save(other.revisions().single(), "changed")
            other.synchronizeApple(remote)
            first.synchronizeApple(remote)
            assertTrue(runCatching { first.save(stale, "stale draft") }.isFailure)
            val reopened = repo("one")
            reopened.load()
            assertEquals("changed", reopened.snapshot.value.notes.single().latest.body)
            reopened.moveToTrash(reopened.revisions().single(), true)
            reopened.synchronizeApple(remote)
            other.synchronizeApple(remote)
            assertTrue(other.snapshot.value.notes.single().trashed)
            other.moveToTrash(other.revisions().single(), false)
            other.synchronizeApple(remote)
            reopened.synchronizeApple(remote)
            assertFalse(reopened.snapshot.value.notes.single().trashed)
            reopened.save(reopened.revisions().single(), "one")
            other.save(other.revisions().single(), "two")
            other.synchronizeApple(remote)
            assertTrue(runCatching { reopened.synchronizeApple(remote) }.exceptionOrNull() is VaultConflict)
            assertEquals("one", reopened.snapshot.value.notes.single().latest.body)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun reopensCiphertextWithKeystoreAndUnlocksSecondVaultUsingExportedKey() = runBlocking {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val root = File(context.cacheDir, "vault-test-" + System.nanoTime())
        try {
            val firstDirectory = File(root, "a")
            val first = VaultRepository(VaultFiles(firstDirectory))
            val body = "# Private workspace\nThis text should be encrypted."
            first.save(null, body)
            val fingerprint = first.snapshot.value.fingerprints.single()
            val keyFile = first.exportKey(fingerprint)
            val original = first.revisions().single()

            val markdown = File(firstDirectory, "revisions").listFiles()!!.single().readText()
            assertTrue(markdown.contains(ENCRYPTED_PREFIX))
            assertFalse(markdown.contains("Private workspace"))
            val wrapped = File(firstDirectory, "keys").listFiles()!!.single().readBytes()
            assertFalse(wrapped.toString(Charsets.UTF_8).contains("key_material"))

            val reopened = VaultRepository(VaultFiles(firstDirectory))
            reopened.load()
            assertEquals(body, reopened.snapshot.value.notes.single().latest.body)

            val second = VaultRepository(VaultFiles(File(root, "b")))
            second.receive(listOf(original))
            assertNull(second.snapshot.value.notes.single().latest.body)
            assertTrue(runCatching { second.save(null, "New note") }.exceptionOrNull() is MissingKeyException)
            second.importKey(keyFile)
            assertEquals(body, second.snapshot.value.notes.single().latest.body)
            assertEquals(fingerprint, second.snapshot.value.fingerprints.single())

            second.importMarkdown(reopened.exportMarkdown(original.id))
            assertEquals(2, second.snapshot.value.notes.size)
            assertTrue(second.snapshot.value.notes.all { it.latest.body == body })

            val id = original.note.id
            second.moveToTrash(original, true)
            val trashed = second.snapshot.value.notes.single { it.id == id }
            assertTrue(trashed.trashed)
            second.moveToTrash(trashed.latest.revision, false)
            assertFalse(second.snapshot.value.notes.single { it.id == id }.trashed)
        } finally {
            root.deleteRecursively()
        }
    }
}
