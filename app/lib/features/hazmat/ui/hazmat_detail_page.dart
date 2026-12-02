import 'package:flutter/material.dart';

import '../../../design_system/design_system.dart';
import '../data/models/hazmat.dart';
import '../state/hazmat_store.dart';
import 'hazmat_page.dart';
import 'hazmat_tactical_card.dart';

/// 危化品速查单条详情直达页（供重点单位等关联入口点击直跳，Design System v3.0）。
class HazmatDetailPage extends StatelessWidget {
  const HazmatDetailPage({
    super.key,
    required this.item,
    this.sourceSiteName = '',
    this.gateway,
  });

  final HazmatItem item;
  final String sourceSiteName;
  final HazmatGateway? gateway;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final colors = ds.colors;
    final typo = ds.typography;
    final cleanSiteName = sourceSiteName.trim();

    return CommandScaffold(
      appBar: AppBar(
        title: Text(
          item.nameCn.isEmpty ? '危化品速查详情' : item.nameCn,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: <Widget>[
          TextButton.icon(
            key: const ValueKey<String>('hazmat-detail-open-all-btn'),
            onPressed: () {
              Navigator.of(context).push<void>(
                MaterialPageRoute<void>(
                  builder: (_) => HazmatPage(gateway: gateway),
                ),
              );
            },
            icon: const Icon(DsIcons.search, size: DsSizes.iconSm),
            label: const Text('危化速查'),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: DsSpacing.sm),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(
          DsSpacing.pageMargin,
          DsSpacing.md,
          DsSpacing.pageMargin,
          DsSpacing.xxl,
        ),
        children: <Widget>[
          if (cleanSiteName.isNotEmpty) ...<Widget>[
            Padding(
              padding: const EdgeInsets.only(bottom: DsSpacing.sm),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  Icon(
                    DsIcons.toolKeySites,
                    size: DsSizes.iconSm,
                    color: colors.textTertiary,
                  ),
                  const SizedBox(width: DsSpacing.xs),
                  Expanded(
                    child: Text(
                      '关联重点单位：$cleanSiteName',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: typo.caption.copyWith(color: colors.textSecondary),
                    ),
                  ),
                ],
              ),
            ),
          ],
          HazmatTacticalCard(item: item),
        ],
      ),
    );
  }
}
