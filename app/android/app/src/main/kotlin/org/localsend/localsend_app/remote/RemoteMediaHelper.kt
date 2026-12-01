package org.localsend.localsend_app.remote

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.ImageFormat
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.ImageReader
import android.media.MediaRecorder
import android.os.Handler
import android.os.HandlerThread
import java.net.NetworkInterface
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

class RemoteMediaHelper(private val context: Context) {
    private var audioRecording = false
    private var audioRecord: AudioRecord? = null
    private var audioTrack: AudioTrack? = null
    private val capturedAudioQueue = ConcurrentLinkedQueue<ByteArray>()

    fun hasCameraPermission(): Boolean {
        return context.checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
    }

    fun hasAudioPermission(): Boolean {
        return context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
    }

    fun queryMacAddresses(): List<String> {
        val result = mutableListOf<String>()
        try {
            val interfaces = NetworkInterface.getNetworkInterfaces() ?: return result
            for (nif in interfaces) {
                if (nif.isLoopback || !nif.isUp) continue
                val hw = nif.hardwareAddress ?: continue
                if (hw.size == 6) {
                    val mac = hw.joinToString(":") { String.format("%02X", it) }
                    if (mac != "02:00:00:00:00:00" && mac != "00:00:00:00:00:00" && !result.contains(mac)) {
                        result.add(mac)
                    }
                }
            }
        } catch (_: Exception) {
        }
        return result
    }

    @SuppressLint("MissingPermission")
    fun captureSingleCameraJpeg(frontCamera: Boolean): ByteArray? {
        if (!hasCameraPermission()) return null
        val manager = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
        val targetFacing = if (frontCamera) CameraCharacteristics.LENS_FACING_FRONT else CameraCharacteristics.LENS_FACING_BACK
        val camId = try {
            manager.cameraIdList.firstOrNull { id ->
                manager.getCameraCharacteristics(id).get(CameraCharacteristics.LENS_FACING) == targetFacing
            } ?: manager.cameraIdList.firstOrNull()
        } catch (_: Exception) {
            null
        } ?: return null

        val camThread = HandlerThread("UniDeskCamSnap").apply { start() }
        val handler = Handler(camThread.looper)
        val reader = ImageReader.newInstance(640, 480, ImageFormat.JPEG, 2)
        var jpegResult: ByteArray? = null
        val latch = CountDownLatch(1)
        var openedCamera: CameraDevice? = null

        reader.setOnImageAvailableListener({ r ->
            val img = try { r.acquireLatestImage() } catch (_: Exception) { null }
            if (img != null) {
                try {
                    val buf = img.planes[0].buffer
                    val bytes = ByteArray(buf.remaining())
                    buf.get(bytes)
                    jpegResult = bytes
                } finally {
                    img.close()
                    latch.countDown()
                }
            }
        }, handler)

        try {
            manager.openCamera(camId, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    openedCamera = camera
                    try {
                        @Suppress("DEPRECATION")
                        camera.createCaptureSession(
                            listOf(reader.surface),
                            object : CameraCaptureSession.StateCallback() {
                                override fun onConfigured(session: CameraCaptureSession) {
                                    try {
                                        val req = camera.createCaptureRequest(CameraDevice.TEMPLATE_STILL_CAPTURE).apply {
                                            addTarget(reader.surface)
                                        }
                                        session.capture(req.build(), null, handler)
                                    } catch (_: Exception) {
                                        latch.countDown()
                                    }
                                }

                                override fun onConfigureFailed(session: CameraCaptureSession) {
                                    latch.countDown()
                                }
                            },
                            handler
                        )
                    } catch (_: Exception) {
                        latch.countDown()
                    }
                }

                override fun onDisconnected(camera: CameraDevice) {
                    camera.close()
                    latch.countDown()
                }

                override fun onError(camera: CameraDevice, error: Int) {
                    camera.close()
                    latch.countDown()
                }
            }, handler)

            latch.await(1500, TimeUnit.MILLISECONDS)
        } catch (_: Exception) {
        } finally {
            try { openedCamera?.close() } catch (_: Exception) {}
            try { reader.close() } catch (_: Exception) {}
            camThread.quitSafely()
        }
        return jpegResult
    }

    @SuppressLint("MissingPermission")
    @Synchronized
    fun startAudio(): Boolean {
        if (audioRecording) return true
        val sampleRate = 16000
        val outMinBuf = AudioTrack.getMinBufferSize(
            sampleRate,
            AudioFormat.CHANNEL_OUT_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        ).coerceAtLeast(3200)

        try {
            val track = AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build()
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setSampleRate(sampleRate)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                        .build()
                )
                .setBufferSizeInBytes(outMinBuf)
                .setTransferMode(AudioTrack.MODE_STREAM)
                .build()
            track.play()
            audioTrack = track
        } catch (_: Exception) {
        }

        if (!hasAudioPermission()) {
            return audioTrack != null
        }

        val inMinBuf = AudioRecord.getMinBufferSize(
            sampleRate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        ).coerceAtLeast(3200)

        return try {
            val rec = AudioRecord(
                MediaRecorder.AudioSource.VOICE_COMMUNICATION,
                sampleRate,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                inMinBuf
            )
            if (rec.state != AudioRecord.STATE_INITIALIZED) {
                rec.release()
                return audioTrack != null
            }
            audioRecord = rec
            audioRecording = true
            rec.startRecording()
            thread(name = "UniDeskMicReader", isDaemon = true) {
                val buf = ByteArray(1280)
                while (audioRecording) {
                    val read = try { rec.read(buf, 0, buf.size) } catch (_: Exception) { -1 }
                    if (read > 0) {
                        if (capturedAudioQueue.size < 25) {
                            capturedAudioQueue.offer(buf.copyOf(read))
                        }
                    } else {
                        Thread.sleep(15)
                    }
                }
            }
            true
        } catch (_: Exception) {
            audioTrack != null
        }
    }

    fun pollCapturedAudio(): ByteArray? = capturedAudioQueue.poll()

    fun playPcm(bytes: ByteArray) {
        val track = audioTrack ?: return
        try {
            track.write(bytes, 0, bytes.size)
        } catch (_: Exception) {
        }
    }

    @Synchronized
    fun stopAudio() {
        audioRecording = false
        capturedAudioQueue.clear()
        try {
            audioRecord?.stop()
            audioRecord?.release()
        } catch (_: Exception) {
        }
        audioRecord = null
        try {
            audioTrack?.stop()
            audioTrack?.release()
        } catch (_: Exception) {
        }
        audioTrack = null
    }
}
