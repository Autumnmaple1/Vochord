import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';

import '../../audio/wav_codec.dart';
import '../../l10n/app_localizations.dart';
import '../../models/project.dart';
import '../../services/mix_service.dart';
import '../../services/storage_service.dart';
import '../project/project_screen.dart';
import '../theme/app_theme.dart';
import '../theme/soft_widgets.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  final _storage = StorageService();
  bool _initialized = false;
  bool _hasPermission = false;
  List<Project> _projects = [];
  bool _loading = false;
  final Map<String, List<double>> _waveformCache = {};
  final Set<String> _waveformLoading = {};
  AudioPlayer? _previewPlayer;
  StreamSubscription<PlayerState>? _previewStateSub;
  String? _previewingProjectName;
  String? _preparingPreviewProjectName;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bootstrap();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_previewStateSub?.cancel());
    unawaited(_previewPlayer?.dispose() ?? Future.value());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _initialized &&
        !_hasPermission) {
      _checkPermission();
    }
  }

  Future<void> _bootstrap() async {
    try {
      await _storage.ensureInitialized();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('初始化失败: $e')));
      }
    }
    await _checkPermission();
  }

  Future<void> _checkPermission() async {
    final granted = await _storage.hasStoragePermission();
    if (!mounted) return;
    setState(() {
      _initialized = true;
      _hasPermission = granted;
    });
    if (granted) await _refresh();
  }

  Future<void> _refresh() async {
    setState(() => _loading = true);
    try {
      final names = await _storage.listProjectNames();
      final projects =
          await Future.wait(names.map((n) => _storage.loadProject(n)));
      projects.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      if (!mounted) return;
      setState(() => _projects = projects);
      if (projects.isNotEmpty) {
        unawaited(_prepareFeaturedWaveform(projects.first));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('读取项目失败: $e')));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _createProject() async {
    final l = AppLocalizations.of(context);
    final name = await _showNameDialog(
      title: l.newProject,
      actionLabel: l.create,
      hint: l.projectNameHint,
    );
    if (name == null || name.trim().isEmpty) return;
    try {
      final project = await _storage.createProject(name.trim());
      await _refresh();
      if (!mounted) return;
      _open(project);
    } on ProjectExistsException {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(l.duplicateName)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('创建失败: $e')));
      }
    }
  }

  Future<void> _deleteProject(Project project) async {
    final l = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l.deleteConfirmTitle),
        content: Text(l.deleteConfirmMessage(project.name)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l.delete,
                style: const TextStyle(color: SoftColors.danger)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (_previewingProjectName == project.name ||
        _preparingPreviewProjectName == project.name) {
      await _stopHomePreview();
    }
    await _storage.deleteProject(project.name);
    await _refresh();
  }

  Future<void> _open(Project project) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ProjectScreen(
          projectName: project.name,
          storage: _storage,
        ),
      ),
    );
    if (mounted) await _refresh();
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
    if (mounted) {
      setState(() => _previewingProjectName = null);
    }
    try {
      await player.pause();
      await player.seek(Duration.zero);
    } catch (e) {
      debugPrint('首页预览完成后重置失败: $e');
    }
  }

  Future<void> _toggleFeaturedPreview(Project project) async {
    if (project.tracks.isEmpty) return;
    if (_previewingProjectName == project.name ||
        _preparingPreviewProjectName == project.name) {
      await _stopHomePreview();
    } else {
      await _startHomePreview(project);
    }
  }

  Future<void> _startHomePreview(Project project) async {
    setState(() => _preparingPreviewProjectName = project.name);
    try {
      final file = await _writeHomePreview(project);
      if (file == null) {
        if (!mounted) return;
        setState(() => _preparingPreviewProjectName = null);
        return;
      }
      final player = _ensurePreviewPlayer();
      await player.stop();
      await player.setFilePath(file.path);
      if (!mounted) return;
      setState(() {
        _preparingPreviewProjectName = null;
        _previewingProjectName = project.name;
      });
      unawaited(player.play().catchError((Object e) {
        if (!mounted) return;
        setState(() => _previewingProjectName = null);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('播放失败: $e')));
      }));
    } catch (e) {
      if (!mounted) return;
      setState(() => _preparingPreviewProjectName = null);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('预览失败: $e')));
    }
  }

  Future<void> _stopHomePreview() async {
    final player = _previewPlayer;
    if (player != null) {
      await player.stop();
      await player.seek(Duration.zero);
    }
    if (!mounted) return;
    setState(() {
      _previewingProjectName = null;
      _preparingPreviewProjectName = null;
    });
  }

  Future<File?> _writeHomePreview(Project project) {
    final safeName = project.name.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final file = File('${Directory.systemTemp.path}/vochord_home_$safeName.wav');
    return MixService.writeMix(project, _storage, file);
  }

  Future<void> _prepareFeaturedWaveform(Project project) async {
    final key = _waveformKey(project);
    if (_waveformCache.containsKey(key) || _waveformLoading.contains(key)) {
      return;
    }
    if (project.tracks.isEmpty) {
      setState(() => _waveformCache[key] = const []);
      return;
    }
    setState(() => _waveformLoading.add(key));
    try {
      final file = await _writeHomePreview(project);
      final bars = file == null ? const <double>[] : _sampleWaveform(await WavCodec.read(file));
      if (!mounted) return;
      setState(() {
        _waveformCache[key] = bars;
        _waveformLoading.remove(key);
      });
    } catch (e) {
      debugPrint('首页真实波形生成失败: $e');
      if (!mounted) return;
      setState(() {
        _waveformCache[key] = const [];
        _waveformLoading.remove(key);
      });
    }
  }

  Future<String?> _showNameDialog({
    required String title,
    required String actionLabel,
    required String hint,
    String initialValue = '',
  }) {
    final controller = TextEditingController(text: initialValue);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(hintText: hint),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, null),
            child: Text(AppLocalizations.of(ctx).cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: Text(actionLabel),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_initialized) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (!_hasPermission) {
      return _PermissionGate(storage: _storage, onGranted: _checkPermission);
    }

    return Scaffold(
      body: SafeArea(
        child: Stack(
          children: [
            RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                children: [
                  const _HomeHeader(),
                  const SizedBox(height: 22),
                  if (_loading && _projects.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(top: 100),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (_projects.isEmpty)
                    _EmptyState(onCreate: _createProject)
                  else ...[
                    const _SectionTitle(title: '最近项目'),
                    const SizedBox(height: 12),
                    _FeaturedProjectCard(
                      project: _projects.first,
                      onOpen: () => _open(_projects.first),
                      onDelete: () => _deleteProject(_projects.first),
                      onPreview: () => _toggleFeaturedPreview(_projects.first),
                      previewing: _previewingProjectName == _projects.first.name,
                      preparingPreview:
                          _preparingPreviewProjectName == _projects.first.name,
                      waveform: _waveformCache[_waveformKey(_projects.first)],
                      waveformLoading:
                          _waveformLoading.contains(_waveformKey(_projects.first)),
                    ),
                    const SizedBox(height: 22),
                    const _SectionTitle(title: '全部项目'),
                    const SizedBox(height: 12),
                    ..._projects.skip(1).map(
                          (p) => Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: _CompactProjectCard(
                              project: p,
                              onOpen: () => _open(p),
                              onDelete: () => _deleteProject(p),
                            ),
                          ),
                        ),
                    if (_projects.length == 1)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 20),
                        child: Text(
                          '还没有更多项目',
                          style: TextStyle(color: SoftColors.textMuted),
                        ),
                      ),
                  ],
                ],
              ),
            ),
            Positioned(
              left: 16,
              right: 16,
              bottom: 12,
              child: Align(
                alignment: Alignment.center,
                child: SizedBox(
                  width: 180,
                  child: _HomeCreateButton(onTap: _createProject),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HomeHeader extends StatelessWidget {
  const _HomeHeader();

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Expanded(
          child: Text(
            'Vochord',
            style: TextStyle(
              fontSize: 28,
              height: 1.0,
              fontWeight: FontWeight.w900,
              color: SoftColors.text,
            ),
          ),
        ),
      ],
    );
  }
}

class _HomeCreateButton extends StatelessWidget {
  final VoidCallback onTap;

  const _HomeCreateButton({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: onTap,
      child: Container(
        height: 46,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          gradient: const LinearGradient(
            colors: [Color(0xFFFF766D), Color(0xFFFF3F8F)],
          ),
          boxShadow: const [
            BoxShadow(
              color: Color(0x33FF4F7A),
              blurRadius: 16,
              offset: Offset(0, 7),
            ),
          ],
        ),
        child: const Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.add, color: Colors.white, size: 22),
            SizedBox(width: 8),
            Text(
              '新建项目',
              style: TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String title;
  final String? action;
  final VoidCallback? onAction;

  const _SectionTitle({required this.title, this.action, this.onAction});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
          ),
        ),
        if (action != null)
          TextButton(
            onPressed: onAction,
            child: Row(
              children: [
                Text(action!,
                    style: const TextStyle(
                      color: SoftColors.mint,
                      fontWeight: FontWeight.w800,
                    )),
                const Icon(Icons.chevron_right,
                    color: SoftColors.mint, size: 18),
              ],
            ),
          ),
      ],
    );
  }
}

class _FeaturedProjectCard extends StatelessWidget {
  final Project project;
  final VoidCallback onOpen;
  final VoidCallback onDelete;
  final VoidCallback onPreview;
  final bool previewing;
  final bool preparingPreview;
  final List<double>? waveform;
  final bool waveformLoading;

  const _FeaturedProjectCard({
    required this.project,
    required this.onOpen,
    required this.onDelete,
    required this.onPreview,
    required this.previewing,
    required this.preparingPreview,
    required this.waveform,
    required this.waveformLoading,
  });

  @override
  Widget build(BuildContext context) {
    return SoftCard(
      onTap: onOpen,
      borderColor: SoftColors.mint.withValues(alpha: 0.65),
      padding: const EdgeInsets.all(14),
      radius: 10,
      child: Column(
        children: [
          Row(
            children: [
              _ProjectIcon(icon: Icons.music_note, color: SoftColors.mint),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            project.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        const SoftPill(label: '进行中'),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '${project.tracks.length} 条音轨   ${_formatDate(project.updatedAt)} 编辑',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: SoftColors.textMuted,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: onDelete,
                icon: const Icon(Icons.more_horiz),
              ),
            ],
          ),
          const SizedBox(height: 12),
          const Divider(color: SoftColors.line),
          Row(
            children: [
              SoftIconButton(
                icon: previewing ? Icons.stop : Icons.play_arrow,
                background: SoftColors.mintSoft,
                color: SoftColors.mint,
                size: 40,
                onTap: project.tracks.isEmpty ? null : onPreview,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: RealWaveform(
                  bars: waveform,
                  color: SoftColors.mint,
                  height: 34,
                  loading: waveformLoading || preparingPreview,
                ),
              ),
              const SizedBox(width: 8),
              Text(_projectDuration(project),
                  style: const TextStyle(color: SoftColors.textMuted)),
            ],
          ),
        ],
      ),
    );
  }
}

class RealWaveform extends StatelessWidget {
  final List<double>? bars;
  final Color color;
  final double height;
  final bool loading;

  const RealWaveform({
    super.key,
    required this.bars,
    required this.color,
    required this.height,
    required this.loading,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: CustomPaint(
        painter: _RealWaveformPainter(
          bars: bars ?? const [],
          color: color,
          loading: loading,
        ),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _RealWaveformPainter extends CustomPainter {
  final List<double> bars;
  final Color color;
  final bool loading;

  const _RealWaveformPainter({
    required this.bars,
    required this.color,
    required this.loading,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color.withValues(alpha: loading ? 0.22 : 0.7)
      ..strokeCap = StrokeCap.round;
    final center = size.height / 2;
    if (bars.isEmpty) {
      paint.strokeWidth = 2;
      canvas.drawLine(Offset(0, center), Offset(size.width, center), paint);
      return;
    }
    final step = size.width / bars.length;
    paint.strokeWidth = math.max(1.1, step * 0.42);
    for (var i = 0; i < bars.length; i++) {
      final h = (0.12 + bars[i] * 0.88) * size.height;
      final x = i * step + step / 2;
      canvas.drawLine(
        Offset(x, center - h / 2),
        Offset(x, center + h / 2),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _RealWaveformPainter oldDelegate) =>
      oldDelegate.bars != bars ||
      oldDelegate.color != color ||
      oldDelegate.loading != loading;
}

class _CompactProjectCard extends StatelessWidget {
  final Project project;
  final VoidCallback onOpen;
  final VoidCallback onDelete;

  const _CompactProjectCard({
    required this.project,
    required this.onOpen,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final color = trackAccent(project.name.length);
    return SoftCard(
      onTap: onOpen,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      radius: 10,
      child: Row(
        children: [
          _ProjectIcon(icon: Icons.graphic_eq, color: color, small: true),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  project.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style:
                      const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 4),
                Text(
                  '${project.tracks.length} 条音轨   ${_formatDate(project.updatedAt)} 编辑',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: SoftColors.textMuted,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
          Text(_projectDuration(project),
              style: const TextStyle(color: SoftColors.textMuted)),
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: onDelete,
            icon: const Icon(Icons.more_horiz),
          ),
        ],
      ),
    );
  }
}

class _ProjectIcon extends StatelessWidget {
  final IconData icon;
  final Color color;
  final bool small;

  const _ProjectIcon({
    required this.icon,
    required this.color,
    this.small = false,
  });

  @override
  Widget build(BuildContext context) {
    final size = small ? 44.0 : 54.0;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(small ? 10 : 12),
      ),
      child: Icon(icon, color: color, size: small ? 22 : 28),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final VoidCallback onCreate;

  const _EmptyState({required this.onCreate});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 80),
      child: SoftCard(
        child: Column(
          children: [
            const _ProjectIcon(icon: Icons.mic, color: SoftColors.mint),
            const SizedBox(height: 18),
            const Text('还没有项目',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900)),
            const SizedBox(height: 8),
            const Text('创建一个项目，开始录制你的第一段合唱。',
                textAlign: TextAlign.center,
                style: TextStyle(color: SoftColors.textMuted)),
            const SizedBox(height: 22),
            GradientActionButton(
              label: '新建项目',
              icon: Icons.add,
              onTap: onCreate,
            ),
          ],
        ),
      ),
    );
  }
}

class _PermissionGate extends StatelessWidget {
  final StorageService storage;
  final VoidCallback onGranted;

  const _PermissionGate({required this.storage, required this.onGranted});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: SoftCard(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const _ProjectIcon(icon: Icons.folder_open, color: SoftColors.mint),
                const SizedBox(height: 22),
                Text(l.storagePermissionTitle,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w900,
                    )),
                const SizedBox(height: 12),
                Text(l.storagePermissionMessage,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      height: 1.5,
                      color: SoftColors.textMuted,
                    )),
                const SizedBox(height: 24),
                GradientActionButton(
                  label: l.confirm,
                  icon: Icons.check,
                  onTap: () async {
                    await storage.requestStoragePermission();
                    if (!context.mounted) return;
                    onGranted();
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

String _formatDate(DateTime d) =>
    '${d.month.toString().padLeft(2, '0')}/${d.day.toString().padLeft(2, '0')}';

String _projectDuration(Project p) {
  final ms = p.tracks.fold<int>(
    0,
    (max, t) => t.effectiveDurationMs > max ? t.effectiveDurationMs : max,
  );
  if (ms <= 0) return '00:00';
  final s = ms ~/ 1000;
  final m = s ~/ 60;
  return '$m:${(s % 60).toString().padLeft(2, '0')}';
}

String _waveformKey(Project project) =>
    '${project.name}|${project.updatedAt.millisecondsSinceEpoch}|${project.tracks.length}';

List<double> _sampleWaveform(PcmData pcm, {int count = 72}) {
  final samples = pcm.samples;
  if (samples.isEmpty) return const [];
  final bars = <double>[];
  final step = math.max(1, samples.length ~/ count);
  for (var i = 0; i < count; i++) {
    final start = i * step;
    if (start >= samples.length) break;
    final end = math.min(samples.length, start + step);
    var peak = 0;
    for (var j = start; j < end; j++) {
      final v = samples[j].abs();
      if (v > peak) peak = v;
    }
    bars.add(math.sqrt(peak / 32768).clamp(0.0, 1.0).toDouble());
  }
  return bars;
}
