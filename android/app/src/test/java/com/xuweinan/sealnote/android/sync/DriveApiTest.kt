package com.xuweinan.sealnote.android.sync

import com.xuweinan.sealnote.android.data.MarkdownNote
import com.xuweinan.sealnote.android.data.NoteCrypto
import com.xuweinan.sealnote.android.data.Revision
import com.xuweinan.sealnote.android.data.newId
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant

class DriveApiTest {
    @Test
    fun keepsLegacyFoldersAndMarksNewSharedDefault() = runBlocking {
        MockWebServer().use { server ->
            server.enqueue(response("""{"files":[{"id":"folder-A","name":"A"}]}"""))
            server.enqueue(response("""{"files":[]}"""))
            server.enqueue(response("""{"files":[{"id":"A","name":"Seal Note"}]}"""))
            server.enqueue(response("""{"id":"folder-B"}"""))
            val drive = DriveApi("token", server.url("/"))
            assertEquals(listOf(DriveFolder("folder-A", "A")), drive.folders())
            assertTrue(server.takeRequest().requestUrl!!.queryParameter("q")!!.contains("android-folder-v1"))
            assertEquals(DriveFolder("folder-B", "Seal Note 2", true), drive.defaultFolder())
            assertTrue(server.takeRequest().requestUrl!!.queryParameter("q")!!.contains("sealnoteDefault"))
            server.takeRequest()
            val create = server.takeRequest()
            assertEquals("POST", create.method)
            assertTrue(create.body.readUtf8().contains("application/vnd.google-apps.folder"))
            assertTrue(runCatching { drive.list() }.isFailure)
            assertEquals(4, server.requestCount)
        }
    }

    @Test
    fun restrictsListingToSelectedFolderAndFollowsEveryPage() = runBlocking {
        MockWebServer().use { server ->
            val first = newId()
            val second = newId()
            server.enqueue(response("""{"user":{"permissionId":"stable-user","emailAddress":"abc@example.com"}}"""))
            server.enqueue(response("""{"nextPageToken":"page 2","files":[{"id":"A","name":"$first.md"}]}"""))
            server.enqueue(response("""{"files":[{"id":"B","name":"$second.md"}]}"""))
            val drive = DriveApi("test-access-token", server.url("/"), folderId = "folder-1")
            assertEquals(DriveAccount("stable-user", "abc@example.com"), drive.account())
            assertEquals(listOf(RemoteRevision("A", first), RemoteRevision("B", second)), drive.list())

            assertEquals("/drive/v3/about", server.takeRequest().requestUrl!!.encodedPath)
            val page = server.takeRequest()
            assertEquals("Bearer test-access-token", page.getHeader("Authorization"))
            assertEquals("/drive/v3/files", page.requestUrl!!.encodedPath)
            assertEquals("drive", page.requestUrl!!.queryParameter("spaces"))
            assertTrue(page.requestUrl!!.queryParameter("q")!!.contains("'folder-1' in parents"))
            assertEquals("page 2", server.takeRequest().requestUrl!!.queryParameter("pageToken"))
        }
    }

    @Test
    fun generatesDriveIdAndUploadsEncryptedMarkdownAsMultipart() = runBlocking {
        MockWebServer().use { server ->
            val key = ByteArray(32) { 3 }
            val now = Instant.EPOCH
            val note = MarkdownNote(newId(), now, now, NoteCrypto.encrypt("This text must never leave the device.", key))
            val revision = Revision(newId(), note, emptySet(), NoteCrypto.fingerprint(key), false)
            server.enqueue(response("""{"ids":["drive-1"]}"""))
            server.enqueue(response("""{"id":"drive-1"}"""))
            server.enqueue(response(revision.render()))
            val drive = DriveApi("test-token", server.url("/"), folderId = "folder-1")

            val id = drive.generateId()
            drive.create(id, revision)
            assertEquals(revision, drive.download(id))

            val generate = server.takeRequest()
            assertEquals("/drive/v3/files/generateIds", generate.requestUrl!!.encodedPath)
            assertEquals("drive", generate.requestUrl!!.queryParameter("space"))
            val upload = server.takeRequest()
            assertEquals("POST", upload.method)
            assertEquals("/upload/drive/v3/files", upload.requestUrl!!.encodedPath)
            assertEquals("multipart", upload.requestUrl!!.queryParameter("uploadType"))
            assertTrue(upload.getHeader("Content-Type")!!.startsWith("multipart/related;"))
            val body = upload.body.readUtf8()
            assertTrue(body.contains(""""parents":["folder-1"]"""))
            assertTrue(body.contains(""""id":"drive-1""""))
            assertTrue(body.contains(revision.render()))
            assertFalse(body.contains("This text must never leave the device."))
            assertEquals("media", server.takeRequest().requestUrl!!.queryParameter("alt"))
        }
    }

    @Test
    fun distinguishesQuotaRetriesFromPermanentPermissionFailures() = runBlocking {
        MockWebServer().use { server ->
            server.enqueue(response("""{"error":{"errors":[{"reason":"rateLimitExceeded"}]}}""", 403))
            server.enqueue(response("""{"error":{"errors":[{"reason":"accessNotConfigured"}]}}""", 403))
            val drive = DriveApi("test-token", server.url("/"), folderId = "folder-1")
            val throttle = runCatching { drive.list() }.exceptionOrNull() as DriveException
            val denied = runCatching { drive.list() }.exceptionOrNull() as DriveException
            assertTrue(throttle.retryable)
            assertFalse(denied.retryable)
        }
    }

    @Test
    fun sharesMacDefaultAndRoundTripsBinaryData() = runBlocking {
        MockWebServer().use { server ->
            val drive = DriveApi("token", server.url("/"), folderId = "shared")
            val data = checkNotNull(javaClass.getResourceAsStream("/mac.snvault")).use { it.readBytes() }
            val revision = AppleRevision("snap", AppleRevision.genesis, "1".repeat(64))
            server.enqueue(response("""{"files":[{"id":"shared","name":"Mac"}]}"""))
            server.enqueue(response("""{"files":[{"id":"snap","name":"${revision.name}"}]}"""))
            server.enqueue(MockResponse().setBody(okio.Buffer().write(data)))
            server.enqueue(response("""{"id":"added"}"""))
            assertEquals(DriveFolder("shared", "Mac", true), drive.defaultFolder())
            assertEquals(listOf(revision), drive.historyFiles())
            assertTrue(data.contentEquals(drive.fetch("snap")))
            drive.upload(revision, data)
            assertTrue(server.takeRequest().requestUrl!!.queryParameter("q")!!.contains("apple-v1"))
            assertTrue(server.takeRequest().requestUrl!!.queryParameter("q")!!.contains("'shared' in parents"))
            assertEquals("media", server.takeRequest().requestUrl!!.queryParameter("alt"))
            val upload = server.takeRequest().body
            assertTrue(upload.indexOf(okio.ByteString.of(*data)) >= 0)
            assertTrue(upload.readUtf8().contains(revision.name))
        }
    }

    private fun response(body: String, code: Int = 200) = MockResponse()
        .setResponseCode(code)
        .setHeader("Content-Type", "application/json")
        .setBody(body)
}
