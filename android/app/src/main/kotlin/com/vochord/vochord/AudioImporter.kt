package com.vochord.vochord

import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.roundToInt

private const val IMPORT_SAMPLE_RATE = 44100
private const val IMPORT_CHANNELS = 1
private const val IMPORT_BITS_PER_SAMPLE = 16
private const val DEQUEUE_TIMEOUT_US = 10_000L

data class ImportedAudioResult(
    val durationMs: Int,
    val path: String,
    val sampleCount: Int,
)

object AudioImporter {
    fun convertToCanonicalWav(
        inputPath: String,
        outputPath: String,
        onProgress: (Double) -> Unit = {},
    ): ImportedAudioResult {
        val input = File(inputPath)
        require(input.exists() && input.length() > 0) { "输入音频不存在或为空" }
        onProgress(0.0)

        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            extractor.setDataSource(inputPath)
            val trackIndex = selectAudioTrack(extractor)
            require(trackIndex >= 0) { "文件中没有可解码的音频轨" }
            extractor.selectTrack(trackIndex)

            val inputFormat = extractor.getTrackFormat(trackIndex)
            val mime = inputFormat.getString(MediaFormat.KEY_MIME)
                ?: throw IllegalArgumentException("音频轨缺少 MIME")
            val decoder = MediaCodec.createDecoderByType(mime)
            codec = decoder
            decoder.configure(inputFormat, null, null, 0)
            decoder.start()

            val out = FloatSampleBuffer()
            val bufferInfo = MediaCodec.BufferInfo()
            var outputFormat = inputFormat
            var sourceSampleRate = readSampleRate(outputFormat)
            val durationUs = if (inputFormat.containsKey(MediaFormat.KEY_DURATION)) {
                inputFormat.getLong(MediaFormat.KEY_DURATION).coerceAtLeast(1L)
            } else {
                -1L
            }
            var lastProgressSentAt = 0L
            var inputDone = false
            var outputDone = false

            while (!outputDone) {
                if (!inputDone) {
                    val inputIndex = decoder.dequeueInputBuffer(DEQUEUE_TIMEOUT_US)
                    if (inputIndex >= 0) {
                        val inputBuffer = decoder.getInputBuffer(inputIndex)
                        if (inputBuffer == null) {
                            decoder.queueInputBuffer(
                                inputIndex,
                                0,
                                0,
                                0L,
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                            )
                            inputDone = true
                        } else {
                            inputBuffer.clear()
                            val sampleSize = extractor.readSampleData(inputBuffer, 0)
                            if (sampleSize < 0) {
                                decoder.queueInputBuffer(
                                    inputIndex,
                                    0,
                                    0,
                                    0L,
                                    MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                                )
                                inputDone = true
                            } else {
                                if (durationUs > 0) {
                                    val now = System.currentTimeMillis()
                                    if (now - lastProgressSentAt > 180) {
                                        lastProgressSentAt = now
                                        onProgress(
                                            (extractor.sampleTime.toDouble() / durationUs)
                                                .coerceIn(0.0, 0.92),
                                        )
                                    }
                                }
                                decoder.queueInputBuffer(
                                    inputIndex,
                                    0,
                                    sampleSize,
                                    extractor.sampleTime.coerceAtLeast(0L),
                                    0,
                                )
                                extractor.advance()
                            }
                        }
                    }
                }

                when (val outputIndex = decoder.dequeueOutputBuffer(bufferInfo, DEQUEUE_TIMEOUT_US)) {
                    MediaCodec.INFO_TRY_AGAIN_LATER -> Unit
                    MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        outputFormat = decoder.outputFormat
                        sourceSampleRate = readSampleRate(outputFormat)
                    }
                    MediaCodec.INFO_OUTPUT_BUFFERS_CHANGED -> Unit
                    else -> {
                        if (outputIndex >= 0) {
                            val outputBuffer = decoder.getOutputBuffer(outputIndex)
                            if (
                                outputBuffer != null &&
                                bufferInfo.size > 0 &&
                                bufferInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0
                            ) {
                                val chunk = ByteArray(bufferInfo.size)
                                outputBuffer.position(bufferInfo.offset)
                                outputBuffer.limit(bufferInfo.offset + bufferInfo.size)
                                outputBuffer.get(chunk)
                                appendPcm(chunk, outputFormat, out)
                            }
                            outputDone =
                                bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                            decoder.releaseOutputBuffer(outputIndex, false)
                        }
                    }
                }
            }

            require(out.size > 0) { "解码后没有音频数据" }
            onProgress(0.94)
            val sampleCount = writeResampledWav(
                File(outputPath),
                out,
                sourceSampleRate,
                onProgress,
            )
            onProgress(1.0)

            return ImportedAudioResult(
                durationMs = (sampleCount * 1000L / IMPORT_SAMPLE_RATE).toInt(),
                path = outputPath,
                sampleCount = sampleCount,
            )
        } finally {
            try {
                codec?.stop()
            } catch (_: Exception) {
                // 解码器可能尚未 start；忽略清理异常。
            }
            codec?.release()
            extractor.release()
        }
    }

    private fun selectAudioTrack(extractor: MediaExtractor): Int {
        for (i in 0 until extractor.trackCount) {
            val format = extractor.getTrackFormat(i)
            val mime = format.getString(MediaFormat.KEY_MIME) ?: continue
            if (mime.startsWith("audio/")) return i
        }
        return -1
    }

    private fun readSampleRate(format: MediaFormat): Int {
        require(format.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
            "音频轨缺少采样率"
        }
        return format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
    }

    private fun readChannelCount(format: MediaFormat): Int {
        require(format.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
            "音频轨缺少声道数"
        }
        return format.getInteger(MediaFormat.KEY_CHANNEL_COUNT).coerceAtLeast(1)
    }

    private fun readPcmEncoding(format: MediaFormat): Int {
        return if (format.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
            format.getInteger(MediaFormat.KEY_PCM_ENCODING)
        } else {
            AudioFormat.ENCODING_PCM_16BIT
        }
    }

    private fun appendPcm(bytes: ByteArray, format: MediaFormat, out: FloatSampleBuffer) {
        val channels = readChannelCount(format)
        when (readPcmEncoding(format)) {
            AudioFormat.ENCODING_PCM_16BIT -> appendPcm16(bytes, channels, out)
            AudioFormat.ENCODING_PCM_FLOAT -> appendPcmFloat(bytes, channels, out)
            AudioFormat.ENCODING_PCM_8BIT -> appendPcm8(bytes, channels, out)
            else -> throw IllegalArgumentException("不支持的 PCM 编码")
        }
    }

    private fun appendPcm16(bytes: ByteArray, channels: Int, out: FloatSampleBuffer) {
        val frameSize = channels * 2
        val frameCount = bytes.size / frameSize
        val bd = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        for (frame in 0 until frameCount) {
            var sum = 0f
            val base = frame * frameSize
            for (ch in 0 until channels) {
                sum += bd.getShort(base + ch * 2) / 32768f
            }
            out.add((sum / channels).coerceIn(-1f, 1f))
        }
    }

    private fun appendPcmFloat(bytes: ByteArray, channels: Int, out: FloatSampleBuffer) {
        val frameSize = channels * 4
        val frameCount = bytes.size / frameSize
        val bd = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        for (frame in 0 until frameCount) {
            var sum = 0f
            val base = frame * frameSize
            for (ch in 0 until channels) {
                sum += bd.getFloat(base + ch * 4)
            }
            out.add((sum / channels).coerceIn(-1f, 1f))
        }
    }

    private fun appendPcm8(bytes: ByteArray, channels: Int, out: FloatSampleBuffer) {
        val frameCount = bytes.size / channels
        for (frame in 0 until frameCount) {
            var sum = 0f
            val base = frame * channels
            for (ch in 0 until channels) {
                sum += ((bytes[base + ch].toInt() and 0xFF) - 128) / 128f
            }
            out.add((sum / channels).coerceIn(-1f, 1f))
        }
    }

    private fun writeResampledWav(
        file: File,
        input: FloatSampleBuffer,
        srcRate: Int,
        onProgress: (Double) -> Unit,
    ): Int {
        val sampleCount = if (srcRate == IMPORT_SAMPLE_RATE) {
            input.size
        } else {
            (input.size * (IMPORT_SAMPLE_RATE.toDouble() / srcRate)).roundToInt()
        }.coerceAtLeast(0)
        require(sampleCount > 0) { "重采样后没有音频数据" }

        val dataSize = sampleCount * 2
        file.parentFile?.mkdirs()
        FileOutputStream(file).use { out ->
            out.write(buildWavHeader(dataSize))
            val chunkSamples = 8192
            val chunkBytes = ByteArray(chunkSamples * 2)
            val ratio = srcRate.toDouble() / IMPORT_SAMPLE_RATE
            var written = 0
            while (written < sampleCount) {
                val count = minOf(chunkSamples, sampleCount - written)
                val bd = ByteBuffer.wrap(chunkBytes).order(ByteOrder.LITTLE_ENDIAN)
                for (i in 0 until count) {
                    val outIndex = written + i
                    val sample = if (srcRate == IMPORT_SAMPLE_RATE) {
                        input[outIndex]
                    } else {
                        val srcPos = outIndex * ratio
                        val i0 = srcPos.toInt().coerceIn(0, input.lastIndex)
                        val i1 = (i0 + 1).coerceAtMost(input.lastIndex)
                        val frac = (srcPos - i0).toFloat()
                        input[i0] * (1f - frac) + input[i1] * frac
                    }
                    bd.putShort(floatToPcm16(sample))
                }
                out.write(chunkBytes, 0, count * 2)
                written += count
                onProgress(0.94 + 0.05 * (written.toDouble() / sampleCount))
            }
        }
        return sampleCount
    }

    private fun floatToPcm16(sample: Float): Short {
        val clipped = sample.coerceIn(-1f, 1f)
        val intSample = if (clipped < 0f) {
            (clipped * 32768f).roundToInt().coerceAtLeast(-32768)
        } else {
            (clipped * 32767f).roundToInt().coerceAtMost(32767)
        }
        return intSample.toShort()
    }

    private fun buildWavHeader(dataSize: Int): ByteArray {
        val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        header.put("RIFF".toByteArray(Charsets.US_ASCII))
        header.putInt(36 + dataSize)
        header.put("WAVE".toByteArray(Charsets.US_ASCII))
        header.put("fmt ".toByteArray(Charsets.US_ASCII))
        header.putInt(16)
        header.putShort(1.toShort())
        header.putShort(IMPORT_CHANNELS.toShort())
        header.putInt(IMPORT_SAMPLE_RATE)
        header.putInt(IMPORT_SAMPLE_RATE * IMPORT_CHANNELS * (IMPORT_BITS_PER_SAMPLE / 8))
        header.putShort((IMPORT_CHANNELS * (IMPORT_BITS_PER_SAMPLE / 8)).toShort())
        header.putShort(IMPORT_BITS_PER_SAMPLE.toShort())
        header.put("data".toByteArray(Charsets.US_ASCII))
        header.putInt(dataSize)
        return header.array()
    }
}

private class FloatSampleBuffer {
    private var values = FloatArray(IMPORT_SAMPLE_RATE)
    private var length = 0

    val size: Int
        get() = length

    val lastIndex: Int
        get() = length - 1

    fun add(value: Float) {
        if (length == values.size) {
            values = values.copyOf(values.size * 2)
        }
        values[length] = if (abs(value) < 0.0000001f) 0f else value
        length += 1
    }

    operator fun get(index: Int): Float = values[index]
}
