package com.xuweinan.sealnote.android

import android.app.Application
import android.net.Uri
import com.xuweinan.sealnote.android.data.Library
import com.xuweinan.sealnote.android.data.DocumentTree
import com.xuweinan.sealnote.android.data.VaultFiles
import com.xuweinan.sealnote.android.data.VaultRepository
import com.xuweinan.sealnote.android.sync.SyncController
import java.security.MessageDigest

class SealNoteApplication : Application() {
    internal val locations by lazy { getSharedPreferences("storage_location_v1", MODE_PRIVATE) }
    internal val folderVault by lazy {
        VaultRepository(locations.getString("tree_uri", null)?.let(::filesFor))
    }
    private val remoteVault by lazy {
        VaultRepository(locations.getString("drive_location", null)?.let(::filesFor))
    }
    internal fun repository(source: Library) = if (source == Library.FOLDER) folderVault else remoteVault
    internal val sync by lazy { SyncController(this, remoteVault) }

    internal fun filesFor(location: String): VaultFiles {
        val id = MessageDigest.getInstance("SHA-256").digest(location.toByteArray())
            .joinToString("") { "%02x".format(it) }
        val tree = if (location.startsWith("content://")) DocumentTree(contentResolver, Uri.parse(location))
            else { require(location.startsWith("drive:") || location.startsWith("apple:")); null }
        return VaultFiles(noBackupFilesDir.resolve("locations/$id"), tree, location.startsWith("apple:"))
    }
}
