import 'package:flutter/material.dart';

/// 桌面小部件样式预设（WB_SPEC_281）：原版 / 玻璃淡 / 玻璃中 / 玻璃浓。
///
/// 背景 drawable 在原生侧（res/drawable 与 drawable-night 的
/// course_widget_background / course_widget_bg_glass_*.xml），磨砂柔光
/// 覆盖层是 drawable-xxhdpi 与 drawable-night-xxhdpi 的
/// course_widget_frost_*.9.png（WB_SPEC_284）。本枚举的填充与描边色值
/// 必须与原生背景逐字对齐——设置页预览靠它模拟真机效果，改一处须同步
/// 另一处。
/// 存储值与原生 CourseWidgetProvider.presetBgViewId 的 when 分支对齐，
/// 同样改一处须同步另一处。
enum WidgetStylePreset {
  /// 原版实心（默认）：浅 #F8F8F8 / 深 #2B2B2B，无描边。
  original(
    storageValue: 'original',
    label: '原版',
    lightFill: Color(0xFFF8F8F8),
    lightStroke: null,
    darkFill: Color(0xFF2B2B2B),
    darkStroke: null,
  ),

  /// 玻璃淡：浅白 25% / 深黑 35%（282 拉大间距前为 40%/50%）。
  glassLight(
    storageValue: 'glass_light',
    label: '玻璃淡',
    lightFill: Color(0x40FFFFFF),
    lightStroke: Color(0x99FFFFFF),
    darkFill: Color(0x59000000),
    darkStroke: Color(0x40FFFFFF),
  ),

  /// 玻璃中：浅白 55% / 深黑 65%。
  glassMid(
    storageValue: 'glass_mid',
    label: '玻璃中',
    lightFill: Color(0x8CFFFFFF),
    lightStroke: Color(0x99FFFFFF),
    darkFill: Color(0xA6000000),
    darkStroke: Color(0x40FFFFFF),
  ),

  /// 玻璃浓：浅白 85% / 深黑 90%。
  glassStrong(
    storageValue: 'glass_strong',
    label: '玻璃浓',
    lightFill: Color(0xD9FFFFFF),
    lightStroke: Color(0x99FFFFFF),
    darkFill: Color(0xE6000000),
    darkStroke: Color(0x40FFFFFF),
  );

  const WidgetStylePreset({
    required this.storageValue,
    required this.label,
    required this.lightFill,
    required this.lightStroke,
    required this.darkFill,
    required this.darkStroke,
  });

  /// home_widget 偏好里的存储值（键 widget_style_preset）。
  final String storageValue;

  /// 设置页选项文案。
  final String label;

  /// 浅色填充（与 drawable/ 同名 XML 的 solid 对齐）。
  final Color lightFill;

  /// 浅色描边（与 drawable/ 同名 XML 的 stroke 对齐；原版为 null）。
  final Color? lightStroke;

  /// 深色填充（与 drawable-night/ 同名 XML 的 solid 对齐）。
  final Color darkFill;

  /// 深色描边（与 drawable-night/ 同名 XML 的 stroke 对齐；原版为 null）。
  final Color? darkStroke;

  /// 按预览深浅取填充色。
  Color fill({required bool dark}) => dark ? darkFill : lightFill;

  /// 按预览深浅取描边色（原版为 null）。
  Color? stroke({required bool dark}) => dark ? darkStroke : lightStroke;

  /// 存储值 → 预设；无键 / 未知值一律回原版（默认）。
  static WidgetStylePreset fromStorageValue(String? value) {
    for (final preset in values) {
      if (preset.storageValue == value) return preset;
    }
    return WidgetStylePreset.original;
  }
}

/// 小部件文字色（预览镜像用，与 values/colors.xml 与 values-night/colors.xml
/// 的 widget_* 对齐，改一处须同步另一处）。
abstract final class WidgetTextColors {
  static const Color lightTitle = Color(0xFF1A1A1A);
  static const Color lightLine = Color(0xFF333333);
  static const Color lightSub = Color(0xFF555555);

  /// 浅色文字阴影（与 widget_text_shadow 浅色值对齐；深色为透明，不画）。
  static const Color lightShadow = Color(0x59000000);

  static const Color darkTitle = Color(0xFFEAE6E0);
  static const Color darkLine = Color(0xFFB8B4AE);
  static const Color darkSub = Color(0xFFA8A29E);

  static Color title({required bool dark}) => dark ? darkTitle : lightTitle;
  static Color line({required bool dark}) => dark ? darkLine : lightLine;
  static Color sub({required bool dark}) => dark ? darkSub : lightSub;
}

/// 桌面小部件磨砂强度（WB_SPEC_284）：关闭 / 轻 / 中 / 强，默认中。
/// 仅玻璃三档生效，原版实心不叠磨砂。存储值与原生
/// CourseWidgetProvider.frostDrawableRes 的 when 分支对齐，改一处须同步。
enum WidgetFrostLevel {
  off(storageValue: 'off', label: '关闭', strength: 0),
  light(storageValue: 'light', label: '轻', strength: 0.3),
  mid(storageValue: 'mid', label: '中', strength: 1.0),
  strong(storageValue: 'strong', label: '强', strength: 1.0);

  const WidgetFrostLevel({
    required this.storageValue,
    required this.label,
    required this.strength,
  });

  /// home_widget 偏好里的存储值（键 widget_frost_level）。
  final String storageValue;

  /// 设置页选项文案。
  final String label;

  /// 相对中档基准的强度倍率（预览渐变/微粒 alpha 缩放用，与原生覆盖层
  /// 烘焙倍率同源，参数见 WB_SPEC_284）。
  final double strength;

  /// 存储值 → 强度；无键 / 未知值一律回中档（默认）。
  static WidgetFrostLevel fromStorageValue(String? value) {
    for (final level in values) {
      if (level.storageValue == value) return level;
    }
    return WidgetFrostLevel.mid;
  }
}

/// 小部件深浅模式（WB_SPEC_292）：跟随系统（默认）/ 固定浅色 / 固定深色。
/// 存储值与原生 CourseWidgetProvider.effectiveDark 对齐，改一处须同步。
enum WidgetThemeMode {
  system(storageValue: 'system', label: '跟随系统'),
  light(storageValue: 'light', label: '浅色'),
  dark(storageValue: 'dark', label: '深色');

  const WidgetThemeMode({required this.storageValue, required this.label});

  final String storageValue;
  final String label;

  /// 有效深浅：固定档压过系统，跟随读系统。
  bool effectiveDark({required bool systemDark}) => switch (this) {
        WidgetThemeMode.light => false,
        WidgetThemeMode.dark => true,
        WidgetThemeMode.system => systemDark,
      };

  static WidgetThemeMode fromStorageValue(String? value) {
    for (final mode in values) {
      if (mode.storageValue == value) return mode;
    }
    return WidgetThemeMode.system;
  }
}
