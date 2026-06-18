/// 项目内所有音频统一采用此规范格式。
///
/// 录音、导入（解码后）、裁剪、混音、导出全部基于它，
/// 因此混音时无需重采样或声道转换，直接按样本相加即可。
class AudioFormat {
  const AudioFormat._();

  static const int sampleRate = 44100; // Hz
  static const int channels = 1; // 单声道：人声足够，且存储/运算减半
  static const int bitsPerSample = 16; // signed PCM

  /// 每秒字节数 = 采样率 × 声道 × (位深/8)
  static const int bytesPerSecond = sampleRate * channels * (bitsPerSample ~/ 8);
}
