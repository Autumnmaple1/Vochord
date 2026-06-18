import 'dart:async';

import 'package:flutter/services.dart';

/// 原生桥接：通过 MethodChannel(`vochord/native`) 调用 Android 侧能力。
///
/// 当前暴露：外部存储路径、麦克风录音（AudioRecord → 规范 WAV，可选叠录监听）、
/// 音频导入解码（MediaExtractor/MediaCodec → 规范 WAV）。
class NativeBridge {
  const NativeBridge._();

  static const MethodChannel channel = MethodChannel('vochord/native');
  static final StreamController<double> _importProgressController =
      StreamController<double>.broadcast();
  static bool _handlerInstalled = false;

  static Stream<double> get importProgress {
    _ensureHandlerInstalled();
    return _importProgressController.stream;
  }

  static void _ensureHandlerInstalled() {
    if (_handlerInstalled) return;
    channel.setMethodCallHandler((call) async {
      if (call.method == 'importProgress') {
        final args = call.arguments as Map?;
        final value = (args?['progress'] as num?)?.toDouble();
        if (value != null) {
          _importProgressController.add(value.clamp(0.0, 1.0).toDouble());
        }
      }
    });
    _handlerInstalled = true;
  }

  /// 返回公共外部存储根目录，如 `/storage/emulated/0`。
  static Future<String> getExternalStoragePath() async {
    final path = await channel.invokeMethod<String>('getExternalStoragePath');
    if (path == null) {
      throw StateError('无法获取外部存储路径');
    }
    return path;
  }

  /// 开始录音：原生 AudioRecord 按 44100/单声道/16-bit 采集，
  /// PCM 暂存内存，停止时落盘为 [filePath] 指向的规范 WAV。
  ///
  /// 传入 [referencePath]（一条规范 WAV）后，录音期间会用 AudioTrack
  /// 同步播放它作叠录参考监听；为 null 则纯录音。
  static Future<void> startRecording(
    String filePath, {
    String? referencePath,
  }) async {
    await channel.invokeMethod('startRecording', {
      'path': filePath,
      if (referencePath != null) 'referencePath': referencePath,
    });
  }

  /// 停止录音并写入 WAV 文件。返回时长与落盘路径。
  static Future<({int durationMs, String path})> stopRecording() async {
    final res = await channel.invokeMethod<Map>('stopRecording');
    if (res == null) {
      throw StateError('stopRecording 返回为空');
    }
    return (
      durationMs: (res['durationMs'] as num).toInt(),
      path: res['path'] as String,
    );
  }

  /// 当前录音电平峰值（0..32767），用于电平表；未录音时返回 0。
  static Future<int> getAmplitude() async {
    final v = await channel.invokeMethod<int>('getAmplitude');
    return v ?? 0;
  }

  /// 用原生 AudioTrack 播放一条规范 WAV。用于延迟校准，确保校准与叠录监听
  /// 使用同一条 Android 播放链路。
  static Future<void> startCalibrationPlayback(
    String path, {
    bool loop = false,
  }) async {
    await channel.invokeMethod('startCalibrationPlayback', {
      'path': path,
      'loop': loop,
    });
  }

  static Future<void> stopCalibrationPlayback() async {
    await channel.invokeMethod('stopCalibrationPlayback');
  }

  /// 把 Android 可解码的音频文件转换为项目规范 WAV。
  ///
  /// 输出固定为 44100Hz / 单声道 / 16-bit PCM WAV。
  static Future<({int durationMs, String path})> convertAudioToWav(
    String inputPath,
    String outputPath,
  ) async {
    _ensureHandlerInstalled();
    final res = await channel.invokeMethod<Map>('convertAudioToWav', {
      'inputPath': inputPath,
      'outputPath': outputPath,
    });
    if (res == null) {
      throw StateError('convertAudioToWav 返回为空');
    }
    return (
      durationMs: (res['durationMs'] as num).toInt(),
      path: res['path'] as String,
    );
  }
}
