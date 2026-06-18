import 'dart:io';
import 'dart:typed_data';

import '../audio/wav_codec.dart';
import '../models/project.dart';
import 'storage_service.dart';

/// 把项目的可听音轨混音成一条规范 PCM / WAV。
///
/// 一处实现、三处复用：
/// - 录音时把已有音轨作为**参考监听**喂给原生 AudioTrack；
/// - 预览：混音后用 just_audio 播放；
/// - 导出：混音写入 exports/。
class MixService {
  const MixService._();

  /// 读取并混音项目当前「可听」音轨（应用裁剪 + 音量；独奏/静音逻辑已在
  /// [Project.audibleTracks] 内）。无音轨或文件全缺失时返回空 PCM。
  static Future<PcmData> buildMix(
    Project project,
    StorageService storage,
  ) async {
    final audible = project.audibleTracks;
    if (audible.isEmpty) return PcmData(Int16List(0));

    final pcms = <PcmData>[];
    final volumes = <double>[];
    for (final t in audible) {
      final file = File(storage.trackFile(project.name, t.fileName));
      if (!await file.exists()) continue;
      var pcm = await WavCodec.read(file);
      if (t.trimStartMs > 0 || t.trimEndMs > 0) {
        pcm = WavCodec.trim(pcm, t.trimStartMs, t.trimEndMs);
      }
      if (t.latencyCompensationMs != 0) {
        pcm = WavCodec.shift(pcm, t.latencyCompensationMs);
      }
      pcms.add(pcm);
      volumes.add(t.volume);
    }
    if (pcms.isEmpty) return PcmData(Int16List(0));
    return WavCodec.mix(pcms, volumes);
  }

  /// 混音并写成 [output] 指向的 WAV；无音轨返回 null。
  static Future<File?> writeMix(
    Project project,
    StorageService storage,
    File output,
  ) async {
    final mix = await buildMix(project, storage);
    if (mix.samples.isEmpty) return null;
    await WavCodec.write(output, mix);
    return output;
  }
}
