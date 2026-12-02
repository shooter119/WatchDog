import 'package:flutter/material.dart';

import '../../../design_system/design_system.dart';
import '../data/models/key_site_panorama.dart';
import '../data/models/key_site_schema.dart';
import '../data/models/key_sites.dart';
import 'key_site_document_page.dart';
import 'key_site_entry_cards.dart';
import 'key_site_gate.dart';
import 'key_site_hazmat_resolver.dart';
import 'key_site_hazmat_widgets.dart';
import 'key_site_panorama_page.dart';
import 'key_site_tactical_helpers.dart';

/// 重点单位模块详情页（作战信息卡 / 地图 / 应急预案 / 实战联系人 / 危险品与仓储）。
///
/// 始终经由 [KeySiteGate] 与 [KeySitePublishedSnapshot] 校验成员权限并锁定已发布版本。
class KeySiteModulePage extends StatelessWidget {
  const KeySiteModulePage({
    super.key,
    required this.gateway,
    required this.site,
    required this.module,
    this.incidentId,
  });

  final KeySiteGateway gateway;
  final KeySiteVersion site;
  final String module;
  final String? incidentId;

  @override
  Widget build(BuildContext context) {
    return KeySiteGate(
      gateway: gateway,
      builder: (_) => KeySitePublishedSnapshot(
        gateway: gateway,
        site: site,
        incidentId: incidentId,
        builder: (current) => _KeySiteModuleBody(
          gateway: gateway,
          site: current,
          module: module,
          incidentId: incidentId,
        ),
      ),
    );
  }
}

class _KeySiteModuleBody extends StatefulWidget {
  const _KeySiteModuleBody({
    required this.gateway,
    required this.site,
    required this.module,
    this.incidentId,
  });

  final KeySiteGateway gateway;
  final KeySiteVersion site;
  final String module;
  final String? incidentId;

  @override
  State<_KeySiteModuleBody> createState() => _KeySiteModuleBodyState();
}

class _KeySiteModuleBodyState extends State<_KeySiteModuleBody> {
  final TextEditingController _searchController = TextEditingController();
  final Map<int, GlobalKey> _planItemKeys = <int, GlobalKey>{};
  String _query = '';
  String _selectedKind = '';
  KeySiteHazmatCatalog _hazmatCatalog = KeySiteHazmatCatalog(const []);
  bool _hazmatCatalogLoaded = false;

  @override
  void initState() {
    super.initState();
    if (widget.module == 'hazards' || widget.module == 'cards') {
      _loadHazmatCatalog();
    } else {
      _hazmatCatalogLoaded = true;
    }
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
      // 本地词库异常时静默降级，仍保留显式关联展示与友好提示
      if (mounted) {
        setState(() => _hazmatCatalogLoaded = true);
      }
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  bool _matchesQuery(KeySiteEntry entry) {
    if (widget.module != 'hazards' || _query.trim().isEmpty) return true;
    final needle = _query.trim().toLowerCase();
    final linkedText = entry.linkedHazmats
        .map((h) => '${h.name} ${h.unNumber} ${h.hazardClass}')
        .join(' ');
    final haystack =
        '${entry.title} '
        '${entry.fields['location'] ?? ''} '
        '${entry.fields['warehouseName'] ?? ''} '
        '${entry.fields['tankNumber'] ?? ''} '
        '${entry.fields['composition'] ?? ''} '
        '${entry.fields['specialRiskType'] ?? ''} '
        '$linkedText'
            .toLowerCase();
    return haystack.contains(needle);
  }

  bool _matchesKind(KeySiteEntry entry) {
    if (_selectedKind.isEmpty) return true;
    return entry.kind == _selectedKind;
  }

  void _scrollToPlan(int index) {
    final targetContext = _planItemKeys[index]?.currentContext;
    if (targetContext != null) {
      Scrollable.ensureVisible(
        targetContext,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final colors = ds.colors;
    final typo = ds.typography;

    final allMeaningful = (widget.site.content[widget.module] ?? const [])
        .where(isKeySiteEntryMeaningful)
        .toList();

    // 提取可用分项筛选集合（cards / hazards 存在 ≥2 种 kind 时展示筛选条）
    final distinctKinds = <String>[];
    if (widget.module == 'cards' || widget.module == 'hazards') {
      for (final e in allMeaningful) {
        if (e.kind.isNotEmpty && !distinctKinds.contains(e.kind)) {
          distinctKinds.add(e.kind);
        }
      }
    }
    if (_selectedKind.isNotEmpty && !distinctKinds.contains(_selectedKind)) {
      _selectedKind = '';
    }

    final entries = allMeaningful
        .where(_matchesKind)
        .where(_matchesQuery)
        .toList();

    return CommandScaffold(
      appBar: AppBar(title: Text(keySiteModules[widget.module] ?? '资料')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(
          DsSpacing.pageMargin,
          DsSpacing.md,
          DsSpacing.pageMargin,
          DsSpacing.xxl,
        ),
        children: <Widget>[
          Text(
            '${widget.site.name} · v${widget.site.version}',
            style: typo.captionTabular.copyWith(color: colors.textTertiary),
          ),
          const SizedBox(height: DsSpacing.sm),
          if (widget.module == 'hazards') ...<Widget>[
            TextField(
              key: const ValueKey<String>('key-site-hazard-search'),
              controller: _searchController,
              decoration: InputDecoration(
                labelText: '搜索危化品、货物、位置、仓库或储罐编号',
                prefixIcon: const Icon(DsIcons.search),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清空搜索',
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _query = '');
                        },
                        icon: const Icon(DsIcons.close),
                      ),
              ),
              onChanged: (q) => setState(() => _query = q),
            ),
            const SizedBox(height: DsSpacing.sm),
          ],
          if (distinctKinds.length >= 2) ...<Widget>[
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: <Widget>[
                  _KindFilterChip(
                    label: '全部（${allMeaningful.length}）',
                    selected: _selectedKind.isEmpty,
                    onTap: () => setState(() => _selectedKind = ''),
                  ),
                  for (final kind in distinctKinds) ...<Widget>[
                    const SizedBox(width: DsSpacing.xs),
                    _KindFilterChip(
                      label: keySiteRecordLabels[kind] ?? kind,
                      selected: _selectedKind == kind,
                      onTap: () => setState(() => _selectedKind = kind),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: DsSpacing.md),
          ] else if (widget.module == 'hazards')
            const SizedBox(height: DsSpacing.xs),
          if (entries.isEmpty)
            StatePlaceholder.empty(
              icon: keySiteModuleIcon(widget.module),
              message: '暂无资料',
            ),
          if (widget.module == 'plans' && entries.isNotEmpty) ...<Widget>[
            Padding(
              padding: const EdgeInsets.only(bottom: DsSpacing.sm),
              child: Text(
                '预案目录',
                style: typo.title.copyWith(color: colors.textPrimary),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: DsSpacing.md),
              child: SurfaceCard(
                level: DsSurfaceLevel.outlined,
                padding: const EdgeInsets.symmetric(
                  horizontal: DsSpacing.md,
                  vertical: DsSpacing.xs,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    for (final e in entries.asMap().entries) ...<Widget>[
                      if (e.key > 0) Divider(height: 1, color: colors.border),
                      InkWell(
                        borderRadius: DsRadius.borderSm,
                        onTap: () => _scrollToPlan(e.key),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minHeight: DsSizes.touchTarget,
                          ),
                          child: Row(
                            children: <Widget>[
                              Expanded(
                                child: Text(
                                  '${e.key + 1}. ${e.value.title}',
                                  style: typo.bodyTabular.copyWith(
                                    fontWeight: FontWeight.w600,
                                    color: colors.textPrimary,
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
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
          for (final indexed in entries.asMap().entries)
            KeySiteEntryCard(
              key: widget.module == 'plans'
                  ? _planItemKeys.putIfAbsent(indexed.key, GlobalKey.new)
                  : null,
              entry: indexed.value,
              module: widget.module,
              resolvedHazmats: _hazmatCatalog.resolveForEntry(
                indexed.value,
                module: widget.module,
                catalogLoaded: _hazmatCatalogLoaded,
              ),
              onTapHazmat: (target) => handleKeySiteHazmatTap(
                context,
                target,
                onOpenHazmat: widget.gateway.onOpenHazmat,
                sourceSiteName: widget.site.name,
              ),
              mapActionBuilder: widget.module == 'maps'
                  ? (source) => _buildMapButton(context, source)
                  : null,
            ),
        ],
      ),
    );
  }

  Widget _buildMapButton(BuildContext context, KeySiteSource source) {
    final attachments = widget.site.attachments.where(
      (a) => a['id'] == source.attachmentId,
    );
    final attachment = attachments.isEmpty ? null : attachments.first;
    if (attachment != null && hasKeySitePanoramaMetadata(attachment)) {
      final sceneLabel = source.paragraph.trim();
      final ready = isKeySitePanoramaAttachment(attachment);
      if (!ready) {
        final status = attachment['status']?.toString().trim() ?? '';
        final unavailableLabel = status == 'failed'
            ? '360° 全景处理失败'
            : '360° 全景处理中';
        return CommandButton(
          key: ValueKey<String>(
            'key-site-pano-pending-btn-${source.attachmentId}',
          ),
          label: sceneLabel.isEmpty
              ? unavailableLabel
              : '$unavailableLabel · $sceneLabel',
          icon: DsIcons.compass,
          variant: CommandButtonVariant.secondary,
          size: CommandButtonSize.standard,
          enabled: false,
          onPressed: null,
        );
      }
      return CommandButton(
        key: ValueKey<String>('key-site-pano-btn-${source.attachmentId}'),
        label: sceneLabel.isEmpty ? '查看 360° 全景' : '查看 360° 全景 · $sceneLabel',
        icon: DsIcons.compass,
        variant: CommandButtonVariant.primary,
        size: CommandButtonSize.standard,
        onPressed: () => Navigator.push<void>(
          context,
          MaterialPageRoute<void>(
            builder: (_) => KeySitePanoramaPage(
              gateway: widget.gateway,
              site: widget.site,
              initialAttachmentId: source.attachmentId,
              incidentId: widget.incidentId,
            ),
          ),
        ),
      );
    }
    return CommandButton(
      label: '查看地图',
      icon: DsIcons.toolSceneMap,
      variant: CommandButtonVariant.secondary,
      size: CommandButtonSize.standard,
      enabled: attachment != null,
      onPressed: attachment == null
          ? null
          : () => Navigator.push<void>(
              context,
              MaterialPageRoute<void>(
                builder: (_) => KeySiteDocumentPage(
                  gateway: widget.gateway,
                  site: widget.site,
                  attachment: attachment,
                  initialPage: source.page,
                  incidentId: widget.incidentId,
                  map: true,
                ),
              ),
            ),
    );
  }
}

class _KindFilterChip extends StatelessWidget {
  const _KindFilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final colors = ds.colors;
    return InkWell(
      borderRadius: DsRadius.borderPill,
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 36),
        padding: const EdgeInsets.symmetric(
          horizontal: DsSpacing.md,
          vertical: DsSpacing.xs + 2,
        ),
        decoration: BoxDecoration(
          color: selected
              ? colors.brand.withValues(alpha: 0.12)
              : colors.surface,
          borderRadius: DsRadius.borderPill,
          border: Border.all(
            color: selected ? colors.brand : colors.border,
          ),
        ),
        alignment: Alignment.center,
        child: Text(
          label,
          style: ds.typography.captionTabular.copyWith(
            color: selected ? colors.brandText : colors.textSecondary,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}
