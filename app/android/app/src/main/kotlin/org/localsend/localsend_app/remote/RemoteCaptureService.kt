package org.localsend.localsend_app.remote

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.util.DisplayMetrics
import android.view.WindowManager
import org.localsend.localsend_app.MainActivity
import java.io.ByteArrayOutputStream
import kotlin.math.max

class RemoteCaptureService : Service() {
    companion object {
        private const val CHANNEL_ID = "unidesk_remote_capture"
        private const val NOTIFY_ID = 21118

        @Volatile
        var instance: RemoteCaptureService? = null
            private set

        val isReady: Boolean
            get() = instance?.mediaProjection != null

        fun startWithProjection(context: Context, resultCode: Int, data: Intent) {
            val intent = Intent(context, RemoteCaptureService::class.java).apply {
                putExtra("resultCode", resultCode)
                putExtra("data", data)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stopService(context: Context) {
            context.stopService(Intent(context, RemoteCaptureService::class.java))
        }
    }

    private var mediaProjection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var imageReader: ImageReader? = null
    private var bgThread: HandlerThread? = null
    private var bgHandler: Handler? = null

    private var captureWidth: Int = 720
    private var captureHeight: Int = 1280
    private var screenDensity: Int = 320

    @Volatile
    private var latestBitmap: Bitmap? = null
    private var lastFrameHash: Long = 0L
    private val bitmapLock = Any()

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        bgThread = HandlerThread("UniDeskScreenCapture").apply { start() }
        bgHandler = Handler(bgThread!!.looper)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val notification = buildNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIFY_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
        } else {
            startForeground(NOTIFY_ID, notification)
        }

        val resultCode = intent?.getIntExtra("resultCode", Activity.RESULT_CANCELED) ?: Activity.RESULT_CANCELED
        @Suppress("DEPRECATION")
        val data: Intent? = intent?.getParcelableExtra("data")
        if (resultCode == Activity.RESULT_OK && data != null) {
            setupProjection(resultCode, data)
        }
        return START_NOT_STICKY
    }

    private fun setupProjection(resultCode: Int, data: Intent) {
        teardownVirtualDisplay()
        mediaProjection?.stop()

        val mgr = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        val projection = mgr.getMediaProjection(resultCode, data) ?: return
        projection.registerCallback(object : MediaProjection.Callback() {
            override fun onStop() {
                teardownVirtualDisplay()
                mediaProjection = null
            }
        }, bgHandler)
        mediaProjection = projection
        recreateVirtualDisplay(1080)
    }

    private fun readDisplayMetrics(): Triple<Int, Int, Int> {
        val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val bounds = wm.currentWindowMetrics.bounds
            val density = resources.configuration.densityDpi
            Triple(max(1, bounds.width()), max(1, bounds.height()), density)
        } else {
            val dm = DisplayMetrics()
            @Suppress("DEPRECATION")
            wm.defaultDisplay.getRealMetrics(dm)
            Triple(max(1, dm.widthPixels), max(1, dm.heightPixels), dm.densityDpi)
        }
    }

    @Synchronized
    private fun recreateVirtualDisplay(maxDimension: Int) {
        val proj = mediaProjection ?: return
        val (rawW, rawH, density) = readDisplayMetrics()
        screenDensity = density
        val longest = max(rawW, rawH)
        val scale = if (longest > maxDimension) maxDimension.toFloat() / longest.toFloat() else 1.0f
        // Keep even dimensions for graphics buffers
        captureWidth = max(2, ((rawW * scale).toInt() / 2) * 2)
        captureHeight = max(2, ((rawH * scale).toInt() / 2) * 2)

        teardownVirtualDisplay()
        val reader = ImageReader.newInstance(captureWidth, captureHeight, PixelFormat.RGBA_8888, 2)
        reader.setOnImageAvailableListener({ r ->
            val img = try { r.acquireLatestImage() } catch (_: Exception) { null } ?: return@setOnImageAvailableListener
            try {
                val plane = img.planes[0]
                val buffer = plane.buffer
                val pixelStride = plane.pixelStride
                val rowStride = plane.rowStride
                val rowPadding = rowStride - pixelStride * captureWidth
                val paddedWidth = captureWidth + rowPadding / max(1, pixelStride)
                val fullBmp = Bitmap.createBitmap(paddedWidth, captureHeight, Bitmap.Config.ARGB_8888)
                buffer.rewind()
                fullBmp.copyPixelsFromBuffer(buffer)
                val cropped = if (paddedWidth != captureWidth) {
                    Bitmap.createBitmap(fullBmp, 0, 0, captureWidth, captureHeight).also { fullBmp.recycle() }
                } else {
                    fullBmp
                }
                synchronized(bitmapLock) {
                    latestBitmap?.recycle()
                    latestBitmap = cropped
                }
            } catch (_: Exception) {
            } finally {
                img.close()
            }
        }, bgHandler)

        imageReader = reader
        virtualDisplay = proj.createVirtualDisplay(
            "UniDeskRemoteDisplay",
            captureWidth,
            captureHeight,
            screenDensity,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
            reader.surface,
            null,
            bgHandler
        )
    }

    fun getDisplayInfoMap(): Map<String, Any> {
        val (w, h, _) = readDisplayMetrics()
        return mapOf(
            "index" to 0,
            "name" to "安卓屏幕",
            "left" to 0,
            "top" to 0,
            "width" to w,
            "height" to h,
            "scaleFactor" to 1.0,
            "isPrimary" to true
        )
    }

    fun captureJpegFrame(maxWidth: Int, quality: Int, forceKeyframe: Boolean): Map<String, Any?>? {
        val (physW, physH, _) = readDisplayMetrics()
        // If orientation flipped, recreate VirtualDisplay to match current aspect ratio
        if ((physW > physH) != (captureWidth > captureHeight)) {
            recreateVirtualDisplay(max(physW, physH).coerceAtMost(1280))
        }

        val snapshot: Bitmap = synchronized(bitmapLock) {
            val bmp = latestBitmap ?: return null
            if (bmp.isRecycled) return null
            bmp.copy(Bitmap.Config.ARGB_8888, false)
        }

        try {
            val scaled = if (snapshot.width > maxWidth && maxWidth >= 320) {
                val targetH = max(1, (snapshot.height.toLong() * maxWidth / snapshot.width).toInt())
                Bitmap.createScaledBitmap(snapshot, maxWidth, targetH, true)
            } else {
                snapshot
            }

            // Sampled pixel hash to skip unchanged frames
            var hash = -3750763034362895579L
            val stepX = max(1, scaled.width / 24)
            val stepY = max(1, scaled.height / 24)
            var y = 0
            while (y < scaled.height) {
                var x = 0
                while (x < scaled.width) {
                    hash = (hash xor scaled.getPixel(x, y).toLong()) * 1099511628211L
                    x += stepX
                }
                y += stepY
            }

            if (!forceKeyframe && hash == lastFrameHash) {
                val res = mapOf(
                    "unchanged" to true,
                    "width" to scaled.width,
                    "height" to scaled.height
                )
                if (scaled !== snapshot) scaled.recycle()
                return res
            }
            lastFrameHash = hash

            val out = ByteArrayOutputStream(32768)
            scaled.compress(Bitmap.CompressFormat.JPEG, quality.coerceIn(25, 92), out)
            val w = scaled.width
            val h = scaled.height
            if (scaled !== snapshot) scaled.recycle()

            return mapOf(
                "unchanged" to false,
                "width" to w,
                "height" to h,
                "jpegBytes" to out.toByteArray()
            )
        } finally {
            if (!snapshot.isRecycled) {
                snapshot.recycle()
            }
        }
    }

    private fun buildNotification(): Notification {
        val mgr = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val chan = NotificationChannel(CHANNEL_ID, "远程屏幕共享服务", NotificationManager.IMPORTANCE_LOW)
            mgr.createNotificationChannel(chan)
        }
        val tapIntent = MainActivity.createDefaultIntent(this)
        val pending = PendingIntent.getActivity(
            this,
            0,
            tapIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setSmallIcon(android.R.drawable.ic_menu_share)
            .setContentTitle("LinkSend · 远程屏幕共享就绪")
            .setContentText("已配对设备可查看当前屏幕，可在设置中随时关闭")
            .setContentIntent(pending)
            .setOngoing(true)
            .build()
    }

    private fun teardownVirtualDisplay() {
        virtualDisplay?.release()
        virtualDisplay = null
        imageReader?.close()
        imageReader = null
    }

    override fun onDestroy() {
        teardownVirtualDisplay()
        mediaProjection?.stop()
        mediaProjection = null
        synchronized(bitmapLock) {
            latestBitmap?.recycle()
            latestBitmap = null
        }
        bgThread?.quitSafely()
        bgThread = null
        instance = null
        super.onDestroy()
    }
}
