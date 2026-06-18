// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'Vochord';

  @override
  String get tagline => 'Local harmony workstation';

  @override
  String get newProject => 'New project';

  @override
  String get openProject => 'Open';

  @override
  String get deleteProject => 'Delete';

  @override
  String get renameProject => 'Rename';

  @override
  String get emptyTitle => 'No projects yet';

  @override
  String get emptyHint => 'Tap “New project” to lay down your first harmony';

  @override
  String get projectNameLabel => 'Project name';

  @override
  String get projectNameHint => 'Name this project';

  @override
  String get cancel => 'Cancel';

  @override
  String get confirm => 'OK';

  @override
  String get create => 'Create';

  @override
  String get save => 'Save';

  @override
  String get delete => 'Delete';

  @override
  String get deleteConfirmTitle => 'Delete project';

  @override
  String deleteConfirmMessage(String name) {
    return 'Delete “$name”? All recordings and exports will be permanently lost.';
  }

  @override
  String get duplicateName => 'A project with this name already exists';

  @override
  String get settings => 'Settings';

  @override
  String get headphonesHint =>
      'Wear headphones so the guide mix doesn\'t leak into the mic';

  @override
  String trackCount(int count) {
    return '$count track(s)';
  }

  @override
  String get projectFolder => 'Project folder';

  @override
  String get permissionDenied => 'Permission denied';

  @override
  String get storagePermissionTitle => 'Storage permission needed';

  @override
  String get storagePermissionMessage =>
      'Vochord needs “All files access” to create a visible project folder under Music/Vochord/. Tap the button below, enable it in system settings, then come back.';
}
