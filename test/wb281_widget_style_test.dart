import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoma_timetable/pages/settings_sections.dart';
import 'package:xiaoma_timetable/utils/widget_style.dart';

/// WB_SPEC_281：桌面小部件样式预设（原版/玻璃三档）+ 设置页预览。
///
/// home_widget 平台通道用内存 map 模拟：读预设、写预设、updateWidget
/// 都走真通道名与真参数键，页面行为与真机一致。
void main() {
  group('WidgetStylePreset 枚举', () {
    test('存储值与中文名四档齐全', () {
      expect(
        WidgetStylePreset.values.map((p) => p.storageValue),
        ['original', 'glass_light', 'glass_mid', 'glass_strong'],
      );
      expect(
        WidgetStylePreset.values.map((p) => p.label),
        ['原版', '玻璃淡', '玻璃中', '玻璃浓'],
      );
    });

    test('fromStorageValue 往返，未知/空回原版', () {
      for (final preset in WidgetStylePreset.values) {
        expect(
          WidgetStylePreset.fromStorageValue(preset.storageValue),
          preset,
        );
      }
      expect(
        WidgetStylePreset.fromStorageValue(null),
        WidgetStylePreset.original,
      );
      expect(
        WidgetStylePreset.fromStorageValue(''),
        WidgetStylePreset.original,
      );
      expect(
        WidgetStylePreset.fromStorageValue('glass'),
        WidgetStylePreset.original,
      );
    });

    test('填充/描边色值与 drawable XML 对齐（规格 3.1 表）', () {
      expect(WidgetStylePreset.original.lightFill, const Color(0xFFF8F8F8));
      expect(WidgetStylePreset.original.darkFill, const Color(0xFF2B2B2B));
      expect(WidgetStylePreset.original.lightStroke, isNull);
      expect(WidgetStylePreset.original.darkStroke, isNull);

      expect(WidgetStylePreset.glassLight.lightFill, const Color(0x40FFFFFF));
      expect(WidgetStylePreset.glassLight.darkFill, const Color(0x59000000));
      expect(WidgetStylePreset.glassMid.lightFill, const Color(0x8CFFFFFF));
      expect(WidgetStylePreset.glassMid.darkFill, const Color(0xA6000000));
      expect(WidgetStylePreset.glassStrong.lightFill, const Color(0xD9FFFFFF));
      expect(WidgetStylePreset.glassStrong.darkFill, const Color(0xE6000000));

      // 磨砂强度（WB_SPEC_284）：关闭/轻/中/强，默认中，未知回中。
      expect(WidgetFrostLevel.off.strength, 0);
      expect(WidgetFrostLevel.light.strength, 0.3);
      expect(WidgetFrostLevel.mid.strength, 1.0);
      expect(WidgetFrostLevel.strong.strength, 1.0);
      expect(WidgetFrostLevel.fromStorageValue(null), WidgetFrostLevel.mid);
      expect(WidgetFrostLevel.fromStorageValue('off'), WidgetFrostLevel.off);
      expect(
        WidgetFrostLevel.fromStorageValue('junk'),
        WidgetFrostLevel.mid,
      );

      for (final preset in [
        WidgetStylePreset.glassLight,
        WidgetStylePreset.glassMid,
        WidgetStylePreset.glassStrong,
      ]) {
        expect(preset.lightStroke, const Color(0x99FFFFFF));
        expect(preset.darkStroke, const Color(0x40FFFFFF));
      }
    });
  });

  group('WidgetSettingsPage 样式区', () {
    late Map<String, Object?> store;

    setUp(() {
      store = <String, Object?>{};
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('home_widget'),
              (call) async {
        final args = (call.arguments as Map).cast<String, Object?>();
        switch (call.method) {
          case 'getWidgetData':
            return store[args['id']];
          case 'saveWidgetData':
            store[args['id'] as String] = args['data'];
            return true;
          case 'updateWidget':
            return true;
          default:
            return null;
        }
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('home_widget'), null);
    });

    Future<void> pumpPage(WidgetTester tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(home: WidgetSettingsPage()),
        ),
      );
      // 读预设的 future 落定，样式区从占位切到选项+预览
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    Color previewColor(WidgetTester tester) {
      final container =
          tester.widget<Container>(find.byKey(kWidgetStylePreviewKey));
      return (container.decoration! as BoxDecoration).color!;
    }

    testWidgets('四档选项齐全，无存储时默认原版，预览为原版浅色实心',
        (tester) async {
      await pumpPage(tester);

      expect(find.text('小部件样式'), findsOneWidget);
      for (final label in ['原版', '玻璃淡', '玻璃中', '玻璃浓']) {
        expect(find.text(label), findsOneWidget);
      }
      expect(previewColor(tester), const Color(0xFFF8F8F8));
    });

    testWidgets('已存玻璃浓时进页面即选中玻璃浓', (tester) async {
      store['widget_style_preset'] = 'glass_strong';
      await pumpPage(tester);

      expect(previewColor(tester), const Color(0xD9FFFFFF));
    });

    testWidgets('点玻璃中预览变 55% 白且写入偏好，切深色变 65% 黑，再点原版变深色实心',
        (tester) async {
      await pumpPage(tester);

      await tester.tap(find.text('玻璃中'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(previewColor(tester), const Color(0x8CFFFFFF));
      expect(store['widget_style_preset'], 'glass_mid');

      await tester.tap(find.text('深色'));
      await tester.pump();
      expect(previewColor(tester), const Color(0xA6000000));

      await tester.tap(find.text('原版'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(previewColor(tester), const Color(0xFF2B2B2B));
      expect(store['widget_style_preset'], 'original');
    });

    testWidgets('286 栅格标签齐全，一键添加不支持时弹手动说明', (tester) async {
      await pumpPage(tester);
      expect(find.text('预览深浅'), findsOneWidget);
      expect(find.text('玻璃档位'), findsOneWidget);
      expect(find.text('磨砂强度'), findsOneWidget);
      expect(find.text('添加到桌面'), findsOneWidget);
      await tester.tap(find.text('添加到桌面'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('手动添加小部件'), findsOneWidget);
    });
  });
}
