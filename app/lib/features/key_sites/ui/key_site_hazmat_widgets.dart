import 'package:flutter/material.dart';

import '../../../design_system/design_system.dart';
import '../../../models/hazmat.dart';
import 'key_site_hazmat_resolver.dart';

/// 点击重点单位内危化品芯片后跳转到「危化速查」详情页的回调签名。
typedef KeySiteHazmatOpener =
    void Function(
      BuildContext context,
      HazmatItem item, {
      String sourceSiteName,
    });

/// 统一处理危化品芯片点击：有效记录直跳处置卡，已下线记录给出友好中文提示绝不崩溃。
void handleKeySiteHazmatTap(
  BuildContext context,
  ResolvedKeySiteHazmat target, {
  KeySiteHazmatOpener? onOpenHazmat,
  String sourceSiteName = '',
}) {
  if (target.isLoading) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('危化品信息库正在加载，请稍候重试'),
          duration: Duration(seconds: 2),
        ),
      );
    return;
  }
  final item = target.item;
  if (item == null || onOpenHazmat == null) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('「${target.name}」已从危化品信息库下线，暂无法查看速查卡'),
          duration: const Duration(seconds: 3),
        ),
      );
    return;
  }
  onOpenHazmat(context, item, sourceSiteName: sourceSiteName);
}

/// 单个可点击危化品速查芯片（≥ 48dp 触控热区、双通道图标+文字、360dp @ 130% 零溢出）。
class KeySiteHazmatChip extends StatelessWidget {
  const KeySiteHazmatChip({
    super.key,
    required this.target,
    required this.onTap,
  });

  final ResolvedKeySiteHazmat target;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final colors = ds.colors;
    final typo = ds.typography;

    final item = target.item;
    final Color bg;
    final Color border;
    final Color fg;
    final IconData leadingIcon;

    if (target.isLoading) {
      bg = colors.brand.withValues(alpha: 0.08);
      border = colors.brand.withValues(alpha: 0.25);
      fg = colors.brandText;
      leadingIcon = DsIcons.toolHazmat;
    } else if (item == null) {
      final tone = colors.statusColors(DsStatus.neutral);
      bg = tone.pillBg;
      border = colors.border;
      fg = tone.text;
      leadingIcon = DsIcons.info;
    } else if (item.isWaterForbidden) {
      final tone = colors.statusColors(DsStatus.alarm);
      bg = tone.pillBg;
      border = tone.fill.withValues(alpha: 0.45);
      fg = tone.text;
      leadingIcon = DsIcons.warning;
    } else if (item.isWaterReactive) {
      final tone = colors.statusColors(DsStatus.caution);
      bg = tone.pillBg;
      border = tone.fill.withValues(alpha: 0.45);
      fg = tone.text;
      leadingIcon = DsIcons.warning;
    } else {
      bg = colors.brand.withValues(alpha: 0.10);
      border = colors.brand.withValues(alpha: 0.35);
      fg = colors.brandText;
      leadingIcon = DsIcons.toolHazmat;
    }

    final displayLabel = target.unNumber.isNotEmpty
        ? '${target.name} · UN ${target.unNumber}'
        : target.name;

    return Material(
      color: bg,
      shape: RoundedRectangleBorder(
        borderRadius: DsRadius.borderSm,
        side: BorderSide(color: border, width: 1),
      ),
      child: InkWell(
        key: ValueKey<String>('key-site-hazmat-chip-${target.id}'),
        borderRadius: DsRadius.borderSm,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: DsSizes.touchTarget),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: DsSpacing.md,
              vertical: DsSpacing.xs + 2,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Icon(leadingIcon, size: DsSizes.iconSm, color: fg),
                const SizedBox(width: DsSpacing.xs + 2),
                Flexible(
                  child: Text(
                    displayLabel,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: typo.captionTabular.copyWith(
                      color: fg,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: DsSpacing.xs),
                Icon(
                  (target.isAvailable || target.isLoading)
                      ? DsIcons.chevronRight
                      : DsIcons.info,
                  size: DsSizes.iconSm,
                  color: fg,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 条目卡片内部的「关联危化品速查」区块（无套娃边框，细分割线隔离）。
class KeySiteEntryHazmatLinks extends StatelessWidget {
  const KeySiteEntryHazmatLinks({
    super.key,
    required this.hazmats,
    required this.onTapHazmat,
  });

  final List<ResolvedKeySiteHazmat> hazmats;
  final ValueChanged<ResolvedKeySiteHazmat> onTapHazmat;

  @override
  Widget build(BuildContext context) {
    if (hazmats.isEmpty) return const SizedBox.shrink();
    final ds = context.ds;
    final colors = ds.colors;
    final typo = ds.typography;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Divider(height: 1, color: colors.border),
        const SizedBox(height: DsSpacing.sm),
        Row(
          children: <Widget>[
            Icon(
              DsIcons.toolHazmat,
              size: DsSizes.iconSm,
              color: colors.brandText,
            ),
            const SizedBox(width: DsSpacing.xs),
            Expanded(
              child: Text(
                '危化品速查直达',
                style: typo.caption.copyWith(
                  color: colors.textSecondary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: DsSpacing.sm),
        Wrap(
          spacing: DsSpacing.sm,
          runSpacing: DsSpacing.sm,
          children: <Widget>[
            for (final target in hazmats)
              KeySiteHazmatChip(
                target: target,
                onTap: () => onTapHazmat(target),
              ),
          ],
        ),
      ],
    );
  }
}

/// 重点单位详情首屏「涉及危化品速查」汇总卡片。
class KeySiteHazmatSummaryCard extends StatelessWidget {
  const KeySiteHazmatSummaryCard({
    super.key,
    required this.hazmats,
    required this.onTapHazmat,
  });

  final List<ResolvedKeySiteHazmat> hazmats;
  final ValueChanged<ResolvedKeySiteHazmat> onTapHazmat;

  @override
  Widget build(BuildContext context) {
    if (hazmats.isEmpty) return const SizedBox.shrink();
    final ds = context.ds;
    final colors = ds.colors;
    final typo = ds.typography;
    final hasForbidden = hazmats.any((h) => h.item?.isWaterForbidden == true);

    return SurfaceCard(
      key: const ValueKey<String>('key-site-hazmat-summary-card'),
      level: DsSurfaceLevel.outlined,
      accentStatus: hasForbidden ? DsStatus.alarm : DsStatus.caution,
      padding: DsSpacing.cardAll,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                DsIcons.toolHazmat,
                size: DsSizes.iconSm + 2,
                color: hasForbidden
                    ? colors.statusColors(DsStatus.alarm).text
                    : colors.brandText,
              ),
              const SizedBox(width: DsSpacing.xs),
              Expanded(
                child: Text(
                  '涉及危化品速查（${hazmats.length}）',
                  style: DsTypography.tabular(typo.title).copyWith(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: DsSpacing.xs),
          Text(
            '点击危化品名称直达「危化速查」处置卡与禁忌提示',
            style: typo.caption.copyWith(color: colors.textSecondary),
          ),
          const SizedBox(height: DsSpacing.sm),
          Wrap(
            spacing: DsSpacing.sm,
            runSpacing: DsSpacing.sm,
            children: <Widget>[
              for (final target in hazmats)
                KeySiteHazmatChip(
                  target: target,
                  onTap: () => onTapHazmat(target),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
