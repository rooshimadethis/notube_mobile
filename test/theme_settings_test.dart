import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notube_mobile/app_theme.dart';
import 'package:notube_mobile/screens/settings_screen.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('both themes keep solid outlines visible on app surfaces', () {
    for (final brightness in Brightness.values) {
      final theme = buildAppTheme(brightness);
      final colors = theme.colorScheme;
      final cardBorder =
          (theme.cardTheme.shape! as RoundedRectangleBorder).side;

      expect(cardBorder.width, 2);
      expect(cardBorder.color.a, 1);
      for (final background in [
        colors.surface,
        colors.surfaceContainerLow,
        colors.surfaceContainer,
        colors.surfaceContainerHigh,
      ]) {
        final luminances = [
          cardBorder.color.computeLuminance(),
          background.computeLuminance(),
        ]..sort();
        expect(
          (luminances.last + 0.05) / (luminances.first + 0.05),
          greaterThan(3),
        );
      }

      final fields = theme.inputDecorationTheme;
      for (final border in [
        fields.outlineBorder,
        fields.activeIndicatorBorder,
      ]) {
        final stateBorder = border! as WidgetStateBorderSide;
        expect(stateBorder.resolve({}), cardBorder);
        expect(stateBorder.resolve({WidgetState.focused})!.width, 3);
      }
    }
  });

  testWidgets('defaults to light and saves either choice from Settings', (
    tester,
  ) async {
    tester.binding.platformDispatcher.platformBrightnessTestValue =
        Brightness.dark;
    addTearDown(
      tester.binding.platformDispatcher.clearPlatformBrightnessTestValue,
    );
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final theme = AppThemeController(preferences);
    addTearDown(theme.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: theme,
        child: Consumer<AppThemeController>(
          builder: (context, controller, child) => MaterialApp(
            theme: buildAppTheme(Brightness.light),
            darkTheme: buildAppTheme(Brightness.dark),
            themeMode: controller.mode,
            themeAnimationDuration: Duration.zero,
            home: child,
          ),
          child: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final toggle = find.widgetWithText(SwitchListTile, 'Dark mode');
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    expect(Theme.of(tester.element(toggle)).brightness, Brightness.light);
    expect(
      Theme.of(tester.element(toggle)).scaffoldBackgroundColor,
      Colors.white,
    );

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    expect(Theme.of(tester.element(toggle)).brightness, Brightness.dark);
    await preferences.reload();
    final restoredDark = AppThemeController(preferences);
    expect(restoredDark.mode, ThemeMode.dark);
    restoredDark.dispose();

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await preferences.reload();
    final restoredLight = AppThemeController(preferences);
    expect(restoredLight.mode, ThemeMode.light);
    restoredLight.dispose();
  });
}
