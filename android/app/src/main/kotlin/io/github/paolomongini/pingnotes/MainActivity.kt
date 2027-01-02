package io.github.paolomongini.pingnotes

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import android.util.Log
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.content.Intent.FLAG_ACTIVITY_NEW_TASK
import java.io.File
import java.util.UUID
import kotlin.concurrent.thread

class MainActivity: FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        if (intent.getIntExtra("org.chromium.chrome.extra.TASK_ID", -1) == this.taskId) {
            this.finish()
            intent.addFlags(FLAG_ACTIVITY_NEW_TASK);
            startActivity(intent);
        }
        // Not again when Android makes the activity anew.
        if (takesNotebook(intent, isNew = savedInstanceState == null)) {
            // Flutter and its plugins would take it for a link.
            intent = Intent(this, javaClass)
        }
        super.onCreate(savedInstanceState)

        WindowCompat.setDecorFitsSystemWindows(window, false)

        val windowInsetsController = WindowCompat.getInsetsController(window, window.decorView)
        windowInsetsController.isAppearanceLightNavigationBars = true
    }

    // ---- .ping files opened from other apps ----

    private var channel: MethodChannel? = null

    /// What came before Dart asked. Only used on the main thread.
    private val waiting = mutableListOf<String>()
    private var isReady = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger, "pingnotes/open_files"
        ).apply {
            setMethodCallHandler { call, result ->
                if (call.method == "ready") {
                    isReady = true
                    result.success(waiting.toList())
                    waiting.clear()
                } else {
                    result.notImplemented()
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        if (!takesNotebook(intent, isNew = true)) super.onNewIntent(intent)
    }

    /// Whether [intent] gives a .ping file. If it [isNew], Dart gets a copy:
    /// the right to read the file ends with this activity.
    private fun takesNotebook(intent: Intent, isNew: Boolean): Boolean {
        val uri = when (intent.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND -> sentFile(intent)
            else -> null
        } ?: return false
        val name = nameOf(uri)
        if (name == null || !name.endsWith(".ping")) return false
        if (!isNew) return true
        thread {
            val folder = File(cacheDir, "opened/${UUID.randomUUID()}")
            // Without what would lead out of the folder.
            val target = File(folder, File(name).name)
            try {
                folder.mkdirs()
                val input = contentResolver.openInputStream(uri) ?: return@thread
                input.use { from -> target.outputStream().use { from.copyTo(it) } }
                runOnUiThread { give(target.path) }
            } catch (e: Exception) {
                Log.w("OpenFiles", "Cannot copy the opened file", e)
            }
        }
        return true
    }

    private fun give(path: String) {
        if (isReady) {
            channel?.invokeMethod("open", listOf(path))
        } else {
            waiting.add(path)
        }
    }

    private fun sentFile(intent: Intent): Uri? =
        if (Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
        }

    private fun nameOf(uri: Uri): String? {
        if (uri.scheme != "content") return uri.lastPathSegment
        return try {
            contentResolver.query(
                uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null
            )?.use { if (it.moveToFirst()) it.getString(0) else null }
        } catch (e: Exception) {
            null
        }
    }
}
