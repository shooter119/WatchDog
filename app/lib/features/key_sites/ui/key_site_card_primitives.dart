import 'package:flutter/material.dart';

import '../../../design_system/design_system.dart';
import '../data/models/key_site_schema.dart';
import '../data/models/key_sites.dart';
import 'key_site_tactical_helpers.dart';

/// 卡片标题头：当标题与分项名称完全相同时自动去重胶囊。
class KeySiteCardHeader extends StatelessWidget {
  const KeySiteCardHeader({
    super.key,
    required this.entry,
    this.pillStatus = DsStatus.neutral,
  });

  final KeySiteEntry entry;
  final DsStatus pillStatus;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final kindLabel = entry.kind.isNotEmpty
        ? (keySiteRecordLabels[entry.kind] ?? '')
        : '';
    final showPill = kindLabel.isNotEmpty && kindLabel != entry.title.trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (showPill)
          Padding(
            padding: const EdgeInsets.only(bottom: DsSpacing.xs + 2),
            child: StatusPill(
              status: pillStatus,
              icon: pillStatus == DsStatus.caution
                  ? DsIcons.warning
                  : DsIcons.tag,
              label: kindLabel,
            ),
          ),
        Text(
          entry.title,
          style: ds.typography.title.copyWith(
            fontWeight: FontWeight.w700,
            color: ds.colors.textPrimary,
          ),
        ),
      ],
    );
  }
}

/// 卡片内红线/警示强调块（左侧状态色条 + 浅色底）。
class KeySiteHighlightCallout extends StatelessWidget {
  const KeySiteHighlightCallout({
    super.key,
    required this.status,
    required this.icon,
    required this.label,
    required this.value,
  });

  final DsStatus status;
  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final colors = ds.colors;
    final tone = colors.statusColors(status);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
        horizontal: DsSpacing.md,
        vertical: DsSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: tone.pillBg,
        borderRadius: DsRadius.borderSm,
        border: Border(left: BorderSide(color: tone.fill, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(icon, size: DsSizes.iconSm, color: tone.text),
              const SizedBox(width: DsSpacing.xs),
              Expanded(
                child: Text(
                  label,
                  style: ds.typography.caption.copyWith(
                    color: tone.text,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: DsSpacing.xs),
          SelectableText(
            value,
            style: ds.typography.body.copyWith(
              color: colors.textPrimary,
              height: 1.48,
            ),
          ),
        ],
      ),
    );
  }
}

/// 响应式 2 列等宽指标网格（360dp + 130% 字号下零溢出，超长值自动整行）。
class KeySiteMetricPairGrid extends StatelessWidget {
  const KeySiteMetricPairGrid({super.key, required this.items});

  final List<MapEntry<String, String>> items;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final colors = ds.colors;
    final typo = ds.typography;

    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = DsSpacing.sm;
        final canTwoCol = constraints.maxWidth >= 240;
        final halfWidth = (constraints.maxWidth - gap) / 2;

        return Wrap(
          spacing: gap,
          runSpacing: DsSpacing.sm,
          children: <Widget>[
            for (final item in items)
              SizedBox(
                width: (!canTwoCol || item.value.length > 22)
                    ? constraints.maxWidth
                    : halfWidth,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      item.key,
                      style: typo.caption.copyWith(color: colors.textTertiary),
                    ),
                    const SizedBox(height: 2),
                    SelectableText(
                      item.value,
                      style: typo.bodyTabular.copyWith(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w600,
                        height: 1.38,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

/// 智能字段渲染器：短值自动两列网格排布，长值独立整行。
class KeySiteSmartFieldsBlock extends StatelessWidget {
  const KeySiteSmartFieldsBlock({super.key, required this.fields});

  final List<MapEntry<String, String>> fields;

  @override
  Widget build(BuildContext context) {
    final shortItems = <MapEntry<String, String>>[];
    final longItems = <MapEntry<String, String>>[];

    for (final f in fields) {
      final label = keySiteShortLabel(f.key);
      if (f.value.length <= 20 && !f.value.contains('\n')) {
        shortItems.add(MapEntry<String, String>(label, f.value));
      } else {
        longItems.add(MapEntry<String, String>(label, f.value));
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (shortItems.isNotEmpty) KeySiteMetricPairGrid(items: shortItems),
        if (shortItems.isNotEmpty && longItems.isNotEmpty)
          const SizedBox(height: DsSpacing.sm),
        for (var i = 0; i < longItems.length; i++)
          Padding(
            padding: EdgeInsets.only(
              bottom: i == longItems.length - 1 ? 0 : DsSpacing.xs + 2,
            ),
            child: KeySiteLabeledTextRow(
              label: longItems[i].key,
              value: longItems[i].value,
            ),
          ),
      ],
    );
  }
}

/// 键值文本行（启用等宽数字）。
class KeySiteLabeledTextRow extends StatelessWidget {
  const KeySiteLabeledTextRow({
    super.key,
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    return SelectableText.rich(
      TextSpan(
        style: ds.typography.bodyTabular.copyWith(
          color: ds.colors.textPrimary,
          height: 1.48,
        ),
        children: <InlineSpan>[
          TextSpan(
            text: '$label：',
            style: TextStyle(
              color: ds.colors.textSecondary,
              fontWeight: FontWeight.w600,
            ),
          ),
          TextSpan(text: value),
        ],
      ),
    );
  }
}

/// 详细技术参数一键展开区（默认折叠，48dp+ 触控热区，零套娃边框）。
class KeySiteCollapsibleParamsBlock extends StatefulWidget {
  const KeySiteCollapsibleParamsBlock({super.key, required this.specs});

  final List<MapEntry<String, String>> specs;

  @override
  State<KeySiteCollapsibleParamsBlock> createState() =>
      _KeySiteCollapsibleParamsBlockState();
}

class _KeySiteCollapsibleParamsBlockState
    extends State<KeySiteCollapsibleParamsBlock> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final colors = ds.colors;
    final typo = ds.typography;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Divider(height: 1, color: colors.border),
        InkWell(
          borderRadius: DsRadius.borderSm,
          onTap: () => setState(() => _expanded = !_expanded),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: DsSizes.touchTarget),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    _expanded
                        ? '收起详细技术参数'
                        : '展开详细技术参数（${widget.specs.length} 项）',
                    style: typo.captionTabular.copyWith(
                      color: colors.brandText,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Icon(
                  _expanded ? DsIcons.chevronUp : DsIcons.chevronDown,
                  size: DsSizes.iconSm + 2,
                  color: colors.brandText,
                ),
              ],
            ),
          ),
        ),
        if (_expanded) ...<Widget>[
          const SizedBox(height: DsSpacing.xs),
          KeySiteSmartFieldsBlock(fields: widget.specs),
        ],
      ],
    );
  }
}
