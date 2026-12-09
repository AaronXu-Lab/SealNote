package com.xuweinan.sealnote.android.data

import org.json.JSONObject
import java.nio.charset.StandardCharsets.UTF_8
import java.security.MessageDigest
import java.security.SecureRandom
import java.time.Instant
import java.time.temporal.ChronoUnit
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

internal object NoteCrypto {
    private val random = SecureRandom()

    fun randomKey(): ByteArray = ByteArray(32).also(random::nextBytes)

    fun encrypt(body: String, key: ByteArray): String {
        val nonce = ByteArray(12).also(random::nextBytes)
        val cipher = cipher(Cipher.ENCRYPT_MODE, key, nonce)
        return ENCRYPTED_PREFIX + Base64.getUrlEncoder().withoutPadding()
            .encodeToString(nonce + cipher.doFinal(body.toByteArray(UTF_8)))
    }

    fun decrypt(body: String, key: ByteArray): String {
        require(body.startsWith(ENCRYPTED_PREFIX))
        val bytes = Base64.getUrlDecoder().decode(body.removePrefix(ENCRYPTED_PREFIX))
        require(bytes.size >= 28)
        val cipher = cipher(Cipher.DECRYPT_MODE, key, bytes.copyOfRange(0, 12))
        return String(cipher.doFinal(bytes, 12, bytes.size - 12), UTF_8)
    }

    fun fingerprint(key: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(key).joinToString("") { "%02x".format(it) }

    private fun cipher(mode: Int, key: ByteArray, nonce: ByteArray): Cipher =
        Cipher.getInstance("AES/GCM/NoPadding").apply {
            require(key.size == 32)
            init(mode, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        }
}

internal data class VaultKeyFile(val id: String, val createdAt: Instant, val material: ByteArray) {
    val fingerprint: String = NoteCrypto.fingerprint(material)

    fun render(): String = JSONObject()
        .put("version", 2)
        .put("app", "Seal Note")
        .put("type", "vault_key")
        .put("key_id", id)
        .put("created_at", createdAt.truncatedTo(ChronoUnit.SECONDS).toString())
        .put("algorithm", "AES-GCM-256")
        .put("key_material", Base64.getEncoder().encodeToString(material))
        .toString(2)

    companion object {
        fun generate() = VaultKeyFile(newId(), Instant.now(), NoteCrypto.randomKey())

        fun parse(text: String): VaultKeyFile {
            val json = JSONObject(text)
            require(json.getInt("version") == 2)
            require(json.getString("app") == "Seal Note" && json.getString("type") == "vault_key")
            require(json.getString("algorithm") == "AES-GCM-256")
            val material = Base64.getDecoder().decode(json.getString("key_material"))
            val id = json.getString("key_id")
            require(material.size == 32 && id.isNotBlank())
            return VaultKeyFile(id, Instant.parse(json.getString("created_at")), material)
        }
    }
}
