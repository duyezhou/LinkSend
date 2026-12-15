package org.localsend.localsend_app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import android.widget.Toast
import java.io.File
import java.io.FileOutputStream
import java.util.UUID
import kotlin.concurrent.thread

class ShareProxyActivity : Activity() {
    companion object {
        private const val EXTRA_SHORTCUT_ID_COMPAT = "android.intent.extra.shortcut.ID"
        private const val PEER_SHORTCUT_PREFIX = "peer_"
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleIncomingShare(intent)
    }

    private fun handleIncomingShare(incoming: Intent?) {
        if (incoming == null) {
            finish()
            return
        }

        val shortcutId = incoming.getStringExtra(EXTRA_SHORTCUT_ID_COMPAT) ?: ""
        val targetFingerprint = if (shortcutId.startsWith(PEER_SHORTCUT_PREFIX)) {
            shortcutId.removePrefix(PEER_SHORTCUT_PREFIX)
        } else {
            ""
        }
        val targetAlias = AndroidNativeBridgeHost.lookupPeerAlias(this, targetFingerprint)

        val sharedText = incoming.getStringExtra(Intent.EXTRA_TEXT)?.trim().orEmpty()
        val uris = extractUris(incoming)

        if (uris.isEmpty() && sharedText.isEmpty()) {
            finish()
            return
        }

        val fgsTitle = if (!targetAlias.isNullOrEmpty()) {
            "正在发送给 $targetAlias"
        } else {
            "LinkSend 正在准备发送"
        }
        // Pre-start foreground service immediately while this proxy Activity is still in the
        // foreground (before staging large gallery files) so Android 12+/Samsung One UI
        // will not freeze the process during copy, prepareUpload, or upload.
        TransferForegroundService.startOrUpdate(this, fgsTitle, -1)

        // Copy content:// URIs on a background thread while this translucent proxy
        // still holds temporary URI read grants, then dispatch silently and finish.
        thread(name = "LinkSendDirectShareCopy") {
            val copiedPaths = mutableListOf<String>()
            val stagingDir = File(cacheDir, "direct_share_staging").apply {
                if (!exists()) mkdirs()
            }
            for (uri in uris) {
                val staged = copyUriToStaging(uri, stagingDir)
                if (staged != null) {
                    copiedPaths.add(staged.absolutePath)
                }
            }

            if (copiedPaths.isNotEmpty() || sharedText.isNotEmpty()) {
                val payload = mapOf<String, Any?>(
                    "targetFingerprint" to targetFingerprint,
                    "files" to copiedPaths,
                    "text" to sharedText,
                    "prestartedFgs" to true
                )
                runOnUiThread {
                    TransferForegroundService.startOrUpdate(this@ShareProxyActivity, fgsTitle, -1)
                    AndroidNativeBridgeHost.dispatchDirectShare(this@ShareProxyActivity, payload)
                    val label = if (!targetAlias.isNullOrEmpty()) {
                        "正在通过 LinkSend 发送给 $targetAlias..."
                    } else {
                        "已加入 LinkSend 发送队列"
                    }
                    Toast.makeText(applicationContext, label, Toast.LENGTH_SHORT).show()
                    finish()
                }
            } else {
                runOnUiThread {
                    TransferForegroundService.stop(this@ShareProxyActivity)
                    Toast.makeText(applicationContext, "无法读取分享的文件", Toast.LENGTH_SHORT).show()
                    finish()
                }
            }
        }
    }

    private fun extractUris(intent: Intent): List<Uri> {
        val result = mutableListOf<Uri>()
        when (intent.action) {
            Intent.ACTION_SEND -> {
                val single = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_STREAM)
                }
                if (single != null) result.add(single)
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                val multiple = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
                }
                if (multiple != null) result.addAll(multiple)
            }
        }
        return result
    }

    private fun copyUriToStaging(uri: Uri, stagingDir: File): File? {
        return runCatching {
            val displayName = resolveDisplayName(uri)
            val safeName = displayName.replace(Regex("[\\\\/:*?\"<>|]"), "_").ifBlank { "shared_file" }
            val outFile = File(stagingDir, "${UUID.randomUUID().toString().substring(0, 8)}_$safeName")
            contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(outFile).use { output ->
                    input.copyTo(output, bufferSize = 64 * 1024)
                }
            } ?: return null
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
        val fallbackSegment = uri.lastPathSegment?.substringAfterLast('/')
        if (!fallbackSegment.isNullOrBlank() && fallbackSegment.contains('.')) {
            return fallbackSegment
        }
        val mime = contentResolver.getType(uri)
        val ext = if (mime != null) MimeTypeMap.getSingleton().getExtensionFromMimeType(mime) else null
        return if (!ext.isNullOrBlank()) "shared_${System.currentTimeMillis()}.$ext" else "shared_${System.currentTimeMillis()}.bin"
    }
}
