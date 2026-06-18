import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../audio/audio_format.dart';
import '../../audio/wav_codec.dart';
import '../../l10n/app_localizations.dart';
import '../../models/project.dart';
import '../../models/track.dart';
import '../../services/mix_service.dart';
import '../../services/native_bridge.dart';
import '../../services/storage_service.dart';
import '../theme/app_theme.dart';
import '../theme/soft_widgets.dart';
import 'export_share_screen.dart';
import 'latency_calibration_screen.dart';

class ProjectScreen extends StatefulWidget {
  final String projectName;
  final StorageService storage;

  const ProjectScreen({
    super.key,
    required this.projectName,
    required this.storage,
  });

  @override
  State<ProjectScreen> createState() => _ProjectScreenState();
}

class _ProjectScreenState extends State<ProjectScreen> {
  Project? _project;
  bool _loading = true;
  bool _importing = false;
  bool _preparingPreview = false;
  bool _previewing = false;
  AudioPlayer? _previewPlayer;
  StreamSubscription<PlayerState>? _previewStateSub;
  StreamSubscription<double>? _importProgressSub;
  String? _expandedTrackId;
  final Map<String, List<double>> _trackWaveforms = {};

  bool _recording = false;
  double? _importProgress;
  bool _countingIn = false;
  int _countdownSeconds = 0;
  DateTime? _recordStart;
  int _elapsedMs = 0;
  int _amplitude = 0;
  String? _recordFileName;
  int _recordLatencyCompensationMs = 0;
  Timer? _meterTimer;
  Timer? _countdownTimer;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _meterTimer?.cancel();
    _countdownTimer?.cancel();
    unawaited(_importProgressSub?.cancel());
    unawaited(_previewStateSub?.cancel());
    unawaited(_previewPlayer?.dispose() ?? Future.value());
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final p = await widget.storage.loadProject(widget.projectName);
      if (!mounted) return;
      setState(() {
        _project = p;
        _loading = false;
      });
      unawaited(_loadTrackWaveforms(p));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('加载项目失败: $e')));
      Navigator.of(context).maybePop();
    }
  }

  Future<void> _toggleRecord() async {
    if (_countingIn) {
      _cancelCountIn();
    } else if (_recording) {
      await _stopRecord();
    } else {
      await _startCountIn();
    }
  }

  Future<void> _startCountIn() async {
    final p = _project;
    if (p == null || _countingIn || _recording) return;
    await _stopPreview();

    var status = await Permission.microphone.status;
    if (!status.isGranted) status = await Permission.microphone.request();
    if (!status.isGranted) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('需要麦克风权限才能录音')),
      );
      return;
    }

    setState(() {
      _countingIn = true;
      _countdownSeconds = 3;
    });

    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || !_countingIn) {
        timer.cancel();
        return;
      }
      if (_countdownSeconds <= 1) {
        timer.cancel();
        setState(() {
          _countingIn = false;
          _countdownSeconds = 0;
        });
        unawaited(_startRecord());
      } else {
        setState(() => _countdownSeconds -= 1);
      }
    });
  }

  void _cancelCountIn() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    if (!mounted) return;
    setState(() {
      _countingIn = false;
      _countdownSeconds = 0;
    });
  }

  Future<void> _startRecord() async {
    final p = _project;
    if (p == null) return;
    await _stopPreview();

    final ms = DateTime.now().millisecondsSinceEpoch;
    final fileName = 'rec_$ms.wav';
    final path = widget.storage.trackFile(p.name, fileName);

    String? referencePath;
    try {
      referencePath = await _buildRecordingReference(p);
    } catch (e) {
      debugPrint('参考混音失败，将无监听: $e');
    }
    final latencyCompensationMs =
        referencePath == null ? 0 : p.monitorLatencyCompensationMs;

    try {
      await NativeBridge.startRecording(path, referencePath: referencePath);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('无法开始录音: $e')));
      return;
    }

    setState(() {
      _recording = true;
      _recordStart = DateTime.now();
      _elapsedMs = 0;
      _amplitude = 0;
      _recordFileName = fileName;
      _recordLatencyCompensationMs = latencyCompensationMs;
    });

    if (referencePath != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('正在播放参考音轨，请戴耳机')),
      );
    }

    _meterTimer?.cancel();
    _meterTimer = Timer.periodic(const Duration(milliseconds: 80), (_) {
      if (!_recording || _recordStart == null) return;
      final elapsed = DateTime.now().difference(_recordStart!);
      NativeBridge.getAmplitude().then((a) {
        if (!mounted || !_recording) return;
        setState(() {
          _elapsedMs = elapsed.inMilliseconds;
          _amplitude = a;
        });
      });
    });
  }

  Future<void> _stopRecord() async {
    _meterTimer?.cancel();
    _meterTimer = null;
    final fileName = _recordFileName;
    final p = _project;
    Track? addedTrack;

    int durationMs = 0;
    try {
      final res = await NativeBridge.stopRecording();
      durationMs = res.durationMs;
    } catch (e) {
      if (!mounted) return;
      setState(() => _recording = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('录音结束失败: $e')));
      return;
    }

    if (p != null && fileName != null && durationMs > 0) {
      final count =
          p.tracks.where((t) => t.source == TrackSource.recorded).length + 1;
      final track = Track(
        id: fileName.replaceAll('.wav', ''),
        name: '录音 $count',
        fileName: fileName,
        durationMs: durationMs,
        latencyCompensationMs: _recordLatencyCompensationMs,
        source: TrackSource.recorded,
        createdAt: DateTime.now(),
      );
      p.tracks.add(track);
      addedTrack = track;
      try {
        await widget.storage.saveProject(p);
      } catch (e) {
        p.tracks.remove(track);
        addedTrack = null;
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('保存项目失败: $e')));
        }
      }
    }

    if (!mounted) return;
    setState(() {
      _recording = false;
      _recordStart = null;
      _elapsedMs = 0;
      _amplitude = 0;
      _recordFileName = null;
      _recordLatencyCompensationMs = 0;
    });
    if (p != null && addedTrack != null) {
      unawaited(_loadTrackWaveform(p, addedTrack));
    }
  }

  Future<void> _updateLatencyCompensation(int deltaMs) async {
    final p = _project;
    if (p == null || _recording || _countingIn || _importing) return;
    final next =
        (p.monitorLatencyCompensationMs + deltaMs).clamp(-1000, 1000).toInt();
    await _setLatencyCompensation(next);
  }

  Future<void> _setBpm(int value) async {
    final p = _project;
    if (p == null || _recording || _countingIn || _importing) return;
    await _stopPreview();
    final next = value.clamp(40, 240).toInt();
    if (next == p.bpm) return;
    setState(() => p.bpm = next);
    try {
      await widget.storage.saveProject(p);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('保存 BPM 失败: $e')));
    }
  }

  Future<void> _toggleMetronome(bool enabled) async {
    final p = _project;
    if (p == null || _recording || _countingIn || _importing) return;
    await _stopPreview();
    if (enabled == p.metronomeEnabled) return;
    setState(() => p.metronomeEnabled = enabled);
    try {
      await widget.storage.saveProject(p);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('保存节拍器失败: $e')));
    }
  }

  Future<void> _setTimeSignature(int beatsPerBar, int beatUnit) async {
    final p = _project;
    if (p == null || _recording || _countingIn || _importing) return;
    await _stopPreview();
    if (p.beatsPerBar == beatsPerBar && p.beatUnit == beatUnit) return;
    setState(() {
      p.beatsPerBar = beatsPerBar;
      p.beatUnit = beatUnit;
    });
    try {
      await widget.storage.saveProject(p);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('保存拍号失败: $e')));
    }
  }

  Future<void> _openTimeSignaturePicker(Project p) async {
    if (_recording || _countingIn || _importing) return;
    await _stopPreview();
    final selected = await showDialog<({int beats, int unit})>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('选择拍号'),
        children: [
          for (final item in const [
            (beats: 2, unit: 4),
            (beats: 3, unit: 4),
            (beats: 4, unit: 4),
            (beats: 6, unit: 8),
          ])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, item),
              child: Text(
                '${item.beats}/${item.unit}',
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
        ],
      ),
    );
    if (selected == null) return;
    await _setTimeSignature(selected.beats, selected.unit);
  }

  Future<void> _openTapTempo(Project p) async {
    if (_recording || _countingIn || _importing) return;
    await _stopPreview();
    final bpm = await showDialog<int>(
      context: context,
      builder: (ctx) => _TapTempoDialog(initialBpm: p.bpm),
    );
    if (bpm != null) await _setBpm(bpm);
  }

  Future<void> _setLatencyCompensation(int valueMs) async {
    final p = _project;
    if (p == null || _recording || _countingIn || _importing) return;
    await _stopPreview();
    final next = valueMs.clamp(-1000, 1000).toInt();
    if (next == p.monitorLatencyCompensationMs) return;
    setState(() {
      p.monitorLatencyCompensationMs = next;
    });
    try {
      await widget.storage.saveProject(p);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('保存延迟设置失败: $e')));
    }
  }

  Future<void> _openLatencyCalibration(Project p) async {
    if (_recording || _countingIn || _importing) return;
    await _stopPreview();
    final result = await Navigator.of(context).push<int>(
      MaterialPageRoute(
        builder: (_) => LatencyCalibrationScreen(
          bpm: p.bpm,
          initialLatencyMs: p.monitorLatencyCompensationMs,
        ),
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      p.monitorLatencyCompensationMs = result.clamp(-1000, 1000).toInt();
    });
    try {
      await widget.storage.saveProject(p);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('保存延迟设置失败: $e')));
    }
  }

  Future<void> _deleteTrack(Project p, Track track) async {
    if (_recording || _countingIn || _importing) return;
    await _stopPreview();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除音轨'),
        content: Text('确定删除「${track.name}」吗？音频文件也会一起删除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除',
                style: TextStyle(color: SoftColors.danger)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final index = p.tracks.indexWhere((t) => t.id == track.id);
    if (index < 0) return;
    final removed = p.tracks.removeAt(index);
    setState(() {
      if (_expandedTrackId == removed.id) _expandedTrackId = null;
      _trackWaveforms.remove(removed.id);
    });

    try {
      await widget.storage.saveProject(p);
    } catch (e) {
      p.tracks.insert(index, removed);
      if (!mounted) return;
      setState(() {});
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('删除音轨失败: $e')));
      return;
    }

    try {
      final file = File(widget.storage.trackFile(p.name, removed.fileName));
      if (await file.exists()) await file.delete();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('音轨已移除，文件删除失败: $e')));
    }
  }

  Future<void> _updateTrackLatencyDelta(
    Project p,
    Track track,
    int deltaMs,
  ) async {
    if (_recording || _countingIn || _importing) return;
    await _stopPreview();
    track.latencyCompensationMs =
        (track.latencyCompensationMs + deltaMs).clamp(-1000, 1000).toInt();
    setState(() {});
    try {
      await widget.storage.saveProject(p);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('保存音轨延迟失败: $e')));
    }
  }

  Future<void> _setTrackVolume(
    Project p,
    Track track,
    double volume,
  ) async {
    if (_recording || _countingIn || _importing) return;
    track.volume = volume.clamp(0.0, 3.0).toDouble();
    setState(() {});
    try {
      await widget.storage.saveProject(p);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('保存音轨响度失败: $e')));
    }
  }

  Future<void> _loadTrackWaveforms(Project p) async {
    for (final track in List<Track>.of(p.tracks)) {
      if (_trackWaveforms.containsKey(track.id)) continue;
      unawaited(_loadTrackWaveform(p, track));
    }
  }

  Future<void> _loadTrackWaveform(Project p, Track track) async {
    try {
      final file = File(widget.storage.trackFile(p.name, track.fileName));
      if (!await file.exists()) return;
      final pcm = await WavCodec.read(file);
      final peaks = _buildWaveformPeaks(pcm.samples, bins: 96);
      if (!mounted) return;
      setState(() => _trackWaveforms[track.id] = peaks);
    } catch (e) {
      debugPrint('读取音轨波形失败 ${track.name}: $e');
      if (!mounted) return;
      setState(() => _trackWaveforms[track.id] = const []);
    }
  }

  List<double> _buildWaveformPeaks(Int16List samples, {required int bins}) {
    if (samples.isEmpty || bins <= 0) return const [];
    final peaks = List<double>.filled(bins, 0);
    for (var bin = 0; bin < bins; bin++) {
      final start = (bin * samples.length / bins).floor();
      var end = (((bin + 1) * samples.length / bins).floor())
          .clamp(start + 1, samples.length)
          .toInt();
      if (end <= start) {
        end = (start + 1).clamp(0, samples.length).toInt();
      }
      var peak = 0;
      for (var i = start; i < end; i++) {
        final value = samples[i];
        final abs = value < 0 ? -value : value;
        if (abs > peak) peak = abs;
      }
      peaks[bin] = (peak / 32768).clamp(0.0, 1.0).toDouble();
    }
    return peaks;
  }

  AudioPlayer _ensurePreviewPlayer() {
    final existing = _previewPlayer;
    if (existing != null) return existing;
    final player = AudioPlayer();
    _previewStateSub = player.playerStateStream.listen((state) {
      if (state.processingState != ProcessingState.completed) return;
      unawaited(_resetCompletedPreview(player));
    });
    _previewPlayer = player;
    return player;
  }

  Future<void> _resetCompletedPreview(AudioPlayer player) async {
    if (mounted) setState(() => _previewing = false);
    try {
      await player.pause();
      await player.seek(Duration.zero);
    } catch (e) {
      debugPrint('预览播放完成后重置失败: $e');
    }
  }

  Future<void> _togglePreview(Project p) async {
    if (_previewing || _preparingPreview) {
      await _stopPreview();
    } else {
      await _startPreview(p);
    }
  }

  Future<void> _startPreview(Project p) async {
    if (_recording || _countingIn || _preparingPreview || _importing) return;
    setState(() => _preparingPreview = true);
    try {
      final out = File('${Directory.systemTemp.path}/vh_preview.wav');
      final written = await MixService.writeMix(p, widget.storage, out);
      if (written == null) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('没有可预览的音轨')),
        );
        return;
      }
      final player = _ensurePreviewPlayer();
      await player.stop();
      await player.setFilePath(written.path);
      if (!mounted) return;
      setState(() {
        _preparingPreview = false;
        _previewing = true;
      });
      unawaited(player.play().catchError((Object e) {
        if (!mounted) return;
        setState(() => _previewing = false);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('播放失败: $e')));
      }));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('预览失败: $e')));
    } finally {
      if (mounted && _preparingPreview) {
        setState(() => _preparingPreview = false);
      }
    }
  }

  Future<void> _stopPreview() async {
    final player = _previewPlayer;
    if (player != null) {
      await player.stop();
      await player.seek(Duration.zero);
    }
    if (!mounted) return;
    setState(() {
      _preparingPreview = false;
      _previewing = false;
    });
  }

  Future<void> _importAudio(Project p) async {
    if (_importing || _recording || _countingIn) return;
    await _stopPreview();
    await _importProgressSub?.cancel();
    _importProgressSub = NativeBridge.importProgress.listen((progress) {
      if (!mounted || !_importing) return;
      setState(() => _importProgress = progress);
    });
    setState(() {
      _importing = true;
      _importProgress = 0;
    });
    try {
      const audioGroup = XTypeGroup(
        label: 'Audio',
        extensions: ['wav', 'mp3', 'm4a', 'aac', 'flac', 'ogg'],
        mimeTypes: [
          'audio/wav',
          'audio/x-wav',
          'audio/mpeg',
          'audio/mp4',
          'audio/aac',
          'audio/flac',
          'audio/ogg',
        ],
      );
      final picked = await openFile(
        acceptedTypeGroups: const [audioGroup],
        confirmButtonText: '导入',
      );
      if (picked == null) return;

      final ms = DateTime.now().millisecondsSinceEpoch;
      final fileName = 'import_$ms.wav';
      final out = File(widget.storage.trackFile(p.name, fileName));
      await out.parent.create(recursive: true);
      final durationMs = await _writeImportedAudio(picked, out);
      if (mounted) setState(() => _importProgress = 1);

      final importedCount =
          p.tracks.where((t) => t.source == TrackSource.imported).length + 1;
      final displayName = _stripAudioExtension(picked.name.trim()).isEmpty
          ? '导入 $importedCount'
          : _stripAudioExtension(picked.name.trim());
      final track = Track(
        id: fileName.replaceAll('.wav', ''),
        name: displayName,
        fileName: fileName,
        durationMs: durationMs,
        source: TrackSource.imported,
        createdAt: DateTime.now(),
      );

      p.tracks.add(track);
      try {
        await widget.storage.saveProject(p);
      } catch (_) {
        p.tracks.remove(track);
        if (await out.exists()) await out.delete();
        rethrow;
      }

      if (!mounted) return;
      setState(() {});
      unawaited(_loadTrackWaveform(p, track));
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('已导入: ${track.name}')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导入失败：暂不支持该音频格式或文件已损坏。$e')),
      );
    } finally {
      await _importProgressSub?.cancel();
      _importProgressSub = null;
      if (mounted) {
        setState(() {
          _importing = false;
          _importProgress = null;
        });
      }
    }
  }

  Future<int> _writeImportedAudio(XFile picked, File out) async {
    try {
      if (mounted) setState(() => _importProgress = 0.1);
      final pcm = WavCodec.readBytes(await picked.readAsBytes());
      if (mounted) setState(() => _importProgress = 0.65);
      await WavCodec.write(out, pcm);
      if (mounted) setState(() => _importProgress = 0.95);
      return pcm.durationMs;
    } catch (e) {
      debugPrint('Dart WAV 导入失败，尝试原生解码: $e');
      if (mounted) setState(() => _importProgress = 0.05);
    }

    final tempInput = await _materializeImportInput(picked);
    try {
      final converted = await NativeBridge.convertAudioToWav(
        tempInput.path,
        out.path,
      );
      return converted.durationMs;
    } catch (_) {
      if (await out.exists()) await out.delete();
      rethrow;
    } finally {
      if (tempInput.path != picked.path && await tempInput.exists()) {
        await tempInput.delete();
      }
    }
  }

  Future<File> _materializeImportInput(XFile picked) async {
    final inputPath = picked.path;
    if (inputPath.isNotEmpty && await File(inputPath).exists()) {
      return File(inputPath);
    }

    final extension =
        RegExp(r'\.[a-zA-Z0-9]+$').firstMatch(picked.name)?.group(0) ??
            '.audio';
    final safeName =
        'vochord_import_${DateTime.now().millisecondsSinceEpoch}$extension';
    final temp = File('${Directory.systemTemp.path}/$safeName');
    await temp.writeAsBytes(await picked.readAsBytes(), flush: true);
    return temp;
  }

  Future<String?> _buildRecordingReference(Project p) async {
    if (p.tracks.isEmpty && !p.metronomeEnabled) return null;

    PcmData? mix;
    if (p.tracks.isNotEmpty) {
      mix = await MixService.buildMix(p, widget.storage);
    }

    final pcms = <PcmData>[];
    if (mix != null && mix.samples.isNotEmpty) pcms.add(mix);

    if (p.metronomeEnabled) {
      final durationMs = math.max(mix?.durationMs ?? 0, 180000);
      pcms.add(_buildMetronomePcm(p, durationMs));
    }

    if (pcms.isEmpty) return null;
    final reference = pcms.length == 1 ? pcms.first : WavCodec.mix(pcms);
    if (reference.samples.isEmpty) return null;

    final outFile = File('${Directory.systemTemp.path}/vh_reference.wav');
    await WavCodec.write(outFile, reference);
    return outFile.path;
  }

  PcmData _buildMetronomePcm(Project project, int durationMs) {
    final safeBpm = project.bpm.clamp(40, 240).toInt();
    final beatsPerBar = project.beatsPerBar.clamp(1, 12).toInt();
    final beatUnit = project.beatUnit.clamp(1, 16).toInt();
    final beatMs = (60000 / safeBpm * 4 / beatUnit).round();
    final totalSamples =
        (durationMs * AudioFormat.sampleRate / 1000).ceil();
    final samples = Int16List(totalSamples);
    for (var beat = 0; beat * beatMs < durationMs; beat++) {
      final beatInBar = beat % beatsPerBar;
      final isAccent = beatInBar == 0;
      final isSecondaryAccent =
          beatsPerBar == 6 && beatUnit == 8 && beatInBar == 3;
      final start =
          (beat * beatMs * AudioFormat.sampleRate / 1000).round();
      _writeMetronomeClick(
        samples,
        start,
        isAccent: isAccent,
        isSecondaryAccent: isSecondaryAccent,
      );
    }
    return PcmData(samples);
  }

  void _writeMetronomeClick(
    Int16List samples,
    int start, {
    required bool isAccent,
    bool isSecondaryAccent = false,
  }) {
    final sampleRate = AudioFormat.sampleRate;
    final length = (sampleRate * 0.045).round();
    final freq = isAccent
        ? 1600.0
        : isSecondaryAccent
            ? 1220.0
            : 920.0;
    final gain = isAccent
        ? 0.72
        : isSecondaryAccent
            ? 0.56
            : 0.46;
    for (var i = 0; i < length && start + i < samples.length; i++) {
      final t = i / sampleRate;
      final env = math.exp(-i / (length * 0.25));
      final v = math.sin(2 * math.pi * freq * t) * env * gain;
      samples[start + i] =
          (v * 32767).round().clamp(-32768, 32767).toInt();
    }
  }

  void _openExport(Project p) {
    if (p.tracks.isEmpty || _recording || _countingIn || _importing) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ExportShareScreen(project: p, storage: widget.storage),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = _project;
    return PopScope(
      canPop: !_recording && !_countingIn,
      child: Scaffold(
        body: SafeArea(
          child: _loading || p == null
              ? const Center(child: CircularProgressIndicator())
              : Stack(
                  children: [
                    Column(
                      children: [
                        Expanded(
                          child: ListView(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                            children: [
                              _TopBar(
                                project: p,
                                locked:
                                    _recording || _countingIn || _importing,
                                onMetronomeChanged: _toggleMetronome,
                              ),
                              const SizedBox(height: 14),
                              _TrackList(
                                project: p,
                                locked:
                                    _recording || _countingIn || _importing,
                                expandedTrackId: _expandedTrackId,
                                waveforms: _trackWaveforms,
                                onToggleActions: (track) {
                                  setState(() {
                                    _expandedTrackId =
                                        _expandedTrackId == track.id
                                            ? null
                                            : track.id;
                                  });
                                },
                                onLatencyDelta: _updateTrackLatencyDelta,
                                onVolumeChanged: _setTrackVolume,
                                onDelete: _deleteTrack,
                              ),
                            ],
                          ),
                        ),
                        if (p.metronomeEnabled)
                          _TempoDock(
                            project: p,
                            locked: _recording || _countingIn || _importing,
                            onBpmDelta: (delta) => _setBpm(p.bpm + delta),
                            onTapTempo: () => _openTapTempo(p),
                            onTimeSignature: () => _openTimeSignaturePicker(p),
                          ),
                        _LatencyDock(
                          project: p,
                          locked: _recording || _countingIn || _importing,
                          onDelta: _updateLatencyCompensation,
                          onSet: _setLatencyCompensation,
                          onCalibrate: () => _openLatencyCalibration(p),
                        ),
                        _TransportBar(
                          project: p,
                          importing: _importing,
                          importProgress: _importProgress,
                          recording: _recording,
                          countingIn: _countingIn,
                          previewing: _previewing,
                          preparingPreview: _preparingPreview,
                          onImport: () => _importAudio(p),
                          onRecord: _toggleRecord,
                          onPreview: () => _togglePreview(p),
                          onExport: () => _openExport(p),
                        ),
                      ],
                    ),
                    if (_recording)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: Align(
                            alignment: const Alignment(0, -0.12),
                            child: Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 28),
                              child: _RecordingMeter(
                                elapsedMs: _elapsedMs,
                                amplitude: _amplitude,
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (_importing)
                      Positioned(
                        left: 18,
                        right: 18,
                        bottom: p.metronomeEnabled ? 126 : 76,
                        child: _ImportProgressCard(progress: _importProgress),
                      ),
                    if (_countingIn)
                      _CountInOverlay(
                        seconds: _countdownSeconds,
                        onCancel: _cancelCountIn,
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  final Project project;
  final bool locked;
  final ValueChanged<bool> onMetronomeChanged;

  const _TopBar({
    required this.project,
    required this.locked,
    required this.onMetronomeChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        IconButton(
          onPressed: locked ? null : () => Navigator.of(context).pop(),
          icon: const Icon(Icons.arrow_back),
        ),
        const SizedBox(width: 4),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                project.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 2),
              Text('${project.tracks.length} 条音轨',
                  style: const TextStyle(
                    color: SoftColors.textMuted,
                    fontSize: 13,
                  )),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Tooltip(
          message: '节拍器',
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.music_note,
                color: project.metronomeEnabled
                    ? SoftColors.blue
                    : SoftColors.textMuted,
                size: 20,
              ),
              Transform.scale(
                scale: 0.76,
                child: Switch(
                  value: project.metronomeEnabled,
                  onChanged: locked ? null : onMetronomeChanged,
                  activeThumbColor: SoftColors.blue,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _TrackList extends StatelessWidget {
  final Project project;
  final bool locked;
  final String? expandedTrackId;
  final Map<String, List<double>> waveforms;
  final ValueChanged<Track> onToggleActions;
  final Future<void> Function(Project project, Track track, int deltaMs)
      onLatencyDelta;
  final Future<void> Function(Project project, Track track, double volume)
      onVolumeChanged;
  final Future<void> Function(Project project, Track track) onDelete;

  const _TrackList({
    required this.project,
    required this.locked,
    required this.expandedTrackId,
    required this.waveforms,
    required this.onToggleActions,
    required this.onLatencyDelta,
    required this.onVolumeChanged,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    if (project.tracks.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: 70),
        child: Center(
          child: Text(
            AppLocalizations.of(context).emptyHint,
            textAlign: TextAlign.center,
            style: const TextStyle(color: SoftColors.textMuted),
          ),
        ),
      );
    }
    return Column(
      children: [
        for (var i = 0; i < project.tracks.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Dismissible(
              key: ValueKey(project.tracks[i].id),
              direction: locked
                  ? DismissDirection.none
                  : DismissDirection.endToStart,
              confirmDismiss: (_) async {
                await onDelete(project, project.tracks[i]);
                return false;
              },
              background: const SizedBox.shrink(),
              secondaryBackground: Container(
                alignment: Alignment.centerRight,
                padding: const EdgeInsets.only(right: 18),
                decoration: BoxDecoration(
                  color: SoftColors.danger.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.delete_outline,
                  color: SoftColors.danger,
                  size: 26,
                ),
              ),
              child: Column(
                children: [
                  _TrackCard(
                    track: project.tracks[i],
                    index: i,
                    waveform: waveforms[project.tracks[i].id],
                    locked: locked,
                    expanded: expandedTrackId == project.tracks[i].id,
                    onMore: () => onToggleActions(project.tracks[i]),
                  ),
                  if (expandedTrackId == project.tracks[i].id) ...[
                    const SizedBox(height: 8),
                    _TrackActionsCard(
                      track: project.tracks[i],
                      locked: locked,
                      onLatencyDelta: (delta) {
                        unawaited(
                          onLatencyDelta(project, project.tracks[i], delta),
                        );
                      },
                      onVolumeChanged: (volume) {
                        unawaited(
                          onVolumeChanged(project, project.tracks[i], volume),
                        );
                      },
                      onDelete: () {
                        unawaited(onDelete(project, project.tracks[i]));
                      },
                    ),
                  ],
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _TrackCard extends StatelessWidget {
  final Track track;
  final int index;
  final List<double>? waveform;
  final bool locked;
  final bool expanded;
  final VoidCallback onMore;

  const _TrackCard({
    required this.track,
    required this.index,
    required this.waveform,
    required this.locked,
    required this.expanded,
    required this.onMore,
  });

  @override
  Widget build(BuildContext context) {
    final accent = trackAccent(index);
    return SoftCard(
      padding: EdgeInsets.zero,
      borderColor: null,
      radius: 10,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Stack(
          children: [
            if (waveform != null && waveform!.isNotEmpty)
              Positioned.fill(
                left: 58,
                right: 42,
                child: IgnorePointer(
                  child: CustomPaint(
                    painter: _TrackWaveformPainter(
                      peaks: waveform!,
                      color: accent,
                    ),
                  ),
                ),
              ),
            IntrinsicHeight(
              child: Row(
                children: [
                  Container(
                    width: 6,
                    decoration: BoxDecoration(
                      color: accent,
                      borderRadius: const BorderRadius.horizontal(
                        left: Radius.circular(10),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 9, 6, 9),
                      child: Row(
                        children: [
                          Container(
                            width: 34,
                            height: 34,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: accent.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              '${index + 1}',
                              style: TextStyle(
                                color: accent,
                                fontWeight: FontWeight.w900,
                                fontSize: 15,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              track.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            _fmtMs(track.durationMs),
                            style: const TextStyle(
                              color: SoftColors.textMuted,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          IconButton(
                            onPressed: locked ? null : onMore,
                            icon: Icon(
                              expanded ? Icons.expand_less : Icons.more_horiz,
                            ),
                            color: expanded
                                ? SoftColors.blue
                                : SoftColors.textMuted,
                            visualDensity: VisualDensity.compact,
                            iconSize: 22,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (track.latencyCompensationMs != 0)
              Positioned(
                left: 62,
                bottom: 4,
                child: IgnorePointer(
                  child: Text(
                    _fmtSignedMs(track.latencyCompensationMs),
                    style: TextStyle(
                      color: SoftColors.textMuted.withValues(alpha: 0.62),
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _TrackWaveformPainter extends CustomPainter {
  final List<double> peaks;
  final Color color;

  const _TrackWaveformPainter({
    required this.peaks,
    required this.color,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (peaks.isEmpty || size.width <= 0 || size.height <= 0) return;
    final centerY = size.height / 2;
    final maxHeight = size.height * 0.36;
    final step = size.width / peaks.length;
    final paint = Paint()
      ..color = color.withValues(alpha: 0.18)
      ..strokeWidth = math.max(1.2, step * 0.42)
      ..strokeCap = StrokeCap.round;

    for (var i = 0; i < peaks.length; i++) {
      final peak = peaks[i].clamp(0.02, 1.0).toDouble();
      final x = i * step + step / 2;
      final half = peak * maxHeight;
      canvas.drawLine(
        Offset(x, centerY - half),
        Offset(x, centerY + half),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _TrackWaveformPainter oldDelegate) {
    return oldDelegate.peaks != peaks || oldDelegate.color != color;
  }
}

class _TrackActionsCard extends StatelessWidget {
  final Track track;
  final bool locked;
  final ValueChanged<int> onLatencyDelta;
  final ValueChanged<double> onVolumeChanged;
  final VoidCallback onDelete;

  const _TrackActionsCard({
    required this.track,
    required this.locked,
    required this.onLatencyDelta,
    required this.onVolumeChanged,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    return SoftCard(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      radius: 10,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.tune, size: 16, color: SoftColors.blue),
              const SizedBox(width: 6),
              const Text(
                '延迟',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900),
              ),
              const Spacer(),
              _MiniActionIcon(
                icon: Icons.remove,
                onTap: locked ? null : () => onLatencyDelta(-10),
              ),
              SizedBox(
                width: 62,
                child: Text(
                  _fmtSignedMs(track.latencyCompensationMs),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w900,
                    color: SoftColors.purple,
                  ),
                ),
              ),
              _MiniActionIcon(
                icon: Icons.add,
                onTap: locked ? null : () => onLatencyDelta(10),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              const Icon(Icons.graphic_eq, size: 16, color: SoftColors.blue),
              const SizedBox(width: 6),
              const Text(
                '响度',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 2.5,
                    thumbShape:
                        const RoundSliderThumbShape(enabledThumbRadius: 6),
                    overlayShape:
                        const RoundSliderOverlayShape(overlayRadius: 12),
                  ),
                  child: Slider(
                    value: track.volume.clamp(0.0, 3.0).toDouble(),
                    min: 0,
                    max: 3,
                    divisions: 30,
                    label: '${(track.volume * 100).round()}%',
                    onChanged: locked ? null : onVolumeChanged,
                  ),
                ),
              ),
              SizedBox(
                width: 48,
                child: Text(
                  '${(track.volume * 100).round()}%',
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                    color: SoftColors.textMuted,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerRight,
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: locked ? null : onDelete,
              child: Container(
                height: 30,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: SoftColors.danger.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.delete_outline,
                      size: 16,
                      color: SoftColors.danger,
                    ),
                    SizedBox(width: 6),
                    Text(
                      '删除',
                      style: TextStyle(
                        color: SoftColors.danger,
                        fontSize: 12,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniActionIcon extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onTap;

  const _MiniActionIcon({
    required this.icon,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 28,
      height: 28,
      child: IconButton(
        padding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        icon: Icon(icon, size: 16),
        color: SoftColors.blue,
        onPressed: onTap,
      ),
    );
  }
}

class _TempoDock extends StatelessWidget {
  final Project project;
  final bool locked;
  final ValueChanged<int> onBpmDelta;
  final VoidCallback onTapTempo;
  final VoidCallback onTimeSignature;

  const _TempoDock({
    required this.project,
    required this.locked,
    required this.onBpmDelta,
    required this.onTapTempo,
    required this.onTimeSignature,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: SoftCard(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        radius: 10,
        child: Row(
          children: [
            const Icon(Icons.speed, color: SoftColors.blue, size: 20),
            const SizedBox(width: 7),
            Text(
              'BPM ${project.bpm}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: SoftColors.blue,
              ),
            ),
            const SizedBox(width: 8),
            _TimeSignatureButton(
              beatsPerBar: project.beatsPerBar,
              beatUnit: project.beatUnit,
              onTap: locked ? null : onTimeSignature,
            ),
            const Spacer(),
            SizedBox(
              width: 144,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  _DockIconButton(
                    tooltip: '点拍',
                    icon: Icons.touch_app,
                    onPressed: locked ? null : onTapTempo,
                  ),
                  _DockIconButton(
                    icon: Icons.remove,
                    onPressed: locked ? null : () => onBpmDelta(-1),
                  ),
                  _DockValueBox(text: '${project.bpm}'),
                  _DockIconButton(
                    icon: Icons.add,
                    onPressed: locked ? null : () => onBpmDelta(1),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TimeSignatureButton extends StatelessWidget {
  final int beatsPerBar;
  final int beatUnit;
  final VoidCallback? onTap;

  const _TimeSignatureButton({
    required this.beatsPerBar,
    required this.beatUnit,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: '拍号',
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Container(
          width: 30,
          height: 34,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: SoftColors.blueSoft,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                '$beatsPerBar',
                style: const TextStyle(
                  height: 0.9,
                  fontSize: 12,
                  fontWeight: FontWeight.w900,
                  color: SoftColors.blue,
                ),
              ),
              Container(
                width: 14,
                height: 1.4,
                margin: const EdgeInsets.symmetric(vertical: 1.5),
                color: SoftColors.blue,
              ),
              Text(
                '$beatUnit',
                style: const TextStyle(
                  height: 0.9,
                  fontSize: 12,
                  fontWeight: FontWeight.w900,
                  color: SoftColors.blue,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DockIconButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;

  const _DockIconButton({
    required this.icon,
    this.onPressed,
    this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 32,
      height: 34,
      child: IconButton(
        tooltip: tooltip,
        padding: EdgeInsets.zero,
        onPressed: onPressed,
        icon: Icon(icon, size: 20),
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}

class _DockValueBox extends StatelessWidget {
  final String text;
  final VoidCallback? onTap;
  final String? tooltip;

  const _DockValueBox({
    required this.text,
    this.onTap,
    this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    final child = InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: SizedBox(
        width: 48,
        height: 34,
        child: Center(
          child: Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w900,
            ),
          ),
        ),
      ),
    );
    if (tooltip == null) return child;
    return Tooltip(message: tooltip!, child: child);
  }
}

class _TapTempoDialog extends StatefulWidget {
  final int initialBpm;

  const _TapTempoDialog({required this.initialBpm});

  @override
  State<_TapTempoDialog> createState() => _TapTempoDialogState();
}

class _TapTempoDialogState extends State<_TapTempoDialog> {
  final List<int> _tapTimes = [];
  int? _detectedBpm;

  void _tap() {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_tapTimes.isNotEmpty && now - _tapTimes.last > 2500) {
      _tapTimes.clear();
      _detectedBpm = null;
    }
    _tapTimes.add(now);
    if (_tapTimes.length > 8) _tapTimes.removeAt(0);
    if (_tapTimes.length >= 2) {
      final intervals = <int>[];
      for (var i = 1; i < _tapTimes.length; i++) {
        intervals.add(_tapTimes[i] - _tapTimes[i - 1]);
      }
      final avg = intervals.reduce((a, b) => a + b) / intervals.length;
      _detectedBpm = (60000 / avg).round().clamp(40, 240).toInt();
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final bpm = _detectedBpm ?? widget.initialBpm;
    return AlertDialog(
      title: const Text('点拍设定 BPM'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$bpm',
            style: const TextStyle(
              fontSize: 44,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 12),
          InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: _tap,
            child: Container(
              height: 120,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: SoftColors.text,
                borderRadius: BorderRadius.circular(18),
              ),
              child: Text(
                _tapTimes.length < 2 ? '跟着节拍点击' : '${_tapTimes.length} 次',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: _detectedBpm == null
              ? null
              : () => Navigator.pop(context, _detectedBpm),
          child: const Text('应用'),
        ),
      ],
    );
  }
}

class _LatencyDock extends StatelessWidget {
  final Project project;
  final bool locked;
  final ValueChanged<int> onDelta;
  final ValueChanged<int> onSet;
  final VoidCallback onCalibrate;

  const _LatencyDock({
    required this.project,
    required this.locked,
    required this.onDelta,
    required this.onSet,
    required this.onCalibrate,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: SoftCard(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        radius: 10,
        child: Row(
          children: [
            const Icon(Icons.headphones, color: SoftColors.mint, size: 20),
            const SizedBox(width: 7),
            Text(
              '延迟 ${_fmtSignedMs(project.monitorLatencyCompensationMs)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: SoftColors.mint,
              ),
            ),
            const Spacer(),
            SizedBox(
              width: 144,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  _DockIconButton(
                    tooltip: '校准',
                    icon: Icons.tune,
                    onPressed: locked ? null : onCalibrate,
                  ),
                  _DockIconButton(
                    icon: Icons.remove,
                    onPressed: locked ? null : () => onDelta(-10),
                  ),
                  _DockValueBox(
                    text: '${project.monitorLatencyCompensationMs}',
                    tooltip: '输入延迟',
                    onTap: locked ? null : () => _showLatencyInput(context),
                  ),
                  _DockIconButton(
                    icon: Icons.add,
                    onPressed: locked ? null : () => onDelta(10),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showLatencyInput(BuildContext context) async {
    final controller = TextEditingController(
      text: project.monitorLatencyCompensationMs.toString(),
    );
    try {
      final value = await showDialog<int>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('输入延迟'),
          content: TextField(
            controller: controller,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(
              signed: true,
            ),
            decoration: const InputDecoration(
              suffixText: 'ms',
              hintText: '-1000 到 1000',
            ),
            onSubmitted: (text) {
              final parsed = int.tryParse(text.trim());
              if (parsed != null) Navigator.pop(ctx, parsed);
            },
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () {
                final parsed = int.tryParse(controller.text.trim());
                if (parsed != null) Navigator.pop(ctx, parsed);
              },
              child: const Text('确定'),
            ),
          ],
        ),
      );
      if (value != null) onSet(value);
    } finally {
      controller.dispose();
    }
  }
}

class _TransportBar extends StatelessWidget {
  final Project project;
  final bool importing;
  final double? importProgress;
  final bool recording;
  final bool countingIn;
  final bool previewing;
  final bool preparingPreview;
  final VoidCallback onImport;
  final VoidCallback onRecord;
  final VoidCallback onPreview;
  final VoidCallback onExport;

  const _TransportBar({
    required this.project,
    required this.importing,
    required this.importProgress,
    required this.recording,
    required this.countingIn,
    required this.previewing,
    required this.preparingPreview,
    required this.onImport,
    required this.onRecord,
    required this.onPreview,
    required this.onExport,
  });

  @override
  Widget build(BuildContext context) {
    final hasTracks = project.tracks.isNotEmpty;
    final locked = importing || countingIn;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: SoftCard(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        radius: 10,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            _TransportAction(
              icon: Icons.file_download_outlined,
              label: importing ? _progressLabel(importProgress) : '导入',
              onTap: locked || recording ? null : onImport,
            ),
            const SizedBox(width: 6),
            _TransportAction(
              icon: previewing ? Icons.stop : Icons.play_arrow,
              label: preparingPreview ? '准备' : (previewing ? '停止' : '预览'),
              onTap: !hasTracks || locked || recording ? null : onPreview,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  InkWell(
                    borderRadius: BorderRadius.circular(28),
                    onTap: importing ? null : onRecord,
                    child: Container(
                      width: 56,
                      height: 56,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: const LinearGradient(
                          colors: [Color(0xFFFF7A75), Color(0xFFFF3F8F)],
                        ),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x33FF4F7A),
                            blurRadius: 30,
                            offset: Offset(0, 12),
                          ),
                        ],
                        border: Border.all(color: Colors.white, width: 4),
                      ),
                      child: Icon(
                        countingIn
                            ? Icons.close
                            : recording
                                ? Icons.stop
                                : Icons.mic,
                        color: Colors.white,
                        size: 28,
                      ),
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    countingIn ? '取消' : (recording ? '停止' : '点击录制'),
                    style: const TextStyle(
                      color: SoftColors.textMuted,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            _TransportAction(
              icon: Icons.ios_share,
              label: '导出',
              onTap: !hasTracks || locked || recording ? null : onExport,
            ),
          ],
        ),
      ),
    );
  }
}

class _ImportProgressCard extends StatelessWidget {
  final double? progress;

  const _ImportProgressCard({required this.progress});

  @override
  Widget build(BuildContext context) {
    final value = (progress ?? 0).clamp(0.0, 1.0).toDouble();
    return SoftCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      color: SoftColors.text,
      radius: 10,
      child: Row(
        children: [
          const Icon(Icons.file_download_outlined, color: SoftColors.mint),
          const SizedBox(width: 10),
          Text(
            '导入 ${_progressPercent(value)}',
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                minHeight: 7,
                value: value <= 0 ? null : value,
                backgroundColor: Colors.white12,
                valueColor:
                    const AlwaysStoppedAnimation<Color>(SoftColors.mint),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TransportAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  const _TransportAction({
    required this.icon,
    required this.label,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: SizedBox(
        width: 54,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: enabled ? SoftColors.cardAlt : SoftColors.line,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon,
                  color: enabled ? SoftColors.text : SoftColors.textMuted,
                  size: 22),
            ),
            const SizedBox(height: 4),
            Text(label,
                style: TextStyle(
                  color: enabled ? SoftColors.text : SoftColors.textMuted,
                  fontWeight: FontWeight.w800,
                  fontSize: 12,
                )),
          ],
        ),
      ),
    );
  }
}

class _RecordingMeter extends StatelessWidget {
  final int elapsedMs;
  final int amplitude;

  const _RecordingMeter({
    required this.elapsedMs,
    required this.amplitude,
  });

  @override
  Widget build(BuildContext context) {
    final level = (amplitude / 32767).clamp(0.04, 1.0).toDouble();
    return SoftCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      color: SoftColors.text,
      radius: 10,
      child: Row(
        children: [
          const Icon(Icons.fiber_manual_record, color: SoftColors.coral),
          const SizedBox(width: 10),
          Text('REC ${_fmtMs(elapsedMs)}',
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w900,
              )),
          const SizedBox(width: 14),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                minHeight: 7,
                value: level,
                backgroundColor: Colors.white12,
                valueColor:
                    const AlwaysStoppedAnimation<Color>(SoftColors.coral),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CountInOverlay extends StatelessWidget {
  final int seconds;
  final VoidCallback onCancel;

  const _CountInOverlay({
    required this.seconds,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: Container(
        color: Colors.white.withValues(alpha: 0.78),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '$seconds',
                style: const TextStyle(
                  fontSize: 112,
                  height: 0.92,
                  fontWeight: FontWeight.w900,
                  color: SoftColors.coral,
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'READY',
                style: TextStyle(
                  color: SoftColors.textMuted,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 28),
              TextButton.icon(
                onPressed: onCancel,
                icon: const Icon(Icons.close),
                label: const Text('取消录音'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _fmtMs(int ms) {
  final s = ms ~/ 1000;
  final m = s ~/ 60;
  return '$m:${(s % 60).toString().padLeft(2, '0')}';
}

String _fmtSignedMs(int ms) => ms > 0 ? '+${ms}ms' : '${ms}ms';

String _progressLabel(double? progress) =>
    progress == null ? '导入中' : _progressPercent(progress);

String _progressPercent(double progress) {
  final percent = (progress.clamp(0.0, 1.0) * 100).round();
  return '$percent%';
}

String _stripAudioExtension(String name) {
  return name.replaceFirst(
    RegExp(r'\.(wav|mp3|m4a|aac|flac|ogg)$', caseSensitive: false),
    '',
  );
}
