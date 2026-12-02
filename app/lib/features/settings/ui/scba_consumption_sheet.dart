import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../design_system/design_system.dart';
import '../../../services/scba_consumption_calculator.dart';
import '../../../services/settings.dart';
import 'scba_consumption_sheet_sections.dart';

/// 空呼耗气量设置面板交互模式。
enum ScbaConsumptionMode {
  /// 通过进入/离开压力与内部作业时间实测计算。
  trainingCalc,

  /// 直接输入或选择个人耗气量。
  directInput,
}

/// 弹出双模式空呼耗气量设置与训练读数测算底部面板。
///
/// 返回用户确认保存的安全生效耗气量（L/min，始终在 40–120 范围内）；
/// 取消或关闭时返回 `null`。
Future<double?> showScbaConsumptionSheet(
  BuildContext context, {
  required double currentConsumptionLpm,
  required double cylinderVolL,
  double fullPressureMpa = 30.0,
  ScbaConsumptionMode initialMode = ScbaConsumptionMode.trainingCalc,
  Future<void> Function(double consumptionLpm, double cylinderVolL)? onSave,
}) {
  final capturedTheme = Theme.of(context);
  final capturedMediaQuery = MediaQuery.of(context);

  return showModalBottomSheet<double>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black54,
    builder: (BuildContext routeContext) {
      return Theme(
        data: capturedTheme,
        child: MediaQuery(
          data: capturedMediaQuery.copyWith(
            viewInsets: MediaQuery.viewInsetsOf(routeContext),
            padding: MediaQuery.paddingOf(routeContext),
            viewPadding: MediaQuery.viewPaddingOf(routeContext),
          ),
          child: ScbaConsumptionSheet(
            currentConsumptionLpm: currentConsumptionLpm,
            cylinderVolL: cylinderVolL,
            fullPressureMpa: fullPressureMpa,
            initialMode: initialMode,
            onSave: onSave,
          ),
        ),
      );
    },
  );
}

/// 空呼耗气量双模式设置面板（训练读数测算 + 直接设置 + 最低安全值保护）。
class ScbaConsumptionSheet extends StatefulWidget {
  const ScbaConsumptionSheet({
    super.key,
    required this.currentConsumptionLpm,
    required this.cylinderVolL,
    this.fullPressureMpa = 30.0,
    this.initialMode = ScbaConsumptionMode.trainingCalc,
    this.onSave,
  });

  final double currentConsumptionLpm;
  final double cylinderVolL;
  final double fullPressureMpa;
  final ScbaConsumptionMode initialMode;
  final Future<void> Function(double consumptionLpm, double cylinderVolL)? onSave;

  @override
  State<ScbaConsumptionSheet> createState() => _ScbaConsumptionSheetState();
}

class _ScbaConsumptionSheetState extends State<ScbaConsumptionSheet> {
  late ScbaConsumptionMode _mode;
  late double _cylinderVolL;
  late final TextEditingController _enterCtrl;
  late final TextEditingController _exitCtrl;
  late final TextEditingController _durationCtrl;
  late final TextEditingController _directCtrl;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _mode = widget.initialMode;
    _cylinderVolL = Settings.normalizeCylinderVol(widget.cylinderVolL);
    _enterCtrl = TextEditingController();
    _exitCtrl = TextEditingController();
    _durationCtrl = TextEditingController();
    final safeCurrent = ScbaConsumptionCalculator.clampSafeConsumption(
      widget.currentConsumptionLpm,
    );
    _directCtrl = TextEditingController(
      text: ScbaConsumptionCalculator.formatLpm(safeCurrent),
    );
  }

  @override
  void dispose() {
    _enterCtrl.dispose();
    _exitCtrl.dispose();
    _durationCtrl.dispose();
    _directCtrl.dispose();
    super.dispose();
  }

  bool get _hasAnyTrainingInput =>
      _enterCtrl.text.trim().isNotEmpty ||
      _exitCtrl.text.trim().isNotEmpty ||
      _durationCtrl.text.trim().isNotEmpty;

  ScbaTrainingCalcResult get _trainingResult =>
      ScbaConsumptionCalculator.calculateFromTraining(
        enterPressureMpa: double.tryParse(_enterCtrl.text.trim()),
        exitPressureMpa: double.tryParse(_exitCtrl.text.trim()),
        durationMinutes: double.tryParse(_durationCtrl.text.trim()),
        cylinderVolumeLiters: _cylinderVolL,
      );

  ScbaConsumptionValidationResult get _directResult =>
      ScbaConsumptionCalculator.validateDirectInput(
        double.tryParse(_directCtrl.text.trim()),
      );

  Future<void> _saveValue(double rawTarget) async {
    if (_saving) return;
    final safeValue = ScbaConsumptionCalculator.clampSafeConsumption(rawTarget);
    setState(() => _saving = true);
    try {
      if (widget.onSave != null) {
        await widget.onSave!(safeValue, _cylinderVolL);
      }
      if (!mounted) return;
      HapticFeedback.mediumImpact();
      Navigator.of(context).pop(safeValue);
    } catch (err) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('保存耗气量失败：$err'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  void _selectPreset(double lpm) {
    HapticFeedback.selectionClick();
    setState(() {
      _directCtrl.text = ScbaConsumptionCalculator.formatLpm(lpm);
    });
  }

  @override
  Widget build(BuildContext context) {
    final safeCurrent = ScbaConsumptionCalculator.clampSafeConsumption(
      widget.currentConsumptionLpm,
    );
    final isTraining = _mode == ScbaConsumptionMode.trainingCalc;
    final training = _trainingResult;
    final direct = _directResult;

    final double? primaryTarget;
    final String primaryLabel;
    if (isTraining) {
      primaryTarget = training.canApply ? training.effectiveConsumptionLpm : null;
      primaryLabel = !training.canApply
          ? '请先输入训练读数'
          : training.isBelowMinSafe
          ? '按最低安全值 ${ScbaConsumptionCalculator.formatLpm(ScbaConsumptionCalculator.minSafeConsumptionLpm)} L/min 保存'
          : '应用并保存 ${ScbaConsumptionCalculator.formatLpm(training.effectiveConsumptionLpm!)} L/min';
    } else {
      primaryTarget = direct.isValid ? direct.effectiveValue : null;
      primaryLabel = direct.isValid
          ? '保存 ${ScbaConsumptionCalculator.formatLpm(direct.effectiveValue!)} L/min'
          : direct.isBelowMinSafe
          ? '低于最低安全值，禁止保存'
          : '请输入合法耗气量';
    }

    final double? targetValue = primaryTarget;
    return CommandSheet(
      title: '空呼耗气量设置',
      subtitle: '用于空呼倒计时与安全撤离预警计算，个人设置实时生效',
      actions: <Widget>[
        CommandButton(
          key: const Key('scba-sheet-reset-btn'),
          label: '恢复默认 (${ScbaConsumptionCalculator.formatLpm(ScbaConsumptionCalculator.defaultConsumptionLpm)})',
          variant: CommandButtonVariant.secondary,
          size: CommandButtonSize.large,
          enabled: !_saving,
          onPressed: () => _saveValue(
            ScbaConsumptionCalculator.defaultConsumptionLpm,
          ),
        ),
        CommandButton(
          key: const Key('scba-sheet-save-btn'),
          label: _saving ? '保存中…' : primaryLabel,
          icon: DsIcons.shieldCheck,
          variant: CommandButtonVariant.primary,
          size: CommandButtonSize.large,
          isLoading: _saving,
          enabled: targetValue != null && !_saving,
          onPressed: targetValue == null ? null : () => _saveValue(targetValue),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildCurrentSummaryCard(context, safeCurrent),
          const SizedBox(height: DsSpacing.md),
          _buildModeSwitch(context),
          const SizedBox(height: DsSpacing.md),
          if (isTraining)
            ScbaTrainingModeSection(
              cylinderVolL: _cylinderVolL,
              onSelectCylinderVol: (v) => setState(() => _cylinderVolL = v),
              enterController: _enterCtrl,
              exitController: _exitCtrl,
              durationController: _durationCtrl,
              hasAnyInput: _hasAnyTrainingInput,
              result: training,
              onInputChanged: () => setState(() {}),
            )
          else
            ScbaDirectModeSection(
              directController: _directCtrl,
              result: direct,
              onInputChanged: () => setState(() {}),
              onSelectPreset: _selectPreset,
            ),
        ],
      ),
    );
  }

  Widget _buildCurrentSummaryCard(BuildContext context, double safeCurrent) {
    final ds = context.ds;
    final colors = ds.colors;
    final estMin = ScbaConsumptionCalculator.estimateDurationMinutes(
      cylinderVolumeLiters: _cylinderVolL,
      pressureMpa: widget.fullPressureMpa,
      consumptionLpm: safeCurrent,
    );
    return SurfaceCard(
      key: const Key('scba-current-summary'),
      level: DsSurfaceLevel.flat,
      backgroundColor: colors.surfaceMuted,
      padding: const EdgeInsets.all(DsSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            spacing: DsSpacing.sm,
            runSpacing: DsSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Text(
                '当前生效耗气量',
                style: ds.typography.caption.copyWith(
                  color: colors.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const StatusPill(
                status: DsStatus.safe,
                icon: DsIcons.shieldCheck,
                label: '最低安全值 40 L/min',
              ),
            ],
          ),
          const SizedBox(height: DsSpacing.xs),
          Wrap(
            spacing: DsSpacing.sm,
            runSpacing: DsSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Text(
                '${ScbaConsumptionCalculator.formatLpm(safeCurrent)} L/min',
                style: DsTypography.tabular(
                  ds.typography.metric.copyWith(color: colors.textPrimary),
                ),
              ),
              Text(
                '${_cylinderVolL == 9.0 ? '9' : '6.8'}L 满压约 ${estMin.round()} 分钟',
                style: ds.typography.captionTabular.copyWith(
                  color: colors.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: DsSpacing.xs),
          Text(
            '安全范围 40–120 L/min · 系统默认 80 L/min',
            style: ds.typography.caption.copyWith(color: colors.textTertiary),
          ),
        ],
      ),
    );
  }

  Widget _buildModeSwitch(BuildContext context) {
    return Row(
      children: <Widget>[
        Expanded(
          child: _modeTab(
            context,
            key: const Key('scba-mode-training'),
            label: '训练读数测算',
            icon: DsIcons.calculator,
            selected: _mode == ScbaConsumptionMode.trainingCalc,
            onTap: () => setState(() => _mode = ScbaConsumptionMode.trainingCalc),
          ),
        ),
        const SizedBox(width: DsSpacing.sm),
        Expanded(
          child: _modeTab(
            context,
            key: const Key('scba-mode-direct'),
            label: '直接设置',
            icon: DsIcons.gasMeter,
            selected: _mode == ScbaConsumptionMode.directInput,
            onTap: () => setState(() => _mode = ScbaConsumptionMode.directInput),
          ),
        ),
      ],
    );
  }

  Widget _modeTab(
    BuildContext context, {
    required Key key,
    required String label,
    required IconData icon,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final ds = context.ds;
    final colors = ds.colors;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: DsSizes.touchTarget),
      child: Material(
        key: key,
        color: selected ? colors.brand : colors.surfaceMuted,
        shape: RoundedRectangleBorder(
          borderRadius: DsRadius.borderMd,
          side: BorderSide(color: selected ? colors.brand : colors.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: DsSpacing.sm,
              vertical: DsSpacing.sm,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Icon(
                  icon,
                  size: 16,
                  color: selected ? colors.onBrand : colors.textSecondary,
                ),
                const SizedBox(width: DsSpacing.xs),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: ds.typography.caption.copyWith(
                      fontWeight: FontWeight.w700,
                      color: selected ? colors.onBrand : colors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
