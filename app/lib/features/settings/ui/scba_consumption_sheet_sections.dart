import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../design_system/design_system.dart';
import '../../../services/scba_consumption_calculator.dart';
import 'settings_widgets.dart';

/// 训练实测计算表单（气瓶容积选择 + 进入/离开压力 + 内部时间 + 实时计算结果）。
class ScbaTrainingModeSection extends StatelessWidget {
  const ScbaTrainingModeSection({
    super.key,
    required this.cylinderVolL,
    required this.onSelectCylinderVol,
    required this.enterController,
    required this.exitController,
    required this.durationController,
    required this.hasAnyInput,
    required this.result,
    required this.onInputChanged,
  });

  final double cylinderVolL;
  final ValueChanged<double> onSelectCylinderVol;
  final TextEditingController enterController;
  final TextEditingController exitController;
  final TextEditingController durationController;
  final bool hasAnyInput;
  final ScbaTrainingCalcResult result;
  final VoidCallback onInputChanged;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final colors = ds.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          '气瓶容积',
          style: ds.typography.caption.copyWith(
            color: colors.textSecondary,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: DsSpacing.xs),
        Row(
          children: <Widget>[
            for (var i = 0; i < ScbaConsumptionCalculator.allowedCylinderVolumes.length; i++) ...<Widget>[
              if (i > 0) const SizedBox(width: DsSpacing.sm),
              Expanded(
                child: _volumeChip(
                  context,
                  volume: ScbaConsumptionCalculator.allowedCylinderVolumes[i],
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: DsSpacing.md),
        ScbaNumberInputField(
          fieldKey: const Key('scba-enter-pressure-input'),
          controller: enterController,
          label: '进入火场压力',
          hint: '例如 28',
          suffix: 'MPa',
          onChanged: onInputChanged,
        ),
        const SizedBox(height: DsSpacing.sm),
        ScbaNumberInputField(
          fieldKey: const Key('scba-exit-pressure-input'),
          controller: exitController,
          label: '离开火场压力',
          hint: '例如 13',
          suffix: 'MPa',
          onChanged: onInputChanged,
        ),
        const SizedBox(height: DsSpacing.sm),
        ScbaNumberInputField(
          fieldKey: const Key('scba-duration-input'),
          controller: durationController,
          label: '内部作业时间',
          hint: '例如 20（1–180）',
          suffix: '分钟',
          onChanged: onInputChanged,
        ),
        const SizedBox(height: DsSpacing.md),
        _buildResultCard(context),
      ],
    );
  }

  Widget _volumeChip(BuildContext context, {required double volume}) {
    final ds = context.ds;
    final colors = ds.colors;
    final selected = (cylinderVolL - volume).abs() < 0.01;
    final label = '${volume == 9.0 ? '9' : '6.8'} L 气瓶';
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: DsSizes.touchTarget),
      child: Material(
        key: Key('scba-vol-$volume'),
        color: selected ? colors.brand.withValues(alpha: 0.14) : colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: DsRadius.borderMd,
          side: BorderSide(
            color: selected ? colors.brand : colors.border,
            width: selected ? 1.5 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            HapticFeedback.selectionClick();
            onSelectCylinderVol(volume);
          },
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: DsSpacing.sm,
                vertical: DsSpacing.sm,
              ),
              child: Text(
                label,
                style: ds.typography.bodyTabular.copyWith(
                  fontWeight: FontWeight.w700,
                  color: selected ? colors.brandText : colors.textPrimary,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildResultCard(BuildContext context) {
    final ds = context.ds;
    final colors = ds.colors;
    if (!hasAnyInput) {
      return const SettingsNoticeBanner(
        status: DsStatus.neutral,
        icon: DsIcons.info,
        title: '计算公式',
        text: '耗气量 = (进入压力 − 离开压力) × 10 × 气瓶容积 ÷ 内部时间',
      );
    }
    if (result.errorMessage != null) {
      return SettingsNoticeBanner(
        key: const Key('scba-training-error-banner'),
        status: DsStatus.alarm,
        icon: DsIcons.warning,
        title: '无法计算',
        text: result.errorMessage!,
      );
    }
    final raw = result.rawConsumptionLpm!;
    final effective = result.effectiveConsumptionLpm!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SurfaceCard(
          key: const Key('scba-training-result-card'),
          level: DsSurfaceLevel.flat,
          backgroundColor: colors.surfaceMuted,
          padding: const EdgeInsets.all(DsSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '实测耗气量结果',
                style: ds.typography.caption.copyWith(
                  color: colors.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: DsSpacing.xs),
              Wrap(
                spacing: DsSpacing.sm,
                runSpacing: DsSpacing.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  Text(
                    '${ScbaConsumptionCalculator.formatLpm(raw)} L/min',
                    style: DsTypography.tabular(
                      ds.typography.metric.copyWith(
                        color: result.isBelowMinSafe
                            ? colors.alarmText
                            : colors.safeText,
                      ),
                    ),
                  ),
                  StatusPill(
                    status: result.isBelowMinSafe ? DsStatus.alarm : DsStatus.safe,
                    icon: result.isBelowMinSafe
                        ? DsIcons.statusAlarm
                        : DsIcons.statusSafe,
                    label: result.isBelowMinSafe
                        ? '已限制最低 ${ScbaConsumptionCalculator.formatLpm(effective)} L/min'
                        : '安全有效',
                  ),
                ],
              ),
              const SizedBox(height: DsSpacing.xs),
              Text(
                '压降 ${ScbaConsumptionCalculator.formatLpm(result.pressureDropMpa!)} MPa · '
                '${cylinderVolL == 9.0 ? '9' : '6.8'} L 瓶',
                style: ds.typography.captionTabular.copyWith(
                  color: colors.textTertiary,
                ),
              ),
            ],
          ),
        ),
        if (result.safetyNotice != null) ...<Widget>[
          const SizedBox(height: DsSpacing.sm),
          SettingsNoticeBanner(
            key: const Key('scba-training-safety-banner'),
            status: DsStatus.alarm,
            icon: DsIcons.warning,
            title: '最低安全值保护已触发',
            text: result.safetyNotice!,
          ),
        ],
      ],
    );
  }
}

/// 直接输入/快捷档位选择表单。
class ScbaDirectModeSection extends StatelessWidget {
  const ScbaDirectModeSection({
    super.key,
    required this.directController,
    required this.result,
    required this.onInputChanged,
    required this.onSelectPreset,
  });

  final TextEditingController directController;
  final ScbaConsumptionValidationResult result;
  final VoidCallback onInputChanged;
  final ValueChanged<double> onSelectPreset;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final colors = ds.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        ScbaNumberInputField(
          fieldKey: const Key('scba-direct-input'),
          controller: directController,
          label: '个人空呼耗气量',
          hint: '请输入 40–120',
          suffix: 'L/min',
          onChanged: onInputChanged,
        ),
        const SizedBox(height: DsSpacing.sm),
        Text(
          '常用快捷档位（L/min）',
          style: ds.typography.caption.copyWith(
            color: colors.textSecondary,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: DsSpacing.xs),
        Wrap(
          spacing: DsSpacing.sm,
          runSpacing: DsSpacing.sm,
          children: <Widget>[
            for (final level in ScbaConsumptionCalculator.presetConsumptionLevels)
              _presetButton(context, level: level),
          ],
        ),
        if (!result.isValid && result.message != null) ...<Widget>[
          const SizedBox(height: DsSpacing.md),
          SettingsNoticeBanner(
            key: const Key('scba-direct-error-banner'),
            status: DsStatus.alarm,
            icon: DsIcons.warning,
            title: result.isBelowMinSafe ? '低于最低安全值' : '输入无效',
            text: result.message!,
          ),
          if (result.isBelowMinSafe) ...<Widget>[
            const SizedBox(height: DsSpacing.sm),
            CommandButton(
              key: const Key('scba-direct-use-min-safe-btn'),
              label: '改为最低安全值 40 L/min',
              icon: DsIcons.shieldCheck,
              variant: CommandButtonVariant.secondary,
              expanded: true,
              onPressed: () => onSelectPreset(
                ScbaConsumptionCalculator.minSafeConsumptionLpm,
              ),
            ),
          ],
        ],
      ],
    );
  }

  Widget _presetButton(BuildContext context, {required double level}) {
    final ds = context.ds;
    final colors = ds.colors;
    final parsed = double.tryParse(directController.text.trim());
    final selected = parsed != null && (parsed - level).abs() < 0.05;
    final label = ScbaConsumptionCalculator.formatLpm(level);
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minWidth: 64,
        minHeight: DsSizes.touchTarget,
      ),
      child: Material(
        key: Key('scba-preset-$label'),
        color: selected ? colors.brand : colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: DsRadius.borderMd,
          side: BorderSide(color: selected ? colors.brand : colors.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => onSelectPreset(level),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: DsSpacing.md,
              vertical: DsSpacing.sm,
            ),
            child: Center(
              widthFactor: 1,
              child: Text(
                label,
                style: ds.typography.bodyTabular.copyWith(
                  fontWeight: FontWeight.w700,
                  color: selected ? colors.onBrand : colors.textPrimary,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 等宽数字输入框（支持小数，统一 DS v3.0 边框与单位后缀）。
class ScbaNumberInputField extends StatelessWidget {
  const ScbaNumberInputField({
    super.key,
    required this.fieldKey,
    required this.controller,
    required this.label,
    required this.hint,
    required this.suffix,
    required this.onChanged,
  });

  final Key fieldKey;
  final TextEditingController controller;
  final String label;
  final String hint;
  final String suffix;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final colors = ds.colors;
    final border = OutlineInputBorder(
      borderRadius: DsRadius.borderMd,
      borderSide: BorderSide(color: colors.border),
    );
    return TextField(
      key: fieldKey,
      controller: controller,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: <TextInputFormatter>[
        TextInputFormatter.withFunction((oldValue, newValue) {
          if (newValue.text.isEmpty ||
              RegExp(r'^\d*\.?\d*$').hasMatch(newValue.text)) {
            return newValue;
          }
          return oldValue;
        }),
      ],
      onChanged: (_) => onChanged(),
      style: ds.typography.bodyTabular.copyWith(color: colors.textPrimary),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        suffixText: suffix,
        filled: true,
        fillColor: colors.surface,
        border: border,
        enabledBorder: border,
        focusedBorder: OutlineInputBorder(
          borderRadius: DsRadius.borderMd,
          borderSide: BorderSide(color: colors.brand, width: 2),
        ),
        suffixStyle: ds.typography.caption.copyWith(
          color: colors.textSecondary,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
