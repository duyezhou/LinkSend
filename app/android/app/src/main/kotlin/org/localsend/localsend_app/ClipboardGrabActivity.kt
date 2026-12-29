package org.localsend.localsend_app

import android.app.Activity
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import android.widget.Toast
import java.io.File
import java.io.FileOutputStream
import java.util.UUID
import kotlin.concurrent.thread

/**
 * 1-frame translucent activity launched from ClipboardTileService so Android 10+ grants
 * foreground window focus to read ClipboardManager.primaryClip, then dispatches silently
 * to the default paired peer and finishes immediately.
 */
class ClipboardGrabActivity : Activity() {
    companion object {
        const val EXTRA_MODE = "mode"
        const val MODE_QUICK_SEND = "quick_send"
        const val MODE_CLIPBOARD_SYNC = "clipboard_sync"
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var handled = false

    private val safetyTimeoutRunnable = Runnable {
        if (!handled) {
            handled = true
            finish()
            overridePendingTransition(0, 0)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        overridePendingTransition(0, 0)
        mainHandler.postDelayed(safetyTimeoutRunnable, 1500L)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus || handled) return
        handled = true
        mainHandler.removeCallbacks(safetyTimeoutRunnable)
        captureAndDispatchClipboard()
    }

    override fun onDestroy() {
        mainHandler.removeCallbacks(safetyTimeoutRunnable)
        super.onDestroy()
    }

    private fun captureAndDispatchClipboard() {
        val mode = intent?.getStringExtra(EXTRA_MODE) ?: MODE_QUICK_SEND
        val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
        val clip = runCatching { clipboard?.primaryClip }.getOrNull()
        if (clip == null || clip.itemCount <= 0) {
            val emptyMsg = if (mode == MODE_CLIPBOARD_SYNC) {
                "剪贴板为空，暂无可同步文本"
            } else {
                "剪贴板为空，暂无可发送内容"
            }
            Toast.makeText(applicationContext, emptyMsg, Toast.LENGTH_SHORT).show()
            finishSilently()
            return
        }

        val uris = mutableListOf<Uri>()
        val textParts = mutableListOf<String>()
        for (i in 0 until clip.itemCount) {
            val item = clip.getItemAt(i) ?: continue
            val uri = item.uri
            if (uri != null) {
                uris.add(uri)
            } else {
                val txt = runCatching { item.coerceToText(this)?.toString() }.getOrNull()?.trim().orEmpty()
                if (txt.isNotEmpty()) {
                    textParts.add(txt)
                }
            }
        }
        val combinedText = textParts.joinToString("\n").trim()

        if (mode == MODE_CLIPBOARD_SYNC) {
            if (combinedText.isEmpty()) {
                Toast.makeText(applicationContext, "剪贴板为空，暂无可同步文本", Toast.LENGTH_SHORT).show()
                finishSilently()
                return
            }
            if (combinedText.toByteArray(Charsets.UTF_8).size > 256 * 1024) {
                Toast.makeText(applicationContext, "剪贴板文本超过 256KB，暂不支持同步", Toast.LENGTH_SHORT).show()
                finishSilently()
                return
            }
            val isSensitive = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                clip.description?.extras?.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE, false) == true
            } else {
                clip.description?.extras?.getBoolean("android.content.extra.IS_SENSITIVE", false) == true
            }
            AndroidNativeBridgeHost.dispatchSilentClipboardSync(this, combinedText, isSensitive)
            finishSilently()
            return
        }

        if (uris.isEmpty() && combinedText.isEmpty()) {
            Toast.makeText(applicationContext, "剪贴板为空，暂无可发送内容", Toast.LENGTH_SHORT).show()
            finishSilently()
            return
        }

        if (uris.isNotEmpty()) {
            thread(name = "LinkSendClipboardCopy") {
                val stagingDir = File(cacheDir, "clipboard_staging").apply {
                    if (!exists()) mkdirs()
                }
                val stagedFiles = mutableListOf<String>()
                for (uri in uris) {
                    val out = copyUriToStaging(uri, stagingDir)
                    if (out != null) {
                        stagedFiles.add(out.absolutePath)
                    }
                }
                if (stagedFiles.isNotEmpty() || combinedText.isNotEmpty()) {
                    val payload = mapOf<String, Any?>(
                        "files" to stagedFiles,
                        "text" to combinedText,
                        "prestartedFgs" to true
                    )
                    runOnUiThread {
                        TransferForegroundService.startOrUpdate(
                            this@ClipboardGrabActivity,
                            "正在发送剪贴板内容",
                            -1
                        )
                        AndroidNativeBridgeHost.dispatchClipboardQuickSend(
                            this@ClipboardGrabActivity,
                            payload
                        )
                        Toast.makeText(applicationContext, "正在通过 LinkSend 发送剪贴板内容...", Toast.LENGTH_SHORT).show()
                        finishSilently()
                    }
                } else {
                    runOnUiThread {
                        Toast.makeText(applicationContext, "无法读取剪贴板中的媒体文件", Toast.LENGTH_SHORT).show()
                        finishSilently()
                    }
                }
            }
        } else {
            TransferForegroundService.startOrUpdate(this, "正在发送剪贴板文本", -1)
            AndroidNativeBridgeHost.dispatchClipboardQuickSend(
                this,
                mapOf(
                    "files" to emptyList<String>(),
                    "text" to combinedText,
                    "prestartedFgs" to true
                )
            )
            Toast.makeText(applicationContext, "正在通过 LinkSend 发送剪贴板文本...", Toast.LENGTH_SHORT).show()
            finishSilently()
        }
    }

    private fun finishSilently() {
        finish()
        overridePendingTransition(0, 0)
    }

    private fun copyUriToStaging(uri: Uri, stagingDir: File): File? {
        return runCatching {
            val displayName = resolveDisplayName(uri)
            val safeName = displayName.replace(Regex("[\\\\/:*?\"<>|]"), "_").ifBlank { "clipboard_media" }
            val outFile = File(stagingDir, "${UUID.randomUUID().toString().substring(0, 8)}_$safeName")
            contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(outFile).use { output ->
                    input.copyTo(output, bufferSize = 64 * 1024)
                }
            } ?: return null
            if (outFile.length() <= 0L) {
                outFile.delete()
                return null
            }
            outFile
        }.getOrNull()
    }

    private fun resolveDisplayName(uri: Uri): String {
        runCatching {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    val name = c.getString(0)
                    if (!name.isNullOrBlank()) return name
                }
            }
        }
        val mime = contentResolver.getType(uri)
        val ext = if (mime != null) MimeTypeMap.getSingleton().getExtensionFromMimeType(mime) else null
        return if (!ext.isNullOrBlank()) {
            "clipboard_${System.currentTimeMillis()}.$ext"
        } else {
            "clipboard_${System.currentTimeMillis()}.png"
        }
    }
}
