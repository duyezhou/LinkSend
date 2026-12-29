package org.localsend.localsend_app

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.database.Cursor
import android.media.MediaScannerConnection
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Environment
import android.os.PersistableBundle
import android.provider.DocumentsContract
import android.provider.Settings
import android.webkit.MimeTypeMap
import java.security.MessageDigest
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.localsend.localsend_app.remote.RemoteCaptureService
import org.localsend.localsend_app.remote.RemoteInputAccessibilityService
import org.localsend.localsend_app.remote.RemoteMediaHelper
import androidx.core.app.Person
import androidx.core.content.pm.ShortcutInfoCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.core.graphics.drawable.IconCompat
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import kotlin.concurrent.thread


private const val CHANNEL = "org.localsend.localsend_app/localsend"
private const val REMOTE_CHANNEL = "org.localsend.unidesk/native_remote"
private const val REQUEST_CODE_PICK_DIRECTORY = 1
private const val REQUEST_CODE_PICK_DIRECTORY_PATH = 2
private const val REQUEST_CODE_PICK_FILE = 3
private const val REQUEST_CODE_LOCAL_NETWORK = 4
private const val REQUEST_CODE_MEDIA_PROJECTION = 5
private const val REQUEST_CODE_MEDIA_PERMS = 6
private const val REQUEST_CODE_PHOTO_SYNC_PERMS = 7

// Not available as a constant in compileSdk 36.
private const val PERMISSION_ACCESS_LOCAL_NETWORK = "android.permission.ACCESS_LOCAL_NETWORK"
private const val API_LEVEL_ANDROID_17 = 37

class MainActivity : FlutterActivity() {
    private var pendingResult: MethodChannel.Result? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingProjectionResult: MethodChannel.Result? = null
    private var pendingMediaPermResult: MethodChannel.Result? = null
    private var pendingPhotoSyncPermResult: MethodChannel.Result? = null
    private val remoteMediaHelper by lazy { RemoteMediaHelper(applicationContext) }
    private var multicastLock: WifiManager.MulticastLock? = null
    private var androidNativeChannel: MethodChannel? = null
    private var autoPhotoSyncObserver: AutoPhotoSyncObserver? = null
    private var recentDownloadsObserver: RecentDownloadsObserver? = null
    private var clipboardManager: ClipboardManager? = null
    private var primaryClipListener: ClipboardManager.OnPrimaryClipChangedListener? = null
    @Volatile
    private var suppressNextClipHash: String? = null

    private fun ensureMulticastLock() {
        try {
            if (multicastLock == null) {
                val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                multicastLock = wm?.createMulticastLock("LinkSendMulticastLock")?.apply {
                    setReferenceCounted(false)
                }
            }
            if (multicastLock?.isHeld == false) {
                multicastLock?.acquire()
            }
        } catch (_: Throwable) {}
    }

    override fun onResume() {
        super.onResume()
        ensureMulticastLock()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            inspectPrimaryClipboard()
        }
    }

    override fun onDestroy() {
        primaryClipListener?.let { listener ->
            runCatching { clipboardManager?.removePrimaryClipChangedListener(listener) }
        }
        primaryClipListener = null
        clipboardManager = null
        recentDownloadsObserver?.release()
        recentDownloadsObserver = null
        autoPhotoSyncObserver?.release()
        autoPhotoSyncObserver = null
        androidNativeChannel?.let { AndroidNativeBridgeHost.detachChannel(it) }
        androidNativeChannel = null
        try {
            if (multicastLock?.isHeld == true) {
                multicastLock?.release()
            }
        } catch (_: Throwable) {}
        super.onDestroy()
    }

    /// share_handler drops share intents arriving via onNewIntent while the Dart side
    /// is not subscribed to its media stream yet, which happens when this singleTask
    /// activity is relaunched into an existing task while the app is still starting.
    /// Hold such intents back until Dart reports readiness ("shareIntentReady"), then
    /// replay them through the regular plugin path.
    private val pendingShareIntents = mutableListOf<Intent>()
    private var shareIntentReady = false

    override fun onNewIntent(intent: Intent) {
        if (!shareIntentReady && (intent.action == Intent.ACTION_SEND || intent.action == Intent.ACTION_SEND_MULTIPLE)) {
            pendingShareIntents.add(intent)
            return
        }
        super.onNewIntent(intent)
    }

    private fun onShareIntentReady() {
        shareIntentReady = true
        val pending = pendingShareIntents.toList()
        pendingShareIntents.clear()
        for (intent in pending) {
            super.onNewIntent(intent)
        }
    }

    // Overriding the static methods we need from the Java class, as described
    // in the documentation of `FlutterActivity.NewEngineIntentBuilder`
    companion object {
        fun withNewEngine(): NewEngineIntentBuilder {
            return NewEngineIntentBuilder(MainActivity::class.java)
        }

        fun createDefaultIntent(launchContext: Context): Intent {
            return withNewEngine().build(launchContext)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        ensureMulticastLock()
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "pickDirectory" -> {
                    pendingResult = result
                    openDirectoryPicker(onlyPath = false)
                }

                "pickFiles" -> {
                    pendingResult = result
                    openFilePicker()
                }

                "pickDirectoryPath" -> {
                    pendingResult = result
                    openDirectoryPicker(onlyPath = true)
                }

                "createDirectory" -> handleCreateDirectory(call, result)

                "getFileDescriptor" -> handleGetFileDescriptor(call, result)

                "createFile" -> handleCreateFile(call, result)

                "openFileForWriting" -> handleOpenFileForWriting(call, result)

                "scanFile" -> handleScanFile(call, result)

                "openContentUri" -> {
                    openUri(context, call.argument<String>("uri")!!)
                    result.success(null)
                }

                "openGallery" -> {
                    openGallery()
                    result.success(null)
                }

                "shareIntentReady" -> {
                    onShareIntentReady()
                    result.success(null)
                }

                "isAnimationsEnabled" -> {
                    result.success(isAnimationsEnabled())
                }

                "getDownloadsDirectory" -> {
                    result.success(getDownloadsDirectory())
                }

                "requestLocalNetworkPermission" -> {
                    if (hasLocalNetworkPermission()) {
                        result.success(true)
                    } else {
                        pendingPermissionResult = result
                        requestPermissions(arrayOf(PERMISSION_ACCESS_LOCAL_NETWORK), REQUEST_CODE_LOCAL_NETWORK)
                    }
                }

                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            REMOTE_CHANNEL
        ).setMethodCallHandler { call, result ->
            handleRemoteMethodCall(call, result)
        }

        val nativeChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            AndroidNativeBridgeHost.CHANNEL_NAME
        )
        androidNativeChannel = nativeChannel
        AndroidNativeBridgeHost.attachChannel(nativeChannel)
        nativeChannel.setMethodCallHandler { call, result ->
            handleAndroidNativeMethodCall(call, result)
        }
        ensureClipboardListener()
    }

    private fun handleAndroidNativeMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "startTransferService" -> {
                val title = call.argument<String>("title") ?: "LinkSend 正在高速传输"
                val progress = call.argument<Int>("progress") ?: -1
                TransferForegroundService.startOrUpdate(this, title, progress)
                result.success(null)
            }
            "updateTransferProgress" -> {
                val title = call.argument<String>("title") ?: "LinkSend 正在高速传输"
                val progress = call.argument<Int>("progress") ?: -1
                TransferForegroundService.updateProgressIfRunning(this, title, progress)
                result.success(null)
            }
            "stopTransferService" -> {
                TransferForegroundService.stop(this)
                result.success(null)
            }
            "showQuickSendFeedback" -> {
                val title = call.argument<String>("title") ?: "LinkSend"
                val message = call.argument<String>("message") ?: ""
                val isError = call.argument<Boolean>("isError") ?: false
                if (message.isNotEmpty()) {
                    AndroidNativeBridgeHost.showQuickSendFeedback(this, title, message, isError)
                }
                result.success(null)
            }
            "bringToFront" -> {
                AndroidNativeBridgeHost.bringMainActivityToFront(this)
                result.success(null)
            }
            "syncDirectShareShortcuts" -> {
                @Suppress("UNCHECKED_CAST")
                val rawPeers = call.argument<List<Map<String, Any?>>>("peers") ?: emptyList()
                syncDirectShareShortcuts(rawPeers)
                result.success(null)
            }
            "consumePendingDirectShare" -> {
                result.success(AndroidNativeBridgeHost.consumePendingDirectShares())
            }
            "consumePendingClipboardPayloads" -> {
                result.success(AndroidNativeBridgeHost.consumePendingClipboardPayloads())
            }
            "consumePendingClipboardSync" -> {
                val pending = AndroidNativeBridgeHost.consumePendingClipboardSync() ?: readCurrentClipboardSnapshot()
                result.success(pending)
            }
            "startPhotoSync" -> {
                handleStartPhotoSync(result)
            }
            "stopPhotoSync" -> {
                autoPhotoSyncObserver?.stop()
                result.success(null)
            }
            "triggerMessageAlert" -> {
                val playSound = call.argument<Boolean>("sound") ?: false
                val vibrate = call.argument<Boolean>("vibrate") ?: false
                AndroidNativeBridgeHost.triggerMessageAlert(this, playSound, vibrate)
                result.success(null)
            }
            "hasAllFilesPermission" -> {
                val granted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    Environment.isExternalStorageManager()
                } else {
                    true
                }
                result.success(granted)
            }
            "openAllFilesPermissionSettings" -> {
                val opened = openAllFilesPermissionSettings()
                result.success(opened)
            }
            "listRecentDownloadedFiles" -> {
                val maxAgeDays = call.argument<Int>("maxAgeDays") ?: 7
                val limit = call.argument<Int>("limit") ?: 50
                val observer = ensureRecentDownloadsObserver()
                thread(isDaemon = true, name = "LinkSendRecentScan") {
                    val files = runCatching { observer.scanRecentFiles(maxAgeDays, limit) }.getOrDefault(emptyList())
                    runOnUiThread { result.success(files) }
                }
            }
            "startRecentDownloadsWatch" -> {
                ensureRecentDownloadsObserver().startWatching()
                result.success(null)
            }
            "stopRecentDownloadsWatch" -> {
                recentDownloadsObserver?.stopWatching()
                result.success(null)
            }
            "setClipboardText" -> {
                val text = call.argument<String>("text") ?: ""
                val isSensitive = call.argument<Boolean>("isSensitive") ?: false
                val ok = setPrimaryClipboardText(text, isSensitive)
                result.success(ok)
            }
            else -> result.notImplemented()
        }
    }

    private fun ensureRecentDownloadsObserver(): RecentDownloadsObserver {
        val existing = recentDownloadsObserver
        if (existing != null) return existing
        val created = RecentDownloadsObserver {
            AndroidNativeBridgeHost.notifyRecentDownloadsChanged()
        }
        recentDownloadsObserver = created
        return created
    }

    private fun openAllFilesPermissionSettings(): Boolean {
        return runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val perApp = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION).apply {
                    data = Uri.parse("package:$packageName")
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                if (perApp.resolveActivity(packageManager) != null) {
                    startActivity(perApp)
                    return@runCatching true
                }
                val fallback = Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                startActivity(fallback)
                true
            } else {
                false
            }
        }.getOrDefault(false)
    }

    private fun ensureClipboardListener() {
        if (primaryClipListener != null) return
        val mgr = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
        clipboardManager = mgr
        val listener = ClipboardManager.OnPrimaryClipChangedListener {
            inspectPrimaryClipboard()
        }
        primaryClipListener = listener
        runCatching { mgr.addPrimaryClipChangedListener(listener) }
    }

    private fun sha256Hex(text: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(text.toByteArray(Charsets.UTF_8))
        val chars = CharArray(digest.size * 2)
        val hex = "0123456789abcdef"
        for (i in digest.indices) {
            val v = digest[i].toInt() and 0xff
            chars[i * 2] = hex[v ushr 4]
            chars[i * 2 + 1] = hex[v and 0x0f]
        }
        return String(chars)
    }

    private fun readCurrentClipboardSnapshot(): Map<String, Any?>? {
        return runCatching {
            val mgr = clipboardManager ?: (getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager) ?: return null
            val clip = mgr.primaryClip ?: return null
            if (clip.itemCount <= 0) return null
            val item = clip.getItemAt(0) ?: return null
            val rawText = item.coerceToText(this)?.toString() ?: return null
            if (rawText.isEmpty()) return null
            val utf8Bytes = rawText.toByteArray(Charsets.UTF_8)
            if (utf8Bytes.size > 256 * 1024) return null
            val hash = sha256Hex(rawText)
            if (hash == suppressNextClipHash) {
                suppressNextClipHash = null
                return null
            }

            val isSensitive = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                clip.description?.extras?.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE, false) == true
            } else {
                clip.description?.extras?.getBoolean("android.content.extra.IS_SENSITIVE", false) == true
            }
            mapOf<String, Any?>(
                "text" to rawText,
                "isSensitive" to isSensitive,
                "force" to false,
                "fromQuickTile" to false,
            )
        }.getOrNull()
    }

    private fun inspectPrimaryClipboard() {
        val snap = readCurrentClipboardSnapshot() ?: return
        val text = snap["text"] as? String ?: return
        val isSensitive = snap["isSensitive"] as? Boolean ?: false
        AndroidNativeBridgeHost.notifyClipboardChanged(text, isSensitive)
    }

    private fun setPrimaryClipboardText(text: String, isSensitive: Boolean): Boolean {
        return runCatching {
            val mgr = clipboardManager ?: (getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager) ?: return false
            val clip = ClipData.newPlainText("LinkSend", text)
            if (isSensitive && Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                val extras = PersistableBundle().apply {
                    putBoolean(
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            ClipDescription.EXTRA_IS_SENSITIVE
                        } else {
                            "android.content.extra.IS_SENSITIVE"
                        },
                        true
                    )
                }
                clip.description.extras = extras
            }
            suppressNextClipHash = sha256Hex(text)
            mgr.setPrimaryClip(clip)
            true
        }.getOrDefault(false)
    }

    private fun requiredPhotoSyncPermission(): String {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Manifest.permission.READ_MEDIA_IMAGES
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }
    }

    private fun handleStartPhotoSync(result: MethodChannel.Result) {
        val perm = requiredPhotoSyncPermission()
        if (checkSelfPermission(perm) == PackageManager.PERMISSION_GRANTED) {
            startAutoPhotoObserver()
            result.success(true)
        } else {
            pendingPhotoSyncPermResult?.success(false)
            pendingPhotoSyncPermResult = result
            requestPermissions(arrayOf(perm), REQUEST_CODE_PHOTO_SYNC_PERMS)
        }
    }

    private fun startAutoPhotoObserver() {
        if (autoPhotoSyncObserver == null) {
            autoPhotoSyncObserver = AutoPhotoSyncObserver(
                context = applicationContext,
                onNewPhoto = { path -> AndroidNativeBridgeHost.notifyAutoPhotoCaptured(path) },
                onAutoStopped = { AndroidNativeBridgeHost.notifyAutoPhotoStopped() },
            )
        }
        autoPhotoSyncObserver?.start()
    }

    private fun syncDirectShareShortcuts(peers: List<Map<String, Any?>>) {
        runCatching {
            val existingIds = ShortcutManagerCompat.getDynamicShortcuts(this)
                .map { it.id }
                .filter { it.startsWith("peer_") }
            if (existingIds.isNotEmpty()) {
                ShortcutManagerCompat.removeDynamicShortcuts(this, existingIds)
            }

            val aliasPairs = mutableListOf<Pair<String, String>>()
            val topPeers = peers.take(4)
            for ((index, peer) in topPeers.withIndex()) {
                val fp = (peer["fingerprint"] as? String)?.trim().orEmpty()
                val alias = (peer["alias"] as? String)?.trim().orEmpty()
                if (fp.isEmpty() || alias.isEmpty()) continue
                aliasPairs.add(fp to alias)

                val shortcutId = "peer_$fp"
                val launchIntent = Intent(this, MainActivity::class.java).apply {
                    action = Intent.ACTION_VIEW
                    putExtra("target_fingerprint", fp)
                }
                val person = Person.Builder()
                    .setName(alias)
                    .setKey(fp)
                    .build()
                val shortcut = ShortcutInfoCompat.Builder(this, shortcutId)
                    .setShortLabel(alias)
                    .setLongLabel(alias)
                    .setLongLived(true)
                    .setRank(index)
                    .setIcon(IconCompat.createWithResource(this, R.mipmap.ic_launcher))
                    .setCategories(setOf("org.localsend.linksend.category.DIRECT_SHARE"))
                    .setPerson(person)
                    .setIntent(launchIntent)
                    .build()
                ShortcutManagerCompat.pushDynamicShortcut(this, shortcut)
            }
            AndroidNativeBridgeHost.savePeerAliases(this, aliasPairs)
        }
    }

    private fun handleRemoteMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getCapabilities" -> {
                val capDisplay = RemoteCaptureService.instance?.getDisplayInfoMap() ?: mapOf(
                    "index" to 0,
                    "name" to "安卓屏幕",
                    "left" to 0,
                    "top" to 0,
                    "width" to resources.displayMetrics.widthPixels,
                    "height" to resources.displayMetrics.heightPixels,
                    "scaleFactor" to 1.0,
                    "isPrimary" to true
                )
                result.success(
                    mapOf(
                        "platform" to "android",
                        "screenCaptureSupported" to true,
                        "screenCaptureGranted" to RemoteCaptureService.isReady,
                        "inputControlSupported" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N),
                        "inputControlGranted" to RemoteInputAccessibilityService.isEnabled,
                        "cameraSupported" to true,
                        "cameraGranted" to remoteMediaHelper.hasCameraPermission(),
                        "audioSupported" to true,
                        "audioGranted" to remoteMediaHelper.hasAudioPermission(),
                        "macAddresses" to remoteMediaHelper.queryMacAddresses(),
                        "displays" to listOf(capDisplay)
                    )
                )
            }
            "getDisplays" -> {
                val capDisplay = RemoteCaptureService.instance?.getDisplayInfoMap() ?: mapOf(
                    "index" to 0,
                    "name" to "安卓屏幕",
                    "left" to 0,
                    "top" to 0,
                    "width" to resources.displayMetrics.widthPixels,
                    "height" to resources.displayMetrics.heightPixels,
                    "scaleFactor" to 1.0,
                    "isPrimary" to true
                )
                result.success(listOf(capDisplay))
            }
            "requestScreenCapturePermission" -> {
                if (RemoteCaptureService.isReady) {
                    result.success(true)
                    return
                }
                pendingProjectionResult = result
                val mgr = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
                val captureIntent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                    mgr.createScreenCaptureIntent(
                        android.media.projection.MediaProjectionConfig.createConfigForDefaultDisplay()
                    )
                } else {
                    mgr.createScreenCaptureIntent()
                }
                startActivityForResult(captureIntent, REQUEST_CODE_MEDIA_PROJECTION)
            }
            "stopScreenCaptureService" -> {
                RemoteCaptureService.stopService(this)
                result.success(null)
            }
            "openAccessibilitySettings" -> {
                val intent = Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                startActivity(intent)
                result.success(null)
            }
            "requestMediaPermissions" -> {
                val wantCam = call.argument<Boolean>("camera") ?: true
                val wantAudio = call.argument<Boolean>("audio") ?: true
                val needed = mutableListOf<String>()
                if (wantCam && !remoteMediaHelper.hasCameraPermission()) needed.add(Manifest.permission.CAMERA)
                if (wantAudio && !remoteMediaHelper.hasAudioPermission()) needed.add(Manifest.permission.RECORD_AUDIO)
                if (needed.isEmpty()) {
                    result.success(true)
                } else {
                    pendingMediaPermResult = result
                    requestPermissions(needed.toTypedArray(), REQUEST_CODE_MEDIA_PERMS)
                }
            }
            "captureScreen" -> {
                val maxWidth = call.argument<Int>("maxWidth") ?: 1080
                val quality = call.argument<Int>("quality") ?: 65
                val forceKeyframe = call.argument<Boolean>("forceKeyframe") ?: false
                thread(isDaemon = true) {
                    val frame = RemoteCaptureService.instance?.captureJpegFrame(maxWidth, quality, forceKeyframe)
                    runOnUiThread { result.success(frame) }
                }
            }
            "injectMouse" -> {
                val action = call.argument<String>("action") ?: "move"
                val x = call.argument<Double>("normX") ?: 0.5
                val y = call.argument<Double>("normY") ?: 0.5
                val button = call.argument<String>("button") ?: "left"
                val deltaY = call.argument<Double>("deltaY") ?: 0.0
                val svc = RemoteInputAccessibilityService.instance
                if (svc != null) {
                    when (action) {
                        "click", "down" -> {
                            val dur = if (button == "right") 550L else 55L
                            svc.dispatchNormalizedTap(x, y, dur)
                        }
                        "scroll" -> {
                            val dyNorm = if (deltaY > 0) -0.22 else 0.22
                            svc.dispatchNormalizedSwipe(x, y, x, (y + dyNorm).coerceIn(0.05, 0.95), 200L)
                        }
                    }
                }
                result.success(null)
            }
            "injectGesture" -> {
                val gesture = call.argument<String>("gesture") ?: "tap"
                val x1 = call.argument<Double>("normX1") ?: 0.5
                val y1 = call.argument<Double>("normY1") ?: 0.5
                val x2 = call.argument<Double>("normX2") ?: x1
                val y2 = call.argument<Double>("normY2") ?: y1
                val durationMs = (call.argument<Int>("durationMs") ?: 220).toLong()
                val svc = RemoteInputAccessibilityService.instance
                if (svc != null) {
                    when (gesture) {
                        "tap" -> svc.dispatchNormalizedTap(x1, y1, 55L)
                        "longPress" -> svc.dispatchNormalizedTap(x1, y1, 600L)
                        else -> svc.dispatchNormalizedSwipe(x1, y1, x2, y2, durationMs)
                    }
                }
                result.success(null)
            }
            "performSystemAction" -> {
                val action = call.argument<String>("action") ?: ""
                RemoteInputAccessibilityService.instance?.performNavAction(action)
                result.success(null)
            }
            "captureCameraFrame" -> {
                val front = call.argument<Boolean>("frontCamera") ?: false
                thread(isDaemon = true) {
                    val jpg = remoteMediaHelper.captureSingleCameraJpeg(front)
                    runOnUiThread { result.success(jpg) }
                }
            }
            "startAudioStream" -> result.success(remoteMediaHelper.startAudio())
            "readAudioChunk" -> result.success(remoteMediaHelper.pollCapturedAudio())
            "playAudioChunk" -> {
                val pcm = call.argument<ByteArray>("pcmBytes")
                if (pcm != null) remoteMediaHelper.playPcm(pcm)
                result.success(null)
            }
            "stopAudioStream" -> {
                remoteMediaHelper.stopAudio()
                result.success(null)
            }
            else -> result.success(null)
        }
    }

    /// Android 17+ gates local network access behind a runtime permission; older versions grant it implicitly.
    private fun hasLocalNetworkPermission(): Boolean {
        if (Build.VERSION.SDK_INT < API_LEVEL_ANDROID_17) {
            return true
        }
        return checkSelfPermission(PERMISSION_ACCESS_LOCAL_NETWORK) == PackageManager.PERMISSION_GRANTED
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQUEST_CODE_LOCAL_NETWORK) {
            pendingPermissionResult?.success(grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED)
            pendingPermissionResult = null
        } else if (requestCode == REQUEST_CODE_MEDIA_PERMS) {
            pendingMediaPermResult?.success(grantResults.isNotEmpty() && grantResults.all { it == PackageManager.PERMISSION_GRANTED })
            pendingMediaPermResult = null
        } else if (requestCode == REQUEST_CODE_PHOTO_SYNC_PERMS) {
            val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
            if (granted) {
                startAutoPhotoObserver()
            }
            pendingPhotoSyncPermResult?.success(granted)
            pendingPhotoSyncPermResult = null
        }
    }

    /// Absolute path of the shared "Download" directory (usually /storage/emulated/0/Download).
    @Suppress("DEPRECATION")
    private fun getDownloadsDirectory(): String {
        return Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS).absolutePath
    }

    private fun isAnimationsEnabled() : Boolean {
        return Settings.Global.getFloat(this.getContentResolver(),
            Settings.Global.ANIMATOR_DURATION_SCALE, 1.0f) != 0.0f;
    }

    private fun handleScanFile(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path")
        if (path.isNullOrBlank() || !File(path).isAbsolute) {
            result.error("INVALID_ARGUMENT", "Expected an absolute filesystem path", null)
            return
        }

        try {
            MediaScannerConnection.scanFile(applicationContext, arrayOf(path), null) { _, uri ->
                result.success(uri != null)
            }
        } catch (e: Exception) {
            result.error("SCAN_FAILED", e.message ?: "Failed to scan file", null)
        }
    }

    private fun handleGetFileDescriptor(call: MethodCall, result: MethodChannel.Result) {
        val uriString = call.argument<String>("uri")
        if (uriString == null) {
            result.error("INVALID_ARGUMENT", "Missing content URI", null)
            return
        }

        val uri = Uri.parse(uriString)
        if (uri.scheme != ContentResolver.SCHEME_CONTENT) {
            result.error("INVALID_ARGUMENT", "Expected a content:// URI", null)
            return
        }

        try {
            val parcelFileDescriptor = contentResolver.openFileDescriptor(uri, "r")
            if (parcelFileDescriptor == null) {
                result.error("OPEN_FAILED", "The content provider did not return a file descriptor", null)
                return
            }

            // Ownership of the detached descriptor is transferred to the caller. It must be
            // closed by Rust (or whichever native consumer receives it) after use.
            parcelFileDescriptor.use {
                result.success(it.detachFd())
            }
        } catch (e: SecurityException) {
            result.error("PERMISSION_DENIED", e.message ?: "Permission denied for content URI", null)
        } catch (e: Exception) {
            result.error("OPEN_FAILED", e.message ?: "Failed to open content URI", null)
        }
    }

    /// Creates a new file inside a SAF directory and opens it for writing.
    ///
    /// Returns the URI of the created document (Android may rename the file on
    /// collisions) and an owned writable file descriptor. The descriptor must be
    /// closed by the native consumer it is passed to.
    private fun handleCreateFile(call: MethodCall, result: MethodChannel.Result) {
        val parentUriString = call.argument<String>("parentUri")
        val fileName = call.argument<String>("fileName")
        if (parentUriString == null || fileName == null) {
            result.error("INVALID_ARGUMENT", "Missing parentUri or fileName", null)
            return
        }

        try {
            val parentUri = Uri.parse(parentUriString)

            // A pure tree URI (content://…/tree/X) must be converted to its
            // document form before it can be used as a parent document.
            val segments = parentUri.pathSegments
            val parentDocumentUri = if (segments.size == 2 && segments[0] == "tree") {
                DocumentsContract.buildDocumentUriUsingTree(
                    parentUri,
                    DocumentsContract.getTreeDocumentId(parentUri)
                )
            } else {
                parentUri
            }

            // Providers append an extension when the MIME type does not match the one Android maps the
            // file's extension to (e.g. "test.conf" as text/plain becomes "test.conf.txt"), so derive it
            // from the same map. application/octet-stream keeps the name as-is for unknown extensions.
            val extension = fileName.substringAfterLast('.', "").lowercase(Locale.ROOT)
            val mimeType = MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension)
                ?: "application/octet-stream"

            val documentUri =
                DocumentsContract.createDocument(contentResolver, parentDocumentUri, mimeType, fileName)
            if (documentUri == null) {
                result.error("CREATE_FAILED", "Could not create $fileName in $parentUriString", null)
                return
            }

            // "wt" is write + truncate: the document is new, unless the provider
            // handed out an existing one instead of creating a second document.
            val parcelFileDescriptor = contentResolver.openFileDescriptor(documentUri, "wt")
            if (parcelFileDescriptor == null) {
                result.error("OPEN_FAILED", "The content provider did not return a file descriptor", null)
                return
            }

            parcelFileDescriptor.use {
                result.success(
                    mapOf(
                        "uri" to documentUri.toString(),
                        "fd" to it.detachFd(),
                    )
                )
            }
        } catch (e: SecurityException) {
            result.error("PERMISSION_DENIED", e.message ?: "Permission denied for content URI", null)
        } catch (e: Exception) {
            result.error("CREATE_FAILED", e.message ?: "Failed to create file", null)
        }
    }

    /// Opens an existing document created by [handleCreateFile] for writing,
    /// discarding its current content.
    ///
    /// Used to write a file again after a failed attempt, so that it keeps its
    /// name instead of being created a second time under a numbered one.
    ///
    /// Returns an owned writable file descriptor. It stays open after this call
    /// and must be closed by the native consumer it is passed to.
    private fun handleOpenFileForWriting(call: MethodCall, result: MethodChannel.Result) {
        val uriString = call.argument<String>("uri")
        if (uriString == null) {
            result.error("INVALID_ARGUMENT", "Missing content URI", null)
            return
        }

        val uri = Uri.parse(uriString)
        if (uri.scheme != ContentResolver.SCHEME_CONTENT) {
            result.error("INVALID_ARGUMENT", "Expected a content:// URI", null)
            return
        }

        try {
            // "wt" is write + truncate. A document provider may ignore the
            // truncation, so the writer additionally shortens the file itself.
            val parcelFileDescriptor = contentResolver.openFileDescriptor(uri, "wt")
            if (parcelFileDescriptor == null) {
                result.error("OPEN_FAILED", "The content provider did not return a file descriptor", null)
                return
            }

            parcelFileDescriptor.use {
                result.success(it.detachFd())
            }
        } catch (e: SecurityException) {
            result.error("PERMISSION_DENIED", e.message ?: "Permission denied for content URI", null)
        } catch (e: Exception) {
            result.error("OPEN_FAILED", e.message ?: "Failed to open content URI", null)
        }
    }

    private fun openDirectoryPicker(onlyPath: Boolean) {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        startActivityForResult(
            intent,
            if (onlyPath) REQUEST_CODE_PICK_DIRECTORY_PATH else REQUEST_CODE_PICK_DIRECTORY
        )
    }

    private fun openFilePicker() {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            putExtra("multi-pick", true)
            type = "*/*"
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        }
        startActivityForResult(intent, REQUEST_CODE_PICK_FILE)
    }

    @SuppressLint("WrongConstant")
    @Override
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQUEST_CODE_MEDIA_PROJECTION) {
            if (resultCode == Activity.RESULT_OK && data != null) {
                RemoteCaptureService.startWithProjection(this, resultCode, data)
                pendingProjectionResult?.success(true)
            } else {
                pendingProjectionResult?.success(false)
            }
            pendingProjectionResult = null
            return
        }

        if (resultCode == Activity.RESULT_CANCELED) {
            pendingResult?.error("CANCELED", "Canceled", null)
            pendingResult = null
            return
        }

        if (resultCode != Activity.RESULT_OK || data == null) {
            pendingResult?.error("Error $resultCode", "Failed to access directory or file", null)
            pendingResult = null
            return
        }

        when (requestCode) {
            REQUEST_CODE_PICK_DIRECTORY -> {
                val uri: Uri? = data.data
                val takeFlags: Int =
                    data.flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                if (uri != null) {
                    contentResolver.takePersistableUriPermission(uri, takeFlags)

                    val files = mutableListOf<FileInfo>()
                    listFiles(uri, files)
                    val resultData = PickDirectoryResult(uri.toString(), files)
                    pendingResult?.success(resultData.toMap())
                    pendingResult = null
                } else {
                    pendingResult?.error("Error", "Failed to access directory", null)
                    pendingResult = null
                }
            }

            REQUEST_CODE_PICK_DIRECTORY_PATH -> {
                val uri: Uri? = data.data
                val takeFlags: Int =
                    data.flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                if (uri != null) {
                    contentResolver.takePersistableUriPermission(uri, takeFlags)
                    pendingResult?.success(uri.toString())
                    pendingResult = null
                } else {
                    pendingResult?.error("Error", "Failed to access directory", null)
                    pendingResult = null
                }
            }

            REQUEST_CODE_PICK_FILE -> {
                val uriList: List<Uri> = when {
                    data.clipData != null -> {
                        val clipData = data.clipData
                        val uris = mutableListOf<Uri>()
                        for (i in 0 until clipData!!.itemCount) {
                            uris.add(clipData.getItemAt(i).uri)
                        }
                        uris
                    }

                    data.data != null -> listOf(data.data!!)
                    else -> {
                        pendingResult?.error("Error", "Failed to access file", null)
                        return
                    }
                }

                val takeFlags: Int =
                    data.flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)

                val resultList = mutableListOf<FileInfo>()
                for (uri in uriList) {
                    contentResolver.takePersistableUriPermission(uri, takeFlags)
                    val documentFile = FastDocumentFile.fromDocumentUri(this, uri)
                    if (documentFile == null) {
                        pendingResult?.error("Error", "Failed to access file", null)
                        return
                    }
                    resultList.add(
                        FileInfo(
                            name = documentFile.name,
                            size = documentFile.size,
                            uri = uri.toString(),
                            lastModified = documentFile.lastModified?.toRfc3339(),
                        )
                    )
                }

                pendingResult?.success(resultList.map { it.toMap() })
                pendingResult = null
            }
        }
    }

    private fun listFiles(uri: Uri, files: MutableList<FileInfo>) {
        val pickedDir: FastDocumentFile = FastDocumentFile.fromTreeUri(this, uri)

        for (file in pickedDir.listFiles()) {
            if (file.isDirectory) {
                // Recursive call
                listFiles(file.uri, files)
            } else if (file.isFile) {
                files.add(
                    FileInfo(
                        name = file.name,
                        size = file.size,
                        uri = file.uri.toString(),
                        lastModified = file.lastModified?.toRfc3339(),
                    ),
                )
            }
        }
    }

    @SuppressLint("WrongConstant")
    private fun handleCreateDirectory(call: MethodCall, result: MethodChannel.Result) {
        val documentUri = Uri.parse(call.argument<String>("documentUri")!!)
        val directoryName = call.argument<String>("directoryName")!!

        if (folderExists(documentUri, directoryName)) {
            result.success(null)
            return
        }

        DocumentsContract.createDocument(
            context.contentResolver, documentUri, DocumentsContract.Document.MIME_TYPE_DIR,
            directoryName
        )

        result.success(null)
    }

    private fun folderExists(documentUri: Uri, folderName: String): Boolean {
        var cursor: Cursor? = null
        try {
            val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(documentUri, DocumentsContract.getDocumentId(documentUri))
            cursor = contentResolver.query(
                childrenUri,
                arrayOf(
                    DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                    DocumentsContract.Document.COLUMN_MIME_TYPE
                ),
                null,
                null,
                null,
            )

            if (cursor != null) {
                while (cursor.moveToNext()) {
                    val displayName = cursor.getString(0)
                    val mimeType = cursor.getString(1)

                    if (folderName == displayName && DocumentsContract.Document.MIME_TYPE_DIR == mimeType) {
                        return true
                    }
                }
            }
        } finally {
            cursor?.close()
        }
        return false
    }

    private fun openGallery() {
        val intent = Intent()
        intent.action = Intent.ACTION_VIEW
        intent.type = "image/*"
        startActivity(intent)
    }
}

data class PickDirectoryResult(
    val directoryUri: String,
    val files: List<FileInfo>,
) {
    fun toMap(): Map<String, Any> {
        return mapOf(
            "directoryUri" to directoryUri,
            "files" to files.map { it.toMap() }
        )
    }
}

data class FileInfo(
    val name: String,
    val size: Long,
    val uri: String,
    val lastModified: String?
) {
    fun toMap(): Map<String, Any?> {
        return mapOf(
            "name" to name,
            "size" to size,
            "uri" to uri,
            "lastModified" to lastModified
        )
    }
}

/// Formats milliseconds since epoch as an RFC 3339 string in UTC.
private fun Long.toRfc3339(): String {
    val format = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US)
    format.timeZone = TimeZone.getTimeZone("UTC")
    return format.format(Date(this))
}
