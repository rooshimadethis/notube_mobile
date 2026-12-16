import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

class AppThemeController extends ChangeNotifier {
  AppThemeController(this._preferences)
    : _isDark = _preferences.getBool(_key) ?? false;

  static const _key = 'useDarkTheme';
  final SharedPreferences _preferences;
  bool _isDark;

  bool get isDark => _isDark;
  ThemeMode get mode => _isDark ? ThemeMode.dark : ThemeMode.light;

  Future<void> setDark(bool value) async {
    if (value == _isDark) return;
    // Persist before updating the app so a failed write doesn't advertise a
    // preference that will disappear on the next launch.
    if (!await _preferences.setBool(_key, value)) {
      throw StateError('Couldn’t save the theme.');
    }
    _isDark = value;
    notifyListeners();
  }
}

BorderSide appOutline(ColorScheme colors) =>
    BorderSide(color: colors.outline, width: 2);

ThemeData buildAppTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final colors =
      ColorScheme.fromSeed(
        seedColor: const Color(0xFF334E73),
        brightness: brightness,
      ).copyWith(
        primary: dark ? const Color(0xFFE2EBF8) : const Color(0xFF1C3553),
        onPrimary: dark ? const Color(0xFF0F172A) : Colors.white,
        secondaryContainer: dark
            ? const Color(0xFFB7C6DA)
            : const Color(0xFF34465E),
        onSecondaryContainer: dark ? const Color(0xFF0F172A) : Colors.white,
        surface: dark ? const Color(0xFF0F172A) : Colors.white,
        onSurface: dark ? const Color(0xFFF0F4FA) : const Color(0xFF181818),
        onSurfaceVariant: dark
            ? const Color(0xFFD5DFEC)
            : const Color(0xFF333333),
        surfaceContainerLow: dark ? const Color(0xFF1B263B) : Colors.white,
        surfaceContainer: dark
            ? const Color(0xFF1E293B)
            : const Color(0xFFF3F3F3),
        surfaceContainerHigh: dark
            ? const Color(0xFF25324B)
            : const Color(0xFFECECEC),
        outline: dark ? const Color(0xFF9CAEC6) : const Color(0xFF595959),
        outlineVariant: dark
            ? const Color(0xFF9CAEC6)
            : const Color(0xFF595959),
      );
  // Fast e-ink refresh can lose thin, faint edges between similar surfaces.
  final outline = appOutline(colors);
  final cardShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(12),
    side: outline,
  );
  final inputBorder = WidgetStateBorderSide.fromMap({
    WidgetState.disabled: outline.copyWith(
      color: Color.alphaBlend(
        colors.onSurface.withValues(alpha: 0.45),
        colors.surface,
      ),
    ),
    WidgetState.error & WidgetState.focused: BorderSide(
      color: colors.error,
      width: 3,
    ),
    WidgetState.error: outline.copyWith(color: colors.error),
    WidgetState.focused: BorderSide(color: colors.primary, width: 3),
    WidgetState.any: outline,
  });
  return ThemeData(
    colorScheme: colors,
    useMaterial3: true,
    scaffoldBackgroundColor: colors.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: colors.surface,
      foregroundColor: colors.onSurface,
      surfaceTintColor: Colors.transparent,
      shape: Border(bottom: outline),
    ),
    cardTheme: CardThemeData(
      color: colors.surfaceContainerLow,
      elevation: 0,
      shape: cardShape,
    ),
    dialogTheme: DialogThemeData(shape: cardShape),
    popupMenuTheme: PopupMenuThemeData(shape: cardShape),
    dividerTheme: DividerThemeData(color: colors.outline, thickness: 2),
    inputDecorationTheme: InputDecorationThemeData(
      border: const OutlineInputBorder(),
      // Material uses the active indicator side for filled fields, even
      // when their shape is an outline, as it is for the browser URL bar.
      activeIndicatorBorder: inputBorder,
      outlineBorder: inputBorder,
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: ButtonStyle(
        side: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.disabled) ? null : outline,
        ),
      ),
    ),
    switchTheme: SwitchThemeData(
      trackOutlineWidth: const WidgetStatePropertyAll(2),
      trackOutlineColor: WidgetStateProperty.fromMap({
        WidgetState.disabled: null,
        WidgetState.selected: colors.primary,
        WidgetState.any: colors.outline,
      }),
      trackColor: WidgetStateProperty.fromMap({
        WidgetState.disabled: null,
        WidgetState.selected: colors.primary,
        WidgetState.any: colors.surface,
      }),
      thumbColor: WidgetStateProperty.fromMap({
        WidgetState.disabled: null,
        WidgetState.selected: colors.onPrimary,
        WidgetState.any: colors.onSurfaceVariant,
      }),
    ),
    bottomNavigationBarTheme: BottomNavigationBarThemeData(
      backgroundColor: colors.surfaceContainer,
      selectedItemColor: colors.primary,
      unselectedItemColor: colors.onSurfaceVariant,
      selectedLabelStyle: const TextStyle(fontWeight: FontWeight.w700),
    ),
  );
}
