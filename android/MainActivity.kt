package com.nemo.nemo_app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import android.speech.RecognizerIntent
import android.webkit.MimeTypeMap
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.Locale

class MainActivity : FlutterActivity() {
    private val channelName = "nemo/picker"
    private val reqPick = 9001
    private val reqVoice = 9002
    private var pendingResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pickFile" -> {
                        if (pendingResult != null) {
                            result.error("BUSY", "Another action is open", null)
                            return@setMethodCallHandler
                        }
                        pendingResult = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                            putExtra(
                                Intent.EXTRA_MIME_TYPES,
                                arrayOf(
                                    "image/*",
                                    "video/*",
                                    "application/pdf",
                                    "text/*",
                                    "application/json",
                                    "application/zip",
                                    "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
                                )
                            )
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        startActivityForResult(intent, reqPick)
                    }
                    "voiceInput" -> {
                        if (pendingResult != null) {
                            result.error("BUSY", "Another action is open", null)
                            return@setMethodCallHandler
                        }
                        pendingResult = result
                        try {
                            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                                putExtra(
                                    RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                                    RecognizerIntent.LANGUAGE_MODEL_FREE_FORM
                                )
                                putExtra(RecognizerIntent.EXTRA_LANGUAGE, Locale.getDefault())
                                putExtra(RecognizerIntent.EXTRA_PROMPT, "Speak to NEMO...")
                            }
                            startActivityForResult(intent, reqVoice)
                        } catch (e: Exception) {
                            pendingResult = null
                            result.error("VOICE_UNAVAILABLE", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    @Deprecated("Deprecated in Android")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != reqPick && requestCode != reqVoice) return
        val cb = pendingResult
        pendingResult = null
        if (cb == null) return

        if (requestCode == reqVoice) {
            if (resultCode != Activity.RESULT_OK || data == null) {
                cb.success(null)
                return
            }
            val matches = data.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
            cb.success(matches?.firstOrNull())
            return
        }

        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            cb.success(null)
            return
        }
        try {
            val uri: Uri = data.data!!
            val rawName = queryName(uri)
            val extFromMime = contentResolver.getType(uri)?.let {
                MimeTypeMap.getSingleton().getExtensionFromMimeType(it)
            }
            val name = when {
                !rawName.isNullOrBlank() && rawName.contains(".") -> rawName
                !rawName.isNullOrBlank() && !extFromMime.isNullOrBlank() -> "$rawName.$extFromMime"
                !extFromMime.isNullOrBlank() -> "upload_${System.currentTimeMillis()}.$extFromMime"
                else -> "upload_${System.currentTimeMillis()}.bin"
            }.replace(Regex("[^A-Za-z0-9._-]"), "_")

            val outDir = File(cacheDir, "nemo_uploads").apply { mkdirs() }
            val outFile = File(outDir, name)
            contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(outFile).use { output -> input.copyTo(output) }
            } ?: throw IllegalStateException("Unable to open selected file stream")

            cb.success(
                mapOf(
                    "path" to outFile.absolutePath,
                    "name" to name,
                    "mime" to (contentResolver.getType(uri) ?: "application/octet-stream")
                )
            )
        } catch (e: Exception) {
            cb.error("PICK_ERR", e.message, null)
        }
    }

    private fun queryName(uri: Uri): String? {
        contentResolver.query(uri, null, null, null, null)?.use { c ->
            val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            if (idx >= 0 && c.moveToFirst()) return c.getString(idx)
        }
        return null
    }
}
