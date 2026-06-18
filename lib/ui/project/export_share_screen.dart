import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../../models/project.dart';
import '../../services/mix_service.dart';
import '../../services/storage_service.dart';
import '../theme/app_theme.dart';
import '../theme/soft_widgets.dart';

class ExportShareScreen extends StatefulWidget {
  final Project project;
  final StorageService storage;

  const ExportShareScreen({
    super.key,
    required this.project,
    required this.storage,
  });

  @override
  State<ExportShareScreen> createState() => _ExportShareScreenState();
}

class _ExportShareScreenState extends State<ExportShareScreen> {
  late final TextEditingController _fileNameController;
  File? _exported;
  Object? _error;
  bool _exporting = true;

  @override
  void initState() {
    super.initState();
    _fileNameController = TextEditingController(
      text: '${_sanitizeFilePart(widget.project.name)}_mix.wav',
    );
    unawaited(_export());
  }

  @override
  void dispose() {
    _fileNameController.dispose();
    super.dispose();
  }

  Future<void> _export() async {
    setState(() {
      _exporting = true;
      _error = null;
    });
    try {
      final exportDir = Directory(
        widget.storage.exportsDir(widget.project.name),
      );
      await exportDir.create(recursive: true);
      final file = File('${exportDir.path}/${_normalizedFileName()}');
      final exported =
          await MixService.writeMix(widget.project, widget.storage, file);
      if (!mounted) return;
      setState(() {
        _exported = exported;
        _exporting = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _exporting = false;
      });
    }
  }

  String _normalizedFileName() {
    final raw = _sanitizeFilePart(_fileNameController.text);
    final base = raw.isEmpty ? 'vochord_mix' : raw;
    return base.toLowerCase().endsWith('.wav') ? base : '$base.wav';
  }

  Future<void> _share() async {
    final file = _exported;
    if (file == null) return;
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path, mimeType: 'audio/wav')],
        text: 'Vochord 导出混音: ${widget.project.name}',
        subject: 'Vochord - ${widget.project.name}',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 24),
          children: [
            Row(
              children: [
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.arrow_back),
                ),
                const Expanded(
                  child: Text(
                    '导出',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900),
                  ),
                ),
                const SizedBox(width: 48),
              ],
            ),
            const SizedBox(height: 18),
            _StatusCard(
              projectName: widget.project.name,
              file: _exported,
              exporting: _exporting,
              error: _error,
            ),
            const SizedBox(height: 14),
            SoftCard(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              radius: 10,
              child: TextField(
                controller: _fileNameController,
                enabled: !_exporting,
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration(
                  border: InputBorder.none,
                  isDense: true,
                  icon: Icon(Icons.drive_file_rename_outline),
                  labelText: '文件名',
                  suffixText: 'WAV',
                ),
                onSubmitted: (_) {
                  if (!_exporting) unawaited(_export());
                },
              ),
            ),
            const SizedBox(height: 16),
            GradientActionButton(
              label: '分享',
              icon: Icons.ios_share,
              onTap: _exported == null ? null : _share,
            ),
            const SizedBox(height: 10),
            SoftCard(
              onTap: _exporting ? null : _export,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
              radius: 10,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.refresh, size: 20),
                  const SizedBox(width: 8),
                  Text(
                    _exported == null ? '导出' : '按当前文件名重新导出',
                    style: const TextStyle(fontWeight: FontWeight.w800),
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

class _StatusCard extends StatelessWidget {
  final String projectName;
  final File? file;
  final bool exporting;
  final Object? error;

  const _StatusCard({
    required this.projectName,
    required this.file,
    required this.exporting,
    required this.error,
  });

  @override
  Widget build(BuildContext context) {
    final success = file != null && error == null;
    return SoftCard(
      padding: const EdgeInsets.all(16),
      radius: 10,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: success ? SoftColors.mint : SoftColors.cardAlt,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              exporting
                  ? Icons.hourglass_empty
                  : success
                      ? Icons.check
                      : Icons.error_outline,
              color: success ? Colors.white : SoftColors.textMuted,
              size: 24,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  projectName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  exporting
                      ? '正在导出 WAV...'
                      : success
                          ? '导出完成'
                          : '导出失败',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  exporting
                      ? 'WAV 生成中'
                      : success
                          ? '${file!.path.split(Platform.pathSeparator).last} · ${_fileSize(file!)} · ${_todayLabel()}'
                          : '$error',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: SoftColors.textMuted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

String _sanitizeFilePart(String value) {
  return value
      .trim()
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'\.+$'), '');
}

String _fileSize(File file) {
  final bytes = file.existsSync() ? file.lengthSync() : 0;
  if (bytes <= 0) return '--';
  final mb = bytes / (1024 * 1024);
  return '${mb.toStringAsFixed(1)} MB';
}

String _todayLabel() {
  final now = DateTime.now();
  return '今天 ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
}
