import 'package:flutter/material.dart';

import 'l10n/app_localizations.dart';
import 'ui/home/home_screen.dart';
import 'ui/theme/app_theme.dart';

class VochordApp extends StatelessWidget {
  const VochordApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Vochord',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.dark(),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) {
        final media = MediaQuery.of(context);
        return MediaQuery(
          data: media.copyWith(textScaler: TextScaler.noScaling),
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: const HomeScreen(),
    );
  }
}
