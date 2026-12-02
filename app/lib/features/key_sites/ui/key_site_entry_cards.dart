import 'package:flutter/material.dart';

import '../../../design_system/design_system.dart';
import '../data/models/key_sites.dart';
import 'key_site_card_primitives.dart';
import 'key_site_common_cards.dart';
import 'key_site_hazmat_resolver.dart';
import 'key_site_hazmat_widgets.dart';
import 'key_site_tactical_helpers.dart';

/// 重点单位模块条目的专业化实战卡片分发器（按 `kind` 定制布局，严格遵守 DS v3.0）。
class KeySiteEntryCard extends StatelessWidget {
  const KeySiteEntryCard({
    super.key,
    required this.entry,
    required this.module,
    this.mapActionBuilder,
    this.resolvedHazmats = const <ResolvedKeySiteHazmat>[],
    this.onTapHazmat,
  });

  final KeySiteEntry entry;
  final String module;
  final Widget? Function(KeySiteSource source)? mapActionBuilder;
  final List<ResolvedKeySiteHazmat> resolvedHazmats;
  final ValueChanged<ResolvedKeySiteHazmat>? onTapHazmat;

  String _f(String key) => entry.fields[key]?.trim() ?? '';

  List<MapEntry<String, String>> _pickFields(List<String> keys) => [
    for (final k in keys)
      if (_f(k).isNotEmpty) MapEntry<String, String>(k, _f(k)),
  ];

  List<MapEntry<String, String>> _remainingFields(Set<String> consumed) => [
    for (final e in entry.fields.entries)
      if (e.value.trim().isNotEmpty && !consumed.contains(e.key))
        MapEntry<String, String>(e.key, e.value.trim()),
  ];

  @override
  Widget build(BuildContext context) {
    return switch (entry.kind) {
      'contact' => KeySiteCommonCards.buildContact(context, entry),
      'tacticalBrief' => KeySiteCommonCards.buildTacticalBrief(
          context,
          entry,
          resolvedHazmats: resolvedHazmats,
          onTapHazmat: onTapHazmat,
        ),
      'accessAndSurroundings' || 'surroundings' =>
        KeySiteCommonCards.buildAccess(context, entry),
      'waterAndFireSystem' || 'fireProtection' =>
        KeySiteCommonCards.buildWaterFire(context, entry),
      'siteOverview' => KeySiteCommonCards.buildSiteOverview(context, entry),
      'buildingVertical' => _buildDirectGridCard(
          context,
          gridKeys: const [
            'floorsAndHeight',
            'undergroundFloors',
            'refugeFloors',
            'exteriorInsulation',
            'atriumFloors',
          ],
          detailKeys: const ['fireElevators', 'smokeStairs', 'notes'],
        ),
      'occupantProfile' => _buildOccupantCard(context),
      'safetyNotice' => _buildSafetyNoticeCard(context),
      'processFlow' => _buildProcessFlowCard(context),
      'storageTank' => _buildCollapsibleSpecCard(
          context,
          status: _f('extinguishingTaboo').isNotEmpty
              ? DsStatus.alarm
              : DsStatus.caution,
          heroKeys: const ['tankNumber', 'quantity', 'location'],
          alertKey: 'extinguishingTaboo',
          highlightKeys: const ['coolingAndFoam', 'risk'],
          specKeys: const [
            'composition', 'tankForm', 'tankMaterial', 'diameterAndHeight',
            'designVolume', 'designPressure', 'designTemperature',
            'nitrogenBlanket', 'floatingRoof', 'insulation', 'refrigeration',
            'dikeAndDrain', 'storage', 'notes',
          ],
        ),
      'warehouseStock' => _buildCollapsibleSpecCard(
          context,
          status: _f('extinguishingTaboo').isNotEmpty
              ? DsStatus.alarm
              : DsStatus.caution,
          heroKeys: const ['warehouseName', 'quantity', 'location', 'fireHazardClass'],
          alertKey: 'extinguishingTaboo',
          highlightKeys: const ['risk', 'composition'],
          specKeys: const [
            'buildingStructure', 'buildingArea', 'storageForm',
            'packageCapacity', 'containment', 'storage', 'notes',
          ],
        ),
      'storageLogistics' => _buildCollapsibleSpecCard(
          context,
          status: _f('extinguishingTaboo').isNotEmpty
              ? DsStatus.alarm
              : DsStatus.caution,
          heroKeys: const ['warehouseName', 'location', 'quantity', 'specialRiskType'],
          alertKey: 'extinguishingTaboo',
          highlightKeys: const ['composition', 'response'],
          specKeys: const ['storageForm', 'fixedFireFacilities', 'notes'],
        ),
      'productionUnit' => _buildCollapsibleSpecCard(
          context,
          status: DsStatus.caution,
          heroKeys: const ['location', 'chemicals', 'dangerousProcess'],
          alertKey: 'esdLocation',
          alertStatus: DsStatus.caution,
          highlightKeys: const ['risk'],
          specKeys: const [
            'operatingParams', 'fixedFireFacilities', 'fireResistance',
            'floorsAndHeight', 'processFlow', 'confidentiality', 'notes',
          ],
        ),
      'plantStructure' => _buildCollapsibleSpecCard(
          context,
          status: DsStatus.caution,
          heroKeys: const ['fireHazardClass', 'fireResistance', 'floorsAndHeight', 'buildingArea'],
          alertKey: 'loadBearingStructure',
          alertStatus: DsStatus.caution,
          highlightKeys: const ['fireCompartment'],
          specKeys: const ['rackHeightAndAisle', 'smokeVents', 'notes'],
        ),
      'keyHazardArea' => _buildCollapsibleSpecCard(
          context,
          status: DsStatus.caution,
          heroKeys: const ['location', 'powerShutoff'],
          alertKey: 'risk',
          alertStatus: DsStatus.caution,
          highlightKeys: const ['attackRoute', 'response'],
          specKeys: const ['fixedFireFacilities', 'notes'],
        ),
      'generalProfile' => _buildDirectGridCard(
          context,
          gridKeys: const ['buildingStructure'],
          detailKeys: const ['useAndZones', 'protectionRequirements', 'evacuationExits', 'notes'],
        ),
      _ => _buildGenericCard(context),
    };
  }

  Widget _buildOccupantCard(BuildContext context) {
    final vulnerable = _f('vulnerableGroups');
    final rest = _pickFields(const [
      'nightLockStatus', 'staffOverview', 'evacuationExits', 'assemblyPoint', 'notes',
    ]);
    return Padding(
      padding: const EdgeInsets.only(bottom: DsSpacing.md),
      child: SurfaceCard(
        level: DsSurfaceLevel.outlined,
        accentStatus: vulnerable.isNotEmpty ? DsStatus.caution : null,
        padding: DsSpacing.cardAll,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            KeySiteCardHeader(entry: entry),
            if (vulnerable.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              KeySiteHighlightCallout(
                status: DsStatus.caution,
                icon: DsIcons.warning,
                label: '特殊受困群体分布',
                value: vulnerable,
              ),
            ],
            if (rest.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              KeySiteSmartFieldsBlock(fields: rest),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSafetyNoticeCard(BuildContext context) {
    final warnings = _f('specialWarnings');
    final rest = _pickFields(const ['risk', 'response', 'confidentiality', 'notes']);
    return Padding(
      padding: const EdgeInsets.only(bottom: DsSpacing.md),
      child: SurfaceCard(
        level: DsSurfaceLevel.outlined,
        accentStatus: DsStatus.caution,
        padding: DsSpacing.cardAll,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            KeySiteCardHeader(entry: entry, pillStatus: DsStatus.caution),
            if (warnings.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              SelectableText(
                warnings,
                style: context.ds.typography.body.copyWith(
                  color: context.ds.colors.textPrimary,
                  height: 1.55,
                ),
              ),
            ],
            if (rest.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              KeySiteSmartFieldsBlock(fields: rest),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildProcessFlowCard(BuildContext context) {
    final flow = _f('processFlow');
    final confidentiality = _f('confidentiality');
    final notes = _f('notes');
    return Padding(
      padding: const EdgeInsets.only(bottom: DsSpacing.md),
      child: SurfaceCard(
        level: DsSurfaceLevel.outlined,
        padding: DsSpacing.cardAll,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            KeySiteCardHeader(entry: entry),
            if (flow.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              SelectableText(
                flow,
                style: context.ds.typography.body.copyWith(
                  color: context.ds.colors.textPrimary,
                  height: 1.55,
                ),
              ),
            ],
            if (confidentiality.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              KeySiteHighlightCallout(
                status: DsStatus.neutral,
                icon: DsIcons.info,
                label: '涉密/未提供说明',
                value: confidentiality,
              ),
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

  Widget _buildDirectGridCard(
    BuildContext context, {
    required List<String> gridKeys,
    required List<String> detailKeys,
  }) {
    final grid = _pickFields(gridKeys);
    final details = _pickFields(detailKeys);
    final extra = _remainingFields({...gridKeys, ...detailKeys});
    return Padding(
      padding: const EdgeInsets.only(bottom: DsSpacing.md),
      child: SurfaceCard(
        level: DsSurfaceLevel.outlined,
        padding: DsSpacing.cardAll,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            KeySiteCardHeader(entry: entry),
            if (grid.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              KeySiteMetricPairGrid(
                items: [for (final e in grid) MapEntry(keySiteShortLabel(e.key), e.value)],
              ),
            ],
            if (details.isNotEmpty || extra.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              KeySiteSmartFieldsBlock(fields: [...details, ...extra]),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildCollapsibleSpecCard(
    BuildContext context, {
    required DsStatus status,
    required List<String> heroKeys,
    required String alertKey,
    DsStatus alertStatus = DsStatus.alarm,
    required List<String> highlightKeys,
    required List<String> specKeys,
  }) {
    final heroItems = _pickFields(heroKeys);
    final alertValue = _f(alertKey);
    final highlightItems = _pickFields(highlightKeys);
    final allSpecs = [
      ..._pickFields(specKeys),
      ..._remainingFields({...heroKeys, alertKey, ...highlightKeys, ...specKeys}),
    ];

    return Padding(
      padding: const EdgeInsets.only(bottom: DsSpacing.md),
      child: SurfaceCard(
        level: DsSurfaceLevel.outlined,
        accentStatus: alertValue.isNotEmpty ? alertStatus : status,
        padding: DsSpacing.cardAll,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            KeySiteCardHeader(entry: entry),
            if (heroItems.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              KeySiteMetricPairGrid(
                items: [for (final e in heroItems) MapEntry(keySiteShortLabel(e.key), e.value)],
              ),
            ],
            if (alertValue.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              KeySiteHighlightCallout(
                status: alertStatus,
                icon: DsIcons.warning,
                label: keySiteShortLabel(alertKey),
                value: alertValue,
              ),
            ],
            if (highlightItems.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              KeySiteSmartFieldsBlock(fields: highlightItems),
            ],
            if (entry.body.trim().isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              SelectableText(
                entry.body.trim(),
                style: context.ds.typography.body.copyWith(
                  color: context.ds.colors.textPrimary,
                  height: 1.52,
                ),
              ),
            ],
            if (resolvedHazmats.isNotEmpty && onTapHazmat != null) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              KeySiteEntryHazmatLinks(
                hazmats: resolvedHazmats,
                onTapHazmat: onTapHazmat!,
              ),
            ],
            if (allSpecs.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              KeySiteCollapsibleParamsBlock(specs: allSpecs),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildGenericCard(BuildContext context) {
    final nonEmpty = [
      for (final e in entry.fields.entries)
        if (e.value.trim().isNotEmpty) MapEntry(e.key, e.value.trim()),
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: DsSpacing.md),
      child: SurfaceCard(
        level: DsSurfaceLevel.outlined,
        padding: DsSpacing.cardAll,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            KeySiteCardHeader(entry: entry),
            if (entry.body.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: DsSpacing.sm),
                child: SelectableText(
                  entry.body.trim(),
                  style: context.ds.typography.body.copyWith(
                    color: context.ds.colors.textPrimary,
                    height: 1.55,
                  ),
                ),
              ),
            if (nonEmpty.isNotEmpty) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              KeySiteSmartFieldsBlock(fields: nonEmpty),
            ],
            if (resolvedHazmats.isNotEmpty && onTapHazmat != null) ...<Widget>[
              const SizedBox(height: DsSpacing.sm),
              KeySiteEntryHazmatLinks(
                hazmats: resolvedHazmats,
                onTapHazmat: onTapHazmat!,
              ),
            ],
            if (module == 'maps' && mapActionBuilder != null)
              for (final source in entry.sources)
                if (mapActionBuilder!(source) case final Widget action)
                  Padding(
                    padding: const EdgeInsets.only(top: DsSpacing.sm),
                    child: action,
                  ),
          ],
        ),
      ),
    );
  }
}
