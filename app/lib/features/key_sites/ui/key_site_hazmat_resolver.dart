import '../../../models/hazmat.dart';
import '../data/models/key_sites.dart';
import 'key_site_tactical_helpers.dart';

/// 重点单位中解析出的可跳转危化品项（融合显式 ID 关联与存量纯文本智能匹配）。
class ResolvedKeySiteHazmat {
  const ResolvedKeySiteHazmat({
    required this.id,
    required this.name,
    this.unNumber = '',
    this.hazardClass = '',
    this.item,
    this.isExplicit = false,
  });

  final String id;
  final String name;
  final String unNumber;
  final String hazardClass;
  final HazmatItem? item;
  final bool isExplicit;

  bool get isAvailable => item != null;

  String get dedupKey => id.isNotEmpty ? 'id:$id' : 'name:${name.toLowerCase()}';
}

class _HazmatTerm {
  const _HazmatTerm({required this.termLower, required this.item});

  final String termLower;
  final HazmatItem item;
}

/// 基于已加载危化品库（180+ 离线种子 + 服务端同步）的双轨匹配索引器。
class KeySiteHazmatCatalog {
  KeySiteHazmatCatalog(List<HazmatItem> items) {
    final multiMap = <String, HazmatItem>{};
    for (final item in items) {
      if (!item.active || item.id.isEmpty) continue;
      _byId[item.id] = item;
      final un = item.unNumber.trim().toLowerCase();
      if (un.isNotEmpty && !_byUn.containsKey(un)) {
        _byUn[un] = item;
      }
      final candidates = <String>[item.nameCn, ...item.aliases];
      for (final raw in candidates) {
        final term = raw.trim().toLowerCase();
        if (term.isEmpty) continue;
        if (term.length == 1) {
          _singleCharTerms.putIfAbsent(term, () => item);
        } else {
          multiMap.putIfAbsent(term, () => item);
        }
      }
    }
    _multiCharTerms = multiMap.entries
        .map((e) => _HazmatTerm(termLower: e.key, item: e.value))
        .toList()
      ..sort((a, b) => b.termLower.length.compareTo(a.termLower.length));
  }

  static const Set<String> _autoMatchCardKinds = <String>{
    'productionUnit',
    'keyHazardArea',
    'tacticalBrief',
  };

  static final RegExp _unCodeRe = RegExp(
    r'\bUN[\s-]?(\d{4})\b',
    caseSensitive: false,
  );
  static final RegExp _tokenSplitRe = RegExp(
    r'[\s,，、;；/|·+()（）\[\]【】《》:：\-]+',
  );

  final Map<String, HazmatItem> _byId = <String, HazmatItem>{};
  final Map<String, HazmatItem> _byUn = <String, HazmatItem>{};
  final Map<String, HazmatItem> _singleCharTerms = <String, HazmatItem>{};
  late final List<_HazmatTerm> _multiCharTerms;

  bool get isEmpty => _byId.isEmpty;

  /// 解析单条重点单位记录的关联危化品：
  /// 1. 优先保留后台显式关联的 `entry.linkedHazmats`（按 `id` 精确解析，缺失时保留下线占位）；
  /// 2. 兼容存量纯文本记录，按 UN 编号与品名/别名（长词优先、单字仅独立词匹配）自动识别兜底。
  List<ResolvedKeySiteHazmat> resolveForEntry(
    KeySiteEntry entry, {
    required String module,
  }) {
    final result = <ResolvedKeySiteHazmat>[];
    final seenIds = <String>{};

    // 轨道 1：显式关联优先
    for (final ref in entry.linkedHazmats) {
      if (ref.id.isEmpty || !seenIds.add(ref.id)) continue;
      final matched = _byId[ref.id];
      result.add(
        ResolvedKeySiteHazmat(
          id: ref.id,
          name: matched?.nameCn.isNotEmpty == true ? matched!.nameCn : ref.name,
          unNumber: matched?.unNumber.isNotEmpty == true
              ? matched!.unNumber
              : ref.unNumber,
          hazardClass: matched?.dangerCategory.isNotEmpty == true
              ? matched!.dangerCategory
              : ref.hazardClass,
          item: matched,
          isExplicit: true,
        ),
      );
    }

    // 轨道 2：存量纯文本智能识别兜底
    final shouldAutoMatch =
        module == 'hazards' || _autoMatchCardKinds.contains(entry.kind);
    if (!shouldAutoMatch || _byId.isEmpty) {
      return result;
    }

    final texts = <String>[
      entry.title,
      entry.fields['composition'] ?? '',
      entry.fields['chemicals'] ?? '',
      entry.fields['specialRiskType'] ?? '',
      entry.fields['fatalHazards'] ?? '',
      entry.fields['risk'] ?? '',
      if (module == 'hazards') entry.body,
    ];

    void addAuto(HazmatItem item) {
      if (!seenIds.add(item.id)) return;
      result.add(
        ResolvedKeySiteHazmat(
          id: item.id,
          name: item.nameCn,
          unNumber: item.unNumber,
          hazardClass: item.dangerCategory,
          item: item,
          isExplicit: false,
        ),
      );
    }

    for (final rawText in texts) {
      final clean = rawText.trim();
      if (clean.isEmpty) continue;
      final lower = clean.toLowerCase();

      // 2a. UN 编号精确匹配（如 UN1005 / UN 1428）
      for (final match in _unCodeRe.allMatches(clean)) {
        final digits = match.group(1);
        if (digits == null) continue;
        final item = _byUn[digits];
        if (item != null) addAuto(item);
      }

      // 2b. 长词优先匹配（避免短子串误匹配）
      final claimed = <(int, int)>[];
      for (final entryTerm in _multiCharTerms) {
        final term = entryTerm.termLower;
        var start = 0;
        while (start < lower.length) {
          final idx = lower.indexOf(term, start);
          if (idx == -1) break;
          final end = idx + term.length;
          final overlaps = claimed.any(
            (range) => idx < range.$2 && end > range.$1,
          );
          if (!overlaps) {
            claimed.add((idx, end));
            addAuto(entryTerm.item);
            break;
          }
          start = idx + 1;
        }
      }

      // 2c. 单字品名/别名仅在独立分词精确相等时匹配
      if (_singleCharTerms.isNotEmpty) {
        for (final token in lower.split(_tokenSplitRe)) {
          if (token.length != 1) continue;
          final item = _singleCharTerms[token];
          if (item != null) addAuto(item);
        }
      }
    }

    return result;
  }

  /// 汇总整家重点单位涉及的全部危化品（优先扫描 hazards，再扫描 cards，自动去重）。
  List<ResolvedKeySiteHazmat> resolveForSite(KeySiteVersion site) {
    final result = <ResolvedKeySiteHazmat>[];
    final seen = <String>{};

    for (final module in const <String>['hazards', 'cards']) {
      final entries = (site.content[module] ?? const <KeySiteEntry>[])
          .where(isKeySiteEntryMeaningful);
      for (final entry in entries) {
        for (final resolved in resolveForEntry(entry, module: module)) {
          if (seen.add(resolved.dedupKey)) {
            result.add(resolved);
          }
        }
      }
    }
    return result;
  }
}
