import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../design_system/design_system.dart';
import '../data/models/key_site_panorama.dart';
import '../data/models/key_sites.dart';
import 'key_site_common_cards.dart';
import 'key_site_gate.dart';
import 'key_site_hazmat_resolver.dart';
import 'key_site_hazmat_widgets.dart';
import 'key_site_module_page.dart';
import 'key_site_panorama_list_page.dart';
import 'key_site_tactical_helpers.dart';

/// 重点单位详情页：通过 [KeySiteGate] 受保护读取指定或最新版本，记录最近查看，展示作战速览并导航至五大资料模块。
class KeySiteDetailPage extends StatelessWidget {
  const KeySiteDetailPage({
    super.key,
    required this.gateway,
    required this.siteId,
    this.version,
    this.incidentId,
  });

  final KeySiteGateway gateway;
  final String siteId;
  final int? version;
  final String? incidentId;

  @override
  Widget build(BuildContext context) {
    return KeySiteGate(
      gateway: gateway,
      builder: (scope) => _KeySiteDetailLoader(
        gateway: gateway,
        scope: scope,
        siteId: siteId,
        version: version,
        incidentId: incidentId,
      ),
    );
  }
}

class _KeySiteDetailLoader extends StatefulWidget {
  const _KeySiteDetailLoader({
    required this.gateway,
    required this.scope,
    required this.siteId,
    this.version,
    this.incidentId,
  });

  final KeySiteGateway gateway;
  final String scope;
  final String siteId;
  final int? version;
  final String? incidentId;

  @override
  State<_KeySiteDetailLoader> createState() => _KeySiteDetailLoaderState();
}

class _KeySiteDetailLoaderState extends State<_KeySiteDetailLoader> {
  late Future<KeySiteVersion> _data;
  KeySiteHazmatCatalog _hazmatCatalog = KeySiteHazmatCatalog(const []);
  bool _hazmatCatalogLoaded = false;

  @override
  void initState() {
    super.initState();
    _data = _load();
    _loadHazmatCatalog();
  }

  Future<void> _loadHazmatCatalog() async {
    try {
      final items = await widget.gateway.effectiveHazmatLocalStore
          .loadAllActive();
      if (!mounted) return;
      setState(() {
        _hazmatCatalog = KeySiteHazmatCatalog(items);
        _hazmatCatalogLoaded = true;
      });
    } catch (_) {
      // 本地危化品词库不可用时静默降级，仍展示显式关联项并在点击时给出提示
      if (mounted) {
        setState(() => _hazmatCatalogLoaded = true);
      }
    }
  }

  Future<KeySiteVersion> _load() async {
    final value = await widget.gateway.fetchKeySite(
      widget.siteId,
      version: widget.version,
      incident: widget.incidentId,
    );
    if (mounted) {
      await widget.gateway.recents.viewed(widget.scope, widget.siteId);
    }
    return value;
  }

  @override
  Widget build(BuildContext context) {
    return CommandScaffold(
      appBar: AppBar(title: const Text('单位资料')),
      body: FutureBuilder<KeySiteVersion>(
        future: _data,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return KeySiteFailure(
              error: snapshot.error!,
              retry: () => setState(() => _data = _load()),
            );
          }
          if (!snapshot.hasData) {
            return const StatePlaceholder.loading(message: '正在加载重点单位资料...');
          }
          final site = snapshot.data!;
          final resolvedHazmats = _hazmatCatalog.resolveForSite(
            site,
            catalogLoaded: _hazmatCatalogLoaded,
          );
          return KeySiteDetailContent(
            site: site,
            resolvedHazmats: resolvedHazmats,
            onTapHazmat: (target) => handleKeySiteHazmatTap(
              context,
              target,
              onOpenHazmat: widget.gateway.onOpenHazmat,
              sourceSiteName: site.name,
            ),
            onOpenModule: (moduleKey) {
              Navigator.push<void>(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => KeySiteModulePage(
                    gateway: widget.gateway,
                    site: site,
                    module: moduleKey,
                    incidentId: widget.incidentId,
                  ),
                ),
              );
            },
            onOpenPanorama: () {
              Navigator.push<void>(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => KeySitePanoramaListPage(
                    gateway: widget.gateway,
                    site: site,
                    incidentId: widget.incidentId,
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// 重点单位详情主体视图（与在线网关解耦，便于独立测试与 Golden 截图回归）。
class KeySiteDetailContent extends StatelessWidget {
  const KeySiteDetailContent({
    super.key,
    required this.site,
    required this.onOpenModule,
    this.onOpenPanorama,
    this.resolvedHazmats = const <ResolvedKeySiteHazmat>[],
    this.onTapHazmat,
  });

  final KeySiteVersion site;
  final ValueChanged<String> onOpenModule;
  final VoidCallback? onOpenPanorama;
  final List<ResolvedKeySiteHazmat> resolvedHazmats;
  final ValueChanged<ResolvedKeySiteHazmat>? onTapHazmat;

  String _formatPublishedAt(int millis) {
    if (millis <= 0) return '未知时间';
    final dt = DateTime.fromMillisecondsSinceEpoch(millis).toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} '
        '${two(dt.hour)}:${two(dt.minute)}';
  }

  int _meaningfulCount(String moduleKey) {
    return (site.content[moduleKey] ?? const <KeySiteEntry>[])
        .where(isKeySiteEntryMeaningful)
        .where(
          (e) =>
              moduleKey != 'maps' || !isKeySitePanoramaOnlyMapEntry(site, e),
        )
        .length;
  }

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final colors = ds.colors;
    final typo = ds.typography;
    final district = site.profile['district']?.toString().trim() ?? '';
    final siteType = site.profile['site_type']?.toString().trim() ?? '';
    final summary = site.profile['summary']?.toString().trim() ?? '';
    final snapshot = extractTacticalSnapshot(site);
    final panoramas = extractKeySitePanoramas(site);

    return ListView(
      padding: const EdgeInsets.fromLTRB(
        DsSpacing.pageMargin,
        DsSpacing.md,
        DsSpacing.pageMargin,
        DsSpacing.xxl,
      ),
      children: <Widget>[
        SurfaceCard(
          level: DsSurfaceLevel.outlined,
          accentStatus: site.active ? DsStatus.safe : DsStatus.caution,
          padding: DsSpacing.cardAll,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                site.name,
                style: typo.headline.copyWith(
                  fontWeight: FontWeight.w700,
                  color: colors.textPrimary,
                ),
              ),
              if (site.address.isNotEmpty) ...<Widget>[
                const SizedBox(height: DsSpacing.sm),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(
                        DsIcons.locationPin,
                        size: DsSizes.iconSm,
                        color: colors.textSecondary,
                      ),
                    ),
                    const SizedBox(width: DsSpacing.xs),
                    Expanded(
                      child: Text(
                        site.address,
                        style: typo.body.copyWith(color: colors.textSecondary),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: DsSpacing.md),
              Wrap(
                spacing: DsSpacing.sm,
                runSpacing: DsSpacing.sm,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  StatusPill(
                    status: site.active ? DsStatus.safe : DsStatus.caution,
                    icon: site.active ? DsIcons.verified : DsIcons.pauseCircle,
                    label: '资料 v${site.version}',
                  ),
                  if (district.isNotEmpty)
                    StatusPill(
                      status: DsStatus.neutral,
                      icon: DsIcons.toolSceneMap,
                      label: district,
                    ),
                  if (siteType.isNotEmpty)
                    StatusPill(
                      status: DsStatus.neutral,
                      icon: DsIcons.toolKeySites,
                      label: siteType,
                    ),
                ],
              ),
              const SizedBox(height: DsSpacing.sm),
              Text(
                '更新于 ${_formatPublishedAt(site.publishedAt)}',
                style: typo.captionTabular.copyWith(color: colors.textTertiary),
              ),
              if (summary.isNotEmpty) KeySiteSummaryBlock(summary: summary),
            ],
          ),
        ),
        if (!site.active) ...<Widget>[
          const SizedBox(height: DsSpacing.sm),
          const KeySiteStatusBanner(
            status: DsStatus.caution,
            message: '该单位已停用，当前仅供警情历史引用查阅',
          ),
        ],
        if (site.latestVersion > site.version) ...<Widget>[
          const SizedBox(height: DsSpacing.sm),
          KeySiteStatusBanner(
            status: DsStatus.caution,
            message: '已有 v${site.latestVersion}，本警情仍引用 v${site.version}。请返回警情关联区人工核对后更新。',
          ),
        ],
        if (snapshot.hasRedline) ...<Widget>[
          const SizedBox(height: DsSpacing.md),
          KeySiteRedlineCard(snapshot: snapshot, onTap: () => onOpenModule('cards')),
        ],
        if (snapshot.hasQuickBrief) ...<Widget>[
          const SizedBox(height: DsSpacing.md),
          KeySiteQuickBriefCard(snapshot: snapshot),
        ],
        if (resolvedHazmats.isNotEmpty && onTapHazmat != null) ...<Widget>[
          const SizedBox(height: DsSpacing.md),
          KeySiteHazmatSummaryCard(
            hazmats: resolvedHazmats,
            onTapHazmat: onTapHazmat!,
          ),
        ],
        const SizedBox(height: DsSpacing.md),
        Padding(
          padding: const EdgeInsets.only(bottom: DsSpacing.sm),
          child: Text(
            '核对资料模块',
            style: typo.title.copyWith(color: colors.textPrimary),
          ),
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            const spacing = DsSpacing.sm;
            final twoColWidth = (constraints.maxWidth - spacing) / 2;
            final useSingleColumn = twoColWidth < 140;
            final itemWidth = useSingleColumn
                ? constraints.maxWidth
                : math.max(140.0, twoColWidth);
            return Wrap(
              spacing: spacing,
              runSpacing: spacing,
              children: <Widget>[
                for (final module in keySiteModules.entries)
                  SizedBox(
                    width: itemWidth,
                    child: _ModuleTile(
                      moduleKey: module.key,
                      title: module.value,
                      itemCount: _meaningfulCount(module.key),
                      onTap: () => onOpenModule(module.key),
                    ),
                  ),
                SizedBox(
                  width: itemWidth,
                  child: _ModuleTile(
                    moduleKey: 'panorama',
                    title: '360° 全景',
                    itemCount: panoramas.length,
                    countSuffix: '个全景影像',
                    onTap: onOpenPanorama ?? () {},
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _ModuleTile extends StatelessWidget {
  const _ModuleTile({
    required this.moduleKey,
    required this.title,
    required this.itemCount,
    required this.onTap,
    this.countSuffix = '项已核对资料',
  });

  final String moduleKey;
  final String title;
  final int itemCount;
  final VoidCallback onTap;
  final String countSuffix;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final colors = ds.colors;
    final typo = ds.typography;
    final isEmpty = itemCount == 0;

    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 76),
      child: SurfaceCard(
        key: ValueKey<String>('key-site-module-$moduleKey'),
        level: DsSurfaceLevel.outlined,
        padding: const EdgeInsets.all(DsSpacing.md),
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: colors.surfaceMuted,
                    borderRadius: DsRadius.borderSm,
                  ),
                  child: Icon(
                    keySiteModuleIcon(moduleKey),
                    size: DsSizes.iconSm + 2,
                    color: isEmpty ? colors.textTertiary : colors.brandText,
                  ),
                ),
                const SizedBox(width: DsSpacing.sm),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: typo.body.copyWith(
                      fontWeight: FontWeight.w700,
                      color: isEmpty ? colors.textSecondary : colors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: DsSpacing.sm),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Expanded(
                  child: Text(
                    isEmpty ? '暂无资料' : '$itemCount $countSuffix',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: typo.captionTabular.copyWith(
                      color: colors.textTertiary,
                    ),
                  ),
                ),
                const SizedBox(width: DsSpacing.xs),
                Icon(
                  DsIcons.chevronRight,
                  size: DsSizes.iconSm,
                  color: colors.textTertiary,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
