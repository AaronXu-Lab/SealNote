package com.xuweinan.sealnote.android

import android.app.Application
import com.xuweinan.sealnote.android.data.VaultFiles
import com.xuweinan.sealnote.android.data.VaultRepository
import com.xuweinan.sealnote.android.sync.LocalRevisions
import com.xuweinan.sealnote.android.sync.RevisionSync
import com.xuweinan.sealnote.android.sync.SyncController

class SealNoteApplication : Application() {
    internal val vault by lazy { VaultRepository(VaultFiles(noBackupFilesDir.resolve("vault"))) }
    internal val sync by lazy { SyncController(this, RevisionSync(LocalRevisions(vault))) }
}
