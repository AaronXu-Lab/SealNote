package com.xuweinan.sealnote.android.data

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import org.json.JSONObject
import com.xuweinan.sealnote.android.sync.AppleState
import java.io.File
import java.io.InputStream
import java.nio.charset.StandardCharsets.UTF_8
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal fun InputStream.readBounded(maxBytes: Int): ByteArray {
    val output = java.io.ByteArrayOutputStream()
    val buffer = ByteArray(8192)
    while (true) {
        val count = read(buffer)
        if (count < 0) return output.toByteArray()
        require(output.size() + count <= maxBytes) { "File exceeds the supported size" }
        output.write(buffer, 0, count)
    }
}

internal fun AtomicFile.replace(bytes: ByteArray) {
    val output = startWrite()
    try {
        output.write(bytes)
        finishWrite(output)
    } catch (error: Throwable) {
        failWrite(output)
        throw error
    }
}

internal class VaultFiles(root: File, private val tree: DocumentTree? = null, val apple: Boolean = false) {
    private val snapshot = AtomicFile(File(root, "vault.snvault"))
    private val state = AtomicFile(File(root, "sync.json"))

    fun readApple(): AppleSnapshot? {
        check(apple)
        val bytes = try { snapshot.readFully() } catch (_: java.io.FileNotFoundException) { return null }
        return AppleSnapshot.decode(bytes)
    }

    fun writeApple(value: AppleSnapshot) {
        check(apple)
        snapshot.replace(value.encode())
    }

    fun readState(): AppleState {
        val json = try { JSONObject(state.readFully().decodeToString()) }
            catch (_: java.io.FileNotFoundException) { return AppleState() }
        return AppleState(json.optString("base").ifEmpty { null }, json.optString("pending").ifEmpty { null })
    }

    fun writeState(value: AppleState) {
        state.replace(JSONObject().put("base", value.base).put("pending", value.pending).toString().toByteArray())
    }

    private val revisions = File(root, "revisions")
    private val keys = File(root, "keys")
    private val uploads = File(root, "uploads")
    private val keystore by lazy {
        KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    }

    fun readRevisions(): List<Revision> = if (apple) readApple()?.revisions.orEmpty() else tree?.read() ?: filesIn(revisions, "md").map { file ->
        val revision = Revision.parse(AtomicFile(file).readFully().toString(UTF_8))
        check(file.nameWithoutExtension == revision.id)
        revision
    }

    fun write(revision: Revision) {
        if (tree != null) return tree.write(revision)
        val file = AtomicFile(File(revisions, revision.id + ".md"))
        file.replace(revision.render().toByteArray(UTF_8))
    }

    fun readKeys(): List<VaultKeyFile> = filesIn(keys, "wrapped").map { file ->
        val bytes = AtomicFile(file).readFully()
        require(bytes.size >= 28)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, wrappingKey(create = false), GCMParameterSpec(128, bytes, 0, 12))
        VaultKeyFile.parse(cipher.doFinal(bytes, 12, bytes.size - 12).toString(UTF_8)).also {
            check(file.nameWithoutExtension == it.fingerprint)
        }
    }

    fun writeKey(key: VaultKeyFile) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, wrappingKey(create = true))
        val encrypted = cipher.iv + cipher.doFinal(key.render().toByteArray(UTF_8))
        AtomicFile(File(keys, key.fingerprint + ".wrapped")).replace(encrypted)
    }

    fun uploadId(revisionId: String): String? {
        val file = AtomicFile(File(uploads, revisionId))
        return try {
            file.readFully().toString(UTF_8)
        } catch (_: java.io.FileNotFoundException) {
            null
        }
    }

    fun rememberUploadId(revisionId: String, driveId: String) {
        AtomicFile(File(uploads, revisionId)).replace(driveId.toByteArray(UTF_8))
    }

    private fun filesIn(directory: File, extension: String): List<File> {
        check(directory.isDirectory || directory.mkdirs())
        return checkNotNull(directory.listFiles()).filter { it.isFile && it.extension == extension }
    }

    private fun wrappingKey(create: Boolean): SecretKey {
        val alias = "sealnote-vault-key-wrapper-v1"
        (keystore.getKey(alias, null) as? SecretKey)?.let { return it }
        check(create) { "The Android Keystore wrapping key is missing" }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(
                KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setKeySize(256)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .build()
            )
        }.generateKey()
    }
}
