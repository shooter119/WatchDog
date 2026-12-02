import 'package:flutter/material.dart';

import '../../../core/ui/phone_text.dart';
import '../../../design_system/design_system.dart';
import '../data/models/key_site_panorama.dart';
import '../data/models/key_site_schema.dart';
import '../data/models/key_sites.dart';

/// 判断重点单位条目是否包含有效信息（过滤 0 字段、0 正文、0 附件来源、0 关联危化品的空壳条目）。
bool isKeySiteEntryMeaningful(KeySiteEntry entry) {
  if (entry.body.trim().isNotEmpty) return true;
  if (entry.fields.values.any((v) => v.trim().isNotEmpty)) return true;
  if (entry.sources.isNotEmpty) return true;
  if (entry.linkedHazmats.isNotEmpty) return true;
  return false;
}

/// 获取阅读端精简短标签（去除后台填表防呆括号提示）。
String keySiteShortLabel(String key) {
  return keySiteDisplayFieldLabels[key] ?? keySiteFieldLabels[key] ?? key;
}

/// 详情首页「黄金 60 秒作战速览」数据快照（同时兼容新版实战底座与旧版存量分项）。
class KeySiteTacticalSnapshot {
  const KeySiteTacticalSnapshot({
    this.fatalHazards = '',
    this.extinguishingTaboo = '',
    this.recommendedAgents = '',
    this.dutyPhone = '',
    this.powerShutoff = '',
    this.gasAndValveShutoff = '',
    this.metrics = const <MapEntry<String, String>>[],
  });

  final String fatalHazards;
  final String extinguishingTaboo;
  final String recommendedAgents;
  final String dutyPhone;
  final String powerShutoff;
  final String gasAndValveShutoff;
  final List<MapEntry<String, String>> metrics;

  bool get hasRedline =>
      fatalHazards.isNotEmpty || extinguishingTaboo.isNotEmpty;

  bool get hasQuickBrief =>
      dutyPhone.isNotEmpty ||
      powerShutoff.isNotEmpty ||
      gasAndValveShutoff.isNotEmpty ||
      recommendedAgents.isNotEmpty ||
      metrics.isNotEmpty;
}

/// 从已发布版本中提炼详情首页的「红线警示 + 黄金 60 秒速览」快照。
KeySiteTacticalSnapshot extractTacticalSnapshot(KeySiteVersion site) {
  final cards = (site.content['cards'] ?? const <KeySiteEntry>[])
      .where(isKeySiteEntryMeaningful)
      .toList();
  final contacts = (site.content['organization'] ?? const <KeySiteEntry>[])
      .where(isKeySiteEntryMeaningful)
      .toList();

  KeySiteEntry? firstKind(String kind) {
    for (final e in cards) {
      if (e.kind == kind) return e;
    }
    return null;
  }

  String fieldOf(KeySiteEntry? entry, String key) =>
      entry?.fields[key]?.trim() ?? '';

  final brief = firstKind('tacticalBrief');
  final overview = firstKind('siteOverview');
  final notice = firstKind('safetyNotice');
  final vertical = firstKind('buildingVertical');
  final occupant = firstKind('occupantProfile');

  var fatalHazards = fieldOf(brief, 'fatalHazards');
  if (fatalHazards.isEmpty) fatalHazards = fieldOf(notice, 'specialWarnings');
  if (fatalHazards.isEmpty) fatalHazards = fieldOf(notice, 'risk');
  if (fatalHazards.isEmpty) fatalHazards = fieldOf(occupant, 'vulnerableGroups');

  final extinguishingTaboo = fieldOf(brief, 'extinguishingTaboo');
  final recommendedAgents = fieldOf(brief, 'recommendedAgents');

  var dutyPhone = fieldOf(brief, 'dutyPhone');
  if (dutyPhone.isEmpty) dutyPhone = fieldOf(overview, 'dutyPhone');
  if (dutyPhone.isEmpty) {
    for (final c in contacts) {
      final p = c.fields['phone']?.trim() ?? '';
      if (p.isNotEmpty) {
        final role = c.fields['position']?.trim() ?? '';
        final name = c.fields['contact']?.trim() ?? '';
        final who = [role, name].where((s) => s.isNotEmpty).join(' ');
        dutyPhone = who.isNotEmpty ? '$who $p' : p;
        break;
      }
    }
  }

  final powerShutoff = fieldOf(brief, 'powerShutoff');
  final gasAndValveShutoff = fieldOf(brief, 'gasAndValveShutoff');

  final metrics = <MapEntry<String, String>>[];
  void addMetric(String label, String value) {
    if (value.isNotEmpty && metrics.length < 4) {
      metrics.add(MapEntry<String, String>(label, value));
    }
  }

  final staffOverview = fieldOf(brief, 'staffOverview').isNotEmpty
      ? fieldOf(brief, 'staffOverview')
      : fieldOf(occupant, 'staffOverview');
  if (staffOverview.isNotEmpty) {
    addMetric('昼夜人数', staffOverview);
  } else {
    final total = fieldOf(overview, 'totalStaff');
    final day = fieldOf(overview, 'dayStaff');
    final night = fieldOf(overview, 'nightStaff');
    if (total.isNotEmpty) {
      addMetric('人员总数', total);
    } else if (day.isNotEmpty || night.isNotEmpty) {
      addMetric(
        '白/夜班',
        '${day.isEmpty ? '-' : day} / ${night.isEmpty ? '-' : night}',
      );
    }
  }

  final buildingSummary = fieldOf(brief, 'buildingSummary');
  if (buildingSummary.isNotEmpty) {
    addMetric('建筑概况', buildingSummary);
  } else {
    addMetric('层数高度', fieldOf(vertical, 'floorsAndHeight'));
    addMetric('避难层', fieldOf(vertical, 'refugeFloors'));
    addMetric('建筑结构', fieldOf(overview, 'buildingStructure'));
    addMetric('建筑面积', fieldOf(overview, 'buildingArea'));
    addMetric('占地面积', fieldOf(overview, 'siteArea'));
  }

  return KeySiteTacticalSnapshot(
    fatalHazards: fatalHazards,
    extinguishingTaboo: extinguishingTaboo,
    recommendedAgents: recommendedAgents,
    dutyPhone: dutyPhone,
    powerShutoff: powerShutoff,
    gasAndValveShutoff: gasAndValveShutoff,
    metrics: metrics,
  );
}

/// 详情首页：火场红线与重点警示卡。
class KeySiteRedlineCard extends StatelessWidget {
  const KeySiteRedlineCard({
    super.key,
    required this.snapshot,
    required this.onTap,
  });

  final KeySiteTacticalSnapshot snapshot;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final colors = ds.colors;
    final typo = ds.typography;
    final isTaboo = snapshot.extinguishingTaboo.isNotEmpty;
    final status = isTaboo ? DsStatus.alarm : DsStatus.caution;
    final tone = colors.statusColors(status);

    return SurfaceCard(
      key: const ValueKey<String>('key-site-redline-card'),
      level: DsSurfaceLevel.outlined,
      accentStatus: status,
      padding: DsSpacing.cardAll,
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(DsIcons.warning, size: DsSizes.iconSm + 2, color: tone.text),
              const SizedBox(width: DsSpacing.xs),
              Expanded(
                child: Text(
                  '火场红线与重点警示',
                  style: typo.title.copyWith(
                    color: tone.text,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Icon(
                DsIcons.chevronRight,
                size: DsSizes.iconSm,
                color: colors.textTertiary,
              ),
            ],
          ),
          if (snapshot.fatalHazards.isNotEmpty) ...<Widget>[
            const SizedBox(height: DsSpacing.sm),
            Text(
              snapshot.fatalHazards,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: typo.body.copyWith(color: colors.textPrimary, height: 1.48),
            ),
          ],
          if (snapshot.extinguishingTaboo.isNotEmpty) ...<Widget>[
            const SizedBox(height: DsSpacing.sm),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(
                horizontal: DsSpacing.sm,
                vertical: DsSpacing.xs + 2,
              ),
              decoration: BoxDecoration(
                color: tone.pillBg,
                borderRadius: DsRadius.borderSm,
              ),
              child: Text(
                '禁用灭火剂：${snapshot.extinguishingTaboo}',
                style: typo.caption.copyWith(
                  color: tone.text,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 详情首页：黄金 60 秒作战速览卡。
class KeySiteQuickBriefCard extends StatelessWidget {
  const KeySiteQuickBriefCard({super.key, required this.snapshot});

  final KeySiteTacticalSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final colors = ds.colors;
    final typo = ds.typography;

    return SurfaceCard(
      key: const ValueKey<String>('key-site-quick-brief-card'),
      level: DsSurfaceLevel.outlined,
      padding: DsSpacing.cardAll,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '作战速览',
            style: typo.title.copyWith(
              color: colors.textPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
          if (snapshot.dutyPhone.isNotEmpty) ...<Widget>[
            const SizedBox(height: DsSpacing.sm),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Text(
                  '24h值班',
                  style: typo.caption.copyWith(
                    color: colors.textSecondary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: DsSpacing.sm),
                Expanded(
                  child: PhoneText(
                    snapshot.dutyPhone,
                    style: typo.bodyTabular.copyWith(
                      color: colors.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (snapshot.powerShutoff.isNotEmpty ||
              snapshot.gasAndValveShutoff.isNotEmpty ||
              snapshot.recommendedAgents.isNotEmpty) ...<Widget>[
            const SizedBox(height: DsSpacing.sm),
            Divider(height: 1, color: colors.border),
            const SizedBox(height: DsSpacing.sm),
            if (snapshot.powerShutoff.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: DsSpacing.xs),
                child: Text(
                  '断电/光伏：${snapshot.powerShutoff}',
                  style: typo.caption.copyWith(
                    color: colors.textPrimary,
                    height: 1.45,
                  ),
                ),
              ),
            if (snapshot.gasAndValveShutoff.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: DsSpacing.xs),
                child: Text(
                  '断气/切断阀：${snapshot.gasAndValveShutoff}',
                  style: typo.caption.copyWith(
                    color: colors.textPrimary,
                    height: 1.45,
                  ),
                ),
              ),
            if (snapshot.recommendedAgents.isNotEmpty)
              Text(
                '推荐灭火剂：${snapshot.recommendedAgents}',
                style: typo.caption.copyWith(
                  color: colors.textSecondary,
                  height: 1.45,
                ),
              ),
          ],
          if (snapshot.metrics.isNotEmpty) ...<Widget>[
            const SizedBox(height: DsSpacing.sm),
            Divider(height: 1, color: colors.border),
            const SizedBox(height: DsSpacing.sm),
            LayoutBuilder(
              builder: (context, constraints) {
                const gap = DsSpacing.sm;
                final canTwoCol = constraints.maxWidth >= 240;
                final halfWidth = (constraints.maxWidth - gap) / 2;
                return Wrap(
                  spacing: gap,
                  runSpacing: DsSpacing.sm,
                  children: <Widget>[
                    for (final m in snapshot.metrics)
                      SizedBox(
                        width: (!canTwoCol || m.value.length > 20)
                            ? constraints.maxWidth
                            : halfWidth,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              m.key,
                              style: typo.caption.copyWith(
                                color: colors.textTertiary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              m.value,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: typo.bodyTabular.copyWith(
                                color: colors.textPrimary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                );
              },
            ),
          ],
        ],
      ),
    );
  }
}

/// 详情首页：360° 全景漫游入口卡。
class KeySitePanoramaEntryCard extends StatelessWidget {
  const KeySitePanoramaEntryCard({
    super.key,
    required this.scenes,
    required this.onTap,
  });

  final List<KeySitePanoramaScene> scenes;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final colors = ds.colors;
    final typo = ds.typography;
    final firstLabel = scenes.first.label;
    final subtitle = scenes.length == 1
        ? '$firstLabel · 支持 360° 拖拽缩放与全屏查看'
        : '$firstLabel 等 ${scenes.length} 个机位 · 支持多机位切换与全屏查看';

    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: DsSizes.primaryAction),
      child: SurfaceCard(
        key: const ValueKey<String>('key-site-panorama-entry-card'),
        level: DsSurfaceLevel.outlined,
        padding: DsSpacing.cardAll,
        onTap: onTap,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: colors.brand.withValues(alpha: 0.12),
                borderRadius: DsRadius.borderMd,
              ),
              child: Icon(
                DsIcons.compass,
                size: DsSizes.iconMd,
                color: colors.brandText,
              ),
            ),
            const SizedBox(width: DsSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Wrap(
                    spacing: DsSpacing.xs,
                    runSpacing: DsSpacing.xs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      Text(
                        '360° 全景漫游',
                        style: typo.title.copyWith(
                          color: colors.textPrimary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      StatusPill(
                        status: DsStatus.neutral,
                        icon: DsIcons.compass,
                        label: '${scenes.length} 个机位',
                      ),
                    ],
                  ),
                  const SizedBox(height: DsSpacing.xs),
                  Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: typo.caption.copyWith(color: colors.textSecondary),
                  ),
                ],
              ),
            ),
            const SizedBox(width: DsSpacing.sm),
            Icon(
              DsIcons.chevronRight,
              size: DsSizes.iconMd,
              color: colors.textTertiary,
            ),
          ],
        ),
      ),
    );
  }
}
