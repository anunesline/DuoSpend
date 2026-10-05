import 'package:flutter/material.dart';

import '../core/design_system/duo_colors.dart';
import '../core/di/app_dependency_container.dart';
import '../core/notifications/push_notification_service.dart';
import '../features/auth/presentation/pages/login_page.dart';
import '../features/settings/application/orbit_appearance_controller.dart';

class DuoSpendApp extends StatefulWidget {
  final AppDependencyContainer dependencies;
  final PushNotificationService pushNotificationService;

  const DuoSpendApp({
    super.key,
    required this.dependencies,
    required this.pushNotificationService,
  });

  @override
  State<DuoSpendApp> createState() => _DuoSpendAppState();
}

class _DuoSpendAppState extends State<DuoSpendApp> {
  static TextStyle? _larger(TextStyle? style) {
    final fontSize = style?.fontSize;
    return fontSize == null
        ? style
        : style!.copyWith(fontSize: fontSize * 1.04);
  }

  static TextTheme _slightlyLargerTextTheme(TextTheme base) => base.copyWith(
    displayLarge: _larger(base.displayLarge),
    displayMedium: _larger(base.displayMedium),
    displaySmall: _larger(base.displaySmall),
    headlineLarge: _larger(base.headlineLarge),
    headlineMedium: _larger(base.headlineMedium),
    headlineSmall: _larger(base.headlineSmall),
    titleLarge: _larger(base.titleLarge),
    titleMedium: _larger(base.titleMedium),
    titleSmall: _larger(base.titleSmall),
    bodyLarge: _larger(base.bodyLarge),
    bodyMedium: _larger(base.bodyMedium),
    bodySmall: _larger(base.bodySmall),
    labelLarge: _larger(base.labelLarge),
    labelMedium: _larger(base.labelMedium),
    labelSmall: _larger(base.labelSmall),
  );

  @override
  void initState() {
    super.initState();
    OrbitAppearanceController.instance.loadForCurrentUser();
  }

  @override
  void dispose() {
    widget.pushNotificationService.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: OrbitAppearanceController.instance,
      builder: (context, _) => MaterialApp(
        title: 'DuoSpend',
        debugShowCheckedModeBanner: false,
        themeMode: OrbitAppearanceController.instance.themeMode,
        theme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.light,
          // Increase only styles with an explicit size; TextTheme.apply cannot
          // scale its null-sized styles.
          textTheme: _slightlyLargerTextTheme(ThemeData.light().textTheme),
          colorScheme: ColorScheme.fromSeed(
            seedColor: DuoColors.orbitAccent,
            brightness: Brightness.light,
          ),
        ),
        darkTheme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.dark,
          scaffoldBackgroundColor: DuoColors.background,
          cardColor: DuoColors.surface,
          dividerColor: DuoColors.divider,
          textTheme: _slightlyLargerTextTheme(ThemeData.dark().textTheme),
          colorScheme: const ColorScheme.dark(
            primary: DuoColors.primary,
            secondary: DuoColors.primaryLight,
            surface: DuoColors.surface,
            error: DuoColors.error,
            onPrimary: DuoColors.textPrimary,
            onSecondary: DuoColors.textPrimary,
            onSurface: DuoColors.textPrimary,
            onError: DuoColors.textPrimary,
          ),
          appBarTheme: const AppBarTheme(
            backgroundColor: DuoColors.background,
            foregroundColor: DuoColors.textPrimary,
            surfaceTintColor: Colors.transparent,
          ),
        ),
        home: LoginPage(dependencies: widget.dependencies),
      ),
    );
  }
}
