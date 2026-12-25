package com.example.voidchat

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Build
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Low-latency streaming 24 kHz mono PCM16 LE player for Open Skydive /
 * Gemini Live `voice_out` (`kind = 3`) binary chunks, with:
 * - Hardware AEC routing (`USAGE_VOICE_COMMUNICATION` + `MODE_IN_COMMUNICATION`
 *   + speakerphone) during active live voice sessions
 * - Instant barge-in `flush()` (<20ms pause/flush/play)
 */
class VoidSkydiveAudioPlayer {
    companion object {
        private const val SAMPLE_RATE = 24_000
    }

    private val queue = LinkedBlockingQueue<ByteArray>(256)
    private val running = AtomicBoolean(false)
    private var appContext: Context? = null
    private var track: AudioTrack? = null
    private var worker: Thread? = null
    private var voiceModeActive = false
    private var previousAudioMode: Int = AudioManager.MODE_NORMAL
    private var previousSpeakerphone: Boolean = false

    @Synchronized
    fun attachContext(context: Context) {
        appContext = context.applicationContext
    }

    @Synchronized
    fun setVoiceSessionActive(active: Boolean) {
        if (voiceModeActive == active) return
        val mgr = appContext?.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
        try {
            if (active) {
                previousAudioMode = mgr.mode
                @Suppress("DEPRECATION")
                previousSpeakerphone = mgr.isSpeakerphoneOn
                mgr.mode = AudioManager.MODE_IN_COMMUNICATION
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    val speaker = mgr.availableCommunicationDevices
                        .firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
                    if (speaker != null) {
                        mgr.setCommunicationDevice(speaker)
                    } else {
                        @Suppress("DEPRECATION")
                        mgr.isSpeakerphoneOn = true
                    }
                } else {
                    @Suppress("DEPRECATION")
                    mgr.isSpeakerphoneOn = true
                }
                voiceModeActive = true
            } else {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    mgr.clearCommunicationDevice()
                }
                @Suppress("DEPRECATION")
                mgr.isSpeakerphoneOn = previousSpeakerphone
                mgr.mode = previousAudioMode
                voiceModeActive = false
            }
        } catch (_: Exception) {
        }
    }

    @Synchronized
    fun enqueuePcm16(pcmBytes: ByteArray) {
        if (pcmBytes.isEmpty()) return
        ensureStarted()
        if (!queue.offer(pcmBytes)) {
            queue.poll()
            queue.offer(pcmBytes)
        }
    }

    @Synchronized
    fun flush() {
        queue.clear()
        try {
            track?.pause()
            track?.flush()
            track?.play()
        } catch (_: Exception) {
        }
    }

    @Synchronized
    fun stop() {
        running.set(false)
        queue.clear()
        val currentTrack = track
        track = null
        try {
            currentTrack?.pause()
            currentTrack?.flush()
            currentTrack?.stop()
        } catch (_: Exception) {
        }
        val currentWorker = worker
        worker = null
        currentWorker?.interrupt()
        try {
            currentWorker?.join(250L)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
        }
        try {
            currentTrack?.release()
        } catch (_: Exception) {
        }
        setVoiceSessionActive(false)
    }

    private fun ensureStarted() {
        if (running.get() && track != null) return
        val minBuf = AudioTrack.getMinBufferSize(
            SAMPLE_RATE,
            AudioFormat.CHANNEL_OUT_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
        ).coerceAtLeast(4096)

        val audioTrack = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build(),
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(SAMPLE_RATE)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .build(),
            )
            .setBufferSizeInBytes(minBuf * 2)
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()

        audioTrack.play()
        track = audioTrack
        running.set(true)

        worker = Thread({
            while (running.get()) {
                try {
                    val chunk = queue.take()
                    val t = track ?: break
                    t.write(chunk, 0, chunk.size, AudioTrack.WRITE_BLOCKING)
                } catch (_: InterruptedException) {
                    break
                } catch (_: Exception) {
                }
            }
        }, "VoidSkydiveAudio").apply {
            isDaemon = true
            start()
        }
    }
}
