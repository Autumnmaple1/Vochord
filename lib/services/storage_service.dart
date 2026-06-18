import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';

import '../models/project.dart';
import 'native_bridge.dart';

/// 项目在公共存储中的布局：
///   <外部存储>/Music/Vochord/<项目名>/
///     ├─ project.json   元数据 / BPM / 拍号 / 音轨列表 / 设置
///     ├─ tracks/        各音轨 WAV
///     └─ exports/       最终混音导出
class StorageService {
  StorageService();

  static const _rootRel = 'Music/Vochord';
  static const _projectJson = 'project.json';
  static const _tracksDir = 'tracks';
  static const _exportsDir = 'exports';

  String? _externalRoot;

  /// 获取并缓存外部存储根路径。必须在首次使用前调用一次。
  Future<void> ensureInitialized() async {
    _externalRoot ??= await NativeBridge.getExternalStoragePath();
  }

  String get externalRoot {
    final r = _externalRoot;
    if (r == null) {
      throw StateError('StorageService 未初始化，请先调用 ensureInitialized()');
    }
    return r;
  }

  String get projectsRoot => p.join(externalRoot, _rootRel);
  String projectDir(String name) => p.join(projectsRoot, name);
  String projectJsonPath(String name) => p.join(projectDir(name), _projectJson);
  String tracksDir(String name) => p.join(projectDir(name), _tracksDir);
  String exportsDir(String name) => p.join(projectDir(name), _exportsDir);
  String trackFile(String projectName, String fileName) =>
      p.join(tracksDir(projectName), fileName);

  // ---- 权限（MANAGE_EXTERNAL_STORAGE，通过 permission_handler）----

  Future<bool> hasStoragePermission() =>
      Permission.manageExternalStorage.isGranted;

  Future<bool> requestStoragePermission() async {
    final result = await Permission.manageExternalStorage.request();
    return result.isGranted;
  }

  // ---- 项目 CRUD ----

  /// 列出所有有效项目名（含 project.json 的子目录），按字母序。
  Future<List<String>> listProjectNames() async {
    final root = Directory(projectsRoot);
    if (!await root.exists()) return const [];
    final names = <String>[];
    await for (final entry in root.list()) {
      if (entry is Directory) {
        if (await File(p.join(entry.path, _projectJson)).exists()) {
          names.add(p.basename(entry.path));
        }
      }
    }
    names.sort();
    return names;
  }

  Future<Project> loadProject(String name) async {
    final file = File(projectJsonPath(name));
    final raw = await file.readAsString();
    return Project.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  Future<void> saveProject(Project project) async {
    project.updatedAt = DateTime.now();
    // 确保子目录存在
    await Directory(tracksDir(project.name)).create(recursive: true);
    await Directory(exportsDir(project.name)).create(recursive: true);
    final encoder = const JsonEncoder.withIndent('  ');
    await File(projectJsonPath(project.name))
        .writeAsString(encoder.convert(project.toJson()), flush: true);
  }

  /// 创建新项目。若同名目录已存在则抛出 [ProjectExistsException]。
  Future<Project> createProject(String name) async {
    if (await Directory(projectDir(name)).exists()) {
      throw ProjectExistsException(name);
    }
    final project = Project.createNew(name);
    await Directory(projectDir(name)).create(recursive: true);
    await Directory(tracksDir(name)).create(recursive: true);
    await Directory(exportsDir(name)).create(recursive: true);
    await saveProject(project);
    return project;
  }

  Future<void> deleteProject(String name) async {
    final dir = Directory(projectDir(name));
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }

  /// 重命名项目目录（移动文件夹 + 更新 project.json 中的 name）。
  Future<Project> renameProject(String oldName, String newName) async {
    if (oldName == newName) return loadProject(oldName);
    if (await Directory(projectDir(newName)).exists()) {
      throw ProjectExistsException(newName);
    }
    final project = await loadProject(oldName);
    final newProject = Project(
      name: newName,
      bpm: project.bpm,
      beatsPerBar: project.beatsPerBar,
      beatUnit: project.beatUnit,
      metronomeEnabled: project.metronomeEnabled,
      monitorLatencyCompensationMs: project.monitorLatencyCompensationMs,
      createdAt: project.createdAt,
      updatedAt: project.updatedAt,
      tracks: project.tracks,
    );
    await Directory(projectDir(oldName)).rename(projectDir(newName));
    await saveProject(newProject);
    return newProject;
  }
}

/// 项目名已存在。
class ProjectExistsException implements Exception {
  final String name;
  const ProjectExistsException(this.name);
  @override
  String toString() => '项目「$name」已存在';
}
