import 'dart:io';
import 'dart:typed_data';

import 'audio_format.dart';

/// 规范 PCM 数据：44100Hz / 单声道 / 16-bit。
/// 读入任何 WAV 都会被 [WavCodec.read] 归一化为此格式。
class PcmData {
  final Int16List samples;

  const PcmData(this.samples);

  int get sampleRate => AudioFormat.sampleRate;
  int get channels => AudioFormat.channels;
  int get bitsPerSample => AudioFormat.bitsPerSample;
  int get durationMs => (samples.length * 1000 / sampleRate).round();
}

/// WAV 读写 + PCM 混音/裁剪/音量。纯 Dart 实现，无外部依赖。
///
/// 读取支持 8/16/24/32-bit、单声道/立体声、任意采样率（线性插值重采样）。
/// 写出固定为规范格式。
class WavCodec {
  const WavCodec._();

  // 四字符标识（little-endian 读取）
  static const int _riff = 0x46464952; // "RIFF"
  static const int _wave = 0x45564157; // "WAVE"
  static const int _fmt = 0x20746d66; // "fmt "
  static const int _data = 0x61746164; // "data"

  /// 从文件读取并归一化为规范 PCM。
  static Future<PcmData> read(File file) async {
    final bytes = await file.readAsBytes();
    return readBytes(bytes);
  }

  static PcmData readBytes(Uint8List bytes) {
    if (bytes.length < 12) {
      throw const FormatException('WAV 文件过短');
    }
    final bd = bytes.buffer.asByteData(bytes.offsetInBytes, bytes.lengthInBytes);
    if (bd.getUint32(0, Endian.little) != _riff) {
      throw const FormatException('缺少 RIFF 头');
    }
    if (bd.getUint32(8, Endian.little) != _wave) {
      throw const FormatException('缺少 WAVE 标识');
    }

    int offset = 12;
    int audioFormat = 1, channels = 1, sampleRate = 44100, bitsPerSample = 16;
    int dataOffset = 0, dataLength = 0;
    bool foundData = false;

    while (offset + 8 <= bytes.length) {
      final id = bd.getUint32(offset, Endian.little);
      final size = bd.getUint32(offset + 4, Endian.little);
      final body = offset + 8;
      if (id == _fmt) {
        audioFormat = bd.getUint16(body, Endian.little);
        channels = bd.getUint16(body + 2, Endian.little);
        sampleRate = bd.getUint32(body + 4, Endian.little);
        bitsPerSample = bd.getUint16(body + 14, Endian.little);
      } else if (id == _data) {
        dataOffset = body;
        dataLength = size;
        foundData = true;
        break;
      }
      // chunk 之间可能有 1 字节对齐填充
      offset = body + size + (size.isOdd ? 1 : 0);
    }

    if (audioFormat != 1) {
      throw FormatException('仅支持 PCM WAV（audioFormat=$audioFormat）');
    }
    if (!foundData) throw const FormatException('缺少 data 块');

    final mono16 = _decodePcm(
      bd,
      dataOffset,
      dataLength,
      channels,
      bitsPerSample,
    );
    final resampled = sampleRate == AudioFormat.sampleRate
        ? mono16
        : _resampleLinear(mono16, sampleRate, AudioFormat.sampleRate);
    return PcmData(resampled);
  }

  /// 把规范 PCM 写成 WAV 文件。
  static Future<void> write(File file, PcmData pcm) async {
    final data = pcm.samples;
    final dataSize = data.lengthInBytes;
    final out = Uint8List(44 + dataSize);
    final bd = out.buffer.asByteData();

    bd.setUint32(0, _riff, Endian.little);
    bd.setUint32(4, 36 + dataSize, Endian.little);
    bd.setUint32(8, _wave, Endian.little);

    bd.setUint32(12, _fmt, Endian.little);
    bd.setUint32(16, 16, Endian.little); // PCM fmt 子块大小
    bd.setUint16(20, 1, Endian.little); // audioFormat = PCM
    bd.setUint16(22, AudioFormat.channels, Endian.little);
    bd.setUint32(24, AudioFormat.sampleRate, Endian.little);
    bd.setUint32(28, AudioFormat.bytesPerSecond, Endian.little); // byte rate
    bd.setUint16(
      32,
      AudioFormat.channels * (AudioFormat.bitsPerSample ~/ 8),
      Endian.little,
    ); // block align
    bd.setUint16(34, AudioFormat.bitsPerSample, Endian.little);

    bd.setUint32(36, _data, Endian.little);
    bd.setUint32(40, dataSize, Endian.little);

    // sublistView 正确处理 offsetInBytes（trim 返回的可能是切片视图）
    final src = Uint8List.sublistView(data);
    out.setRange(44, 44 + dataSize, src);
    await file.writeAsBytes(out, flush: true);
  }

  /// 头尾裁剪（毫秒）。返回的 PcmData 是原缓冲的切片视图。
  static PcmData trim(PcmData pcm, int startMs, int endMs) {
    final sr = AudioFormat.sampleRate;
    final len = pcm.samples.length;
    final start = (startMs * sr / 1000).round().clamp(0, len);
    final tail = (endMs * sr / 1000).round().clamp(0, len);
    final end = len - tail;
    if (end <= start) return PcmData(Int16List(0));
    return PcmData(Int16List.sublistView(pcm.samples, start, end));
  }

  /// 时间移位（毫秒）：正数提前，负数延后。
  ///
  /// 提前通过裁掉开头样本实现；延后通过在开头补零实现。
  static PcmData shift(PcmData pcm, int shiftMs) {
    if (shiftMs == 0 || pcm.samples.isEmpty) return pcm;
    final count = (shiftMs.abs() * AudioFormat.sampleRate / 1000).round();
    if (count <= 0) return pcm;
    if (shiftMs > 0) {
      if (count >= pcm.samples.length) return PcmData(Int16List(0));
      return PcmData(Int16List.sublistView(pcm.samples, count));
    }

    final out = Int16List(count + pcm.samples.length);
    out.setRange(count, out.length, pcm.samples);
    return PcmData(out);
  }

  /// 整轨音量缩放（0.0 ~ 1.0+）。
  static PcmData applyVolume(PcmData pcm, double volume) {
    final out = Int16List(pcm.samples.length);
    for (var i = 0; i < pcm.samples.length; i++) {
      out[i] = (pcm.samples[i] * volume).round().clamp(-32768, 32767);
    }
    return PcmData(out);
  }

  /// 多轨混音：按 [volumes] 加权相加；若峰值超过 16-bit 范围则整体等比缩小，
  /// 避免硬削波失真。输入轨可为不同长度，短轨以零填充。
  static PcmData mix(List<PcmData> tracks, [List<double>? volumes]) {
    if (tracks.isEmpty) return PcmData(Int16List(0));
    final maxLen = tracks
        .map((t) => t.samples.length)
        .fold<int>(0, (a, b) => a > b ? a : b);
    final acc = Int32List(maxLen);
    for (var i = 0; i < tracks.length; i++) {
      final s = tracks[i].samples;
      final v = (volumes != null && i < volumes.length) ? volumes[i] : 1.0;
      for (var j = 0; j < s.length; j++) {
        acc[j] += (s[j] * v).round();
      }
    }
    // 防削波：峰值超限时整体缩小
    int peak = 0;
    for (final v in acc) {
      final a = v < 0 ? -v : v;
      if (a > peak) peak = a;
    }
    final scale = peak > 32767 ? 32767 / peak : 1.0;
    final out = Int16List(maxLen);
    for (var i = 0; i < maxLen; i++) {
      out[i] = (acc[i] * scale).round().clamp(-32768, 32767);
    }
    return PcmData(out);
  }

  // ---- 内部 ----

  static Int16List _decodePcm(
      ByteData bd, int offset, int length, int channels, int bits) {
    final bytesPerSample = bits ~/ 8;
    final frameSize = bytesPerSample * channels;
    final frameCount = length ~/ frameSize;
    final out = Int16List(frameCount);
    for (var f = 0; f < frameCount; f++) {
      final base = offset + f * frameSize;
      var sum = 0;
      for (var c = 0; c < channels; c++) {
        sum += _readSample(bd, base + c * bytesPerSample, bits);
      }
      out[f] = (sum ~/ channels).clamp(-32768, 32767);
    }
    return out;
  }

  static int _readSample(ByteData bd, int off, int bits) {
    switch (bits) {
      case 8:
        // 8-bit PCM 是 unsigned（0..255），中心 128
        return (bd.getUint8(off) - 128) * 256;
      case 16:
        return bd.getInt16(off, Endian.little);
      case 24:
        var v = bd.getUint8(off) |
            (bd.getUint8(off + 1) << 8) |
            (bd.getUint8(off + 2) << 16);
        if ((v & 0x800000) != 0) v -= 0x1000000; // 符号扩展
        return v >> 8; // 24 → 16
      case 32:
        return bd.getInt32(off, Endian.little) >> 16; // 32 → 16
      default:
        throw FormatException('不支持的位深: $bits');
    }
  }

  /// 线性插值重采样。
  static Int16List _resampleLinear(Int16List input, int srcRate, int dstRate) {
    final outLen = (input.length * (dstRate / srcRate)).round();
    if (outLen <= 0) return Int16List(0);
    final out = Int16List(outLen);
    final ratio = srcRate / dstRate;
    for (var i = 0; i < outLen; i++) {
      final srcPos = i * ratio;
      final i0 = srcPos.floor();
      final i1 = i0 + 1 < input.length ? i0 + 1 : i0;
      final frac = srcPos - i0;
      final v = (input[i0] * (1 - frac) + input[i1] * frac).round();
      out[i] = v.clamp(-32768, 32767);
    }
    return out;
  }
}
