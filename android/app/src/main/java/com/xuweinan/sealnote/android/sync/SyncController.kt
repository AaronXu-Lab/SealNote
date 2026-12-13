package com.xuweinan.sealnote.android.sync

import android.content.Context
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

internal enum class SyncPhase { OFF, READY, QUEUED, RUNNING, REAUTHORIZE, NETWORK_ERROR, ACCOUNT_MISMATCH, ERROR }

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
    private val _location = MutableStateFlow(prefs.getString("label", null))
    val location = _location.asStateFlow()
    private val mutex = Mutex()
    private val auth = DriveAuthorization(context)
    private val _status = MutableStateFlow(readStatus())
    val status = _status.asStateFlow()

    private val connectedNetwork = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()

    fun scheduleForeground() = enqueue(ExistingWorkPolicy.KEEP)
    fun scheduleAfterWrite() {
        if (status.value.account != null) prefs.edit().putBoolean("pending", true).apply()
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
        if (status.value.account != null) check(status.value.phase == SyncPhase.READY && !prefs.getBoolean("pending", false))
    }

    suspend fun selectTree(uri: Uri) = withContext(Dispatchers.IO) {
        mutex.withLock {
            requireSettled()
            val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            context.contentResolver.takePersistableUriPermission(uri, flags)
            val label = android.provider.DocumentsContract.getTreeDocumentId(uri).substringAfter(':')
            vault.switchTo(context.filesFor(uri.toString())) {
                check(prefs.edit().clear().putString("location", uri.toString()).putString("label", label).commit())
            }
            _status.value = readStatus()
            _location.value = label
            WorkManager.getInstance(context).cancelUniqueWork(PERIODIC)
        }
    }

    suspend fun connect(token: String, folder: DriveFolder) = withContext(Dispatchers.IO) {
        mutex.withLock {
            val drive = DriveApi(token, folderId = folder.id)
            val actual = drive.account()
            val location = "drive:${actual.id}:${folder.id}"
            if (prefs.getString("location", null) != location) requireSettled()
            val next = context.filesFor(location)
            val candidate = VaultRepository(next)
            RevisionSync(LocalRevisions(candidate)).synchronize(drive, actual, actual)
            val label = "Google Drive / ${folder.name}"
            vault.switchTo(next) {
                check(prefs.edit().clear().putString("location", location).putString("label", label)
                    .putString("folder_id", folder.id).putString("account_id", actual.id)
                    .putString("account_email", actual.email).putBoolean("enabled", true).commit())
            }
            _status.value = readStatus()
            _location.value = label
            markSuccess()
            schedulePeriodic()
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
                val token = requestToken(bound)
                try {
                    syncWithToken(token, bound)
                } catch (error: DriveException) {
                    if (error.status != 401) throw error
                    auth.clearToken(token)
                    syncWithToken(requestToken(bound), bound)
                }
                markSuccess()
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
        engine.synchronize(drive, bound, drive.account())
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
        val account = if (id != null && email != null) DriveAccount(id, email) else null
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
