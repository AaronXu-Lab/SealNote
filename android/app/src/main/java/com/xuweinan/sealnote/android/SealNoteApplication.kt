package com.xuweinan.sealnote.android

import android.app.Application
import android.net.Uri
import com.xuweinan.sealnote.android.data.DocumentTree
import com.xuweinan.sealnote.android.data.VaultFiles
import com.xuweinan.sealnote.android.data.VaultRepository
import com.xuweinan.sealnote.android.sync.SyncController
import java.security.MessageDigest

class SealNoteApplication : Application() {
    internal val locations by lazy { getSharedPreferences("storage_location_v1", MODE_PRIVATE) }
    internal val vault by lazy {
        VaultRepository(locations.getString("location", null)?.let(::filesFor))
    }
    internal val sync by lazy { SyncController(this, vault) }

    internal fun filesFor(location: String): VaultFiles {
        val id = MessageDigest.getInstance("SHA-256").digest(location.toByteArray())
            .joinToString("") { "%02x".format(it) }
        val tree = if (location.startsWith("content://")) DocumentTree(contentResolver, Uri.parse(location))
            else { require(location.startsWith("drive:")); null }
        return VaultFiles(noBackupFilesDir.resolve("locations/$id"), tree)
    }
}
