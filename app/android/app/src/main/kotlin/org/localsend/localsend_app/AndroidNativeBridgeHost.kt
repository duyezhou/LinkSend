package org.localsend.localsend_app

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.Ringtone
import android.media.RingtoneManager
import android.media.ToneGenerator
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.Settings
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
    private var pendingClipboardSync: Map<String, Any?>? = null

    @Volatile
    private var channel: MethodChannel? = null

    @Volatile
    private var dartReady: Boolean = false

    @Volatile
    private var activeAlertRingtone: Ringtone? = null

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

    fun notifyRecentDownloadsChanged() {
        val activeChannel = channel ?: return
        mainHandler.post {
            try {
                activeChannel.invokeMethod("onRecentDownloadsChanged", null)
            } catch (_: Throwable) {}
        }
    }

    fun notifyClipboardChanged(
        text: String,
        isSensitive: Boolean,
        force: Boolean = false,
        fromQuickTile: Boolean = false,
    ) {
        val payload = mapOf<String, Any?>(
            "text" to text,
            "isSensitive" to isSensitive,
            "force" to force,
            "fromQuickTile" to fromQuickTile,
        )
        val activeChannel = channel
        if (activeChannel != null && dartReady) {
            mainHandler.post {
                try {
                    activeChannel.invokeMethod(
                        "onClipboardChanged",
                        payload,
                        object : MethodChannel.Result {
                            override fun success(result: Any?) {}
                            override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                                pendingClipboardSync = payload
                            }
                            override fun notImplemented() {
                                dartReady = false
                                pendingClipboardSync = payload
                            }
                        }
                    )
                } catch (_: Throwable) {
                    pendingClipboardSync = payload
                }
            }
        } else {
            pendingClipboardSync = payload
        }
    }

    fun dispatchSilentClipboardSync(context: Context, text: String, isSensitive: Boolean) {
        notifyClipboardChanged(
            text = text,
            isSensitive = isSensitive,
            force = true,
            fromQuickTile = true,
        )
        if (channel == null) {
            launchMainActivityIfCold(context)
        }
    }

    fun consumePendingClipboardSync(): Map<String, Any?>? {
        dartReady = true
        val payload = pendingClipboardSync
        pendingClipboardSync = null
        return payload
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

    fun triggerMessageAlert(context: Context, playSound: Boolean, vibrate: Boolean) {
        val appCtx = context.applicationContext
        if (playSound) {
            runCatching {
                val audioManager = appCtx.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
                val ringerMode = audioManager?.ringerMode ?: AudioManager.RINGER_MODE_NORMAL
                if (ringerMode == AudioManager.RINGER_MODE_NORMAL) {
                    val uri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
                        ?: Settings.System.DEFAULT_NOTIFICATION_URI
                    val ringtone = RingtoneManager.getRingtone(appCtx, uri)
                    if (ringtone != null) {
                        runCatching { activeAlertRingtone?.stop() }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
                            ringtone.audioAttributes = AudioAttributes.Builder()
                                .setUsage(AudioAttributes.USAGE_NOTIFICATION_COMMUNICATION_INSTANT)
                                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                                .build()
                        }
                        activeAlertRingtone = ringtone
                        ringtone.play()
                    } else {
                        val tg = ToneGenerator(AudioManager.STREAM_NOTIFICATION, 85)
                        tg.startTone(ToneGenerator.TONE_PROP_BEEP2, 220)
                        mainHandler.postDelayed({ runCatching { tg.release() } }, 350L)
                    }
                }
            }
        }
        if (vibrate) {
            runCatching {
                val vibrator: Vibrator? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    val vm = appCtx.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager
                    vm?.defaultVibrator
                } else {
                    @Suppress("DEPRECATION")
                    appCtx.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
                }
                if (vibrator != null && vibrator.hasVibrator()) {
                    val timings = longArrayOf(0L, 140L, 90L, 140L)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        val effect = VibrationEffect.createWaveform(
                            timings,
                            intArrayOf(0, VibrationEffect.DEFAULT_AMPLITUDE, 0, VibrationEffect.DEFAULT_AMPLITUDE),
                            -1
                        )
                        val attrs = VibrationAttributes.Builder()
                            .setUsage(VibrationAttributes.USAGE_NOTIFICATION)
                            .build()
                        vibrator.vibrate(effect, attrs)
                    } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        val effect = VibrationEffect.createWaveform(
                            timings,
                            intArrayOf(0, VibrationEffect.DEFAULT_AMPLITUDE, 0, VibrationEffect.DEFAULT_AMPLITUDE),
                            -1
                        )
                        val audioAttrs = AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_NOTIFICATION_COMMUNICATION_INSTANT)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                            .build()
                        @Suppress("DEPRECATION")
                        vibrator.vibrate(effect, audioAttrs)
                    } else {
                        @Suppress("DEPRECATION")
                        vibrator.vibrate(timings, -1)
                    }
                }
            }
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
