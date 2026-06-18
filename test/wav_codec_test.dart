import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vochord/audio/wav_codec.dart';

void main() {
  test('WAV round-trip 保持样本不变', () async {
    final samples =
        Int16List.fromList([0, 100, -100, 32767, -32768, 0, 5000, -5000]);
    final tmp = File('${Directory.systemTemp.path}/vh_rt_test.wav');
    await WavCodec.write(tmp, PcmData(samples));
    final back = await WavCodec.read(tmp);
    expect(back.samples.length, samples.length);
    for (var i = 0; i < samples.length; i++) {
      expect(back.samples[i], samples[i]);
    }
    await tmp.delete();
  });

  test('mix 精确求和（峰值未超限时）', () {
    final a = PcmData(Int16List.fromList([1000, 2000, -500]));
    final b = PcmData(Int16List.fromList([1000, 1500, -500]));
    final mixed = WavCodec.mix([a, b]);
    expect(mixed.samples, [2000, 3500, -1000]);
  });

  test('mix 峰值超限时整体缩小，避免削波', () {
    final a = PcmData(Int16List.fromList([20000, 0]));
    final b = PcmData(Int16List.fromList([20000, 0]));
    final mixed = WavCodec.mix([a, b]);
    expect(mixed.samples.every((v) => v >= -32768 && v <= 32767), isTrue);
    expect(mixed.samples[0], 32767); // 40000 缩放回满幅
  });

  test('trim 去头去尾', () {
    final pcm =
        PcmData(Int16List.fromList(List.generate(44100, (i) => i % 100)));
    final trimmed = WavCodec.trim(pcm, 100, 100); // 各 100ms
    // 100ms = 4410 样本；总长 44100 - 8820 = 35280
    expect(trimmed.samples.length, 35280);
  });

  test('applyVolume 缩放', () {
    final pcm = PcmData(Int16List.fromList([10000, -8000, 32767]));
    final out = WavCodec.applyVolume(pcm, 0.5);
    expect(out.samples[0], 5000);
    expect(out.samples[1], -4000);
    expect(out.samples[2], 16384); // 32767 * 0.5
  });

  test('shift 正数提前音轨', () {
    final pcm = PcmData(Int16List.fromList(List.generate(44100, (i) => i)));
    final shifted = WavCodec.shift(pcm, 100); // 裁掉前 100ms
    expect(shifted.samples.length, 39690);
    expect(shifted.samples.first, 4410);
  });

  test('shift 负数延后音轨', () {
    final pcm = PcmData(Int16List.fromList([100, 200, 300]));
    final shifted = WavCodec.shift(pcm, -100);
    expect(shifted.samples.length, 4413);
    expect(shifted.samples.take(4410).every((v) => v == 0), isTrue);
    expect(shifted.samples[4410], 100);
  });
}
