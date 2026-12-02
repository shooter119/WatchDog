import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:watchdog/design_system/design_system.dart';
import 'package:watchdog/features/monitor/state/alert_clock_store.dart';
import 'package:watchdog/features/monitor/state/monitor_store.dart';
import 'package:watchdog/features/monitor/ui/monitor_page.dart';
import 'package:watchdog/features/settings/state/settings_store.dart';
import 'package:watchdog/features/settings/ui/profile_hub_page.dart';
import 'package:watchdog/features/settings/ui/scba_consumption_sheet.dart';
import 'package:watchdog/services/alarm_service.dart';
import 'package:watchdog/services/settings.dart';
import 'package:watchdog/services/tts_service.dart';

class _SilentAlarm extends AlarmService {
  @override
  Future<void> stopAlarm() async {}
}

class _SilentTts extends TtsService {
  @override
  void speak(String text) {}
}

Future<void> _pumpHost(
  WidgetTester tester, {
  required Widget child,
  Size size = const Size(390, 844),
  double textScale = 1.0,
  Brightness brightness = Brightness.light,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  await tester.pumpWidget(
    MediaQuery(
      data: MediaQueryData(
        size: size,
        devicePixelRatio: 1.0,
        textScaler: TextScaler.linear(textScale),
        disableAnimations: true,
      ),
      child: MaterialApp(
        theme: buildCommandTheme(brightness),
        home: child,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('watchdog/screen'),
          (_) async => null,
        );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('watchdog/screen'), null);
  });

  group('ScbaConsumptionSheet 双模式交互与最低安全值保护', () {
    testWidgets('训练读数测算（6.8L 28→13 MPa 20分钟）精确得出 51 L/min 并保存', (
      tester,
    ) async {
      double? savedLpm;
      double? savedVol;
      await _pumpHost(
        tester,
        child: Scaffold(
          body: ScbaConsumptionSheet(
            currentConsumptionLpm: 80,
            cylinderVolL: 6.8,
            onSave: (lpm, vol) async {
              savedLpm = lpm;
              savedVol = vol;
            },
          ),
        ),
      );

      await tester.enterText(
        find.byKey(const Key('scba-enter-pressure-input')),
        '28',
      );
      await tester.enterText(
        find.byKey(const Key('scba-exit-pressure-input')),
        '13',
      );
      await tester.enterText(
        find.byKey(const Key('scba-duration-input')),
        '20',
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('scba-training-result-card')), findsOneWidget);
      expect(find.text('51 L/min'), findsOneWidget);

      await tester.tap(find.byKey(const Key('scba-sheet-save-btn')));
      await tester.pumpAndSettle();

      expect(savedLpm, 51.0);
      expect(savedVol, 6.8);
    });

    testWidgets('训练读数低于 40 L/min 时高亮安全提示并强制按 40 L/min 保存', (
      tester,
    ) async {
      double? savedLpm;
      await _pumpHost(
        tester,
        child: Scaffold(
          body: ScbaConsumptionSheet(
            currentConsumptionLpm: 80,
            cylinderVolL: 6.8,
            onSave: (lpm, _) async => savedLpm = lpm,
          ),
        ),
      );

      await tester.enterText(
        find.byKey(const Key('scba-enter-pressure-input')),
        '20',
      );
      await tester.enterText(
        find.byKey(const Key('scba-exit-pressure-input')),
        '15',
      );
      await tester.enterText(
        find.byKey(const Key('scba-duration-input')),
        '15',
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('scba-training-safety-banner')), findsOneWidget);
      expect(find.text('22.7 L/min'), findsOneWidget);
      expect(find.textContaining('按最低安全值 40 L/min 保存'), findsOneWidget);

      await tester.tap(find.byKey(const Key('scba-sheet-save-btn')));
      await tester.pumpAndSettle();

      expect(savedLpm, 40.0);
    });

    testWidgets('直接输入低于 40 L/min 禁止保存，改用最低安全值与恢复默认均正常', (
      tester,
    ) async {
      final saved = <double>[];
      await _pumpHost(
        tester,
        child: Scaffold(
          body: ScbaConsumptionSheet(
            currentConsumptionLpm: 60,
            cylinderVolL: 6.8,
            initialMode: ScbaConsumptionMode.directInput,
            onSave: (lpm, _) async => saved.add(lpm),
          ),
        ),
      );

      await tester.enterText(find.byKey(const Key('scba-direct-input')), '15');
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('scba-direct-error-banner')), findsOneWidget);
      // 直接点保存会被拦截，不会触发 onSave
      await tester.tap(find.byKey(const Key('scba-sheet-save-btn')));
      await tester.pumpAndSettle();
      expect(saved, isEmpty);

      // 点击「改为最低安全值 40 L/min」后再保存
      await tester.tap(find.byKey(const Key('scba-direct-use-min-safe-btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('scba-sheet-save-btn')));
      await tester.pumpAndSettle();
      expect(saved, <double>[40.0]);
    });

    testWidgets('点击恢复默认保存 80 L/min', (tester) async {
      double? savedLpm;
      await _pumpHost(
        tester,
        child: Scaffold(
          body: ScbaConsumptionSheet(
            currentConsumptionLpm: 52,
            cylinderVolL: 6.8,
            onSave: (lpm, _) async => savedLpm = lpm,
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('scba-sheet-reset-btn')));
      await tester.pumpAndSettle();
      expect(savedLpm, 80.0);
    });

    testWidgets('写入失败时弹窗不关闭并展示错误提示', (tester) async {
      await _pumpHost(
        tester,
        child: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showScbaConsumptionSheet(
                context,
                currentConsumptionLpm: 80,
                cylinderVolL: 6.8,
                initialMode: ScbaConsumptionMode.directInput,
                onSave: (_, __) async => throw StateError('磁盘写入失败'),
              ),
              child: const Text('打开面板'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开面板'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('scba-direct-input')), '55');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('scba-sheet-save-btn')));
      await tester.pumpAndSettle();

      // 弹窗仍在屏幕上未关闭，且展示错误提示
      expect(find.byType(ScbaConsumptionSheet), findsOneWidget);
      expect(find.textContaining('保存耗气量失败'), findsOneWidget);
    });

    testWidgets('数字输入框禁止录入多个小数点', (tester) async {
      await _pumpHost(
        tester,
        child: const Scaffold(
          body: ScbaConsumptionSheet(
            currentConsumptionLpm: 80,
            cylinderVolL: 6.8,
          ),
        ),
      );

      final enterField = find.byKey(const Key('scba-enter-pressure-input'));
      await tester.enterText(enterField, '28.5');
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(enterField).controller?.text, '28.5');

      // 再次输入含双小数点的非法文本，格式化器拒绝并保留原值
      await tester.enterText(enterField, '28..5');
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(enterField).controller?.text, '28.5');
    });

    for (final brightness in Brightness.values) {
      final themeName = brightness == Brightness.light ? '昼白' : '暗曜';
      testWidgets('360dp @ 130% 字体缩放 $themeName主题双模式零溢出', (tester) async {
        await _pumpHost(
          tester,
          size: const Size(360, 740),
          textScale: 1.3,
          brightness: brightness,
          child: const Scaffold(
            body: ScbaConsumptionSheet(
              currentConsumptionLpm: 80,
              cylinderVolL: 6.8,
            ),
          ),
        );

        // 训练模式触发安全提示态
        await tester.enterText(
          find.byKey(const Key('scba-enter-pressure-input')),
          '20',
        );
        await tester.enterText(
          find.byKey(const Key('scba-exit-pressure-input')),
          '15',
        );
        await tester.enterText(
          find.byKey(const Key('scba-duration-input')),
          '15',
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // 切到直接设置模式触发低于安全值提示态
        await tester.tap(find.byKey(const Key('scba-mode-direct')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('scba-direct-input')), '18');
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('设置页与安全管控入口联动', () {
    testWidgets('ProfileHubPage 计算参数内联保护、打开测算弹窗与恢复默认全链路生效', (
      tester,
    ) async {
      final store = SettingsStore(
        gateway: SettingsGateway(nowMs: () => 1700000010000),
      );
      addTearDown(store.dispose);

      await _pumpHost(tester, child: ProfileHubPage(store: store));

      final list = find.byType(ListView).first;
      final scrollable = find
          .descendant(of: list, matching: find.byType(Scrollable))
          .first;
      await tester.scrollUntilVisible(
        find.text('计算参数'),
        200,
        scrollable: scrollable,
      );
      await tester.tap(find.text('计算参数'));
      await tester.pumpAndSettle();

      // 输入低于 40 的值，展示内联红色警告且不落盘
      await tester.scrollUntilVisible(
        find.widgetWithText(TextField, '消耗率'),
        200,
        scrollable: scrollable,
      );
      await tester.enterText(find.widgetWithText(TextField, '消耗率'), '20');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('settings-consumption-warning')), findsOneWidget);
      expect(await Settings.consumptionLpm, 80.0);

      // 点击「按最低安全值 40 L/min 应用」
      await tester.scrollUntilVisible(
        find.byKey(const Key('settings-consumption-apply-min-btn')),
        200,
        scrollable: scrollable,
      );
      await tester.tap(find.byKey(const Key('settings-consumption-apply-min-btn')));
      await tester.pumpAndSettle();
      expect(await Settings.consumptionLpm, 40.0);

      // 点击「训练读数测算」弹窗输入 28→13 MPa 20 分钟 -> 保存 51 L/min
      await tester.tap(
        find.byKey(const Key('settings-open-scba-calculator-btn')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('scba-enter-pressure-input')),
        '28',
      );
      await tester.enterText(
        find.byKey(const Key('scba-exit-pressure-input')),
        '13',
      );
      await tester.enterText(
        find.byKey(const Key('scba-duration-input')),
        '20',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('scba-sheet-save-btn')));
      await tester.pumpAndSettle();
      expect(await Settings.consumptionLpm, 51.0);

      // 点击「恢复默认 (80)」
      await tester.tap(find.byKey(const Key('settings-reset-consumption-btn')));
      await tester.pumpAndSettle();
      expect(await Settings.consumptionLpm, 80.0);

      // P2-2 回归：输入框存在未保存的非法草稿 15 时，打开测算弹窗仍展示已落盘生效值 80 L/min
      await tester.enterText(find.widgetWithText(TextField, '消耗率'), '15');
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('settings-open-scba-calculator-btn')),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const Key('scba-current-summary')),
          matching: find.text('80 L/min'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('MonitorPage 注入回调时显示空呼耗气量设置快捷入口并响应点击', (
      tester,
    ) async {
      var opened = 0;
      final monitor = MonitorStore(nowMs: () => 1700000000000);
      final clock = AlertClockStore(
        alarm: _SilentAlarm(),
        tts: _SilentTts(),
        entriesProvider: () => monitor.entries,
        calcConfigProvider: () => monitor.calcConfig,
        nowMs: () => 1700000000000,
      );
      addTearDown(monitor.dispose);
      addTearDown(clock.dispose);

      await _pumpHost(
        tester,
        child: Scaffold(
          body: MonitorPage(
            monitorStore: monitor,
            alertClockStore: clock,
            onOpenConsumptionSettings: () => opened++,
            nowMs: () => 1700000000000,
          ),
        ),
      );

      final btn = find.byKey(const Key('monitor-consumption-btn'));
      expect(btn, findsOneWidget);
      await tester.tap(btn);
      await tester.pumpAndSettle();
      expect(opened, 1);
    });
  });
}
