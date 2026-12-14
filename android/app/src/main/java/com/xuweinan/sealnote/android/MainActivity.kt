package com.xuweinan.sealnote.android

import android.app.Activity
import android.os.Bundle
import android.os.Build
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.lifecycle.lifecycleScope
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.android.gms.common.api.ApiException
import com.google.android.gms.common.api.CommonStatusCodes
import com.xuweinan.sealnote.android.sync.AuthorizationRequiredException
import com.xuweinan.sealnote.android.sync.DriveAuthorization
import com.xuweinan.sealnote.android.ui.ExportFile
import com.xuweinan.sealnote.android.ui.ImportKind
import com.xuweinan.sealnote.android.ui.NoteViewModel
import com.xuweinan.sealnote.android.ui.SealNoteScreen
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private val viewModel: NoteViewModel by viewModels()
    private val authorization by lazy { DriveAuthorization(this) }

    private val folder = registerForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        if (uri != null) viewModel.selectTree(uri)
    }
    private val consent = registerForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { result ->
        if (result.resultCode == Activity.RESULT_OK) {
            try {
                viewModel.acceptAuthorization(authorization.token(authorization.result(result.data)))
            } catch (error: Exception) {
                authorizationFailed(error)
            }
        } else {
            viewModel.setAuthorizing(false)
            viewModel.message(R.string.google_cancelled)
        }
    }
    private val importMarkdown = registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) viewModel.import(uri, ImportKind.MARKDOWN)
    }
    private val importKey = registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) viewModel.import(uri, ImportKind.KEY)
    }
    private val exportMarkdown = registerForActivityResult(ActivityResultContracts.CreateDocument("text/markdown")) {
        viewModel.finishExport(it)
    }
    private val exportKey = registerForActivityResult(ActivityResultContracts.CreateDocument("application/octet-stream")) {
        viewModel.finishExport(it)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        if (Build.VERSION.SDK_INT >= 33) {
            lifecycleScope.launch {
                viewModel.options.collect { setRecentsScreenshotEnabled(!it.privacy) }
            }
        }
        setContent {
            SealNoteScreen(
                model = viewModel,
                connect = ::connectDrive,
                chooseFolder = { folder.launch(null) },
                openMarkdown = { importMarkdown.launch(arrayOf("*/*")) },
                openKey = { importKey.launch(arrayOf("*/*")) },
                export = ::exportFile,
            )
        }
    }

    override fun onPause() {
        if (Build.VERSION.SDK_INT < 33 && viewModel.options.value.privacy) {
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
        viewModel.flushBackground()
        super.onPause()
    }

    override fun onResume() {
        super.onResume()
        if (Build.VERSION.SDK_INT < 33) window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
    }

    override fun onStart() {
        super.onStart()
        viewModel.sync.scheduleForeground()
    }

    private fun connectDrive() {
        val availability = GoogleApiAvailability.getInstance()
        val status = availability.isGooglePlayServicesAvailable(this)
        if (status != ConnectionResult.SUCCESS) {
            viewModel.message(R.string.play_services_missing)
            return
        }
        viewModel.setAuthorizing(true)
        lifecycleScope.launch {
            try {
                val result = authorization.authorize(viewModel.sync.status.value.account)
                val pending = result.pendingIntent
                if (result.hasResolution() && pending != null) {
                    consent.launch(IntentSenderRequest.Builder(pending.intentSender).build())
                } else {
                    viewModel.acceptAuthorization(authorization.token(result))
                }
            } catch (cancelled: CancellationException) {
                viewModel.setAuthorizing(false)
                throw cancelled
            } catch (error: Exception) {
                authorizationFailed(error)
            }
        }
    }

    private fun authorizationFailed(error: Exception) {
        viewModel.setAuthorizing(false)
        val message = when {
            error is AuthorizationRequiredException -> R.string.google_scope_denied
            error is ApiException && error.statusCode == CommonStatusCodes.CANCELED -> R.string.google_cancelled
            error is ApiException && error.statusCode == CommonStatusCodes.NETWORK_ERROR -> R.string.sync_network_error
            else -> R.string.google_setup_failed
        }
        viewModel.message(message)
    }

    private fun exportFile(request: ExportFile) {
        viewModel.prepareExport(request)
        when (request) {
            is ExportFile.Markdown -> exportMarkdown.launch("seal-note-${request.revision.note.id.take(8)}.md")
            is ExportFile.Key -> exportKey.launch("seal-note-${request.fingerprint.take(8)}.snkey")
        }
    }
}
