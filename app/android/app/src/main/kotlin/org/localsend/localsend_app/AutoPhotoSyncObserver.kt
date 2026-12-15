package org.localsend.localsend_app

import android.content.ContentUris
import android.content.Context
import android.database.ContentObserver
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import java.io.File
import java.io.FileOutputStream
import java.util.Collections
import java.util.concurrent.Executors

/**
 * On-demand shoot-and-send ContentObserver for MediaStore Images.
 * Watches DCIM/Camera and Pictures/Screenshots ONLY while explicitly enabled,
 * waits for Android 10+ IS_PENDING == 0, deduplicates by MediaStore._ID,
 * and auto-stops after 15 minutes.
 */
class AutoPhotoSyncObserver(
    private val context: Context,
    private val onNewPhoto: (String) -> Unit,
    private val onAutoStopped: () -> Unit,
) {
    companion object {
        private const val AUTO_STOP_MS = 15L * 60L * 1000L
        private const val SETTLE_DELAY_MS = 500L
        private const val PENDING_RETRY_MS = 800L
        private const val MAX_ITEM_RETRIES = 10
    }

    private val appContext = context.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val executor = Executors.newSingleThreadExecutor()
    private val seenIds = Collections.synchronizedSet(HashSet<Long>())
    private val retryCounts = Collections.synchronizedMap(HashMap<Long, Int>())

    @Volatile
    var isActive: Boolean = false
        private set

    private var startedAtSec: Long = 0L
    private var observer: ContentObserver? = null

    private val scanRunnable = Runnable {
        if (!isActive) return@Runnable
        executor.execute { scanRecentImages() }
    }

    private val autoStopRunnable = Runnable {
        if (isActive) {
            stop()
            onAutoStopped()
        }
    }

    fun start() {
        stop()
        seenIds.clear()
        retryCounts.clear()
        startedAtSec = System.currentTimeMillis() / 1000L
        isActive = true

        // Snapshot existing recent IDs on worker thread before registering,
        // so pre-existing gallery photos are never emitted.
        executor.execute {
            snapshotExistingIds()
            mainHandler.post {
                if (!isActive) return@post
                val obs = object : ContentObserver(mainHandler) {
                    override fun onChange(selfChange: Boolean) {
                        scheduleScan(SETTLE_DELAY_MS)
                    }

                    override fun onChange(selfChange: Boolean, uri: Uri?) {
                        scheduleScan(SETTLE_DELAY_MS)
                    }
                }
                observer = obs
                runCatching {
                    appContext.contentResolver.registerContentObserver(
                        MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                        true,
                        obs
                    )
                }
                mainHandler.postDelayed(autoStopRunnable, AUTO_STOP_MS)
            }
        }
    }

    fun stop() {
        isActive = false
        mainHandler.removeCallbacks(scanRunnable)
        mainHandler.removeCallbacks(autoStopRunnable)
        observer?.let {
            runCatching { appContext.contentResolver.unregisterContentObserver(it) }
        }
        observer = null
    }

    fun release() {
        stop()
        runCatching { executor.shutdownNow() }
    }

    private fun scheduleScan(delayMs: Long) {
        if (!isActive) return
        mainHandler.removeCallbacks(scanRunnable)
        mainHandler.postDelayed(scanRunnable, delayMs)
    }

    private fun snapshotExistingIds() {
        val thresholdSec = startedAtSec - 60L
        runCatching {
            appContext.contentResolver.query(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                arrayOf(MediaStore.Images.Media._ID),
                "${MediaStore.Images.Media.DATE_ADDED} >= ?",
                arrayOf(thresholdSec.toString()),
                "${MediaStore.Images.Media._ID} DESC"
            )?.use { cursor ->
                val idCol = cursor.getColumnIndex(MediaStore.Images.Media._ID)
                if (idCol >= 0) {
                    var count = 0
                    while (cursor.moveToNext() && count < 100) {
                        seenIds.add(cursor.getLong(idCol))
                        count++
                    }
                }
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun scanRecentImages() {
        if (!isActive) return
        val projection = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            arrayOf(
                MediaStore.Images.Media._ID,
                MediaStore.Images.Media.DISPLAY_NAME,
                MediaStore.Images.Media.DATE_ADDED,
                MediaStore.Images.Media.RELATIVE_PATH,
                MediaStore.Images.Media.IS_PENDING,
            )
        } else {
            arrayOf(
                MediaStore.Images.Media._ID,
                MediaStore.Images.Media.DISPLAY_NAME,
                MediaStore.Images.Media.DATE_ADDED,
                MediaStore.Images.Media.DATA,
            )
        }

        val thresholdSec = (startedAtSec - 2L).coerceAtLeast(0L)
        var hasPendingItem = false

        runCatching {
            appContext.contentResolver.query(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                projection,
                "${MediaStore.Images.Media.DATE_ADDED} >= ?",
                arrayOf(thresholdSec.toString()),
                "${MediaStore.Images.Media._ID} DESC"
            )?.use { cursor ->
                val idCol = cursor.getColumnIndex(MediaStore.Images.Media._ID)
                val nameCol = cursor.getColumnIndex(MediaStore.Images.Media.DISPLAY_NAME)
                val relPathCol = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    cursor.getColumnIndex(MediaStore.Images.Media.RELATIVE_PATH)
                } else {
                    -1
                }
                val pendingCol = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    cursor.getColumnIndex(MediaStore.Images.Media.IS_PENDING)
                } else {
                    -1
                }
                val dataCol = if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                    cursor.getColumnIndex(MediaStore.Images.Media.DATA)
                } else {
                    -1
                }

                var scanned = 0
                while (cursor.moveToNext() && scanned < 20 && isActive) {
                    scanned++
                    if (idCol < 0) continue
                    val id = cursor.getLong(idCol)
                    if (seenIds.contains(id)) continue

                    if (pendingCol >= 0 && cursor.getInt(pendingCol) != 0) {
                        val tries = (retryCounts[id] ?: 0) + 1
                        if (tries >= MAX_ITEM_RETRIES) {
                            retryCounts.remove(id)
                            seenIds.add(id)
                        } else {
                            retryCounts[id] = tries
                            hasPendingItem = true
                        }
                        continue
                    }

                    val folderPath = when {
                        relPathCol >= 0 -> cursor.getString(relPathCol) ?: ""
                        dataCol >= 0 -> cursor.getString(dataCol) ?: ""
                        else -> ""
                    }
                    if (!isTargetCameraOrScreenshotPath(folderPath)) {
                        seenIds.add(id)
                        continue
                    }

                    val displayName = (if (nameCol >= 0) cursor.getString(nameCol) else null)
                        ?.takeIf { it.isNotBlank() } ?: "photo_$id.jpg"
                    val staged = stageImageToCache(id, displayName)
                    if (staged != null) {
                        retryCounts.remove(id)
                        seenIds.add(id)
                        mainHandler.post {
                            if (isActive) {
                                onNewPhoto(staged.absolutePath)
                            }
                        }
                    } else {
                        val tries = (retryCounts[id] ?: 0) + 1
                        if (tries >= MAX_ITEM_RETRIES) {
                            retryCounts.remove(id)
                            seenIds.add(id)
                        } else {
                            retryCounts[id] = tries
                            hasPendingItem = true
                        }
                    }
                }
            }
        }

        if (hasPendingItem && isActive) {
            scheduleScan(PENDING_RETRY_MS)
        }
    }

    private fun isTargetCameraOrScreenshotPath(rawPath: String): Boolean {
        val norm = rawPath.replace('\\', '/').lowercase()
        return norm.contains("dcim/camera") ||
            norm.contains("pictures/screenshots") ||
            norm.contains("dcim/screenshots")
    }

    private fun stageImageToCache(mediaId: Long, displayName: String): File? {
        return runCatching {
            val contentUri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, mediaId)
            val stagingDir = File(appContext.cacheDir, "auto_photo_staging").apply {
                if (!exists()) mkdirs()
            }
            val safeName = displayName.replace(Regex("[\\\\/:*?\"<>|]"), "_")
            val outFile = File(stagingDir, "${mediaId}_$safeName")
            appContext.contentResolver.openInputStream(contentUri)?.use { input ->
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
}
