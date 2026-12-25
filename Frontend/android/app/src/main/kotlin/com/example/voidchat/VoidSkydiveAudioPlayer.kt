package com.example.voidchat

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Low-latency streaming 24 kHz mono PCM16 LE player for Open Skydive
 * `voice_out` (`kind = 3`) binary chunks, with instant barge-in `flush()`.
 */
class VoidSkydiveAudioPlayer {
    companion object {
        private const val SAMPLE_RATE = 24_000
    }

    private val queue = LinkedBlockingQueue<ByteArray>(256)
    private val running = AtomicBoolean(false)
    private var track: AudioTrack? = null
    private var worker: Thread? = null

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
                    .setUsage(AudioAttributes.USAGE_ASSISTANT)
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
