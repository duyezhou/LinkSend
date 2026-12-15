package org.localsend.localsend_app

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.widget.Toast
import androidx.core.app.NotificationCompat
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ConcurrentLinkedQueue

object AndroidNativeBridgeHost {
    const val CHANNEL_NAME = "org.localsend.linksend/android_native"
    const val PREFS_NAME = "linksend_native_bridge"
    const val KEY_PEER_ALIASES = "peer_aliases_prefix_"
    const val KEY_KEEP_ALIVE_ACTIVE = "keep_alive_active"
    private const val ALERT_CHANNEL_ID = "linksend_quick_send_alert"
    private const val ALERT_NOTIF_ID = 4102

    private val mainHandler = Handler(Looper.getMainLooper())
    private val pendingDirectShares = ConcurrentLinkedQueue<Map<String, Any?>>()
    private val pendingClipboardPayloads = ConcurrentLinkedQueue<Map<String, Any?>>()

    @Volatile
    private var channel: MethodChannel? = null

    @Volatile
    private var dartReady: Boolean = false

    fun attachChannel(methodChannel: MethodChannel) {
        channel = methodChannel
        dartReady = false
    }

    fun detachChannel(methodChannel: MethodChannel) {
        if (channel === methodChannel) {
            channel = null
            dartReady = false
        }
    }

    fun savePeerAliases(context: Context, peers: List<Pair<String, String>>) {
        val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val editor = prefs.edit()
        for ((fp, alias) in peers) {
            editor.putString(KEY_PEER_ALIASES + fp, alias)
        }
        editor.apply()
    }

    fun lookupPeerAlias(context: Context, fingerprint: String): String? {
        if (fingerprint.isEmpty()) return null
        val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        return prefs.getString(KEY_PEER_ALIASES + fingerprint, null)
    }

    fun dispatchDirectShare(context: Context, payload: Map<String, Any?>) {
        val activeChannel = channel
        if (activeChannel != null && dartReady) {
            mainHandler.post {
                try {
                    activeChannel.invokeMethod(
                        "onDirectShare",
                        payload,
                        object : MethodChannel.Result {
                            override fun success(result: Any?) {}
                            override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                                pendingDirectShares.add(payload)
                            }
                            override fun notImplemented() {
                                dartReady = false
                                pendingDirectShares.add(payload)
                            }
                        }
                    )
                } catch (_: Throwable) {
                    pendingDirectShares.add(payload)
                }
            }
        } else {
            pendingDirectShares.add(payload)
            if (activeChannel == null) {
                launchMainActivityIfCold(context)
            }
        }
    }

    fun consumePendingDirectShares(): List<Map<String, Any?>> {
        dartReady = true
        val list = mutableListOf<Map<String, Any?>>()
        while (true) {
            val item = pendingDirectShares.poll() ?: break
            list.add(item)
        }
        return list
    }

    fun dispatchClipboardQuickSend(context: Context, payload: Map<String, Any?>) {
        val activeChannel = channel
        if (activeChannel != null && dartReady) {
            mainHandler.post {
                try {
                    activeChannel.invokeMethod(
                        "onClipboardQuickSend",
                        payload,
                        object : MethodChannel.Result {
                            override fun success(result: Any?) {}
                            override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                                pendingClipboardPayloads.add(payload)
                            }
                            override fun notImplemented() {
                                dartReady = false
                                pendingClipboardPayloads.add(payload)
                            }
                        }
                    )
                } catch (_: Throwable) {
                    pendingClipboardPayloads.add(payload)
                }
            }
        } else {
            pendingClipboardPayloads.add(payload)
            if (activeChannel == null) {
                launchMainActivityIfCold(context)
            }
        }
    }

    fun consumePendingClipboardPayloads(): List<Map<String, Any?>> {
        dartReady = true
        val list = mutableListOf<Map<String, Any?>>()
        while (true) {
            val item = pendingClipboardPayloads.poll() ?: break
            list.add(item)
        }
        return list
    }

    fun notifySmartScan() {
        val activeChannel = channel ?: return
        mainHandler.post {
            try {
                activeChannel.invokeMethod("onKeepAliveSmartScan", null)
            } catch (_: Throwable) {}
        }
    }

    fun notifyAutoPhotoCaptured(filePath: String) {
        val activeChannel = channel ?: return
        mainHandler.post {
            try {
                activeChannel.invokeMethod("onAutoPhotoCaptured", mapOf("path" to filePath))
            } catch (_: Throwable) {}
        }
    }

    fun notifyAutoPhotoStopped() {
        val activeChannel = channel ?: return
        mainHandler.post {
            try {
                activeChannel.invokeMethod("onAutoPhotoStopped", null)
            } catch (_: Throwable) {}
        }
    }

    fun bringMainActivityToFront(context: Context) {
        launchMainActivityIfCold(context)
    }

    fun showQuickSendFeedback(context: Context, title: String, message: String, isError: Boolean) {
        val appCtx = context.applicationContext
        mainHandler.post {
            runCatching {
                Toast.makeText(appCtx, message, if (isError) Toast.LENGTH_LONG else Toast.LENGTH_SHORT).show()
            }
        }
        if (!isError) return
        runCatching {
            val nm = appCtx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && nm.getNotificationChannel(ALERT_CHANNEL_ID) == null) {
                nm.createNotificationChannel(
                    NotificationChannel(
                        ALERT_CHANNEL_ID,
                        "快速发送状态提醒",
                        NotificationManager.IMPORTANCE_DEFAULT
                    )
                )
            }
            val openIntent = MainActivity.createDefaultIntent(appCtx).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
            val openPending = PendingIntent.getActivity(
                appCtx,
                ALERT_NOTIF_ID,
                openIntent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
            val notif = NotificationCompat.Builder(appCtx, ALERT_CHANNEL_ID)
                .setSmallIcon(android.R.drawable.stat_notify_error)
                .setContentTitle(title)
                .setContentText(message)
                .setStyle(NotificationCompat.BigTextStyle().bigText(message))
                .setAutoCancel(true)
                .setContentIntent(openPending)
                .build()
            nm.notify(ALERT_NOTIF_ID, notif)
        }
    }

    private fun launchMainActivityIfCold(context: Context) {
        try {
            val intent = MainActivity.createDefaultIntent(context.applicationContext).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
            context.applicationContext.startActivity(intent)
        } catch (_: Throwable) {}
    }
}
