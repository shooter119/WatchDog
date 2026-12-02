import 'package:flutter/material.dart';

import '../../../core/ui/phone_text.dart';
import '../../../design_system/design_system.dart';
import '../data/models/key_sites.dart';
import 'key_site_card_primitives.dart';
import 'key_site_hazmat_resolver.dart';
import 'key_site_hazmat_widgets.dart';
import 'key_site_tactical_helpers.dart';

/// 通用底座实战卡片集合（联系人、作战速览、进场毗邻、供水与固定设施、旧版单位概况）。
class KeySiteCommonCards {
  static String _f(KeySiteEntry entry, String key) =>
      entry.fields[key]?.trim() ?? '';

  static List<MapEntry<String, String>> _pick(
    KeySiteEntry entry,
    List<String> keys,
  ) => [
    for (final k in keys)
      if (_f(entry, k).isNotEmpty) MapEntry<String, String>(k, _f(entry, k)),
  ];

  static Widget buildContact(BuildContext context, KeySiteEntry entry) {
    final ds = context.ds;
    final colors = ds.colors;
    final typo = ds.typography;
    final name = _f(entry, 'contact');
    final position = _f(entry, 'position');
    final phone = _f(entry, 'phone');
    final location = _f(entry, 'location');
    final responsibilities = _f(entry, 'responsibilities');
    final parent = _f(entry, 'parent');
    final notes = _f(entry, 'notes');

    final primaryTitle = name.isNotEmpty ? name : entry.title;
    final roleBadge = position.isNotEmpty && position != primaryTitle
        ? position
        : (entry.title != primaryTitle ? entry.title : '');

    return Padding(
      padding: const EdgeInsets.only(bottom: DsSpacing.sm),
      child: SurfaceCard(
        level: DsSurfaceLevel.outlined,
        padding: const EdgeInsets.all(DsSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: colors.surfaceMuted,
                    borderRadius: DsRadius.borderSm,
                  ),
                  child: Icon(
                    DsIcons.orgTree,
                    size: DsSizes.iconSm + 2,
                    color: colors.brandText,
                  ),
                ),
                const SizedBox(width: DsSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        primaryTitle,
                        style: typo.title.copyWith(
                          fontWeight: FontWeight.w700,
                          color: colors.textPrimary,
                        ),
                      ),
                      if (roleBadge.isNotEmpty || parent.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            [roleBadge, parent]
                                .where((s) => s.isNotEmpty)
                                .toSet()
                                .join(' · '),
                            style: typo.caption.copyWith(
                              color: colors.textSecondary,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            if (phone.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              Divider(height: 1, color: colors.border),
              const SizedBox(height: DsSpacing.sm),
              Row(
                children: <Widget>[
                  Text(
                    '联系电话',
                    style: typo.caption.copyWith(color: colors.textSecondary),
                  ),
                  const SizedBox(width: DsSpacing.sm),
                  Expanded(
                    child: PhoneText(
                      phone,
                      style: typo.bodyTabular.copyWith(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (location.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.xs + 2),
              KeySiteLabeledTextRow(label: '常驻位置', value: location),
            ],
            if (responsibilities.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.xs + 2),
              KeySiteLabeledTextRow(label: '实战职责', value: responsibilities),
            ],
            if (notes.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.xs + 2),
              KeySiteLabeledTextRow(label: '补充说明', value: notes),
            ],
          ],
        ),
      ),
    );
  }

  static Widget buildTacticalBrief(
    BuildContext context,
    KeySiteEntry entry, {
    List<ResolvedKeySiteHazmat> resolvedHazmats = const <ResolvedKeySiteHazmat>[],
    ValueChanged<ResolvedKeySiteHazmat>? onTapHazmat,
  }) {
    final ds = context.ds;
    final colors = ds.colors;
    final fatal = _f(entry, 'fatalHazards');
    final taboo = _f(entry, 'extinguishingTaboo');
    final phone = _f(entry, 'dutyPhone');
    final staff = _f(entry, 'staffOverview');
    final building = _f(entry, 'buildingSummary');
    final rest = _pick(
      entry,
      const ['recommendedAgents', 'powerShutoff', 'gasAndValveShutoff', 'notes'],
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: DsSpacing.md),
      child: SurfaceCard(
        level: DsSurfaceLevel.outlined,
        accentStatus: (fatal.isNotEmpty || taboo.isNotEmpty)
            ? DsStatus.alarm
            : DsStatus.neutral,
        padding: DsSpacing.cardAll,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            KeySiteCardHeader(entry: entry),
            if (fatal.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              KeySiteHighlightCallout(
                status: DsStatus.alarm,
                icon: DsIcons.warning,
                label: '致命风险红线',
                value: fatal,
              ),
            ],
            if (taboo.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              KeySiteHighlightCallout(
                status: DsStatus.caution,
                icon: DsIcons.statusAlarm,
                label: '禁用灭火剂 / 禁忌',
                value: taboo,
              ),
            ],
            if (phone.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              Row(
                children: <Widget>[
                  Text(
                    '24h值班电话：',
                    style: ds.typography.caption.copyWith(
                      color: colors.textSecondary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Expanded(
                    child: PhoneText(
                      phone,
                      style: ds.typography.bodyTabular.copyWith(
                        color: colors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (staff.isNotEmpty || building.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              KeySiteMetricPairGrid(
                items: [
                  if (staff.isNotEmpty) MapEntry('昼夜人数', staff),
                  if (building.isNotEmpty) MapEntry('建筑速览', building),
                ],
              ),
            ],
            if (rest.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              Divider(height: 1, color: colors.border),
              const SizedBox(height: DsSpacing.sm),
              KeySiteSmartFieldsBlock(fields: rest),
            ],
            if (resolvedHazmats.isNotEmpty && onTapHazmat != null) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              KeySiteEntryHazmatLinks(
                hazmats: resolvedHazmats,
                onTapHazmat: onTapHazmat,
              ),
            ],
          ],
        ),
      ),
    );
  }

  static Widget buildAccess(BuildContext context, KeySiteEntry entry) {
    final colors = context.ds.colors;
    final limits = _f(entry, 'vehicleLimits').isNotEmpty
        ? _f(entry, 'vehicleLimits')
        : _f(entry, 'noParkingRoads');
    final mainRows = _pick(
      entry,
      const ['mainEntrance', 'aerialOperationSide', 'access'],
    );
    final compass = [
      if (_f(entry, 'eastNeighbor').isNotEmpty)
        MapEntry('东侧', _f(entry, 'eastNeighbor')),
      if (_f(entry, 'southNeighbor').isNotEmpty)
        MapEntry('南侧', _f(entry, 'southNeighbor')),
      if (_f(entry, 'westNeighbor').isNotEmpty)
        MapEntry('西侧', _f(entry, 'westNeighbor')),
      if (_f(entry, 'northNeighbor').isNotEmpty)
        MapEntry('北侧', _f(entry, 'northNeighbor')),
    ];
    final notes = _f(entry, 'notes');

    return Padding(
      padding: const EdgeInsets.only(bottom: DsSpacing.md),
      child: SurfaceCard(
        level: DsSurfaceLevel.outlined,
        padding: DsSpacing.cardAll,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            KeySiteCardHeader(entry: entry),
            if (limits.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              KeySiteHighlightCallout(
                status: DsStatus.caution,
                icon: DsIcons.warning,
                label: entry.kind == 'surroundings' ? '不可停靠道路' : '通行与承重限制',
                value: limits,
              ),
            ],
            if (mainRows.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              KeySiteSmartFieldsBlock(fields: mainRows),
            ],
            if (compass.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.md),
              Divider(height: 1, color: colors.border),
              const SizedBox(height: DsSpacing.sm),
              Text(
                '四向毗邻',
                style: context.ds.typography.caption.copyWith(
                  color: colors.textSecondary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: DsSpacing.sm),
              KeySiteMetricPairGrid(items: compass),
            ],
            if (notes.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              KeySiteLabeledTextRow(label: '补充说明', value: notes),
            ],
          ],
        ),
      ),
    );
  }

  static Widget buildWaterFire(BuildContext context, KeySiteEntry entry) {
    final sections = <MapEntry<String, List<MapEntry<String, String>>>>[
      MapEntry(
        '指挥与控制',
        _pick(entry, const ['controlRoomLocation', 'controlRoomCount', 'pumpRoomLocation']),
      ),
      MapEntry('水泵接合器', _pick(entry, const ['siameseConnections'])),
      MapEntry(
        '消防水源与水池',
        _pick(entry, const [
          'firePool', 'poolCount', 'poolCapacity', 'poolLocation',
          'replenishment', 'municipalHydrants', 'onsiteHydrants', 'naturalWater',
        ]),
      ),
      MapEntry(
        '固定灭火与排烟系统',
        _pick(entry, const [
          'fixedSystems', 'pumpParams', 'firePumps', 'fireAlarm',
          'highPressureSystem', 'sprinklerSystem', 'smokeExhaust',
          'gasExtinguishing', 'emergencyBroadcast',
        ]),
      ),
      MapEntry(
        '自备力量与避险',
        _pick(entry, const ['onsiteAgents', 'extinguishingAgents', 'escapeRoutes', 'notes']),
      ),
    ].where((s) => s.value.isNotEmpty).toList();

    return Padding(
      padding: const EdgeInsets.only(bottom: DsSpacing.md),
      child: SurfaceCard(
        level: DsSurfaceLevel.outlined,
        padding: DsSpacing.cardAll,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            KeySiteCardHeader(entry: entry),
            for (var i = 0; i < sections.length; i++) ...<Widget>[
              if (i > 0) ...<Widget>[
                const SizedBox(height: DsSpacing.sm),
                Divider(height: 1, color: context.ds.colors.border),
              ],
              const SizedBox(height: DsSpacing.sm),
              Text(
                sections[i].key,
                style: context.ds.typography.caption.copyWith(
                  color: context.ds.colors.brandText,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: DsSpacing.xs + 2),
              KeySiteSmartFieldsBlock(fields: sections[i].value),
            ],
          ],
        ),
      ),
    );
  }

  static Widget buildSiteOverview(BuildContext context, KeySiteEntry entry) {
    final phone = _f(entry, 'dutyPhone');
    final grid = _pick(entry, const [
      'totalStaff', 'dayStaff', 'nightStaff',
      'buildingStructure', 'siteArea', 'buildingArea',
    ]);
    final details = _pick(entry, const [
      'registeredName', 'registeredAddress', 'useAndZones', 'notes',
    ]);

    return Padding(
      padding: const EdgeInsets.only(bottom: DsSpacing.md),
      child: SurfaceCard(
        level: DsSurfaceLevel.outlined,
        padding: DsSpacing.cardAll,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            KeySiteCardHeader(entry: entry),
            if (phone.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              Row(
                children: <Widget>[
                  Text(
                    '值班电话：',
                    style: context.ds.typography.caption.copyWith(
                      color: context.ds.colors.textSecondary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Expanded(
                    child: PhoneText(
                      phone,
                      style: context.ds.typography.bodyTabular.copyWith(
                        color: context.ds.colors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (grid.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              KeySiteMetricPairGrid(
                items: [for (final e in grid) MapEntry(keySiteShortLabel(e.key), e.value)],
              ),
            ],
            if (details.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              Divider(height: 1, color: context.ds.colors.border),
              const SizedBox(height: DsSpacing.sm),
              KeySiteSmartFieldsBlock(fields: details),
            ],
          ],
        ),
      ),
    );
  }
}

/// 单位简介展示块（默认最多 3 行，超出时支持展开/收起）。
class KeySiteSummaryBlock extends StatefulWidget {
  const KeySiteSummaryBlock({super.key, required this.summary});

  final String summary;

  @override
  State<KeySiteSummaryBlock> createState() => _KeySiteSummaryBlockState();
}

class _KeySiteSummaryBlockState extends State<KeySiteSummaryBlock> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final colors = ds.colors;
    final typo = ds.typography;
    final textStyle = typo.body.copyWith(color: colors.textSecondary);

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final painter = TextPainter(
          text: TextSpan(text: widget.summary, style: textStyle),
          maxLines: 3,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: constraints.maxWidth);
        final exceedsThreeLines = painter.didExceedMaxLines;
        painter.dispose();

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const SizedBox(height: DsSpacing.md),
            Divider(height: 1, color: colors.border),
            const SizedBox(height: DsSpacing.sm),
            Text(
              '单位简介',
              style: typo.caption.copyWith(
                color: colors.textTertiary,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: DsSpacing.xs),
            Text(
              widget.summary,
              maxLines: _expanded ? null : 3,
              overflow: _expanded ? TextOverflow.visible : TextOverflow.ellipsis,
              style: textStyle,
            ),
            if (exceedsThreeLines)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => setState(() => _expanded = !_expanded),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(DsSizes.touchTarget, DsSizes.touchTarget),
                    padding: const EdgeInsets.symmetric(horizontal: DsSpacing.sm),
                    tapTargetSize: MaterialTapTargetSize.padded,
                  ),
                  child: Text(
                    _expanded ? '收起' : '展开全部',
                    style: typo.caption.copyWith(
                      color: colors.brandText,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
