import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:watchdog/features/monitor/data/models/calc_config.dart';
import 'package:watchdog/features/settings/state/settings_store.dart';
import 'package:watchdog/services/scba_consumption_calculator.dart';
import 'package:watchdog/services/settings.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  group('ScbaConsumptionCalculator 纯函数计算与安全红线', () {
    test('6.8L 气瓶标准训练读数公式计算准确', () {
      // (28 - 13) * 10 * 6.8 / 20 = 51.0 L/min
      final res = ScbaConsumptionCalculator.calculateFromTraining(
        enterPressureMpa: 28,
        exitPressureMpa: 13,
        durationMinutes: 20,
        cylinderVolumeLiters: 6.8,
      );
      expect(res.canApply, isTrue);
      expect(res.isBelowMinSafe, isFalse);
      expect(res.isAboveMaxSafe, isFalse);
      expect(res.pressureDropMpa, 15.0);
      expect(res.rawConsumptionLpm, 51.0);
      expect(res.effectiveConsumptionLpm, 51.0);
      expect(res.errorMessage, isNull);
      expect(res.safetyNotice, isNull);
    });

    test('9.0L 气瓶训练读数公式计算准确', () {
      // (30 - 15) * 10 * 9.0 / 25 = 54.0 L/min
      final res = ScbaConsumptionCalculator.calculateFromTraining(
        enterPressureMpa: 30,
        exitPressureMpa: 15,
        durationMinutes: 25,
        cylinderVolumeLiters: 9.0,
      );
      expect(res.canApply, isTrue);
      expect(res.isBelowMinSafe, isFalse);
      expect(res.rawConsumptionLpm, 54.0);
      expect(res.effectiveConsumptionLpm, 54.0);
    });

    test('训练读数非法输入全部拦截（离开>=进入、0分钟、负数、NaN、超限）', () {
      // 离开压力 == 进入压力
      final eq = ScbaConsumptionCalculator.calculateFromTraining(
        enterPressureMpa: 20,
        exitPressureMpa: 20,
        durationMinutes: 15,
        cylinderVolumeLiters: 6.8,
      );
      expect(eq.canApply, isFalse);
      expect(eq.errorMessage, contains('高于'));

      // 离开压力 > 进入压力
      final rev = ScbaConsumptionCalculator.calculateFromTraining(
        enterPressureMpa: 12,
        exitPressureMpa: 20,
        durationMinutes: 15,
        cylinderVolumeLiters: 6.8,
      );
      expect(rev.canApply, isFalse);

      // 0 分钟与超 180 分钟
      final zeroDur = ScbaConsumptionCalculator.calculateFromTraining(
        enterPressureMpa: 25,
        exitPressureMpa: 15,
        durationMinutes: 0,
        cylinderVolumeLiters: 6.8,
      );
      expect(zeroDur.canApply, isFalse);

      final hugeDur = ScbaConsumptionCalculator.calculateFromTraining(
        enterPressureMpa: 25,
        exitPressureMpa: 15,
        durationMinutes: 200,
        cylinderVolumeLiters: 6.8,
      );
      expect(hugeDur.canApply, isFalse);

      // 负数与 NaN
      final neg = ScbaConsumptionCalculator.calculateFromTraining(
        enterPressureMpa: -10,
        exitPressureMpa: 5,
        durationMinutes: 10,
        cylinderVolumeLiters: 6.8,
      );
      expect(neg.canApply, isFalse);

      final nan = ScbaConsumptionCalculator.calculateFromTraining(
        enterPressureMpa: double.nan,
        exitPressureMpa: 10,
        durationMinutes: 10,
        cylinderVolumeLiters: 6.8,
      );
      expect(nan.canApply, isFalse);

      // 超出 35 MPa
      final overPressure = ScbaConsumptionCalculator.calculateFromTraining(
        enterPressureMpa: 36,
        exitPressureMpa: 10,
        durationMinutes: 20,
        cylinderVolumeLiters: 6.8,
      );
      expect(overPressure.canApply, isFalse);

      // 非标准气瓶容积
      final badVol = ScbaConsumptionCalculator.calculateFromTraining(
        enterPressureMpa: 28,
        exitPressureMpa: 13,
        durationMinutes: 20,
        cylinderVolumeLiters: 7.5,
      );
      expect(badVol.canApply, isFalse);
    });

    test('训练读数低于最低安全值 40 L/min 时触发硬性保护并钳位到 40', () {
      // (20 - 15) * 10 * 6.8 / 15 = 22.666... -> 22.7 L/min < 40
      final res = ScbaConsumptionCalculator.calculateFromTraining(
        enterPressureMpa: 20,
        exitPressureMpa: 15,
        durationMinutes: 15,
        cylinderVolumeLiters: 6.8,
      );
      expect(res.canApply, isTrue);
      expect(res.isBelowMinSafe, isTrue);
      expect(res.rawConsumptionLpm, 22.7);
      expect(
        res.effectiveConsumptionLpm,
        ScbaConsumptionCalculator.minSafeConsumptionLpm,
      );
      expect(res.safetyNotice, contains('40 L/min'));
    });

    test('训练读数高于合理上限 120 L/min 时拦截保存', () {
      // (30 - 5) * 10 * 6.8 / 10 = 170.0 L/min > 120
      final res = ScbaConsumptionCalculator.calculateFromTraining(
        enterPressureMpa: 30,
        exitPressureMpa: 5,
        durationMinutes: 10,
        cylinderVolumeLiters: 6.8,
      );
      expect(res.canApply, isFalse);
      expect(res.isAboveMaxSafe, isTrue);
      expect(res.rawConsumptionLpm, 170.0);
      expect(res.errorMessage, contains('120 L/min'));
    });

    test('直接输入校验严格守住 [40, 120] 边界', () {
      expect(ScbaConsumptionCalculator.validateDirectInput(40).isValid, isTrue);
      expect(ScbaConsumptionCalculator.validateDirectInput(80).isValid, isTrue);
      expect(
        ScbaConsumptionCalculator.validateDirectInput(120).isValid,
        isTrue,
      );

      final tooLow = ScbaConsumptionCalculator.validateDirectInput(15);
      expect(tooLow.isValid, isFalse);
      expect(tooLow.isBelowMinSafe, isTrue);
      expect(tooLow.effectiveValue, 40.0);
      expect(tooLow.message, contains('40 L/min'));

      final justBelow = ScbaConsumptionCalculator.validateDirectInput(39.96);
      expect(justBelow.isValid, isFalse);
      expect(justBelow.isBelowMinSafe, isTrue);
      expect(
        () => Settings.validateCalculationParameters(consumptionLpm: 39.96),
        throwsArgumentError,
      );

      final justAbove = ScbaConsumptionCalculator.validateDirectInput(120.04);
      expect(justAbove.isValid, isFalse);
      expect(justAbove.isAboveMaxSafe, isTrue);
      expect(
        () => Settings.validateCalculationParameters(consumptionLpm: 120.04),
        throwsArgumentError,
      );

      final nan = ScbaConsumptionCalculator.validateDirectInput(double.nan);
      expect(nan.isValid, isFalse);
    });

    test('clampSafeConsumption 对非法或越界 fallback 同样安全钳位', () {
      expect(
        ScbaConsumptionCalculator.clampSafeConsumption(null, fallback: 10),
        40.0,
      );
      expect(
        ScbaConsumptionCalculator.clampSafeConsumption(null, fallback: 250),
        120.0,
      );
      expect(
        ScbaConsumptionCalculator.clampSafeConsumption(null, fallback: -5),
        80.0,
      );
      expect(
        ScbaConsumptionCalculator.clampSafeConsumption(
          double.nan,
          fallback: double.infinity,
        ),
        80.0,
      );
    });
  });

  group('Settings 持久化兜底与 CalcConfig 联动', () {
    test('Settings 写入拒绝低于 40 或高于 120，读取与同步兜底钳位', () async {
      await expectLater(Settings.setConsumptionLpm(39.9), throwsArgumentError);
      await expectLater(Settings.setConsumptionLpm(15), throwsArgumentError);
      await expectLater(Settings.setConsumptionLpm(121), throwsArgumentError);

      await Settings.setConsumptionLpm(51.0);
      expect(await Settings.consumptionLpm, 51.0);

      // 模拟历史/篡改脏数据落盘
      final sp = await SharedPreferences.getInstance();
      await sp.setDouble('consumption_lpm', 18.0);
      expect(await Settings.consumptionLpm, 40.0);
      expect((await Settings.toSyncMap())['consumption_lpm'], 40.0);

      await sp.setDouble('consumption_lpm', 250.0);
      expect(await Settings.consumptionLpm, 120.0);

      await sp.setDouble('consumption_lpm', -5.0);
      expect(await Settings.consumptionLpm, 80.0);

      // 云端下发异常低值时自动钳位到 40
      await Settings.applyFromServer(
        <String, dynamic>{'consumption_lpm': 22.0},
        updatedAt: 1700000000000,
      );
      expect(await Settings.consumptionLpm, 40.0);

      // 恢复系统默认
      await Settings.resetConsumptionLpm();
      expect(await Settings.consumptionLpm, 80.0);
    });

    test('CalcConfig 联动自定义耗气量并对异常低值强制安全钳位', () {
      // 合法自定义耗气量 50 L/min：6.8L 瓶 25 MPa -> 6.8 * 25 * 10 / 50 = 34.0 min
      final customCfg = CalcConfig(
        cylinderVolL: 6.8,
        fullPressureMpa: 30,
        consumptionLpm: 50,
        warnMin: 10,
        alarmMin: 5,
      );
      expect(customCfg.consumptionLpm, 50.0);
      expect(customCfg.durationMinFor(25), closeTo(34.0, 0.001));

      // 异常低值 10 L/min 被强制钳位至 40 L/min，防止倒计时虚高
      final unsafeCfg = CalcConfig(
        cylinderVolL: 6.8,
        fullPressureMpa: 30,
        consumptionLpm: 10,
        warnMin: 10,
        alarmMin: 5,
      );
      expect(unsafeCfg.consumptionLpm, 40.0);
      expect(unsafeCfg.durationMinFor(20), closeTo(34.0, 0.001));

      // 单次调用传入异常低值同样受钳位保护
      expect(
        customCfg.durationMinFor(20, consumptionLpm: 5),
        closeTo(34.0, 0.001),
      );

      // fromJson 异常低值同样受钳位保护
      final fromJsonCfg = CalcConfig.fromJson(<String, dynamic>{
        'calc': <String, dynamic>{
          'cylinderVolL': 6.8,
          'fullPressureMpa': 30,
          'consumptionLpm': 12,
          'warnMin': 10,
          'alarmMin': 5,
        },
      });
      expect(fromJsonCfg.consumptionLpm, 40.0);
    });

    test('SettingsStore 未加载或存在无关非法草稿时原子保存耗气量不覆写其他设置且异常会上抛', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'real_name': '张伟',
        'full_pressure_mpa': 28.0,
        'warn_min': 12,
        'alarm_min': 6,
        'consumption_lpm': 80.0,
      });

      var refreshed = 0;
      var synced = 0;
      final store = SettingsStore(
        gateway: SettingsGateway(
          nowMs: () => 1700000099000,
          onRefreshConfig: () async => refreshed++,
          onSyncSettings: () => synced++,
        ),
      );
      addTearDown(store.dispose);

      // 模拟 SettingsStore 尚未 load()，且存在无关非法草稿
      expect(store.loaded, isFalse);
      store.updateDraftInputs(fullPressureText: 'not-a-number');

      await store.applyScbaConsumption(52.0, cylinderVolL: 9.0);

      expect(await Settings.consumptionLpm, 52.0);
      expect(await Settings.cylinderVolL, 9.0);
      expect(await Settings.modifiedAt, 1700000099000);
      // 严禁覆写既有已落盘字段
      expect(await Settings.realName, '张伟');
      expect(await Settings.fullPressureMpa, 28.0);
      expect(await Settings.warnMin, 12);
      expect(await Settings.alarmMin, 6);
      expect(refreshed, 1);
      expect(synced, 1);
      expect(store.saveState, SettingsSaveState.saved);

      // 写入/刷新链路失败时向上抛出，不吞错
      final failingStore = SettingsStore(
        gateway: SettingsGateway(
          onRefreshConfig: () async => throw StateError('refresh failed'),
        ),
      );
      addTearDown(failingStore.dispose);
      await expectLater(
        failingStore.applyScbaConsumption(60.0),
        throwsStateError,
      );
      expect(failingStore.saveState, SettingsSaveState.failed);
    });
  });
}
