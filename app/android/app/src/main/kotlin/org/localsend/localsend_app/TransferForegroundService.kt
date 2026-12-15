package org.localsend.localsend_app

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import androidx.core.app.NotificationCompat

class TransferForegroundService : Service() {
    private var wifiLock: WifiManager.WifiLock? = null
    private val idleHandler = Handler(Looper.getMainLooper())
    private val idleTimeoutRunnable = Runnable {
        isRunning = false
        stopSelf()
    }

    companion object {
        const val CHANNEL_ID = "linksend_transfer_channel"
        const val NOTIF_ID = 4101
        const val ACTION_UPDATE = "org.localsend.linksend.TRANSFER_UPDATE"
        const val ACTION_STOP = "org.localsend.linksend.TRANSFER_STOP"
        const val EXTRA_TITLE = "title"
        const val EXTRA_PROGRESS = "progress" // 0..100, -1 indeterminate
        private const val IDLE_SAFETY_TIMEOUT_MS = 5 * 60 * 1000L

        @Volatile
        var isRunning: Boolean = false
            private set

        @Volatile
        private var activeInstance: TransferForegroundService? = null

        fun startOrUpdate(ctx: Context, title: String, progress: Int) {
            val intent = Intent(ctx, TransferForegroundService::class.java).apply {
                action = ACTION_UPDATE
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_PROGRESS, progress)
            }
            runCatching {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    ctx.startForegroundService(intent)
                } else {
                    ctx.startService(intent)
                }
            }
        }

        fun updateProgressIfRunning(ctx: Context, title: String, progress: Int) {
            if (!isRunning) return
            activeInstance?.bumpIdleWatchdog()
            runCatching {
                val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
                val notif = buildNotification(ctx, title, progress)
                nm.notify(NOTIF_ID, notif)
            }
        }

        fun stop(ctx: Context) {
            isRunning = false
            runCatching {
                ctx.stopService(Intent(ctx, TransferForegroundService::class.java))
            }
        }

        private fun buildNotification(ctx: Context, title: String, progress: Int) =
            NotificationCompat.Builder(ctx, CHANNEL_ID)
                .setSmallIcon(android.R.drawable.stat_sys_upload)
                .setContentTitle(title)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setProgress(100, progress.coerceIn(0, 100), progress < 0)
                .build()
    }

    override fun onCreate() {
        super.onCreate()
        ensureChannel()
        runCatching {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                WifiManager.WIFI_MODE_FULL_LOW_LATENCY
            } else {
                @Suppress("DEPRECATION")
                WifiManager.WIFI_MODE_FULL_HIGH_PERF
            }
            wifiLock = wm.createWifiLock(mode, "LinkSend:TransferWifiLock").apply {
                setReferenceCounted(false)
                acquire()
            }
        }
    }

    private fun bumpIdleWatchdog() {
        idleHandler.removeCallbacks(idleTimeoutRunnable)
        idleHandler.postDelayed(idleTimeoutRunnable, IDLE_SAFETY_TIMEOUT_MS)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            idleHandler.removeCallbacks(idleTimeoutRunnable)
            isRunning = false
            stopSelf()
            return START_NOT_STICKY
        }
        val title = intent?.getStringExtra(EXTRA_TITLE) ?: "LinkSend 正在高速传输"
        val progress = intent?.getIntExtra(EXTRA_PROGRESS, -1) ?: -1
        val notif = buildNotification(this, title, progress)

        val started = runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIF_ID, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            } else {
                startForeground(NOTIF_ID, notif)
            }
        }.isSuccess
        if (!started) {
            idleHandler.removeCallbacks(idleTimeoutRunnable)
            isRunning = false
            stopSelf()
            return START_NOT_STICKY
        }
        activeInstance = this
        isRunning = true
        bumpIdleWatchdog()
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        idleHandler.removeCallbacks(idleTimeoutRunnable)
        isRunning = false
        runCatching { wifiLock?.takeIf { it.isHeld }?.release() }
        wifiLock = null
        stopSelf()
    }

    override fun onDestroy() {
        idleHandler.removeCallbacks(idleTimeoutRunnable)
        if (activeInstance === this) {
            activeInstance = null
        }
        isRunning = false
        runCatching { wifiLock?.takeIf { it.isHeld }?.release() }
        wifiLock = null
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(NotificationManager::class.java)
            if (nm != null && nm.getNotificationChannel(CHANNEL_ID) == null) {
                nm.createNotificationChannel(
                    NotificationChannel(
                        CHANNEL_ID,
                        "文件传输保活",
                        NotificationManager.IMPORTANCE_LOW
                    )
                )
            }
        }
    }
}
