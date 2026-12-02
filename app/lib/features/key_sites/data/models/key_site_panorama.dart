import 'key_sites.dart';

/// 重点单位 360° 全景机位描述（与后端 `/admin/js/pano/main.js` 保持一致的场景提取契约）。
class KeySitePanoramaScene {
  const KeySitePanoramaScene({
    required this.attachmentId,
    required this.label,
    this.groupTitle = '',
    this.subtitle = '',
    this.width = 0,
    this.height = 0,
    this.status = 'ready',
  });

  final String attachmentId;
  final String label;
  final String groupTitle;
  final String subtitle;
  final int width;
  final int height;
  final String status;

  bool get isReady => status.isEmpty || status == 'ready';
  bool get isFailed => status == 'failed';
  bool get isProcessing => !isReady && !isFailed;
  String get resolutionLabel => (width > 0 && height > 0) ? '$width×$height' : '';
}

/// 判断附件元数据是否标记为 360° 全景图（不限处理状态）。
///
/// 仅接受 `metadata['panorama'] == true` 或 `Map`，拒绝 `""`、`0`、`false`、`null` 等假值。
bool hasKeySitePanoramaMetadata(Map<String, dynamic> attachment) {
  final metadata = attachment['metadata'];
  if (metadata is! Map) return false;
  final pano = metadata['panorama'];
  return pano == true || pano is Map;
}

/// 判断附件是否为已就绪的 360° 全景图。
bool isKeySitePanoramaAttachment(Map<String, dynamic> attachment) {
  if (!hasKeySitePanoramaMetadata(attachment)) return false;
  final status = attachment['status']?.toString().trim();
  return status == null || status.isEmpty || status == 'ready';
}

/// 判断某附件 ID 在当前重点单位快照中是否指向 360° 全景附件（含处理中/失败）。
bool isKeySitePanoramaAttachmentId(KeySiteVersion site, String attachmentId) {
  final id = attachmentId.trim();
  if (id.isEmpty) return false;
  for (final att in site.attachments) {
    if (att['id']?.toString().trim() == id) {
      return hasKeySitePanoramaMetadata(att);
    }
  }
  return false;
}

/// 判断地图模块条目是否仅关联 360° 全景附件（不含任何平面地图附件）。
bool isKeySitePanoramaOnlyMapEntry(KeySiteVersion site, KeySiteEntry entry) {
  if (entry.sources.isEmpty) return false;
  return entry.sources.every(
    (source) => isKeySitePanoramaAttachmentId(site, source.attachmentId),
  );
}

int _parsePositiveInt(Object? raw) {
  if (raw is int) return raw > 0 ? raw : 0;
  if (raw is num) {
    final v = raw.toInt();
    return v > 0 ? v : 0;
  }
  if (raw is String) {
    final v = int.tryParse(raw.trim());
    return (v != null && v > 0) ? v : 0;
  }
  return 0;
}

String _stripExtension(String filename) {
  final trimmed = filename.trim();
  final dot = trimmed.lastIndexOf('.');
  if (dot <= 0) return trimmed;
  return trimmed.substring(0, dot);
}

/// 从已发布重点单位快照中提取有序的 360° 全景机位列表。
///
/// 默认仅返回已就绪（可查看）的全景机位；当 [includeUnavailable] 为 `true` 时，
/// 一并返回处理中/失败的全景附件，供选择清单展示禁用态与原因提示。
List<KeySitePanoramaScene> extractKeySitePanoramas(
  KeySiteVersion site, {
  bool includeUnavailable = false,
}) {
  final matchedById = <String, Map<String, dynamic>>{};
  for (final att in site.attachments) {
    final id = att['id']?.toString().trim() ?? '';
    if (id.isEmpty) continue;
    final matched = includeUnavailable
        ? hasKeySitePanoramaMetadata(att)
        : isKeySitePanoramaAttachment(att);
    if (matched) {
      matchedById[id] = att;
    }
  }
  if (matchedById.isEmpty) return const <KeySitePanoramaScene>[];

  final scenes = <KeySitePanoramaScene>[];
  final seen = <String>{};

  void addScene(
    Map<String, dynamic> att, {
    required String label,
    required String groupTitle,
    required String subtitle,
  }) {
    final id = att['id'].toString().trim();
    if (seen.contains(id)) return;
    seen.add(id);
    final metadata = att['metadata'] as Map? ?? const {};
    final pano = metadata['panorama'] is Map
        ? metadata['panorama'] as Map
        : const {};
    final width = _parsePositiveInt(pano['width']) > 0
        ? _parsePositiveInt(pano['width'])
        : _parsePositiveInt(metadata['width']);
    final height = _parsePositiveInt(pano['height']) > 0
        ? _parsePositiveInt(pano['height'])
        : _parsePositiveInt(metadata['height']);
    final rawStatus = att['status']?.toString().trim().toLowerCase() ?? '';
    final status = (rawStatus.isEmpty || rawStatus == 'ready')
        ? 'ready'
        : (rawStatus == 'failed' ? 'failed' : rawStatus);
    scenes.add(
      KeySitePanoramaScene(
        attachmentId: id,
        label: label,
        groupTitle: groupTitle == label ? '' : groupTitle,
        subtitle: subtitle == label ? '' : subtitle,
        width: width,
        height: height,
        status: status,
      ),
    );
  }

  final mapEntries = site.content['maps'] ?? const <KeySiteEntry>[];
  for (final entry in mapEntries) {
    final area = entry.fields['area']?.trim() ?? '';
    final capturedAt = entry.fields['capturedAt']?.trim() ?? '';
    final areaNote = <String>[
      if (area.isNotEmpty) area,
      if (capturedAt.isNotEmpty) capturedAt,
    ].join(' · ');
    final entryTitle = entry.title.trim();

    for (final source in entry.sources) {
      final att = matchedById[source.attachmentId];
      if (att == null || seen.contains(source.attachmentId)) continue;
      final filename = att['filename']?.toString() ?? '';
      final para = source.paragraph.trim();
      final label = para.isNotEmpty
          ? para
          : (entry.sources.length > 1 && entryTitle.isNotEmpty
                ? '$entryTitle (${scenes.length + 1})'
                : (entryTitle.isNotEmpty
                      ? entryTitle
                      : _stripExtension(filename)));
      addScene(
        att,
        label: label.isEmpty ? '全景机位 ${scenes.length + 1}' : label,
        groupTitle: entryTitle,
        subtitle: areaNote.isNotEmpty ? areaNote : filename,
      );
    }
  }

  for (final att in matchedById.values) {
    final id = att['id'].toString().trim();
    if (seen.contains(id)) continue;
    final filename = att['filename']?.toString() ?? '';
    final fallbackLabel = _stripExtension(filename);
    addScene(
      att,
      label: fallbackLabel.isNotEmpty
          ? fallbackLabel
          : '全景机位 ${scenes.length + 1}',
      groupTitle: '',
      subtitle: filename,
    );
  }

  return scenes;
}

/// 校验 URL 是否为安全的 http/https 绝对地址，防范 javascript:/file:/data: 协议注入。
bool isSafePanoramaHttpUri(Uri? uri) {
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  return (scheme == 'http' || scheme == 'https') && uri.host.isNotEmpty;
}

/// 从合法的 http/https 地址提取 `scheme://host[:port]` 同源标识（统一剥离 80/443 默认端口）。
String? panoramaOriginOf(Uri? uri) {
  if (!isSafePanoramaHttpUri(uri)) return null;
  final scheme = uri!.scheme.toLowerCase();
  final host = uri.host.toLowerCase();
  if (uri.hasPort) {
    final isDefault =
        (scheme == 'http' && uri.port == 80) ||
        (scheme == 'https' && uri.port == 443);
    return isDefault ? '$scheme://$host' : '$scheme://$host:${uri.port}';
  }
  return '$scheme://$host';
}

/// 构建重点单位 360° 全景查看器 URL（仅用于 App 内嵌同源 WebView，严禁外泄至系统浏览器）。
///
/// 仅接受合法 `http`/`https` 服务端基址；非法或含协议注入时返回 `null`。
Uri? buildKeySitePanoramaUri({
  required String serverBaseUrl,
  required String siteId,
  required int version,
  String? attachmentId,
  String? incidentId,
  String? sessionToken,
}) {
  final trimmedBase = serverBaseUrl.trim();
  if (trimmedBase.isEmpty || siteId.trim().isEmpty || version <= 0) {
    return null;
  }
  final base = Uri.tryParse(trimmedBase);
  if (!isSafePanoramaHttpUri(base)) return null;

  final query = <String, String>{
    'mode': 'app',
    'siteId': siteId.trim(),
    'version': '$version',
    if (attachmentId != null && attachmentId.trim().isNotEmpty)
      'attachmentId': attachmentId.trim(),
    if (incidentId != null && incidentId.trim().isNotEmpty)
      'incidentId': incidentId.trim(),
  };

  final token = sessionToken?.trim() ?? '';
  final fragment = token.isNotEmpty
      ? 'token=${Uri.encodeQueryComponent(token)}'
      : null;

  return Uri(
    scheme: base!.scheme.toLowerCase(),
    host: base.host,
    port: base.hasPort ? base.port : null,
    path: '/admin/pano.html',
    queryParameters: query,
    fragment: fragment,
  );
}
