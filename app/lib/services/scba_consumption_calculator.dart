/// 空呼（SCBA）个人耗气量纯函数计算与安全红线校验模块。
///
/// 与后端 `backend/src/calc.js` 及 `CalcConfig.durationMinFor` 保持同一换算系数：
/// - 物理空气量(L) = 气瓶容积(L) × 压力(MPa) × 10
/// - 训练实测耗气量(L/min) = (进入压力 - 离开压力) × 10 × 气瓶容积 ÷ 内部时间(分钟)
/// - 可用时间(分钟) = 气瓶容积(L) × 压力(MPa) × 10 ÷ 耗气量(L/min)
///
/// 生命安全红线（Fail-Safe）：
/// - 最低安全耗气量硬性下限为 [minSafeConsumptionLpm]（40 L/min），严禁按低于此值保存；
/// - 合理上限为 [maxSafeConsumptionLpm]（120 L/min），防止误输多一位数；
/// - 持久化读取与计算引擎调用时统一通过 [clampSafeConsumption] 兜底钳位。
library;

import 'package:flutter/foundation.dart';

/// 直接输入耗气量的校验结果。
@immutable
class ScbaConsumptionValidationResult {
  const ScbaConsumptionValidationResult({
    required this.isValid,
    required this.isBelowMinSafe,
    required this.isAboveMaxSafe,
    this.rawValue,
    this.effectiveValue,
    this.message,
  });

  /// 输入是否直接合法（在 [40, 120] 范围内）。
  final bool isValid;

  /// 是否因低于最低安全值（40 L/min）被拦截/保护。
  final bool isBelowMinSafe;

  /// 是否超出合理上限（120 L/min）。
  final bool isAboveMaxSafe;

  /// 用户输入的原始数值（非法/空输入时为 null）。
  final double? rawValue;

  /// 安全生效值：合法时等于四舍五入后原值；低于下限时钳位为 40.0；其余非法情况为 null。
  final double? effectiveValue;

  /// 面向现场用户的中文校验/安全提示。
  final String? message;
}

/// 基于训练读数（进入压力、离开压力、内部时间、气瓶容积）的测算结果。
@immutable
class ScbaTrainingCalcResult {
  const ScbaTrainingCalcResult({
    required this.canApply,
    required this.isBelowMinSafe,
    required this.isAboveMaxSafe,
    this.rawConsumptionLpm,
    this.effectiveConsumptionLpm,
    this.pressureDropMpa,
    this.errorMessage,
    this.safetyNotice,
  });

  /// 当前结果是否可应用保存（含被最低安全值 40 L/min 钳位保护后的结果）。
  final bool canApply;

  /// 实测计算值是否低于最低安全值（40 L/min）。
  final bool isBelowMinSafe;

  /// 实测计算值是否超出合理上限（120 L/min）。
  final bool isAboveMaxSafe;

  /// 公式算出的原始耗气量（保留 1 位小数）。
  final double? rawConsumptionLpm;

  /// 经最低安全值保护后的最终生效耗气量（L/min）。
  final double? effectiveConsumptionLpm;

  /// 消耗压降（进入压力 - 离开压力，MPa）。
  final double? pressureDropMpa;

  /// 输入非法或超出合理上限时的阻断错误提示。
  final String? errorMessage;

  /// 低于最低安全值时的高亮红色安全提示。
  final String? safetyNotice;
}

/// 空呼耗气量纯函数计算与安全边界校验工具。
abstract final class ScbaConsumptionCalculator {
  /// 系统默认耗气量（L/min，消防高强度作战保守基准，与后端保持一致）。
  static const double defaultConsumptionLpm = 80.0;

  /// 最低安全耗气量硬性下限（L/min），严禁低于此值保存或参与倒计时。
  static const double minSafeConsumptionLpm = 40.0;

  /// 合理耗气量上限（L/min），防止误输多一位数导致倒计时异常过短。
  static const double maxSafeConsumptionLpm = 120.0;

  /// MPa 换算为标准大气压空气量的倍率（1 MPa ≈ 10 bar）。
  static const double mpaToBarFactor = 10.0;

  /// 训练输入合法压力上限（MPa）。
  static const double maxPressureMpa = 35.0;

  /// 训练输入合法时长下限（分钟）。
  static const double minDurationMinutes = 1.0;

  /// 训练输入合法时长上限（分钟）。
  static const double maxDurationMinutes = 180.0;

  /// 现场标准气瓶容积选项（L）。
  static const List<double> allowedCylinderVolumes = <double>[6.8, 9.0];

  /// 常用直选耗气量档位（L/min）。
  static const List<double> presetConsumptionLevels = <double>[
    40.0,
    50.0,
    60.0,
    80.0,
    100.0,
  ];

  /// 保留 1 位小数（四舍五入）。
  static double round1(double value) => (value * 10).round() / 10;

  /// 格式化耗气量显示（整数去 `.0`，小数保留 1 位）。
  static String formatLpm(double value) {
    final rounded = round1(value);
    if ((rounded - rounded.roundToDouble()).abs() < 0.001) {
      return rounded.round().toString();
    }
    return rounded.toStringAsFixed(1);
  }

  /// 持久化读取与计算引擎兜底：强制钳位在 [minSafeConsumptionLpm, maxSafeConsumptionLpm]。
  static double clampSafeConsumption(
    double? value, {
    double fallback = defaultConsumptionLpm,
  }) {
    final safeFallback = (!fallback.isFinite || fallback <= 0)
        ? defaultConsumptionLpm
        : fallback < minSafeConsumptionLpm
        ? minSafeConsumptionLpm
        : fallback > maxSafeConsumptionLpm
        ? maxSafeConsumptionLpm
        : round1(fallback);
    if (value == null || !value.isFinite || value <= 0) {
      return safeFallback;
    }
    if (value < minSafeConsumptionLpm) return minSafeConsumptionLpm;
    if (value > maxSafeConsumptionLpm) return maxSafeConsumptionLpm;
    return round1(value);
  }

  /// 判断气瓶容积是否为允许的标准瓶型（6.8L / 9.0L）。
  static bool isAllowedCylinderVolume(double volumeLiters) =>
      (volumeLiters - 6.8).abs() < 0.01 || (volumeLiters - 9.0).abs() < 0.01;

  /// 校验用户直接输入的个人耗气量。
  static ScbaConsumptionValidationResult validateDirectInput(double? value) {
    if (value == null || !value.isFinite) {
      return const ScbaConsumptionValidationResult(
        isValid: false,
        isBelowMinSafe: false,
        isAboveMaxSafe: false,
        message: '请输入有效的数字耗气量（40–120 L/min）',
      );
    }
    if (value <= 0) {
      return ScbaConsumptionValidationResult(
        isValid: false,
        isBelowMinSafe: true,
        isAboveMaxSafe: false,
        rawValue: value,
        effectiveValue: minSafeConsumptionLpm,
        message:
            '耗气量必须大于 0，且不得低于最低安全值 ${formatLpm(minSafeConsumptionLpm)} L/min',
      );
    }
    if (value < minSafeConsumptionLpm) {
      return ScbaConsumptionValidationResult(
        isValid: false,
        isBelowMinSafe: true,
        isAboveMaxSafe: false,
        rawValue: value,
        effectiveValue: minSafeConsumptionLpm,
        message:
            '低于最低安全值 ${formatLpm(minSafeConsumptionLpm)} L/min，为保障火场撤离安全已限制最低为 ${formatLpm(minSafeConsumptionLpm)} L/min',
      );
    }
    if (value > maxSafeConsumptionLpm) {
      return ScbaConsumptionValidationResult(
        isValid: false,
        isBelowMinSafe: false,
        isAboveMaxSafe: true,
        rawValue: value,
        message:
            '耗气量不能超过 ${formatLpm(maxSafeConsumptionLpm)} L/min，请检查是否多输位数',
      );
    }
    final rounded = round1(value);
    return ScbaConsumptionValidationResult(
      isValid: true,
      isBelowMinSafe: false,
      isAboveMaxSafe: false,
      rawValue: rounded,
      effectiveValue: rounded,
    );
  }

  /// 根据训练实测的进入压力、离开压力、内部作业时长与气瓶容积计算个人耗气量。
  static ScbaTrainingCalcResult calculateFromTraining({
    required double? enterPressureMpa,
    required double? exitPressureMpa,
    required double? durationMinutes,
    required double cylinderVolumeLiters,
  }) {
    if (!cylinderVolumeLiters.isFinite ||
        !isAllowedCylinderVolume(cylinderVolumeLiters)) {
      return const ScbaTrainingCalcResult(
        canApply: false,
        isBelowMinSafe: false,
        isAboveMaxSafe: false,
        errorMessage: '气瓶容积仅支持标准 6.8 L 或 9 L 气瓶',
      );
    }
    if (enterPressureMpa == null ||
        !enterPressureMpa.isFinite ||
        exitPressureMpa == null ||
        !exitPressureMpa.isFinite ||
        durationMinutes == null ||
        !durationMinutes.isFinite) {
      return const ScbaTrainingCalcResult(
        canApply: false,
        isBelowMinSafe: false,
        isAboveMaxSafe: false,
        errorMessage: '请完整填写进入压力、离开压力与内部作业时间',
      );
    }
    if (enterPressureMpa <= 0 || enterPressureMpa > maxPressureMpa) {
      return const ScbaTrainingCalcResult(
        canApply: false,
        isBelowMinSafe: false,
        isAboveMaxSafe: false,
        errorMessage: '进入压力需在 0 到 35 MPa 之间',
      );
    }
    if (exitPressureMpa <= 0 || exitPressureMpa > maxPressureMpa) {
      return const ScbaTrainingCalcResult(
        canApply: false,
        isBelowMinSafe: false,
        isAboveMaxSafe: false,
        errorMessage: '离开压力需在 0 到 35 MPa 之间',
      );
    }
    if (enterPressureMpa <= exitPressureMpa) {
      return const ScbaTrainingCalcResult(
        canApply: false,
        isBelowMinSafe: false,
        isAboveMaxSafe: false,
        errorMessage: '进入压力必须高于离开压力',
      );
    }
    if (durationMinutes < minDurationMinutes ||
        durationMinutes > maxDurationMinutes) {
      return const ScbaTrainingCalcResult(
        canApply: false,
        isBelowMinSafe: false,
        isAboveMaxSafe: false,
        errorMessage: '内部作业时间需在 1 到 180 分钟之间',
      );
    }

    final drop = round1(enterPressureMpa - exitPressureMpa);
    final raw = round1(
      (enterPressureMpa - exitPressureMpa) *
          mpaToBarFactor *
          cylinderVolumeLiters /
          durationMinutes,
    );

    if (raw < minSafeConsumptionLpm) {
      return ScbaTrainingCalcResult(
        canApply: true,
        isBelowMinSafe: true,
        isAboveMaxSafe: false,
        rawConsumptionLpm: raw,
        effectiveConsumptionLpm: minSafeConsumptionLpm,
        pressureDropMpa: drop,
        safetyNotice:
            '实测值 ${formatLpm(raw)} L/min 低于最低安全值 ${formatLpm(minSafeConsumptionLpm)} L/min，'
            '为保障火场撤离安全已限制最低为 ${formatLpm(minSafeConsumptionLpm)} L/min',
      );
    }

    if (raw > maxSafeConsumptionLpm) {
      return ScbaTrainingCalcResult(
        canApply: false,
        isBelowMinSafe: false,
        isAboveMaxSafe: true,
        rawConsumptionLpm: raw,
        pressureDropMpa: drop,
        errorMessage:
            '计算结果 ${formatLpm(raw)} L/min 超出合理上限 ${formatLpm(maxSafeConsumptionLpm)} L/min，'
            '请核对压力读数与作业时间是否填写正确',
      );
    }

    return ScbaTrainingCalcResult(
      canApply: true,
      isBelowMinSafe: false,
      isAboveMaxSafe: false,
      rawConsumptionLpm: raw,
      effectiveConsumptionLpm: raw,
      pressureDropMpa: drop,
    );
  }

  /// 按当前气瓶容积、压力与耗气量试算物理理论可用时长（分钟）。
  static double estimateDurationMinutes({
    required double cylinderVolumeLiters,
    required double pressureMpa,
    required double consumptionLpm,
  }) {
    final safeConsumption = clampSafeConsumption(consumptionLpm);
    return cylinderVolumeLiters * pressureMpa * mpaToBarFactor / safeConsumption;
  }
}
