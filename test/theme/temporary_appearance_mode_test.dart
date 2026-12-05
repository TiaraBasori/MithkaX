//
//  temporary_appearance_mode_test.dart
//
//  A long press on the sidebar day/night switch flips the painted theme in
//  跟随系统 without pinning it: nothing is stored, the next system brightness
//  change returns to the system, and an explicit choice ends it for good.
//

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/theme/theme_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<ThemeController> _controller(Map<String, Object> values) async {
  SharedPreferences.setMockInitialValues(values);
  final prefs = await SharedPreferences.getInstance();
  final theme = ThemeController(prefs);
  addTearDown(theme.dispose);
  return theme;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a long press flips the painted mode without storing it', () async {
    final theme = await _controller({'appearanceMode': 'system'});

    theme.toggleDayNightTemporarily(Brightness.light);

    expect(theme.themeMode, ThemeMode.dark);
    expect(theme.effectiveMode, AppearanceMode.dark);
    expect(theme.mode, AppearanceMode.system);
    expect(theme.effectiveBrightness, Brightness.dark);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('appearanceMode'), 'system');
  });

  test('a long press flips back to day', () async {
    final theme = await _controller({'appearanceMode': 'system'});

    theme.toggleDayNightTemporarily(Brightness.dark);
    expect(theme.themeMode, ThemeMode.light);
    expect(theme.mode, AppearanceMode.system);
  });

  test('the next system brightness change returns to following it', () async {
    final theme = await _controller({'appearanceMode': 'system'});
    theme.toggleDayNightTemporarily(Brightness.light);
    expect(theme.themeMode, ThemeMode.dark);

    theme.handlePlatformBrightnessChanged();

    expect(theme.themeMode, ThemeMode.system);
    expect(theme.effectiveMode, AppearanceMode.system);
  });

  test('an explicit choice retires the temporary flip', () async {
    final theme = await _controller({'appearanceMode': 'system'});
    theme.toggleDayNightTemporarily(Brightness.light);

    theme.mode = AppearanceMode.light;

    expect(theme.themeMode, ThemeMode.light);
    expect(theme.mode, AppearanceMode.light);
  });

  test('a pinned mode treats the long press as an ordinary toggle', () async {
    final theme = await _controller({'appearanceMode': 'dark'});

    theme.toggleDayNightTemporarily(Brightness.dark);

    expect(theme.mode, AppearanceMode.light);
    expect(theme.themeMode, ThemeMode.light);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('appearanceMode'), 'light');
  });
}
