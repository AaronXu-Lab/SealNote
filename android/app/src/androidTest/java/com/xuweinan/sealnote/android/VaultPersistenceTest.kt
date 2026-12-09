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

@RunWith(AndroidJUnit4::class)
class VaultPersistenceTest {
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
