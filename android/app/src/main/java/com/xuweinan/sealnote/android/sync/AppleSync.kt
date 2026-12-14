package com.xuweinan.sealnote.android.sync

import com.xuweinan.sealnote.android.data.AppleSnapshot
import com.xuweinan.sealnote.android.data.hex
import com.xuweinan.sealnote.android.data.sha256

internal class VaultConflict : Exception()
internal class MissingHistory : Exception()

internal data class AppleRevision(val fileId: String, val parent: String, val digest: String, val snapshot: Boolean = true) {
    val id = sha256("$parent-$digest".toByteArray()).hex()
    val name = "sealnote-v1-$parent-$digest." + if (snapshot) "snvault" else "snrev"

    companion object {
        val genesis = "0".repeat(64)
        private val pattern = Regex("""sealnote-v1-([0-9a-f]{64})-([0-9a-f]{64})\.(snvault|snrev)""")
        fun parse(fileId: String, name: String): AppleRevision {
            val (parent, digest, kind) = requireNotNull(pattern.matchEntire(name)).destructured
            return AppleRevision(fileId, parent, digest, kind == "snvault")
        }

        fun history(files: List<AppleRevision>): List<AppleRevision> {
            val children = mutableMapOf<String, AppleRevision>()
            for (file in files) {
                val other = children[file.parent]
                if (other != null && other.id != file.id) throw VaultConflict()
                if (other == null || file.snapshot) children[file.parent] = file
            }
            val chain = mutableListOf<AppleRevision>()
            while (true) {
                val next = children.remove(chain.lastOrNull()?.id ?: genesis) ?: break
                chain.add(next)
            }
            if (children.isNotEmpty() || chain.lastOrNull()?.snapshot == false) throw MissingHistory()
            return chain
        }
    }
}

internal interface AppleDrive {
    suspend fun historyFiles(): List<AppleRevision>
    suspend fun fetch(fileId: String): ByteArray
    suspend fun upload(revision: AppleRevision, data: ByteArray)
}

internal data class AppleState(val base: String? = null, val pending: String? = null)

/** Persist intent before upload. A lost response can be recovered even after another local edit. */
internal suspend fun syncApple(
    drive: AppleDrive,
    local: AppleSnapshot?,
    state: AppleState,
    save: (AppleState, AppleSnapshot?) -> Unit,
) {
    val chain = AppleRevision.history(drive.historyFiles())
    val tip = chain.lastOrNull()
    val baseId = chain.firstOrNull { it.id == state.pending }?.id ?: state.base
    val base = chain.firstOrNull { it.id == baseId }
    if (baseId != null && base == null) throw MissingHistory()
    if (tip != null && tip.digest == local?.digest) {
        save(AppleState(tip.id), null)
        return
    }
    if (tip != null && (tip.id != baseId || local == null)) {
        if (local != null && local.digest != base?.digest) throw VaultConflict()
        val incoming = AppleSnapshot.decode(drive.fetch(tip.fileId))
        require(incoming.digest == tip.digest)
        if (local != null && local.vaultId != incoming.vaultId) throw VaultConflict()
        save(AppleState(tip.id), incoming)
        return
    }
    if (local == null) return
    val next = AppleRevision("", tip?.id ?: AppleRevision.genesis, local.digest)
    val bytes = local.encode()
    save(AppleState(baseId, next.id), null)
    drive.upload(next, bytes)
    save(AppleState(next.id), null)
}
