import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../audio/audio_format.dart';
import '../../audio/wav_codec.dart';
import '../../services/native_bridge.dart';
import '../theme/app_theme.dart';
import '../theme/soft_widgets.dart';

enum _CalibrationPhase { measuring, verifying }

class LatencyCalibrationScreen extends StatefulWidget {
  final int bpm;
  final int initialLatencyMs;

  const LatencyCalibrationScreen({
    super.key,
    required this.bpm,
    required this.initialLatencyMs,
  });

  @override
  State<LatencyCalibrationScreen> createState() =>
      _LatencyCalibrationScreenState();
}

class _LatencyCalibrationScreenState extends State<LatencyCalibrationScreen> {
  static const _bars = 4;
  static const _beatsPerBar = 4;
  static const _requiredTaps = 3;

  final Map<int, int> _offsetsByAccent = {};
  Timer? _ticker;
  Stopwatch? _playClock;

  File? _clickFile;
  _CalibrationPhase _phase = _CalibrationPhase.measuring;
  bool _loading = true;
  bool _flashOn = false;
  bool _measureEnded = false;
  String? _message;
  late final int _beatMs;
  late final int _loopMs;
  late final List<int> _accentMs;
  int _candidateLatencyMs = 0;

  @override
  void initState() {
    super.initState();
    final safeBpm = widget.bpm.clamp(40, 240).toInt();
    _beatMs = (60000 / safeBpm).round();
    _loopMs = _beatMs * _beatsPerBar * _bars;
    _accentMs = List.generate(
      _bars,
      (bar) => (bar * _beatsPerBar + 3) * _beatMs,
    );
    _candidateLatencyMs = widget.initialLatencyMs;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_startMeasurement());
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    unawaited(NativeBridge.stopCalibrationPlayback());
    final file = _clickFile;
    if (file != null) {
      unawaited(file.delete().catchError((Object _) => file));
    }
    super.dispose();
  }

  Future<void> _startMeasurement() async {
    _ticker?.cancel();
    await NativeBridge.stopCalibrationPlayback();
    setState(() {
      _loading = true;
      _phase = _CalibrationPhase.measuring;
      _flashOn = false;
      _measureEnded = false;
      _message = null;
      _offsetsByAccent.clear();
    });

    _clickFile ??= await _buildClickFile();
    if (!mounted) return;
    setState(() => _loading = false);

    await Future<void>.delayed(const Duration(milliseconds: 120));
    if (!mounted || _phase != _CalibrationPhase.measuring) return;
    await NativeBridge.startCalibrationPlayback(_clickFile!.path);
    _playClock = Stopwatch()..start();
    _ticker = Timer.periodic(const Duration(milliseconds: 120), (_) {
      if (!mounted || _phase != _CalibrationPhase.measuring) return;
      if (_playPositionMs() > _loopMs + _validTapWindowMs &&
          _offsetsByAccent.length < _requiredTaps) {
        setState(() {
          _measureEnded = true;
          _message = '点击不足，点“重测”再来一次';
        });
        return;
      }
      setState(() {});
    });
  }

  Future<void> _startVerification() async {
    _ticker?.cancel();
    await NativeBridge.stopCalibrationPlayback();
    await NativeBridge.startCalibrationPlayback(_clickFile!.path, loop: true);
    _playClock = Stopwatch()..start();

    _ticker = Timer.periodic(const Duration(milliseconds: 24), (_) {
      if (!mounted || _phase != _CalibrationPhase.verifying) return;
      final pos = _playPositionMs() % _loopMs;
      final active = _accentMs.any((accent) {
        final flash = _wrapMs(accent + _candidateLatencyMs, _loopMs);
        final diff = _circularDistanceMs(pos, flash, _loopMs);
        return diff <= 80;
      });
      if (active != _flashOn) setState(() => _flashOn = active);
    });

    if (!mounted) return;
    setState(() {
      _phase = _CalibrationPhase.verifying;
      _flashOn = false;
      _message = null;
    });
  }

  Future<void> _handleTapBeat() async {
    if (_loading || _phase != _CalibrationPhase.measuring || _measureEnded) {
      return;
    }

    final pos = _playPositionMs();
    final nearest = _nearestCountedAccent(pos);
    if (nearest == null) {
      setState(() => _message = '这次不在第 4 拍附近');
      return;
    }
    if (_offsetsByAccent.containsKey(nearest.index)) {
      setState(() => _message = '这一轮已经记录过了');
      return;
    }

    _offsetsByAccent[nearest.index] = pos - nearest.positionMs;
    setState(() => _message = null);

    if (_offsetsByAccent.length == _requiredTaps) {
      final values = _offsetsByAccent.values.toList()..sort();
      _candidateLatencyMs =
          values[values.length ~/ 2].clamp(-1000, 1000).toInt();
      await _startVerification();
    }
  }

  _AccentHit? _nearestCountedAccent(int positionMs) {
    _AccentHit? best;
    for (var i = 1; i < _accentMs.length; i++) {
      final diff = (positionMs - _accentMs[i]).abs();
      if (diff > _validTapWindowMs) continue;
      if (best == null || diff < best.diffMs) {
        best = _AccentHit(i, _accentMs[i], diff);
      }
    }
    return best;
  }

  void _adjustLatency(int deltaMs) {
    setState(() {
      _candidateLatencyMs =
          (_candidateLatencyMs + deltaMs).clamp(-1000, 1000).toInt();
    });
  }

  void _applyLatency() {
    Navigator.of(context).pop(_candidateLatencyMs);
  }

  Future<File> _buildClickFile() async {
    final sampleRate = AudioFormat.sampleRate;
    final totalSamples = (_loopMs * sampleRate / 1000).ceil();
    final samples = Int16List(totalSamples);
    for (var beat = 0; beat < _bars * _beatsPerBar; beat++) {
      final isAccent = beat % _beatsPerBar == 3;
      final start = (beat * _beatMs * sampleRate / 1000).round();
      _writeClick(samples, start, isAccent: isAccent);
    }

    final file = File(
      '${Directory.systemTemp.path}/vochord_latency_${DateTime.now().millisecondsSinceEpoch}.wav',
    );
    await WavCodec.write(file, PcmData(samples));
    return file;
  }

  void _writeClick(
    Int16List samples,
    int start, {
    required bool isAccent,
  }) {
    final sampleRate = AudioFormat.sampleRate;
    final length = (sampleRate * 0.055).round();
    final freq = isAccent ? 1760.0 : 880.0;
    final gain = isAccent ? 0.88 : 0.58;
    for (var i = 0; i < length && start + i < samples.length; i++) {
      final t = i / sampleRate;
      final env = math.exp(-i / (length * 0.24));
      final v = math.sin(2 * math.pi * freq * t) * env * gain;
      samples[start + i] =
          (v * 32767).round().clamp(-32768, 32767).toInt();
    }
  }

  @override
  Widget build(BuildContext context) {
    final measuring = _phase == _CalibrationPhase.measuring;
    return Scaffold(
      body: SafeArea(
        child: Stack(
          children: [
            ListView(
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 24),
              children: [
                Row(
                  children: [
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.arrow_back),
                    ),
                    const Expanded(
                      child: Text(
                        '延迟校准',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: _startMeasurement,
                      icon: const Icon(Icons.refresh),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                if (measuring) _buildMeasurePanel() else _buildVerifyPanel(),
              ],
            ),
            if (_loading)
              const Positioned.fill(
                child: ColoredBox(
                  color: Color(0x99FFFFFF),
                  child: Center(child: CircularProgressIndicator()),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildMeasurePanel() {
    final count = _offsetsByAccent.length;
    final position = _playPositionMs();
    final currentBar = (position ~/ (_beatMs * _beatsPerBar) + 1)
        .clamp(1, _bars)
        .toInt();
    return Column(
      children: [
        SoftCard(
          padding: const EdgeInsets.all(16),
          radius: 10,
          child: Column(
            children: [
              Row(
                children: [
                  const Icon(Icons.timer, color: SoftColors.mint),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      currentBar == 1 ? '第 1/4 次 · 先听一遍' : '第 $currentBar/4 次',
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  SoftPill(label: '$count/$_requiredTaps'),
                ],
              ),
              const SizedBox(height: 14),
              LinearProgressIndicator(
                value: count / _requiredTaps,
                minHeight: 8,
                borderRadius: BorderRadius.circular(8),
                backgroundColor: SoftColors.line,
                valueColor:
                    const AlwaysStoppedAnimation<Color>(SoftColors.mint),
              ),
              if (_message != null) ...[
                const SizedBox(height: 12),
                Text(
                  _message!,
                  style: const TextStyle(
                    color: SoftColors.coral,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 20),
        GestureDetector(
          onTap: _handleTapBeat,
          child: Container(
            height: 220,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _measureEnded ? SoftColors.line : SoftColors.text,
              borderRadius: BorderRadius.circular(18),
              boxShadow: const [
                BoxShadow(
                  color: SoftColors.shadow,
                  blurRadius: 22,
                  offset: Offset(0, 10),
                ),
              ],
            ),
            child: Text(
              _measureEnded
                  ? '点击不足'
                  : currentBar == 1
                      ? '先听一遍'
                      : '听到第 4 拍时点击',
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 24,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
        ),
        const SizedBox(height: 14),
        GradientActionButton(
          label: '重测',
          icon: Icons.refresh,
          onTap: _startMeasurement,
        ),
      ],
    );
  }

  Widget _buildVerifyPanel() {
    return Column(
      children: [
        AnimatedContainer(
          duration: const Duration(milliseconds: 70),
          height: 210,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _flashOn ? SoftColors.coral : SoftColors.text,
            borderRadius: BorderRadius.circular(18),
            boxShadow: [
              BoxShadow(
                color: (_flashOn ? SoftColors.coral : SoftColors.shadow)
                    .withValues(alpha: _flashOn ? 0.45 : 1),
                blurRadius: _flashOn ? 34 : 20,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: Text(
            _flashOn ? 'FLASH' : '验证第 4 拍',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 30,
              fontWeight: FontWeight.w900,
            ),
          ),
        ),
        const SizedBox(height: 16),
        SoftCard(
          padding: const EdgeInsets.all(16),
          radius: 10,
          child: Column(
            children: [
              Text(
                '检测延迟 ${_fmtSignedMs(_candidateLatencyMs)}',
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: _PlainActionButton(
                      label: '闪烁偏早',
                      icon: Icons.arrow_forward,
                      onTap: () => _adjustLatency(10),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _PlainActionButton(
                      label: '闪烁偏晚',
                      icon: Icons.arrow_back,
                      onTap: () => _adjustLatency(-10),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        GradientActionButton(
          label: '准确',
          icon: Icons.check,
          onTap: _applyLatency,
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _PlainActionButton(
                label: '重测',
                icon: Icons.refresh,
                onTap: _startMeasurement,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _PlainActionButton(
                label: '取消',
                icon: Icons.close,
                onTap: () => Navigator.pop(context),
              ),
            ),
          ],
        ),
      ],
    );
  }

  int _playPositionMs() {
    return _playClock?.elapsedMilliseconds ?? 0;
  }

  int get _validTapWindowMs {
    final halfBar = (_beatMs * _beatsPerBar / 2).round();
    return math.min(1200, halfBar);
  }
}

class _AccentHit {
  final int index;
  final int positionMs;
  final int diffMs;

  const _AccentHit(this.index, this.positionMs, this.diffMs);
}

class _PlainActionButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback? onTap;

  const _PlainActionButton({
    required this.label,
    required this.icon,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return SoftCard(
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      radius: 10,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 18),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
    );
  }
}

int _wrapMs(int value, int loopMs) {
  final mod = value % loopMs;
  return mod < 0 ? mod + loopMs : mod;
}

int _circularDistanceMs(int a, int b, int loopMs) {
  final diff = (a - b).abs();
  return math.min(diff, loopMs - diff);
}

String _fmtSignedMs(int ms) => ms > 0 ? '+${ms}ms' : '${ms}ms';
