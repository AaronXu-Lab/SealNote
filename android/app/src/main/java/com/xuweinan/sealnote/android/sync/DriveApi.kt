package com.xuweinan.sealnote.android.sync

import com.xuweinan.sealnote.android.data.MAX_FILE_BYTES
import com.xuweinan.sealnote.android.data.Revision
import com.xuweinan.sealnote.android.data.readBounded
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.MultipartBody
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

internal data class DriveFolder(val id: String, val name: String)
internal data class DriveAccount(val id: String, val email: String)
internal data class RemoteRevision(val driveId: String, val revisionId: String)

internal class DriveException(val status: Int, val reasons: Set<String>) : IOException("Drive HTTP $status") {
    val retryable: Boolean get() = status == 408 || status == 429 || status in 500..599 ||
        reasons.any { it == "rateLimitExceeded" || it == "userRateLimitExceeded" || it == "backendError" }
}

internal interface RevisionDrive {
    suspend fun account(): DriveAccount
    suspend fun list(): List<RemoteRevision>
    suspend fun download(driveId: String): Revision
    suspend fun generateId(): String
    suspend fun create(driveId: String, revision: Revision)
}

internal class DriveApi(
    private val token: String,
    private val root: HttpUrl = "https://www.googleapis.com/".toHttpUrl(),
    private val client: OkHttpClient = http,
    private val folderId: String? = null,
) : RevisionDrive {
    override suspend fun account(): DriveAccount {
        val user = get("drive/v3/about", "fields" to "user(permissionId,emailAddress)").getJSONObject("user")
        return DriveAccount(user.getString("permissionId"), user.getString("emailAddress")).also {
            check(it.id.isNotBlank() && it.email.isNotBlank()) { "Drive account identity is unavailable" }
        }
    }

    suspend fun folders(): List<DriveFolder> {
        val result = mutableListOf<DriveFolder>()
        var page: String? = null
        do {
            val response = get("drive/v3/files", "spaces" to "drive",
                "q" to "trashed = false and mimeType = 'application/vnd.google-apps.folder' and appProperties has { key='sealnote' and value='android-folder-v1' }",
                "fields" to "nextPageToken,incompleteSearch,files(id,name)", "pageToken" to page)
            check(!response.optBoolean("incompleteSearch"))
            val entries = response.getJSONArray("files")
            for (i in 0 until entries.length()) {
                val file = entries.getJSONObject(i)
                result.add(DriveFolder(file.getString("id"), file.getString("name")))
            }
            page = response.optString("nextPageToken").ifBlank { null }
        } while (page != null)
        return result
    }

    suspend fun createFolder(name: String): DriveFolder {
        require(name.isNotBlank())
        val body = JSONObject().put("name", name).put("mimeType", "application/vnd.google-apps.folder")
            .put("appProperties", JSONObject().put("sealnote", "android-folder-v1"))
        val response = JSONObject(request(Request.Builder().url(endpoint("drive/v3/files"))
            .post(body.toString().toRequestBody("application/json".toMediaType()))))
        return DriveFolder(response.getString("id"), name)
    }

    private fun parent(): String = checkNotNull(folderId).also { require(it.matches(Regex("[a-zA-Z0-9_-]+"))) }

    override suspend fun list(): List<RemoteRevision> {
        val revisions = mutableListOf<RemoteRevision>()
        var pageToken: String? = null
        val visited = mutableSetOf<String>()
        do {
            val response = get(
                "drive/v3/files",
                "spaces" to "drive",
                "q" to "trashed = false and '${parent()}' in parents and appProperties has { key='sealnote' and value='android-v1' }",
                "fields" to "nextPageToken,incompleteSearch,files(id,name)",
                "pageSize" to "1000",
                "pageToken" to pageToken,
            )
            if (response.optBoolean("incompleteSearch")) throw IOException("Incomplete Drive search")
            val files = response.optJSONArray("files") ?: JSONArray()
            for (index in 0 until files.length()) {
                val file = files.getJSONObject(index)
                val name = file.getString("name")
                check(revisionName.matches(name)) { "Unexpected revision filename" }
                revisions.add(RemoteRevision(file.getString("id"), name.removeSuffix(".md")))
            }
            pageToken = response.optString("nextPageToken").ifBlank { null }
            check(pageToken == null || visited.add(pageToken)) { "Drive pagination repeated a page" }
        } while (pageToken != null)
        return revisions
    }

    override suspend fun download(driveId: String): Revision {
        val url = endpoint("drive/v3/files").newBuilder()
            .addPathSegment(driveId)
            .addQueryParameter("alt", "media")
            .build()
        return Revision.parse(request(Request.Builder().url(url)))
    }

    override suspend fun generateId(): String =
        get("drive/v3/files/generateIds", "space" to "drive", "count" to "1")
            .getJSONArray("ids").getString(0)

    override suspend fun create(driveId: String, revision: Revision) {
        val metadata = JSONObject()
            .put("id", driveId)
            .put("name", revision.id + ".md")
            .put("mimeType", "text/markdown")
            .put("parents", JSONArray().put(parent()))
            .put("appProperties", JSONObject().put("sealnote", "android-v1"))
        val body = MultipartBody.Builder()
            .setType("multipart/related".toMediaType())
            .addPart(metadata.toString().toRequestBody("application/json; charset=UTF-8".toMediaType()))
            .addPart(revision.render().toRequestBody("text/markdown; charset=UTF-8".toMediaType()))
            .build()
        val url = endpoint("upload/drive/v3/files").newBuilder()
            .addQueryParameter("uploadType", "multipart")
            .addQueryParameter("fields", "id")
            .build()
        val response = JSONObject(request(Request.Builder().url(url).post(body)))
        check(response.getString("id") == driveId) { "Drive returned a different file ID" }
    }

    private suspend fun get(path: String, vararg parameters: Pair<String, String?>): JSONObject {
        val url = endpoint(path).newBuilder().apply {
            parameters.forEach { (key, value) -> if (value != null) addQueryParameter(key, value) }
        }.build()
        return JSONObject(request(Request.Builder().url(url)))
    }

    private fun endpoint(path: String): HttpUrl = root.newBuilder().addPathSegments(path).build()

    private suspend fun request(builder: Request.Builder): String = suspendCancellableCoroutine { continuation ->
        val call = client.newCall(builder.header("Authorization", "Bearer $token").build())
        continuation.invokeOnCancellation { call.cancel() }
        call.enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) = continuation.resumeWithException(e)

            override fun onResponse(call: Call, response: Response) {
                val result = runCatching {
                    response.use {
                        val limit = if (it.isSuccessful) MAX_FILE_BYTES else 64 * 1024
                        val text = it.body?.byteStream()?.readBounded(limit)?.toString(Charsets.UTF_8).orEmpty()
                        if (!it.isSuccessful) throw DriveException(it.code, parseReasons(text))
                        text
                    }
                }
                continuation.resumeWith(result)
            }
        })
    }

    private fun parseReasons(text: String): Set<String> = runCatching {
        val errors = JSONObject(text).getJSONObject("error").getJSONArray("errors")
        (0 until errors.length()).map { errors.getJSONObject(it).getString("reason") }.toSet()
    }.getOrDefault(emptySet())

    private companion object {
        val revisionName = Regex("[0-9a-f-]{36}\\.md")
        val http = OkHttpClient.Builder()
            .callTimeout(30, TimeUnit.SECONDS)
            .followRedirects(false)
            .retryOnConnectionFailure(false)
            .build()
    }
}
