// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Chinese (`zh`).
class AppLocalizationsZh extends AppLocalizations {
  AppLocalizationsZh([String locale = 'zh']) : super(locale);

  @override
  String get appTitle => 'Vochord';

  @override
  String get tagline => '本地和声工作站';

  @override
  String get newProject => '新建项目';

  @override
  String get openProject => '打开';

  @override
  String get deleteProject => '删除';

  @override
  String get renameProject => '重命名';

  @override
  String get emptyTitle => '还没有项目';

  @override
  String get emptyHint => '点「新建项目」开始你的第一段和声';

  @override
  String get projectNameLabel => '项目名称';

  @override
  String get projectNameHint => '给这个项目起个名字';

  @override
  String get cancel => '取消';

  @override
  String get confirm => '确定';

  @override
  String get create => '创建';

  @override
  String get save => '保存';

  @override
  String get delete => '删除';

  @override
  String get deleteConfirmTitle => '删除项目';

  @override
  String deleteConfirmMessage(String name) {
    return '确定删除「$name」吗？所有录音和导出都会被永久删除，无法恢复。';
  }

  @override
  String get duplicateName => '已存在同名项目';

  @override
  String get settings => '设置';

  @override
  String get headphonesHint => '请戴上耳机，避免伴奏漏入麦克风';

  @override
  String trackCount(int count) {
    return '$count 条音轨';
  }

  @override
  String get projectFolder => '项目文件夹';

  @override
  String get permissionDenied => '权限被拒绝';

  @override
  String get storagePermissionTitle => '需要存储权限';

  @override
  String get storagePermissionMessage =>
      'Vochord 需要访问「所有文件」才能在 Music/Vochord/ 下创建可见的项目文件夹。点击下方按钮，在系统设置中开启后返回。';
}
