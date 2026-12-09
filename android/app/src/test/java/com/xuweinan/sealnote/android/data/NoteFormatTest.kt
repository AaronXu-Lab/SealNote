package com.xuweinan.sealnote.android.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import javax.crypto.AEADBadTagException

class NoteFormatTest {
    private val key = ByteArray(32) { it.toByte() }
    private val appleBody = "snenc:v1:ICEiIyQlJicoKSor8Rr1FQ30OkB1CCfEKa9cHGn6CRM3aclihFntMrkV0rZgwTji27cPDFaECBsltJg7"
    private val text = "# Seal Note\n跨平台验证 🌿"
    private val noteId = "11111111-1111-1111-1111-111111111111"
    private val date = Instant.parse("2026-12-09T14:00:00.123Z")

    @Test
    fun opensCryptoKitCiphertextAndRejectsWrongKeys() {
        assertEquals(text, NoteCrypto.decrypt(appleBody, key))
        assertThrows(AEADBadTagException::class.java) {
            NoteCrypto.decrypt(appleBody, ByteArray(32) { 42 })
        }
        val damaged = appleBody.replaceRange(30, 31, "A")
        assertThrows(AEADBadTagException::class.java) { NoteCrypto.decrypt(damaged, key) }
    }

    @Test
    fun encryptsWithFreshNonces() {
        val first = NoteCrypto.encrypt(text, key)
        val second = NoteCrypto.encrypt(text, key)
        assertTrue(first.startsWith(ENCRYPTED_PREFIX))
        assertFalse(first.contains('='))
        assertNotEquals(first, second)
        assertEquals(text, NoteCrypto.decrypt(first, key))
        assertEquals(text, NoteCrypto.decrypt(second, key))
    }

    @Test
    fun parsesSwiftKeyAndExportsWithoutFractionalSeconds() {
        val keyFile = VaultKeyFile.parse(
            """{"app":"Seal Note","version":2,"type":"vault_key","algorithm":"AES-GCM-256",
                "key_id":"test-key","created_at":"2026-12-09T14:00:00Z",
                "key_material":"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8="}"""
        )
        assertEquals(NoteCrypto.fingerprint(key), keyFile.fingerprint)
        assertEquals("test-key", keyFile.id)
        val exported = keyFile.copy(createdAt = date).render()
        assertTrue(exported.contains("2026-12-09T14:00:00Z"))
        assertEquals(keyFile.fingerprint, VaultKeyFile.parse(exported).fingerprint)
        assertThrows(IllegalArgumentException::class.java) {
            VaultKeyFile.parse(exported.replace("AES-GCM-256", "AES-GCM-128"))
        }
    }

    @Test
    fun readsSwiftMarkdownAndKeepsBodyWhitespaceWhenRewriting() {
        val md = "---\r\nnote_id: \"$noteId\"\r\ncreated_at: \"$date\"\r\n" +
            "updated_at: \"$date\"\r\ntitle: \"Sample\"\r\n---\r\n\r\n$appleBody"
        val (note, fields) = MarkdownNote.parse(md)
        assertEquals("Sample", fields["title"])
        assertEquals(appleBody, note.body)
        assertEquals(note, MarkdownNote.parse(note.render()).first)
        val plain = note.copy(body = "\n\n# A\n")
        assertEquals(plain, MarkdownNote.parse(plain.render()).first)
    }

    @Test
    fun revisionRoundTripsMarkdownAndOmitsPlaintext() {
        val rev = Revision(newId(), MarkdownNote(noteId, date, date, appleBody), setOf(newId()),
            NoteCrypto.fingerprint(key), trashed = true)
        assertEquals(rev, Revision.parse(rev.render()))
        assertFalse(rev.render().contains(text))
        assertThrows(IllegalArgumentException::class.java) { Revision.parse(rev.render().replace(appleBody, text)) }
    }
}
