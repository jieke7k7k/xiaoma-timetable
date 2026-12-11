import 'package:flutter/material.dart';

/// 桌面小部件样式预设（WB_SPEC_281）：原版 / 玻璃淡 / 玻璃中 / 玻璃浓。
///
/// 背景 drawable 在原生侧：原版是 res/drawable 与 drawable-night 的
/// course_widget_background.xml；玻璃三档是 drawable-xhdpi 与
/// drawable-night-xhdpi 的 course_widget_bg_glass_*.9.png（WB_SPEC_283
/// 烘焙磨砂噪点，生成脚本与参数见规格）。本枚举的填充与描边色值必须与
/// 原生背景逐字对齐——设置页预览靠它模拟真机效果，改一处须同步另一处。
/// 存储值与原生 CourseWidgetProvider.presetDrawableRes 的 when 分支对齐，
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
    noiseStrength: 0,
  ),

  /// 玻璃淡：浅白 25% / 深黑 35%（282 拉大间距前为 40%/50%）。
  glassLight(
    storageValue: 'glass_light',
    label: '玻璃淡',
    lightFill: Color(0x40FFFFFF),
    lightStroke: Color(0x99FFFFFF),
    darkFill: Color(0x59000000),
    darkStroke: Color(0x40FFFFFF),
    noiseStrength: 1.0,
  ),

  /// 玻璃中：浅白 55% / 深黑 65%。
  glassMid(
    storageValue: 'glass_mid',
    label: '玻璃中',
    lightFill: Color(0x8CFFFFFF),
    lightStroke: Color(0x99FFFFFF),
    darkFill: Color(0xA6000000),
    darkStroke: Color(0x40FFFFFF),
    noiseStrength: 0.7,
  ),

  /// 玻璃浓：浅白 85% / 深黑 90%。
  glassStrong(
    storageValue: 'glass_strong',
    label: '玻璃浓',
    lightFill: Color(0xD9FFFFFF),
    lightStroke: Color(0x99FFFFFF),
    darkFill: Color(0xE6000000),
    darkStroke: Color(0x40FFFFFF),
    noiseStrength: 0.4,
  );

  const WidgetStylePreset({
    required this.storageValue,
    required this.label,
    required this.lightFill,
    required this.lightStroke,
    required this.darkFill,
    required this.darkStroke,
    required this.noiseStrength,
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

  /// 磨砂噪点强度（WB_SPEC_283）：淡/中/浓 = 1.0/0.7/0.4，原版 0。
  /// 原生 nine-patch 已按此烘焙；预览噪点层用它做 Opacity 缩放。
  final double noiseStrength;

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
  static const Color lightLine = Color(0xFF444444);
  static const Color lightSub = Color(0xFF8A8A8A);

  /// 浅色文字阴影（与 widget_text_shadow 浅色值对齐；深色为透明，不画）。
  static const Color lightShadow = Color(0x40000000);

  static const Color darkTitle = Color(0xFFEAE6E0);
  static const Color darkLine = Color(0xFFB8B4AE);
  static const Color darkSub = Color(0xFFA8A29E);

  static Color title({required bool dark}) => dark ? darkTitle : lightTitle;
  static Color line({required bool dark}) => dark ? darkLine : lightLine;
  static Color sub({required bool dark}) => dark ? darkSub : lightSub;
}
