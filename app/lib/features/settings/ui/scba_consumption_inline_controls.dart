import 'package:flutter/material.dart';

import '../../../design_system/design_system.dart';
import '../../../services/scba_consumption_calculator.dart';
import 'settings_widgets.dart';

/// 「我的 → 计算参数」中耗气量输入框下方的安全提示、训练测算入口与恢复默认操作条。
class ScbaConsumptionInlineControls extends StatelessWidget {
  const ScbaConsumptionInlineControls({
    super.key,
    required this.consumptionText,
    required this.onOpenCalculator,
    required this.onApplyMinSafe,
    required this.onResetDefault,
  });

  final String consumptionText;
  final VoidCallback onOpenCalculator;
  final VoidCallback onApplyMinSafe;
  final VoidCallback onResetDefault;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final colors = ds.colors;
    final trimmed = consumptionText.trim();
    final parsed = double.tryParse(trimmed);
    final validation = ScbaConsumptionCalculator.validateDirectInput(parsed);
    final isDefault =
        parsed != null &&
        (parsed - ScbaConsumptionCalculator.defaultConsumptionLpm).abs() < 0.05;

    return Padding(
      padding: const EdgeInsets.only(bottom: DsSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (!validation.isValid && trimmed.isNotEmpty && validation.message != null) ...<Widget>[
            SettingsNoticeBanner(
              key: const Key('settings-consumption-warning'),
              status: DsStatus.alarm,
              icon: DsIcons.warning,
              title: validation.isBelowMinSafe ? '低于最低安全值' : '耗气量无效',
              text: validation.message!,
            ),
            if (validation.isBelowMinSafe) ...<Widget>[
              const SizedBox(height: DsSpacing.xs),
              Align(
                alignment: Alignment.centerLeft,
                child: CommandButton(
                  key: const Key('settings-consumption-apply-min-btn'),
                  label: '按最低安全值 40 L/min 应用',
                  icon: DsIcons.shieldCheck,
                  variant: CommandButtonVariant.secondary,
                  onPressed: onApplyMinSafe,
                ),
              ),
            ],
            const SizedBox(height: DsSpacing.sm),
          ] else ...<Widget>[
            Text(
              '安全范围 40–120 L/min（最低安全值 40 L/min · 系统默认 80 L/min）',
              style: ds.typography.caption.copyWith(color: colors.textTertiary),
            ),
            const SizedBox(height: DsSpacing.sm),
          ],
          Wrap(
            spacing: DsSpacing.sm,
            runSpacing: DsSpacing.sm,
            children: <Widget>[
              CommandButton(
                key: const Key('settings-open-scba-calculator-btn'),
                label: '训练读数测算',
                icon: DsIcons.calculator,
                variant: CommandButtonVariant.secondary,
                onPressed: onOpenCalculator,
              ),
              CommandButton(
                key: const Key('settings-reset-consumption-btn'),
                label: '恢复默认 (80)',
                variant: CommandButtonVariant.ghost,
                enabled: !isDefault,
                onPressed: onResetDefault,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
