import '../models/models.dart';
import 'tactical_brief_engine.dart';

/// 官方《警情通报》信息报送模板引擎（纯端侧、无副作用、可单测）。
///
/// 遵循国内消防救援机构与政府官方公众号标准四段式《警情通报》规范：
/// 1. 时间地点与接警调派
/// 2. 处置进展与现场初步核查（按火灾 / 抢险救援与社会救助分支渲染）
/// 3. 人员伤亡核实与原因调查
/// 4. 发布单位落款与日期
///
/// 严禁编造任何系统未采集的事实数字（如过火面积、伤亡人数、扑灭时间等）；
/// 对外公开必需但尚未采集的要素统一以中文括号 `（请...）` 占位提示用户核实填写。
class InfoSubmissionEngine {
  InfoSubmissionEngine._();

  /// 合理纪元时间范围：2000-01-01T00:00:00Z ~ 2100-01-01T00:00:00Z
  static const int _minEpochSec = 946684800;
  static const int _maxEpochSec = 4102444800;
  static const int _minEpochMs = 946684800000;
  static const int _maxEpochMs = 4102444800000;

  /// 匹配所有 `（请...）` 中文括号待修改提示。
  static final RegExp placeholderPattern = RegExp(r'（请[^）]*）');

  static final RegExp _extinguishedNotePattern = RegExp(
    r'(明火已被扑灭|明火已扑灭|火势已扑灭|已扑灭|扑灭明火|火已灭)',
  );

  static final RegExp _controlledNotePattern = RegExp(
    r'(火势已得到控制|火势已被控制|火势已控制|控制火势|火势受控|明火已控制)',
  );

  static final RegExp _rescueCompletedNotePattern = RegExp(
    r'(处置完毕|救援完毕|救援结束|处置结束|现场已处置完毕|已全部脱困|已安全救出)',
  );

  static final RegExp _terminalStatusPattern = RegExp(
    r'(已扑灭|归队|已归队|结案|已结案|处置完毕|已结束|完成)',
  );

  static final RegExp _firePartPattern = RegExp(
    r'(?:起火部位|着火部位)[为是：:\s]*([^，。；;\n]+)',
  );

  static final RegExp _burnedAreaPattern = RegExp(
    r'过火面积[约约为为：:\s]*([0-9]+(?:\.[0-9]+)?\s*(?:平方米|平米|㎡|m²))',
    caseSensitive: false,
  );

  static final RegExp _burningMaterialPattern = RegExp(
    r'(?:(?:主要)?燃烧物(?:质)?|着火物(?:质)?)[为是：:\s]*([^，。；;\n]+)',
  );

  static final RegExp _dispatchCountPattern = RegExp(
    r'(\d+\s*车\s*\d+\s*人)',
  );

  static final RegExp _trailingPunctPattern = RegExp(r'[\s。，、；;,.！!：:]+$');

  /// 提取文本中所有仍残留的 `（请...）` 待核实占位提示。
  static List<String> findPlaceholders(String text) {
    return placeholderPattern
        .allMatches(text)
        .map((RegExpMatch m) => m.group(0)!)
        .toList(growable: false);
  }

  /// 统计文本中仍残留的 `（请...）` 待核实占位提示数量。
  static int countPlaceholders(String text) =>
      placeholderPattern.allMatches(text).length;

  /// 生成标准官方《警情通报》纯文本草稿，并经过脱敏兜底。
  static String formatOfficialBulletin({
    required Incident? incident,
    required List<IncidentForce> forces,
    required List<Entry> entries,
    required List<Note> notes,
    String unitName = '',
    DateTime? generatedAt,
  }) {
    final now = (generatedAt ?? DateTime.now()).toLocal();
    final orderedNotes = _sortedNotesNewestFirst(notes);
    final resolvedUnit = _resolveUnitName(unitName, incident);
    final receivedDt = _extractReceivedAt(incident);

    final receivedTimeStr = receivedDt != null
        ? formatBulletinDateTime(receivedDt)
        : '（请填写接警时间，如${now.year}年${now.month}月${now.day}日XX时XX分）';

    final receivingUnitStr = resolvedUnit.isNotEmpty
        ? _formatReceivingUnit(resolvedUnit)
        : '（请填写接警单位，如XX县消防救援大队指挥中心）';

    final locationStr = _extractLocationAndPlace(incident);
    final disasterInfo = _classifyDisaster(incident);
    final forceStr = _extractForceSummary(incident, forces);

    final String secondParagraph;
    final String thirdParagraph;

    if (disasterInfo.isFire) {
      final progressSentence = _buildFireProgressSentence(
        incident: incident,
        orderedNotes: orderedNotes,
        receivedAt: receivedDt,
      );
      final firePartStr = _extractFirePart(incident, orderedNotes);
      final burnedAreaStr = _extractBurnedArea(incident, orderedNotes);
      final burningMaterialStr = _extractBurningMaterial(
        incident,
        orderedNotes,
      );
      secondParagraph =
          '$progressSentence'
          '经初步核查，起火部位为$firePartStr，'
          '过火面积约$burnedAreaStr，'
          '主要燃烧物质为$burningMaterialStr。';

      final casualtySentence = _buildCasualtySentence(
        incident,
        orderedNotes,
        isFire: true,
      );
      thirdParagraph = '$casualtySentence。目前，起火原因及财产损失正在进一步调查核实中。';
    } else {
      final progressSentence = _buildRescueProgressSentence(
        incident: incident,
        orderedNotes: orderedNotes,
        receivedAt: receivedDt,
      );
      final rescueDetailSentence = _buildRescueDetailSentence(
        incident,
        orderedNotes,
      );
      secondParagraph = '$progressSentence$rescueDetailSentence';

      final casualtySentence = _buildCasualtySentence(
        incident,
        orderedNotes,
        isFire: false,
      );
      thirdParagraph = '$casualtySentence。目前，事件原因及后续情况正在进一步调查核实中。';
    }

    final signatureUnit = resolvedUnit.isNotEmpty
        ? resolvedUnit
        : '（请填写发布单位全称，如XX市XX区消防救援大队）';
    final dateStr = formatBulletinDate(now);

    final buffer = StringBuffer()
      ..writeln('警情通报')
      ..writeln()
      ..writeln(
        '$receivedTimeStr，$receivingUnitStr接到报警：'
        '位于$locationStr发生${disasterInfo.label}。'
        '接警后，立即调派$forceStr赶赴现场处置。',
      )
      ..writeln()
      ..writeln(secondParagraph)
      ..writeln()
      ..writeln(thirdParagraph)
      ..writeln()
      ..writeln(signatureUnit)
      ..write(dateStr);

    return TacticalBriefEngine.sanitizeBriefText(buffer.toString().trim());
  }

  /// 公文口径日期时间：`YYYY年M月D日H时mm分`
  static String formatBulletinDateTime(DateTime dt) {
    final local = dt.toLocal();
    final min = local.minute.toString().padLeft(2, '0');
    return '${local.year}年${local.month}月${local.day}日${local.hour}时$min分';
  }

  /// 公文口径日期：`YYYY年M月D日`
  static String formatBulletinDate(DateTime dt) {
    final local = dt.toLocal();
    return '${local.year}年${local.month}月${local.day}日';
  }

  /// 按 `createdAt` 降序稳定排序（最新在前），兼容任意输入顺序。
  static List<Note> _sortedNotesNewestFirst(List<Note> notes) {
    if (notes.length <= 1) return notes;
    final indexed = <(int index, Note note)>[
      for (var i = 0; i < notes.length; i++) (i, notes[i]),
    ];
    indexed.sort((a, b) {
      final cmp = b.$2.createdAt.compareTo(a.$2.createdAt);
      return cmp != 0 ? cmp : a.$1.compareTo(b.$1);
    });
    return indexed.map((e) => e.$2).toList(growable: false);
  }

  static String _stripTrailingPunctuation(String text) =>
      text.trim().replaceAll(_trailingPunctPattern, '').trim();

  static String _stripLeadingPrefixes(String text, List<String> prefixes) {
    var result = text.trim();
    var changed = true;
    while (changed) {
      changed = false;
      for (final prefix in prefixes) {
        if (result.startsWith(prefix)) {
          result = result.substring(prefix.length).trim();
          changed = true;
        }
      }
    }
    return result;
  }

  static bool _isReasonableEpochMs(int ms) =>
      ms >= _minEpochMs && ms <= _maxEpochMs;

  /// 公文口径时刻：`H时mm分`（跨日时带 `M月D日`）
  static String _formatClockTime(DateTime dt, {DateTime? reference}) {
    final local = dt.toLocal();
    final min = local.minute.toString().padLeft(2, '0');
    final ref = reference?.toLocal();
    if (ref != null &&
        (local.year != ref.year ||
            local.month != ref.month ||
            local.day != ref.day)) {
      return '${local.month}月${local.day}日${local.hour}时$min分';
    }
    return '${local.hour}时$min分';
  }

  static String _resolveUnitName(String unitName, Incident? incident) {
    final direct = _stripTrailingPunctuation(unitName);
    if (direct.isNotEmpty) return direct;
    if (incident == null) return '';
    for (final key in const <String>['unit_name', 'receiving_unit']) {
      final val = _stripTrailingPunctuation(incident.info[key]?.toString() ?? '');
      if (val.isNotEmpty && val != 'null') return val;
    }
    return '';
  }

  static String _formatReceivingUnit(String unit) {
    if (unit.endsWith('指挥中心')) return unit;
    return '$unit指挥中心';
  }

  static DateTime? _extractReceivedAt(Incident? incident) {
    if (incident == null) return null;
    final raw = incident.info['received_at'];
    if (raw != null) {
      final parsed = _tryParseFlexibleDateTime(raw);
      if (parsed != null) return parsed;
    }
    if (_isReasonableEpochMs(incident.createdAt)) {
      return DateTime.fromMillisecondsSinceEpoch(incident.createdAt).toLocal();
    }
    return null;
  }

  static DateTime? _tryParseFlexibleDateTime(Object raw) {
    try {
      if (raw is int) {
        return _parseEpochOrCompactInt(raw.toString());
      }
      final text = raw.toString().trim();
      if (text.isEmpty || text == 'null') return null;

      if (RegExp(r'^\d+$').hasMatch(text)) {
        return _parseEpochOrCompactInt(text);
      }

      final normalized = text.replaceAll('/', '-');
      final iso = DateTime.tryParse(normalized);
      if (iso != null && iso.year >= 2000 && iso.year <= 2100) {
        return iso.toLocal();
      }

      final cnMatch = RegExp(
        r'(\d{4})年(\d{1,2})月(\d{1,2})日\s*(\d{1,2})[时:：](\d{1,2})分?',
      ).firstMatch(text);
      if (cnMatch != null) {
        return _buildValidatedDateTime(
          year: int.parse(cnMatch.group(1)!),
          month: int.parse(cnMatch.group(2)!),
          day: int.parse(cnMatch.group(3)!),
          hour: int.parse(cnMatch.group(4)!),
          minute: int.parse(cnMatch.group(5)!),
        );
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  static DateTime? _parseEpochOrCompactInt(String digits) {
    if (digits.length == 14) {
      return _buildValidatedDateTime(
        year: int.parse(digits.substring(0, 4)),
        month: int.parse(digits.substring(4, 6)),
        day: int.parse(digits.substring(6, 8)),
        hour: int.parse(digits.substring(8, 10)),
        minute: int.parse(digits.substring(10, 12)),
        second: int.parse(digits.substring(12, 14)),
      );
    }
    final value = int.tryParse(digits);
    if (value == null) return null;
    if (digits.length == 13 && value >= _minEpochMs && value <= _maxEpochMs) {
      return DateTime.fromMillisecondsSinceEpoch(value).toLocal();
    }
    if (digits.length == 10 && value >= _minEpochSec && value <= _maxEpochSec) {
      return DateTime.fromMillisecondsSinceEpoch(value * 1000).toLocal();
    }
    return null;
  }

  static DateTime? _buildValidatedDateTime({
    required int year,
    required int month,
    required int day,
    required int hour,
    required int minute,
    int second = 0,
  }) {
    if (year < 2000 ||
        year > 2100 ||
        month < 1 ||
        month > 12 ||
        day < 1 ||
        day > 31 ||
        hour < 0 ||
        hour > 23 ||
        minute < 0 ||
        minute > 59 ||
        second < 0 ||
        second > 59) {
      return null;
    }
    final dt = DateTime(year, month, day, hour, minute, second);
    if (dt.year != year || dt.month != month || dt.day != day) {
      return null;
    }
    return dt;
  }

  static String _extractLocationAndPlace(Incident? incident) {
    if (incident == null) {
      return '（请填写事发详细地点及场所名称）';
    }
    var loc = _stripTrailingPunctuation(
      _stripLeadingPrefixes(incident.effectiveLocation, const <String>['位于']),
    );
    if (loc.isEmpty) {
      loc = _stripTrailingPunctuation(
        _stripLeadingPrefixes(
          incident.keySiteLink?.address ?? '',
          const <String>['位于'],
        ),
      );
    }
    final siteName = _stripTrailingPunctuation(incident.keySiteLink?.name ?? '');

    if (loc.isNotEmpty && siteName.isNotEmpty) {
      if (loc.contains(siteName)) return loc;
      return '$loc$siteName';
    }
    if (loc.isNotEmpty) return loc;
    if (siteName.isNotEmpty) return siteName;

    return '（请填写事发详细地点及场所名称）';
  }

  static ({bool isFire, String label}) _classifyDisaster(Incident? incident) {
    if (incident == null) return (isFire: true, label: '火灾');
    final info = incident.info;
    final combined = <String>[
      info['specific_type']?.toString() ?? '',
      info['original_category']?.toString() ?? '',
      info['disaster_category']?.toString() ?? '',
      info['situation']?.toString() ?? '',
      incident.title ?? '',
    ].join(' ');

    if (combined.contains('火') ||
        combined.contains('燃烧') ||
        combined.contains('冒烟')) {
      return (isFire: true, label: '火灾');
    }
    if (combined.contains('抢险') || combined.contains('事故')) {
      return (isFire: false, label: '抢险救援警情');
    }
    if (combined.contains('救助')) {
      return (isFire: false, label: '社会救助警情');
    }
    return (isFire: true, label: '火灾');
  }

  static String _extractForceSummary(
    Incident? incident,
    List<IncidentForce> forces,
  ) {
    if (forces.isNotEmpty) {
      var totalVehicles = 0;
      var totalPersonnel = 0;
      var allVehiclesKnown = true;
      var allPersonnelKnown = true;

      for (final f in forces) {
        if (f.vehicleCountKnown) {
          totalVehicles += f.vehicleCount;
        } else {
          allVehiclesKnown = false;
        }
        if (f.personnelCountKnown) {
          totalPersonnel += f.personnelCount;
        } else {
          allPersonnelKnown = false;
        }
      }

      if (allVehiclesKnown &&
          allPersonnelKnown &&
          totalVehicles > 0 &&
          totalPersonnel > 0) {
        return '$totalVehicles车$totalPersonnel人';
      }
      if (allVehiclesKnown && totalVehicles > 0) {
        return '$totalVehicles辆消防车及辖区消防救援力量';
      }
      if (allPersonnelKnown && totalPersonnel > 0) {
        return '$totalPersonnel名消防救援人员';
      }
    }

    if (incident != null &&
        incident.vehicleCount > 0 &&
        incident.personnelCount > 0 &&
        incident.unknownVehicleStationCount == 0 &&
        incident.unknownPersonnelStationCount == 0) {
      return '${incident.vehicleCount}车${incident.personnelCount}人';
    }

    final dispatchSummary =
        (incident?.info['dispatch_summary']?.toString() ?? '').trim();
    if (dispatchSummary.isNotEmpty) {
      final match = _dispatchCountPattern.firstMatch(dispatchSummary);
      if (match != null) {
        return match.group(1)!.replaceAll(RegExp(r'\s+'), '');
      }
    }

    return '辖区消防救援力量';
  }

  static String _buildFireProgressSentence({
    required Incident? incident,
    required List<Note> orderedNotes,
    required DateTime? receivedAt,
  }) {
    for (final note in orderedNotes) {
      final text = note.text.trim();
      if (text.isEmpty) continue;
      if (_extinguishedNotePattern.hasMatch(text)) {
        if (_isReasonableEpochMs(note.createdAt)) {
          final extTime = _formatClockTime(
            DateTime.fromMillisecondsSinceEpoch(note.createdAt),
            reference: receivedAt,
          );
          return '经消防救援力量全力扑救，$extTime明火已被扑灭。';
        }
        return '经消防救援力量全力扑救，（请填写明火扑灭时间，如XX时XX分）明火已被扑灭。';
      }
    }

    final officialStatus =
        (incident?.info['incident_status']?.toString() ?? '').trim();
    final isTerminal = incident != null &&
        (!incident.isActive ||
            incident.archivedAt != null ||
            _terminalStatusPattern.hasMatch(officialStatus));

    if (isTerminal) {
      return '经消防救援力量全力扑救，（请填写明火扑灭时间，如XX时XX分）明火已被扑灭。';
    }

    for (final note in orderedNotes) {
      final text = note.text.trim();
      if (text.isEmpty) continue;
      if (_controlledNotePattern.hasMatch(text)) {
        if (_isReasonableEpochMs(note.createdAt)) {
          final ctrlTime = _formatClockTime(
            DateTime.fromMillisecondsSinceEpoch(note.createdAt),
            reference: receivedAt,
          );
          return '经消防救援力量全力扑救，$ctrlTime火势已得到控制，目前正在清理残火。';
        }
        return '经消防救援力量全力扑救，火势已得到控制，目前正在清理残火。';
      }
    }

    return '目前，消防救援力量正在全力扑救中。';
  }

  static String _buildRescueProgressSentence({
    required Incident? incident,
    required List<Note> orderedNotes,
    required DateTime? receivedAt,
  }) {
    for (final note in orderedNotes) {
      final text = note.text.trim();
      if (text.isEmpty) continue;
      if (_rescueCompletedNotePattern.hasMatch(text)) {
        if (_isReasonableEpochMs(note.createdAt)) {
          final doneTime = _formatClockTime(
            DateTime.fromMillisecondsSinceEpoch(note.createdAt),
            reference: receivedAt,
          );
          return '经消防救援力量全力处置，$doneTime现场已处置完毕。';
        }
        return '经消防救援力量全力处置，（请填写处置完毕时间，如XX时XX分）现场已处置完毕。';
      }
    }

    final officialStatus =
        (incident?.info['incident_status']?.toString() ?? '').trim();
    final isTerminal = incident != null &&
        (!incident.isActive ||
            incident.archivedAt != null ||
            _terminalStatusPattern.hasMatch(officialStatus));

    if (isTerminal) {
      return '经消防救援力量全力处置，（请填写处置完毕时间，如XX时XX分）现场已处置完毕。';
    }

    return '目前，消防救援力量正在紧张处置中。';
  }

  static String _buildRescueDetailSentence(
    Incident? incident,
    List<Note> orderedNotes,
  ) {
    final intel = TacticalBriefEngine.extractIntelligence(
      orderedNotes.reversed.toList(growable: false),
    );
    final rescueNotes = <String>[
      ...intel.technicalRescue,
      ...intel.perimeterAndSupport,
    ]
        .map(_stripTrailingPunctuation)
        .where((String s) => s.isNotEmpty)
        .toList(growable: false);

    if (rescueNotes.isNotEmpty) {
      return '经初步核查，现场处置进展为${rescueNotes.join('，')}（请核实补充现场救援处置进展）。';
    }

    final situation = _stripTrailingPunctuation(
      incident?.info['situation']?.toString() ?? '',
    );
    if (situation.isNotEmpty &&
        situation != '抢险救援' &&
        situation != '社会救助') {
      return '经初步核查，现场情况为$situation（请核实补充现场救援处置进展）。';
    }

    return '经初步核查，现场救援处置情况为（请填写现场救援处置及受困人员脱困情况）。';
  }

  static String _extractFirePart(Incident? incident, List<Note> orderedNotes) {
    final fromInfo = _firstNonEmptyInfo(incident, const <String>[
      'fire_part',
      'ignition_part',
      'fire_location',
    ]);
    if (fromInfo != null) {
      return _stripTrailingPunctuation(
        _stripLeadingPrefixes(fromInfo, const <String>['起火部位为', '为', '是']),
      );
    }

    final fromText = _matchFromNotesAndSituation(
      incident,
      orderedNotes,
      _firePartPattern,
    );
    if (fromText != null) {
      return _stripTrailingPunctuation(
        _stripLeadingPrefixes(fromText, const <String>['为', '是']),
      );
    }

    return '（请填写起火部位/建筑楼层）';
  }

  static String _extractBurnedArea(Incident? incident, List<Note> orderedNotes) {
    final fromInfo = _firstNonEmptyInfo(incident, const <String>[
      'burned_area',
      'fire_area',
    ]);
    if (fromInfo != null) {
      return _stripTrailingPunctuation(
        _stripLeadingPrefixes(fromInfo, const <String>['约为', '大约', '约']),
      );
    }

    final fromText = _matchFromNotesAndSituation(
      incident,
      orderedNotes,
      _burnedAreaPattern,
    );
    if (fromText != null) {
      return _stripTrailingPunctuation(
        _stripLeadingPrefixes(fromText, const <String>['约为', '大约', '约']),
      );
    }

    return '（请填写过火面积，如XX平方米）';
  }

  static String _extractBurningMaterial(
    Incident? incident,
    List<Note> orderedNotes,
  ) {
    final fromInfo = _firstNonEmptyInfo(
      incident,
      const <String>['burning_material', 'combustibles'],
      ignoreValues: const <String>{'无', '暂无', '未知'},
    );
    if (fromInfo != null) {
      return _stripTrailingPunctuation(
        _stripLeadingPrefixes(fromInfo, const <String>['主要燃烧物质为', '为', '是']),
      );
    }

    final fromText = _matchFromNotesAndSituation(
      incident,
      orderedNotes,
      _burningMaterialPattern,
    );
    if (fromText != null) {
      return _stripTrailingPunctuation(
        _stripLeadingPrefixes(fromText, const <String>['为', '是']),
      );
    }

    return '（请填写主要燃烧物质）';
  }

  static String _buildCasualtySentence(
    Incident? incident,
    List<Note> orderedNotes, {
    required bool isFire,
  }) {
    final records = <String>[];
    final info = incident?.info ?? const <String, dynamic>{};

    for (final key in const <String>['trapped', 'injured', 'casualties']) {
      final val = _stripTrailingPunctuation(info[key]?.toString() ?? '');
      if (val.isEmpty ||
          val == 'null' ||
          val == '未知' ||
          val == '待核实' ||
          val == '无') {
        continue;
      }
      if (!records.contains(val)) {
        records.add(val);
      }
    }

    // TacticalBriefEngine.extractIntelligence 内部会 reversed，故传入升序以确保最新优先
    final intel = TacticalBriefEngine.extractIntelligence(
      orderedNotes.reversed.toList(growable: false),
    );
    for (final rawItem in intel.lifeSafety) {
      final item = _stripTrailingPunctuation(rawItem);
      if (item.isNotEmpty && !records.contains(item)) {
        records.add(item);
      }
    }

    if (records.isNotEmpty) {
      return '据现场初步记录：${records.join('，')}（请最终核实确认人员伤亡及疏散人数）';
    }

    if (!isFire) {
      return '（请核实人员伤亡及受困人员脱困情况，如：现场无人员伤亡 / 被困人员已安全救出并移交医疗部门）';
    }
    return '（请核实人员伤亡情况，如：火灾未造成人员伤亡 / 现场安全疏散群众X人，无人员伤亡）';
  }

  static String? _firstNonEmptyInfo(
    Incident? incident,
    List<String> keys, {
    Set<String> ignoreValues = const <String>{},
  }) {
    if (incident == null) return null;
    for (final key in keys) {
      final val = _stripTrailingPunctuation(
        incident.info[key]?.toString() ?? '',
      );
      if (val.isNotEmpty && val != 'null' && !ignoreValues.contains(val)) {
        return val;
      }
    }
    return null;
  }

  static String? _matchFromNotesAndSituation(
    Incident? incident,
    List<Note> orderedNotes,
    RegExp pattern,
  ) {
    for (final note in orderedNotes) {
      final text = note.text.trim();
      if (text.isEmpty) continue;
      final match = pattern.firstMatch(text);
      final value = _stripTrailingPunctuation(match?.group(1) ?? '');
      if (value.isNotEmpty) return value;
    }
    final situation = (incident?.info['situation']?.toString() ?? '').trim();
    if (situation.isNotEmpty) {
      final match = pattern.firstMatch(situation);
      final value = _stripTrailingPunctuation(match?.group(1) ?? '');
      if (value.isNotEmpty) return value;
    }
    return null;
  }
}
