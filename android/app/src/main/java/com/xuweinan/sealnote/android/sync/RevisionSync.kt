package com.xuweinan.sealnote.android.sync

import com.xuweinan.sealnote.android.data.Revision
import com.xuweinan.sealnote.android.data.VaultRepository

internal interface RevisionStore {
    suspend fun revisions(): List<Revision>
    suspend fun receive(downloads: List<Revision>)
    suspend fun uploadId(revisionId: String): String?
    suspend fun rememberUploadId(revisionId: String, driveId: String)
}

internal class LocalRevisions(private val vault: VaultRepository) : RevisionStore {
    override suspend fun revisions() = vault.revisions()
    override suspend fun receive(downloads: List<Revision>) = vault.receive(downloads)
    override suspend fun uploadId(revisionId: String) = vault.uploadId(revisionId)
    override suspend fun rememberUploadId(revisionId: String, driveId: String) = vault.rememberUploadId(revisionId, driveId)
}

internal class DifferentAccountException : Exception()
internal class AuthorizationRequiredException : Exception()

internal class RevisionSync(private val store: RevisionStore) {
    suspend fun synchronize(drive: RevisionDrive, boundAccount: DriveAccount, actual: DriveAccount) {
        // Check the server's identity before listing files or sending any local data.
        if (boundAccount.id != actual.id) throw DifferentAccountException()

        val localIds = store.revisions().mapTo(HashSet()) { it.id }
        val remoteByRevision = drive.list().groupBy { it.revisionId }
        remoteByRevision.values.asSequence()
            .filter { it.first().revisionId !in localIds }
            .chunked(16)
            .forEach { batch ->
                val downloads = batch.map { copies ->
                    val versions = copies.map { drive.download(it.driveId) }
                    check(versions.all { it.id == copies.first().revisionId && it == versions.first() }) {
                        "Drive revision identity mismatch"
                    }
                    versions.first()
                }
                store.receive(downloads)
            }

        val missing = store.revisions().filter { it.id !in remoteByRevision }
        for (revision in missing) {
            val driveId = store.uploadId(revision.id) ?: newUploadId(drive, revision)
            if (!upload(drive, driveId, revision)) {
                check(upload(drive, newUploadId(drive, revision), revision)) {
                    "Drive could not allocate a usable revision ID"
                }
            }
        }
    }

    private suspend fun newUploadId(drive: RevisionDrive, revision: Revision): String =
        drive.generateId().also { store.rememberUploadId(revision.id, it) }

    private suspend fun upload(drive: RevisionDrive, driveId: String, revision: Revision): Boolean {
        try {
            drive.create(driveId, revision)
        } catch (error: DriveException) {
            if (error.status != 409) throw error
            // A connection can fail after Drive commits the upload. Confirm the old ID on retry.
            try {
                check(drive.download(driveId) == revision) { "Drive upload ID belongs to another revision" }
            } catch (readError: DriveException) {
                if (readError.status == 404) return false
                throw readError
            }
        }
        return true
    }
}
