import '../models/models.dart';
import 'tactical_brief_engine.dart';

/// 官方《警情通报》信息报送模板引擎（纯端侧、无副作用、可单测）。
///
/// 遵循国内消防救援机构与政府官方公众号标准四段式《警情通报》规范：
/// 1. 时间地点与接警调派
/// 2. 处置进展与过火/燃烧物初步核查
/// 3. 人员伤亡核实与原因调查
/// 4. 发布单位落款与日期
///
/// 严禁编造任何系统未采集的事实数字（如过火面积、伤亡人数、扑灭时间等）；
/// 对外公开必需但尚未采集的要素统一以中文括号 `（请...）` 占位提示用户核实填写。
class InfoSubmissionEngine {
  InfoSubmissionEngine._();

  /// 匹配所有 `（请...）` 中文括号待修改提示。
  static final RegExp placeholderPattern = RegExp(r'（请[^）]*）');

  static final RegExp _extinguishedNotePattern = RegExp(
    r'(明火已被扑灭|明火已扑灭|火势已扑灭|已扑灭|扑灭明火|火已灭)',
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
    final resolvedUnit = _resolveUnitName(unitName, incident);
    final receivedDt = _extractReceivedAt(incident);

    final receivedTimeStr = receivedDt != null
        ? formatBulletinDateTime(receivedDt)
        : '（请填写接警时间，如${now.year}年${now.month}月${now.day}日XX时XX分）';

    final receivingUnitStr = resolvedUnit.isNotEmpty
        ? _formatReceivingUnit(resolvedUnit)
        : '（请填写接警单位，如XX县消防救援大队指挥中心）';

    final locationStr = _extractLocationAndPlace(incident);
    final disasterTypeStr = _extractDisasterType(incident);
    final forceStr = _extractForceSummary(incident, forces);

    final progressSentence = _buildProgressSentence(
      incident: incident,
      notes: notes,
      receivedAt: receivedDt,
    );

    final firePartStr = _extractFirePart(incident, notes);
    final burnedAreaStr = _extractBurnedArea(incident, notes);
    final burningMaterialStr = _extractBurningMaterial(incident, notes);

    final casualtySentence = _buildCasualtySentence(incident, notes);

    final signatureUnit = resolvedUnit.isNotEmpty
        ? resolvedUnit
        : '（请填写发布单位全称，如XX市XX区消防救援大队）';
    final dateStr = formatBulletinDate(now);

    final buffer = StringBuffer()
      ..writeln('警情通报')
      ..writeln()
      ..writeln(
        '$receivedTimeStr，$receivingUnitStr接到报警：'
        '位于$locationStr发生$disasterTypeStr。'
        '接警后，立即调派$forceStr赶赴现场处置。',
      )
      ..writeln()
      ..writeln(
        '$progressSentence'
        '经初步核查，起火部位为$firePartStr，'
        '过火面积约$burnedAreaStr，'
        '主要燃烧物质为$burningMaterialStr。',
      )
      ..writeln()
      ..writeln(
        '$casualtySentence。目前，起火原因及财产损失正在进一步调查核实中。',
      )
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
    final direct = unitName.trim();
    if (direct.isNotEmpty) return direct;
    if (incident == null) return '';
    for (final key in const <String>['unit_name', 'receiving_unit']) {
      final val = (incident.info[key]?.toString() ?? '').trim();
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
    if (incident.createdAt > 0) {
      return DateTime.fromMillisecondsSinceEpoch(incident.createdAt).toLocal();
    }
    return null;
  }

  static DateTime? _tryParseFlexibleDateTime(Object raw) {
    if (raw is int && raw > 0) {
      final ms = raw < 100000000000 ? raw * 1000 : raw;
      return DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    }
    final text = raw.toString().trim();
    if (text.isEmpty || text == 'null') return null;

    final epoch = int.tryParse(text);
    if (epoch != null && epoch > 0) {
      final ms = epoch < 100000000000 ? epoch * 1000 : epoch;
      return DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    }

    final iso = DateTime.tryParse(text.replaceAll('/', '-'));
    if (iso != null) return iso.toLocal();

    final cnMatch = RegExp(
      r'(\d{4})年(\d{1,2})月(\d{1,2})日\s*(\d{1,2})[时:：](\d{1,2})分?',
    ).firstMatch(text);
    if (cnMatch != null) {
      return DateTime(
        int.parse(cnMatch.group(1)!),
        int.parse(cnMatch.group(2)!),
        int.parse(cnMatch.group(3)!),
        int.parse(cnMatch.group(4)!),
        int.parse(cnMatch.group(5)!),
      );
    }
    return null;
  }

  static String _extractLocationAndPlace(Incident? incident) {
    if (incident == null) {
      return '（请填写事发详细地点及场所名称）';
    }
    var loc = incident.effectiveLocation;
    if (loc.isEmpty) {
      loc = (incident.keySiteLink?.address ?? '').trim();
    }
    final siteName = (incident.keySiteLink?.name ?? '').trim();

    if (loc.isNotEmpty && siteName.isNotEmpty) {
      if (loc.contains(siteName)) return loc;
      return '$loc$siteName';
    }
    if (loc.isNotEmpty) return loc;
    if (siteName.isNotEmpty) return siteName;

    return '（请填写事发详细地点及场所名称）';
  }

  static String _extractDisasterType(Incident? incident) {
    if (incident == null) return '火灾';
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
      return '火灾';
    }
    if (combined.contains('抢险') || combined.contains('事故')) {
      return '抢险救援警情';
    }
    if (combined.contains('救助')) {
      return '社会救助警情';
    }
    return '火灾';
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

  static String _buildProgressSentence({
    required Incident? incident,
    required List<Note> notes,
    required DateTime? receivedAt,
  }) {
    for (final note in notes.reversed) {
      final text = note.text.trim();
      if (text.isEmpty) continue;
      if (_extinguishedNotePattern.hasMatch(text)) {
        if (note.createdAt > 0) {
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

    return '目前，消防救援力量正在全力扑救中。';
  }

  static String _extractFirePart(Incident? incident, List<Note> notes) {
    final fromInfo = _firstNonEmptyInfo(incident, const <String>[
      'fire_part',
      'ignition_part',
      'fire_location',
    ]);
    if (fromInfo != null) return fromInfo;

    final fromText = _matchFromNotesAndSituation(
      incident,
      notes,
      _firePartPattern,
    );
    if (fromText != null) return fromText;

    return '（请填写起火部位/建筑楼层）';
  }

  static String _extractBurnedArea(Incident? incident, List<Note> notes) {
    final fromInfo = _firstNonEmptyInfo(incident, const <String>[
      'burned_area',
      'fire_area',
    ]);
    if (fromInfo != null) return fromInfo;

    final fromText = _matchFromNotesAndSituation(
      incident,
      notes,
      _burnedAreaPattern,
    );
    if (fromText != null) return fromText;

    return '（请填写过火面积，如XX平方米）';
  }

  static String _extractBurningMaterial(Incident? incident, List<Note> notes) {
    final fromInfo = _firstNonEmptyInfo(
      incident,
      const <String>['burning_material', 'combustibles', 'hazardous_materials'],
      ignoreValues: const <String>{'无', '无危险物质', '暂无', '未知'},
    );
    if (fromInfo != null) return fromInfo;

    final fromText = _matchFromNotesAndSituation(
      incident,
      notes,
      _burningMaterialPattern,
    );
    if (fromText != null) return fromText;

    return '（请填写主要燃烧物质）';
  }

  static String _buildCasualtySentence(Incident? incident, List<Note> notes) {
    final records = <String>[];
    final info = incident?.info ?? const <String, dynamic>{};

    for (final key in const <String>['trapped', 'injured', 'casualties']) {
      final val = (info[key]?.toString() ?? '').trim();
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

    final intel = TacticalBriefEngine.extractIntelligence(notes);
    for (final item in intel.lifeSafety) {
      if (!records.contains(item)) {
        records.add(item);
      }
    }

    if (records.isNotEmpty) {
      return '据现场初步记录：${records.join('，')}（请最终核实确认人员伤亡及疏散人数）';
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
      final val = (incident.info[key]?.toString() ?? '').trim();
      if (val.isNotEmpty && val != 'null' && !ignoreValues.contains(val)) {
        return val;
      }
    }
    return null;
  }

  static String? _matchFromNotesAndSituation(
    Incident? incident,
    List<Note> notes,
    RegExp pattern,
  ) {
    for (final note in notes.reversed) {
      final text = note.text.trim();
      if (text.isEmpty) continue;
      final match = pattern.firstMatch(text);
      final value = match?.group(1)?.trim();
      if (value != null && value.isNotEmpty) return value;
    }
    final situation = (incident?.info['situation']?.toString() ?? '').trim();
    if (situation.isNotEmpty) {
      final match = pattern.firstMatch(situation);
      final value = match?.group(1)?.trim();
      if (value != null && value.isNotEmpty) return value;
    }
    return null;
  }
}
