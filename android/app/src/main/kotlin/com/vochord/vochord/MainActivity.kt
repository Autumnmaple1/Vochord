package com.vochord.vochord

import android.Manifest
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.os.Environment
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

private const val TAG = "VochordNative"

// 规范音频格式：44100Hz / 单声道 / 16-bit，与 Dart 侧 AudioFormat 完全对齐。
// 录音直接产出该格式，无需重采样或声道转换。
private const val SAMPLE_RATE = 44100
private const val CHANNEL_IN_CONFIG = AudioFormat.CHANNEL_IN_MONO
private const val CHANNEL_OUT_CONFIG = AudioFormat.CHANNEL_OUT_MONO
private const val AUDIO_ENCODING = AudioFormat.ENCODING_PCM_16BIT

// WAV 四字符标识（按 little-endian 读取）
private const val ID_RIFF = 0x46464952 // "RIFF"
private const val ID_DATA = 0x61746164 // "data"

class MainActivity : FlutterActivity() {

    companion object {
        private const val CHANNEL = "vochord/native"
    }

    private var recorder: VoiceRecorder? = null
    private var calibrationPlayer: NativeWavPlayer? = null
    private lateinit var nativeChannel: MethodChannel

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        nativeChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        nativeChannel.setMethodCallHandler { call, result ->
                when (call.method) {
                    // 返回公共外部存储根目录（如 /storage/emulated/0）。
                    // 用于在 Music/Vochord/ 下创建可见的项目文件夹。
                    "getExternalStoragePath" -> {
                        @Suppress("DEPRECATION")
                        val dir = Environment.getExternalStorageDirectory()
                        result.success(dir.absolutePath)
                    }
                    "startRecording" -> handleStartRecording(
                        call.argument("path"),
                        call.argument("referencePath"),
                        result,
                    )
                    "stopRecording" -> handleStopRecording(result)
                    "getAmplitude" -> result.success(recorder?.currentAmplitude() ?: 0)
                    "startCalibrationPlayback" -> handleStartCalibrationPlayback(
                        call.argument("path"),
                        call.argument<Boolean>("loop") ?: false,
                        result,
                    )
                    "stopCalibrationPlayback" -> handleStopCalibrationPlayback(result)
                    "convertAudioToWav" -> handleConvertAudioToWav(
                        call.argument("inputPath"),
                        call.argument("outputPath"),
                        result,
                    )
                    else -> result.notImplemented()
                }
        }
    }

    private fun hasRecordPermission(): Boolean =
        checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED

    private fun handleStartRecording(
        path: String?,
        referencePath: String?,
        result: MethodChannel.Result,
    ) {
        if (path == null) {
            result.error("invalid_argument", "缺少 path 参数", null)
            return
        }
        if (recorder != null) {
            result.error("already_recording", "已在录音中", null)
            return
        }
        if (!hasRecordPermission()) {
            result.error("no_permission", "RECORD_AUDIO 未授权", null)
            return
        }
        try {
            val r = VoiceRecorder(path, referencePath)
            r.start()
            recorder = r
            result.success(true)
        } catch (e: Exception) {
            recorder = null
            Log.e(TAG, "startRecording 失败", e)
            result.error("start_failed", e.message, null)
        }
    }

    private fun handleStopRecording(result: MethodChannel.Result) {
        val r = recorder
        recorder = null
        if (r == null) {
            result.error("not_recording", "当前未在录音", null)
            return
        }
        try {
            val info = r.stop()
            result.success(
                mapOf(
                    "durationMs" to info.durationMs,
                    "path" to info.path,
                    "samples" to info.sampleCount,
                )
            )
        } catch (e: Exception) {
            Log.e(TAG, "stopRecording 失败", e)
            result.error("stop_failed", e.message, null)
        }
    }

    private fun handleConvertAudioToWav(
        inputPath: String?,
        outputPath: String?,
        result: MethodChannel.Result,
    ) {
        if (inputPath == null || outputPath == null) {
            result.error("invalid_argument", "缺少 inputPath 或 outputPath 参数", null)
            return
        }
        Thread {
            try {
                val info = AudioImporter.convertToCanonicalWav(inputPath, outputPath) {
                    progress -> sendImportProgress(progress)
                }
                runOnUiThread {
                    result.success(
                        mapOf(
                            "durationMs" to info.durationMs,
                            "path" to info.path,
                            "samples" to info.sampleCount,
                        )
                    )
                }
            } catch (e: Exception) {
                Log.e(TAG, "convertAudioToWav 失败", e)
                runOnUiThread {
                    result.error("convert_failed", e.message, null)
                }
            }
        }.apply {
            isDaemon = true
            name = "vochord-importer"
            start()
        }
    }

    private fun handleStartCalibrationPlayback(
        path: String?,
        loop: Boolean,
        result: MethodChannel.Result,
    ) {
        if (path == null) {
            result.error("invalid_argument", "缺少 path 参数", null)
            return
        }
        try {
            calibrationPlayer?.stop()
            val player = NativeWavPlayer(path, loop)
            player.start()
            calibrationPlayer = player
            result.success(true)
        } catch (e: Exception) {
            calibrationPlayer = null
            Log.e(TAG, "startCalibrationPlayback 失败", e)
            result.error("play_failed", e.message, null)
        }
    }

    private fun handleStopCalibrationPlayback(result: MethodChannel.Result) {
        try {
            calibrationPlayer?.stop()
            calibrationPlayer = null
            result.success(true)
        } catch (e: Exception) {
            Log.e(TAG, "stopCalibrationPlayback 失败", e)
            result.error("stop_playback_failed", e.message, null)
        }
    }

    private fun sendImportProgress(progress: Double) {
        runOnUiThread {
            nativeChannel.invokeMethod(
                "importProgress",
                mapOf("progress" to progress.coerceIn(0.0, 1.0)),
            )
        }
    }
}

private fun readWavPcm(file: File): ShortArray? {
    val bytes = try {
        file.readBytes()
    } catch (e: Exception) {
        Log.e(TAG, "readWavPcm 读文件失败", e)
        return null
    }
    if (bytes.size < 44) return null
    val bd = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
    if (bd.getInt(0) != ID_RIFF) return null
    var off = 12
    var dataOff = -1
    var dataLen = 0
    while (off + 8 <= bytes.size) {
        val id = bd.getInt(off)
        val size = bd.getInt(off + 4)
        if (id == ID_DATA) {
            dataOff = off + 8
            dataLen = size
            break
        }
        off = off + 8 + size + (if (size and 1 == 1) 1 else 0)
    }
    if (dataOff < 0 || dataLen < 2) return null
    val n = dataLen / 2
    val out = ShortArray(n)
    bd.position(dataOff)
    bd.asShortBuffer().get(out, 0, n)
    return out
}

private class NativeWavPlayer(
    private val path: String,
    private val loop: Boolean,
) {
    private var track: AudioTrack? = null
    private var thread: Thread? = null
    @Volatile private var running = false

    fun start() {
        val pcm = readWavPcm(File(path))
            ?: throw IllegalArgumentException("校准 WAV 读取失败")
        require(pcm.isNotEmpty()) { "校准 WAV 为空" }
        val playBuf = AudioTrack.getMinBufferSize(
            SAMPLE_RATE,
            CHANNEL_OUT_CONFIG,
            AUDIO_ENCODING,
        ).coerceAtLeast(8192)
        val at = AudioTrack(
            AudioManager.STREAM_MUSIC,
            SAMPLE_RATE,
            CHANNEL_OUT_CONFIG,
            AUDIO_ENCODING,
            playBuf,
            AudioTrack.MODE_STREAM,
        )
        if (at.state != AudioTrack.STATE_INITIALIZED) {
            at.release()
            throw IllegalStateException("AudioTrack 初始化失败")
        }
        track = at
        running = true
        at.play()
        thread = Thread { playbackLoop(pcm) }.apply {
            isDaemon = true
            name = "vochord-calibration-playback"
            start()
        }
    }

    private fun playbackLoop(pcm: ShortArray) {
        val at = track ?: return
        do {
            var written = 0
            val chunk = 2048
            while (running && written < pcm.size) {
                val n = minOf(chunk, pcm.size - written)
                val w = at.write(pcm, written, n)
                if (w <= 0) return
                written += w
            }
        } while (running && loop)
        running = false
    }

    fun stop() {
        running = false
        val at = track
        track = null
        try {
            at?.stop()
        } catch (_: IllegalStateException) {
            // 忽略未处于播放状态的 stop。
        }
        thread?.join(1000)
        at?.release()
    }
}

private data class RecordingResult(
    val durationMs: Int,
    val path: String,
    val sampleCount: Int,
)

/// 原生麦克风录音器：AudioRecord → PCM(44100/单声道/16-bit) → 规范 WAV 文件。
/// 可选叠录监听：传入 [referencePath] 时，录音期间用 AudioTrack 同步播放该参考 WAV。
/// 在独立线程采集/回放，停止时一次性落盘。start/stop 不可重入，由 [MainActivity] 串行调度。
private class VoiceRecorder(
    private val outputPath: String,
    private val referencePath: String? = null,
) {

    private val minBuffer =
        AudioRecord.getMinBufferSize(SAMPLE_RATE, CHANNEL_IN_CONFIG, AUDIO_ENCODING)
    private var record: AudioRecord? = null
    private var track: AudioTrack? = null
    private var refPcm: ShortArray? = null
    private var captureThread: Thread? = null
    private var playbackThread: Thread? = null

    @Volatile private var running = false
    @Volatile private var lastPeak = 0
    private val pcm = ByteArrayOutputStream()

    fun start() {
        require(minBuffer > 0) { "AudioRecord 不可用 (minBuffer=$minBuffer)" }
        // 缓冲取 minBuffer 的 2 倍，兼顾延迟与欠载风险
        val ar = AudioRecord(
            MediaRecorder.AudioSource.MIC,
            SAMPLE_RATE,
            CHANNEL_IN_CONFIG,
            AUDIO_ENCODING,
            minBuffer * 2,
        )
        try {
            check(ar.state == AudioRecord.STATE_INITIALIZED) { "AudioRecord 初始化失败" }
            record = ar
        } catch (e: Exception) {
            ar.release()
            throw e
        }

        // 参考监听：读取参考 WAV 的 PCM，准备 AudioTrack
        if (referencePath != null) {
            val ref = readWavPcm(File(referencePath))
            if (ref != null && ref.isNotEmpty()) {
                refPcm = ref
                val playBuf = AudioTrack.getMinBufferSize(
                    SAMPLE_RATE, CHANNEL_OUT_CONFIG, AUDIO_ENCODING,
                ).coerceAtLeast(8192)
                val at = AudioTrack(
                    AudioManager.STREAM_MUSIC,
                    SAMPLE_RATE,
                    CHANNEL_OUT_CONFIG,
                    AUDIO_ENCODING,
                    playBuf,
                    AudioTrack.MODE_STREAM,
                )
                if (at.state == AudioTrack.STATE_INITIALIZED) {
                    track = at
                } else {
                    // 参考播放初始化失败不阻断录音
                    Log.w(TAG, "AudioTrack 初始化失败，本次无参考监听")
                    at.release()
                }
            } else {
                Log.w(TAG, "参考 WAV 读取失败或为空，本次无参考监听: $referencePath")
            }
        }

        running = true
        // 采集与回放背靠背启动，尽量同步
        ar.startRecording()
        track?.play()
        captureThread = Thread { captureLoop() }.apply {
            isDaemon = true; name = "vochord-recorder"; start()
        }
        playbackThread = Thread { playbackLoop() }.apply {
            isDaemon = true; name = "vochord-refplay"; start()
        }
    }

    private fun captureLoop() {
        val buf = ShortArray(1024) // 每帧 1024 样本 ≈ 23ms@44.1k
        while (running) {
            val read = record?.read(buf, 0, buf.size) ?: break
            if (read < 0) break // 读取出错（如已被 stop），终止采集
            if (read == 0) continue
            // PCM 小端字节写入缓冲
            val bb = ByteBuffer.allocate(read * 2).order(ByteOrder.LITTLE_ENDIAN)
            bb.asShortBuffer().put(buf, 0, read)
            synchronized(pcm) { pcm.write(bb.array(), 0, read * 2) }
            // 本帧峰值，供电平表
            var peak = 0
            for (i in 0 until read) {
                val v = kotlin.math.abs(buf[i].toInt())
                if (v > peak) peak = v
            }
            lastPeak = peak
        }
    }

    /// 参考音回放：把参考 PCM 分块喂给 AudioTrack（阻塞写），直到播完或停止。
    private fun playbackLoop() {
        val ref = refPcm ?: return
        val t = track ?: return
        var written = 0
        val chunk = 2048
        while (running && written < ref.size) {
            val n = minOf(chunk, ref.size - written)
            val w = t.write(ref, written, n) // MODE_STREAM 下会阻塞到写入
            if (w <= 0) break
            written += w
        }
    }

    /** 当前电平峰值（0..32767）；停止后保留最后一次的值。 */
    fun currentAmplitude(): Int = lastPeak

    fun stop(): RecordingResult {
        running = false
        val ar = record
        val at = track
        record = null
        track = null
        try {
            ar?.stop()
        } catch (_: IllegalStateException) {
            // 未在录音状态时 stop 会抛；忽略
        }
        try {
            at?.stop()
        } catch (_: IllegalStateException) {
            // 忽略
        }
        captureThread?.join(2000)
        playbackThread?.join(2000)
        ar?.release()
        at?.release()

        val data: ByteArray
        synchronized(pcm) { data = pcm.toByteArray() }
        val sampleCount = data.size / 2
        val durationMs = (sampleCount * 1000L / SAMPLE_RATE).toInt()
        writeWav(File(outputPath), data)
        return RecordingResult(durationMs, outputPath, sampleCount)
    }

    /// 读取规范 WAV（44100/单声道/16-bit）的 PCM 样本；非 WAV/异常返回 null。
    private fun readWavPcm(file: File): ShortArray? {
        val bytes = try {
            file.readBytes()
        } catch (e: Exception) {
            Log.e(TAG, "readWavPcm 读文件失败", e)
            return null
        }
        if (bytes.size < 44) return null
        val bd = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        if (bd.getInt(0) != ID_RIFF) return null
        var off = 12
        var dataOff = -1
        var dataLen = 0
        while (off + 8 <= bytes.size) {
            val id = bd.getInt(off)
            val size = bd.getInt(off + 4)
            if (id == ID_DATA) {
                dataOff = off + 8
                dataLen = size
                break
            }
            off = off + 8 + size + (if (size and 1 == 1) 1 else 0)
        }
        if (dataOff < 0 || dataLen < 2) return null
        val n = dataLen / 2
        val out = ShortArray(n)
        bd.position(dataOff)
        bd.asShortBuffer().get(out, 0, n)
        return out
    }

    /// 写 44 字节头的规范 PCM WAV（44100/单声道/16-bit）。
    private fun writeWav(file: File, data: ByteArray) {
        file.parentFile?.mkdirs()
        FileOutputStream(file).use { out ->
            val h = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
            h.put("RIFF".toByteArray(Charsets.US_ASCII))
            h.putInt(36 + data.size)
            h.put("WAVE".toByteArray(Charsets.US_ASCII))
            h.put("fmt ".toByteArray(Charsets.US_ASCII))
            h.putInt(16)               // PCM fmt 子块大小
            h.putShort(1)              // audioFormat = PCM
            h.putShort(1)              // 单声道
            h.putInt(SAMPLE_RATE)
            h.putInt(SAMPLE_RATE * 2)  // byte rate = sr * ch * (bits/8)
            h.putShort(2)              // block align = ch * (bits/8)
            h.putShort(16)             // 位深
            h.put("data".toByteArray(Charsets.US_ASCII))
            h.putInt(data.size)
            out.write(h.array())
            out.write(data)
        }
    }
}
