import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/main.dart';
import 'package:proxypin/ui/component/theme_presets.dart';
import 'package:proxypin/ui/component/utils.dart';
import 'package:proxypin/ui/configuration.dart';

class _PaletteConfiguration extends Fake implements AppConfiguration {
  @override
  final ThemePreset themePreset;
  @override
  final bool useMaterial3;
  @override
  final bool useAmoled;
  @override
  final Color themeColor;
  @override
  final EditorColorScheme editorColorScheme = EditorColorScheme.followTheme;

  _PaletteConfiguration({
    this.themePreset = ThemePreset.custom,
    this.useMaterial3 = true,
    this.useAmoled = false,
    this.themeColor = const Color(0xFF4A6CF7),
  });
}

ThemeData _theme(_PaletteConfiguration configuration, Brightness brightness) =>
    FluentApp(const SizedBox.shrink(), configuration).theme(brightness);

void main() {
  for (final preset in ThemePreset.values.where((preset) => preset != ThemePreset.custom)) {
    for (final material3 in [false, true]) {
      test('${preset.name} AMOLED retains its palette with Material ${material3 ? 3 : 2}', () {
        final regular = _theme(_PaletteConfiguration(themePreset: preset, useMaterial3: material3), Brightness.dark);
        final amoled = _theme(
          _PaletteConfiguration(themePreset: preset, useMaterial3: material3, useAmoled: true),
          Brightness.dark,
        );
        final scheme = amoled.colorScheme;
        expect(
          scheme.copyWith(
            surface: regular.colorScheme.surface,
            surfaceDim: regular.colorScheme.surfaceDim,
            surfaceBright: regular.colorScheme.surfaceBright,
            surfaceContainerLowest: regular.colorScheme.surfaceContainerLowest,
            surfaceContainerLow: regular.colorScheme.surfaceContainerLow,
            surfaceContainer: regular.colorScheme.surfaceContainer,
            surfaceContainerHigh: regular.colorScheme.surfaceContainerHigh,
            surfaceContainerHighest: regular.colorScheme.surfaceContainerHighest,
          ),
          preset.colorScheme(Brightness.dark),
        );
        expect(amoled.textTheme, regular.textTheme);
        expect(amoled.tabBarTheme, regular.tabBarTheme);
        expect(amoled.dividerColor, regular.dividerColor);
        expect(amoled.extension<ActiveThemePreset>()?.preset, preset);
        expect([
          scheme.surface,
          scheme.surfaceDim,
          scheme.surfaceBright,
          scheme.surfaceContainerLowest,
          scheme.surfaceContainerLow,
          scheme.surfaceContainer,
          scheme.surfaceContainerHigh,
          scheme.surfaceContainerHighest,
          amoled.scaffoldBackgroundColor,
          amoled.canvasColor,
          amoled.cardColor,
          amoled.appBarTheme.backgroundColor,
          amoled.cardTheme.color,
          amoled.bottomAppBarTheme.color,
          amoled.bottomSheetTheme.backgroundColor,
          amoled.drawerTheme.backgroundColor,
          amoled.popupMenuTheme.color,
          amoled.navigationBarTheme.backgroundColor,
          amoled.navigationRailTheme.backgroundColor,
          amoled.dialogTheme.backgroundColor,
        ], everyElement(Colors.black));
      });
    }

    for (final brightness in Brightness.values) {
      test('${preset.name} Material 2 tabs use the selected ${brightness.name} preset', () {
        final theme = _theme(_PaletteConfiguration(themePreset: preset, useMaterial3: false), brightness);
        expect(theme.tabBarTheme.labelColor, preset.colorScheme(brightness)!.primary);
        expect(theme.tabBarTheme.indicatorColor, theme.tabBarTheme.labelColor);
      });
    }
  }

  for (final material3 in [false, true]) {
    test('custom theme retains legacy colors with Material ${material3 ? 3 : 2}', () {
      for (final themeColor in [const Color(0xFF4A6CF7), Colors.teal]) {
        final configuration = _PaletteConfiguration(useMaterial3: material3, themeColor: themeColor);
        final light = _theme(configuration, Brightness.light);
        final dark = _theme(configuration, Brightness.dark);
        final amoled = _theme(
          _PaletteConfiguration(useMaterial3: material3, themeColor: themeColor, useAmoled: true),
          Brightness.dark,
        );

        expect(light.colorScheme.primary, themeColor);
        expect(light.colorScheme.surface, Colors.white);
        expect(light.colorScheme.onSurface, const Color(0xFF1F2329));
        expect(light.scaffoldBackgroundColor, const Color(0xFFF5F6F8));
        expect(light.dividerColor, const Color(0xFFE4E6EB));
        expect(dark.colorScheme.primary, themeColor == const Color(0xFF4A6CF7) ? DarkPalette.primary : themeColor);
        expect(dark.colorScheme.surface, DarkPalette.panel);
        expect(dark.colorScheme.onSurface, DarkPalette.text1);
        expect(dark.scaffoldBackgroundColor, DarkPalette.bg);
        expect(dark.dividerColor, DarkPalette.border);
        expect(amoled.colorScheme.primary, dark.colorScheme.primary);
        expect(amoled.colorScheme.onSurface, dark.colorScheme.onSurface);
        expect(amoled.colorScheme.surface, Colors.black);
        expect(amoled.scaffoldBackgroundColor, Colors.black);
        if (!material3) {
          for (final theme in [light, dark, amoled]) {
            expect(theme.tabBarTheme.indicatorColor, themeColor);
          }
        }
      }
    });
  }

  test('AMOLED setting preserves the light preset', () {
    final configuration = _PaletteConfiguration(themePreset: ThemePreset.catppuccin, useAmoled: true);
    final theme = _theme(configuration, Brightness.light);
    expect(theme.colorScheme, ThemePreset.catppuccin.colorScheme(Brightness.light));
    expect(theme.scaffoldBackgroundColor, theme.colorScheme.surfaceContainerLow);
  });
}
