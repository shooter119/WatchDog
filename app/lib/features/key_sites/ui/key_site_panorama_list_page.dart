import 'package:flutter/material.dart';

import '../../../design_system/design_system.dart';
import '../data/models/key_site_panorama.dart';
import '../data/models/key_sites.dart';
import 'key_site_gate.dart';
import 'key_site_panorama_page.dart';

/// 重点单位 360° 全景影像选择清单页。
///
/// - 始终经由 [KeySiteGate] 与 [KeySitePublishedSnapshot] 校验成员权限并锁定已发布版本；
/// - 展示当前重点单位挂载的全部 360° 全景机位/影像，支持点选任意已就绪项进入
///   [KeySitePanoramaPage] 并自动定位至对应 `initialAttachmentId`；
/// - 对处理中或失败的全景影像给出明确禁用态提示，防止误点崩溃。
class KeySitePanoramaListPage extends StatelessWidget {
  const KeySitePanoramaListPage({
    super.key,
    required this.gateway,
    required this.site,
    this.incidentId,
    this.panoramaSurfaceBuilder,
  });

  final KeySiteGateway gateway;
  final KeySiteVersion site;
  final String? incidentId;
  final KeySitePanoramaSurfaceBuilder? panoramaSurfaceBuilder;

  @override
  Widget build(BuildContext context) {
    return KeySiteGate(
      gateway: gateway,
      builder: (_) => KeySitePublishedSnapshot(
        gateway: gateway,
        site: site,
        incidentId: incidentId,
        builder: (current) => _KeySitePanoramaListBody(
          gateway: gateway,
          site: current,
          incidentId: incidentId,
          panoramaSurfaceBuilder: panoramaSurfaceBuilder,
        ),
      ),
    );
  }
}

class _KeySitePanoramaListBody extends StatelessWidget {
  const _KeySitePanoramaListBody({
    required this.gateway,
    required this.site,
    this.incidentId,
    this.panoramaSurfaceBuilder,
  });

  final KeySiteGateway gateway;
  final KeySiteVersion site;
  final String? incidentId;
  final KeySitePanoramaSurfaceBuilder? panoramaSurfaceBuilder;

  void _openPanorama(BuildContext context, KeySitePanoramaScene scene) {
    Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) => KeySitePanoramaPage(
          gateway: gateway,
          site: site,
          initialAttachmentId: scene.attachmentId,
          incidentId: incidentId,
          surfaceBuilder: panoramaSurfaceBuilder,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final colors = ds.colors;
    final typo = ds.typography;
    final scenes = extractKeySitePanoramas(site, includeUnavailable: true);
    final readyCount = scenes.where((s) => s.isReady).length;
    final unavailableCount = scenes.length - readyCount;

    return CommandScaffold(
      appBar: AppBar(title: const Text('360° 全景影像')),
      body: scenes.isEmpty
          ? const StatePlaceholder.empty(
              icon: DsIcons.compass,
              message: '暂无 360° 全景影像',
              detail: '该重点单位尚未发布已核对的全景影像资料',
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(
                DsSpacing.pageMargin,
                DsSpacing.md,
                DsSpacing.pageMargin,
                DsSpacing.xxl,
              ),
              children: <Widget>[
                Text(
                  '${site.name} · v${site.version}',
                  style: typo.captionTabular.copyWith(
                    color: colors.textTertiary,
                  ),
                ),
                const SizedBox(height: DsSpacing.xs),
                Text(
                  unavailableCount > 0
                      ? '共 $readyCount 个可用影像 · $unavailableCount 个处理中或异常'
                      : '共 $readyCount 个可用全景影像，点选机位进入 360° 漫游',
                  style: typo.captionTabular.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
                const SizedBox(height: DsSpacing.md),
                for (final scene in scenes)
                  Padding(
                    padding: const EdgeInsets.only(bottom: DsSpacing.sm),
                    child: _PanoramaSceneCard(
                      scene: scene,
                      onTap: scene.isReady
                          ? () => _openPanorama(context, scene)
                          : null,
                    ),
                  ),
              ],
            ),
    );
  }
}

class _PanoramaSceneCard extends StatelessWidget {
  const _PanoramaSceneCard({required this.scene, required this.onTap});

  final KeySitePanoramaScene scene;
  final VoidCallback? onTap;

  String _metaLine() {
    final parts = <String>[];
    final group = scene.groupTitle.trim();
    final sub = scene.subtitle.trim();
    if (group.isNotEmpty) parts.add(group);
    if (sub.isNotEmpty && sub != group) parts.add(sub);
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final colors = ds.colors;
    final typo = ds.typography;
    final ready = scene.isReady;
    final meta = _metaLine();
    final resolution = scene.resolutionLabel;

    final statusPill = ready
        ? const StatusPill(
            status: DsStatus.safe,
            icon: DsIcons.verified,
            label: '可查看',
          )
        : scene.isFailed
        ? const StatusPill(
            status: DsStatus.alarm,
            icon: DsIcons.warning,
            label: '处理失败',
          )
        : const StatusPill(
            status: DsStatus.caution,
            icon: DsIcons.hourglass,
            label: '处理中',
          );

    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: DsSizes.primaryAction),
      child: SurfaceCard(
        key: ValueKey<String>('key-site-pano-item-${scene.attachmentId}'),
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
                color: ready
                    ? colors.brand.withValues(alpha: 0.12)
                    : colors.surfaceMuted,
                borderRadius: DsRadius.borderMd,
              ),
              child: Icon(
                DsIcons.compass,
                size: DsSizes.iconMd,
                color: ready ? colors.brandText : colors.textTertiary,
              ),
            ),
            const SizedBox(width: DsSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    scene.label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: typo.title.copyWith(
                      fontWeight: FontWeight.w700,
                      color: ready ? colors.textPrimary : colors.textSecondary,
                    ),
                  ),
                  if (meta.isNotEmpty) ...<Widget>[
                    const SizedBox(height: DsSpacing.xs),
                    Text(
                      meta,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: typo.caption.copyWith(color: colors.textSecondary),
                    ),
                  ],
                  const SizedBox(height: DsSpacing.sm),
                  Wrap(
                    spacing: DsSpacing.xs,
                    runSpacing: DsSpacing.xs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      statusPill,
                      if (resolution.isNotEmpty)
                        StatusPill(
                          status: DsStatus.neutral,
                          icon: DsIcons.photoLibrary,
                          label: resolution,
                        ),
                    ],
                  ),
                  if (!ready) ...<Widget>[
                    const SizedBox(height: DsSpacing.xs),
                    Text(
                      scene.isFailed ? '全景影像处理失败，暂不可查看' : '全景影像处理中，完成后可查看',
                      style: typo.caption.copyWith(color: colors.textTertiary),
                    ),
                  ],
                ],
              ),
            ),
            if (ready) ...<Widget>[
              const SizedBox(width: DsSpacing.sm),
              Icon(
                DsIcons.chevronRight,
                size: DsSizes.iconMd,
                color: colors.textTertiary,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
