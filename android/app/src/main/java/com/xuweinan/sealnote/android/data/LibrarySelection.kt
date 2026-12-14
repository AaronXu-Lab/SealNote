package com.xuweinan.sealnote.android.data

internal enum class Library { FOLDER, DRIVE;
    fun key(id: String) = "$name:$id"
    companion object {
        fun owner(key: String) = valueOf(key.substringBefore(':'))
    }
}

internal data class LibrarySelection(
    val folder: String? = null,
    val drive: String? = null,
    val folderChecked: Boolean = true,
    val driveChecked: Boolean = false,
    val preferred: Library = Library.FOLDER,
    val unavailable: Set<Library> = emptySet(),
) {
    fun label(source: Library): String? = when (source) {
        Library.FOLDER -> folder.takeIf { folderChecked }
        Library.DRIVE -> drive.takeIf { driveChecked }
    }

    val available get() = Library.entries.filter { label(it) != null && it !in unavailable }
    val destination get() = preferred.takeIf { it in available } ?: available.firstOrNull()

    fun combined(local: VaultSnapshot, remote: VaultSnapshot): VaultSnapshot {
        val active = available.map { it to if (it == Library.FOLDER) local else remote }
        return VaultSnapshot(
            notes = active.flatMap { (source, snapshot) ->
                snapshot.notes.map { it.copy(id = source.key(it.id), sourceLabel = label(source)) }
            }.sortedByDescending { it.latest.revision.note.updatedAt },
            fingerprints = active.flatMap { it.second.fingerprints }.distinct(),
        )
    }
}
