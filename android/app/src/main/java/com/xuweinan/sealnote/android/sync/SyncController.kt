package com.xuweinan.sealnote.android.sync

import android.content.Context
import com.xuweinan.sealnote.android.data.Library
import com.xuweinan.sealnote.android.data.LibrarySelection
import android.content.Intent
import android.net.Uri
import com.xuweinan.sealnote.android.data.VaultRepository
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.google.android.gms.common.api.ApiException
import com.google.android.gms.common.api.CommonStatusCodes
import com.xuweinan.sealnote.android.SealNoteApplication
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.IOException
import java.time.Instant
import java.util.concurrent.TimeUnit

internal enum class SyncPhase { OFF, READY, QUEUED, RUNNING, REAUTHORIZE, NETWORK_ERROR, ACCOUNT_MISMATCH, CONFLICT, HISTORY_ERROR, ERROR }

internal data class SyncStatus(
    val account: DriveAccount?,
    val enabled: Boolean,
    val phase: SyncPhase,
    val lastSync: Instant? = null,
)

internal class SyncController(
    private val context: SealNoteApplication,
    private val vault: VaultRepository,
) {
    private val prefs = context.locations
    private val engine = RevisionSync(LocalRevisions(vault))
    private fun selection() = LibrarySelection(
        folder = prefs.getString("tree_label", null),
        drive = prefs.getString("drive_label", null),
        folderChecked = prefs.getBoolean("folder_checked", true),
        driveChecked = prefs.getBoolean("drive_checked", false),
        preferred = if (prefs.getBoolean("prefer_drive", false)) Library.DRIVE else Library.FOLDER,
    )
    private val _location = MutableStateFlow(selection())
    val location = _location.asStateFlow()
    private val mutex = Mutex()
    private val auth = DriveAuthorization(context)
    private val _status = MutableStateFlow(readStatus())
    val status = _status.asStateFlow()

    private val connectedNetwork = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()

    fun scheduleForeground() = enqueue(ExistingWorkPolicy.KEEP)
    fun scheduleAfterWrite() {
        if (status.value.account != null) {
            prefs.edit().putBoolean("pending", true).putLong("generation", prefs.getLong("generation", 0) + 1).apply()
        }
        _status.update { current ->
            if (current.enabled && current.phase == SyncPhase.READY) current.copy(phase = SyncPhase.QUEUED)
            else current
        }
        enqueue(ExistingWorkPolicy.APPEND_OR_REPLACE)
    }

    fun syncNow() {
        if (status.value.enabled) {
            val failed = status.value.phase == SyncPhase.NETWORK_ERROR
            _status.update { current ->
                if (current.enabled && current.phase != SyncPhase.RUNNING) current.copy(phase = SyncPhase.QUEUED)
                else current
            }
            enqueue(if (failed) ExistingWorkPolicy.REPLACE else ExistingWorkPolicy.APPEND_OR_REPLACE)
        }
    }

    private fun enqueue(policy: ExistingWorkPolicy) {
        if (!status.value.enabled) return
        val request = OneTimeWorkRequestBuilder<DriveSyncWorker>()
            .setConstraints(connectedNetwork)
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
            .build()
        WorkManager.getInstance(context).enqueueUniqueWork(ONE_TIME, policy, request)
    }

    private fun schedulePeriodic() {
        val request = PeriodicWorkRequestBuilder<DriveSyncWorker>(15, TimeUnit.MINUTES)
            .setConstraints(connectedNetwork)
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
            .build()
        WorkManager.getInstance(context).enqueueUniquePeriodicWork(
            PERIODIC, ExistingPeriodicWorkPolicy.KEEP, request,
        )
    }

    private fun requireSettled() {
        if (status.value.account != null) check(!prefs.getBoolean("pending", false))
    }

    suspend fun selectTree(uri: Uri) = withContext(Dispatchers.IO) {
        mutex.withLock {
            val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            context.contentResolver.takePersistableUriPermission(uri, flags)
            check(context.contentResolver.persistedUriPermissions.any {
                it.uri == uri && it.isReadPermission && it.isWritePermission
            })
            val label = android.provider.DocumentsContract.getTreeDocumentId(uri).substringAfter(':')
            context.folderVault.switchTo(context.filesFor(uri.toString())) {
                check(prefs.edit().putString("tree_uri", uri.toString()).putString("tree_label", label).putBoolean("folder_checked", true).commit())
            }
            publishSelection(Library.FOLDER)
        }
    }

    suspend fun connect(token: String, legacy: DriveFolder? = null) = withContext(Dispatchers.IO) {
        mutex.withLock {
            val api = DriveApi(token)
            val actual = api.account()
            if (status.value.account?.id?.let { it != actual.id } == true) throw DifferentAccountException()
            bind(token, actual, legacy ?: api.defaultFolder())
            markSuccess()
            schedulePeriodic()
        }
    }

    private suspend fun bind(token: String, actual: DriveAccount, folder: DriveFolder, upgrading: Boolean = false) {
        val prefix = if (folder.apple) "apple" else "drive"
        val location = "$prefix:${actual.id}:${folder.id}"
        val drive = DriveApi(token, folderId = folder.id)
        val switching = prefs.getString("drive_location", null) != location
        if (switching) requireSettled()
        val next = context.filesFor(location)
        val candidate = if (switching) VaultRepository(next) else vault
        if (folder.apple) candidate.synchronizeApple(drive)
        else RevisionSync(LocalRevisions(candidate)).synchronize(drive, actual, actual)
        val label = "Google Drive / " + folder.name + if (folder.apple) "" else " (Android)"
        fun commit() {
            if (switching) requireSettled()
            check(prefs.edit().putString("drive_location", location).putString("drive_label", label)
                .putBoolean("drive_checked", true).putBoolean("legacy_selected", !folder.apple)
                .putString("folder_id", folder.id).putString("account_id", actual.id)
                .putString("account_email", actual.email).putBoolean("enabled", true).commit())
        }
        if (switching) vault.switchTo(next, requireEmpty = upgrading) { commit() } else commit()
        _status.value = readStatus()
        publishSelection(Library.DRIVE)
    }

    private fun publishSelection(source: Library) {
        _location.update { selection().copy(unavailable = it.unavailable - source) }
    }

    fun prefer(source: Library) {
        check(source in location.value.available)
        prefs.edit().putBoolean("prefer_drive", source == Library.DRIVE).apply()
        _location.update { it.copy(preferred = source) }
    }

    suspend fun load() {
        for (source in Library.entries) {
            if (location.value.label(source) == null) continue
            try {
                context.repository(source).load()
                publishSelection(source)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                _location.update { it.copy(unavailable = it.unavailable + source) }
            }
        }
    }

    suspend fun enable(source: Library, checked: Boolean) = withContext(Dispatchers.IO) {
        mutex.withLock {
            if (checked) context.repository(source).load()
            if (source == Library.DRIVE && !checked) requireSettled()
            val key = if (source == Library.FOLDER) "folder_checked" else "drive_checked"
            check(prefs.edit().putBoolean(key, checked).commit())
            publishSelection(source)
            if (source == Library.DRIVE) {
                _status.value = readStatus()
                if (status.value.enabled) {
                    schedulePeriodic()
                    scheduleForeground()
                } else {
                    WorkManager.getInstance(context).cancelUniqueWork(PERIODIC)
                    WorkManager.getInstance(context).cancelUniqueWork(ONE_TIME)
                }
            }
        }
    }

    suspend fun pause() = withContext(Dispatchers.IO) {
        mutex.withLock {
            check(prefs.edit().putBoolean("enabled", false).commit())
            _status.value = readStatus()
            WorkManager.getInstance(context).apply {
                cancelUniqueWork(ONE_TIME)
                cancelUniqueWork(PERIODIC)
            }
        }
    }

    suspend fun run(): Boolean = withContext(Dispatchers.IO) {
        mutex.withLock {
            val state = status.value
            val bound = state.account ?: return@withLock false
            if (!state.enabled) return@withLock false
            _status.value = state.copy(phase = SyncPhase.RUNNING)
            try {
                val generation = prefs.getLong("generation", 0)
                val token = requestToken(bound)
                try {
                    syncWithToken(token, bound)
                } catch (error: DriveException) {
                    if (error.status != 401) throw error
                    auth.clearToken(token)
                    syncWithToken(requestToken(bound), bound)
                }
                if (generation == prefs.getLong("generation", 0)) {
                    markSuccess()
                } else {
                    _status.value = state.copy(phase = SyncPhase.QUEUED)
                }
                false
            } catch (cancelled: CancellationException) {
                _status.value = readStatus()
                throw cancelled
            } catch (error: Exception) {
                updateFailure(error)
            }
        }
    }

    private suspend fun syncWithToken(token: String, bound: DriveAccount) {
        val drive = DriveApi(token, folderId = checkNotNull(prefs.getString("folder_id", null)))
        val actual = drive.account()
        if (actual.id != bound.id) throw DifferentAccountException()
        if (prefs.getString("drive_location", null)?.startsWith("apple:") == true) {
            vault.synchronizeApple(drive)
        } else {
            // Finish legacy synchronization first. Never mix two non-empty libraries implicitly.
            engine.synchronize(drive, bound, actual)
            if (vault.revisions().isEmpty() && !prefs.getBoolean("pending", false)
                && !prefs.getBoolean("legacy_selected", false)) {
                bind(token, actual, drive.defaultFolder(), upgrading = true)
            }
        }
    }

    private suspend fun requestToken(bound: DriveAccount): String {
        val result = auth.authorize(bound)
        if (result.hasResolution()) throw AuthorizationRequiredException()
        return auth.token(result)
    }

    private fun markSuccess() {
        val now = Instant.now()
        check(prefs.edit().putBoolean("pending", false).putLong("last_sync", now.toEpochMilli()).commit())
        _status.value = status.value.copy(phase = SyncPhase.READY, lastSync = now)
    }

    private fun updateFailure(error: Exception): Boolean {
        val phase = when (error) {
            is VaultConflict -> SyncPhase.CONFLICT
            is MissingHistory -> SyncPhase.HISTORY_ERROR
            is DifferentAccountException -> SyncPhase.ACCOUNT_MISMATCH
            is AuthorizationRequiredException -> SyncPhase.REAUTHORIZE
            is DriveException -> when {
                error.retryable -> SyncPhase.NETWORK_ERROR
                error.status == 401 || "insufficientPermissions" in error.reasons -> SyncPhase.REAUTHORIZE
                else -> SyncPhase.ERROR
            }
            is ApiException -> when (error.statusCode) {
                CommonStatusCodes.NETWORK_ERROR, CommonStatusCodes.TIMEOUT -> SyncPhase.NETWORK_ERROR
                CommonStatusCodes.SIGN_IN_REQUIRED, CommonStatusCodes.RESOLUTION_REQUIRED -> SyncPhase.REAUTHORIZE
                else -> SyncPhase.ERROR
            }
            is IOException -> SyncPhase.NETWORK_ERROR
            else -> SyncPhase.ERROR
        }
        _status.value = status.value.copy(phase = phase)
        return phase == SyncPhase.NETWORK_ERROR
    }

    private fun readStatus(): SyncStatus {
        val id = prefs.getString("account_id", null)
        val email = prefs.getString("account_email", null)
        val account = if (prefs.getBoolean("drive_checked", false) && id != null && email != null) DriveAccount(id, email) else null
        val enabled = account != null && prefs.getBoolean("enabled", false)
        val lastSync = prefs.getLong("last_sync", 0).takeIf { it > 0 }?.let(Instant::ofEpochMilli)
        return SyncStatus(account, enabled, if (enabled) SyncPhase.READY else SyncPhase.OFF, lastSync)
    }

    private companion object {
        const val ONE_TIME = "sealnote-drive-next"
        const val PERIODIC = "sealnote-drive-periodic"
    }
}

class DriveSyncWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        val app = applicationContext as SealNoteApplication
        return if (app.sync.run()) Result.retry() else Result.success()
    }
}
