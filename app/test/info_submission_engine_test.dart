import 'package:flutter_test/flutter_test.dart';
import 'package:watchdog/core/models/incident_key_site_link.dart';
import 'package:watchdog/models/models.dart';
import 'package:watchdog/services/info_submission_engine.dart';

void main() {
  group('InfoSubmissionEngine Tests', () {
    test('完整警情数据可自动抓取全部字段并遵循四段式官方《警情通报》格式', () {
      final receivedAt = DateTime(2026, 11, 30, 14, 25);
      final extinguishedAt = DateTime(2026, 11, 30, 15, 10);
      final incident = Incident(
        id: 'inc-full',
        number: '20261130001',
        title: '示例商业广场火灾',
        status: 'active',
        createdAt: receivedAt.millisecondsSinceEpoch,
        lastActivityAt: extinguishedAt.millisecondsSinceEpoch,
        keySiteLink: const IncidentKeySiteLink(
          siteId: 'ks-1',
          name: '示例商业广场',
          address: '示例县示例路88号',
          version: 1,
          linkedBy: 'm1',
          linkedByName: '张三',
          linkedAt: 1000,
        ),
        info: <String, dynamic>{
          'received_at': receivedAt.toIso8601String(),
          'location': '示例县示例路88号',
          'specific_type': '一级火灾扑救',
          'fire_part': '二楼餐饮商铺厨房',
          'burned_area': '30平方米',
          'burning_material': '油烟管道及厨具杂物',
          'trapped': '无人员被困',
        },
      );

      final forces = <IncidentForce>[
        const IncidentForce(
          id: 'f1',
          incidentId: 'inc-full',
          stationName: '示例路站',
          vehicleCount: 3,
          personnelCount: 15,
          createdAt: 1000,
          updatedAt: 1000,
          version: 1,
        ),
        const IncidentForce(
          id: 'f2',
          incidentId: 'inc-full',
          stationName: '示例南站',
          vehicleCount: 2,
          personnelCount: 10,
          createdAt: 1000,
          updatedAt: 1000,
          version: 1,
        ),
      ];

      // 模拟 AppController.notes 默认降序（最新在前）
      final notes = <Note>[
        Note(
          id: 'n2',
          text: '15时10分明火已被扑灭，正在清理残火',
          category: NoteCategory.water,
          createdAt: extinguishedAt.millisecondsSinceEpoch,
          updatedAt: extinguishedAt.millisecondsSinceEpoch,
        ),
        Note(
          id: 'n1',
          text: '内攻组出水控火，疏散群众12人',
          category: NoteCategory.rescue,
          createdAt: DateTime(2026, 11, 30, 14, 45).millisecondsSinceEpoch,
          updatedAt: DateTime(2026, 11, 30, 14, 45).millisecondsSinceEpoch,
        ),
      ];

      final text = InfoSubmissionEngine.formatOfficialBulletin(
        incident: incident,
        forces: forces,
        entries: const <Entry>[],
        notes: notes,
        unitName: '示例县消防救援大队',
        generatedAt: DateTime(2026, 11, 30, 15, 20),
      );

      expect(text, startsWith('警情通报\n\n'));
      expect(
        text,
        contains(
          '2026年11月30日14时25分，示例县消防救援大队指挥中心接到报警：'
          '位于示例县示例路88号示例商业广场发生火灾。'
          '接警后，立即调派5车25人赶赴现场处置。',
        ),
      );
      expect(
        text,
        contains(
          '经消防救援力量全力扑救，15时10分明火已被扑灭。'
          '经初步核查，起火部位为二楼餐饮商铺厨房，'
          '过火面积约30平方米，主要燃烧物质为油烟管道及厨具杂物。',
        ),
      );
      expect(text, contains('据现场初步记录：无人员被困，内攻组出水控火，疏散群众12人（请最终核实确认人员伤亡及疏散人数）。'));
      expect(text, contains('目前，起火原因及财产损失正在进一步调查核实中。'));
      expect(text, endsWith('示例县消防救援大队\n2026年11月30日'));
      expect(InfoSubmissionEngine.countPlaceholders(text), 1);
    });

    test('倒序 notes（AppController 最新在前）下始终提取最新记录而非旧日志', () {
      final receivedAt = DateTime(2026, 11, 30, 14, 0);
      final olderAt = DateTime(2026, 11, 30, 14, 20);
      final newerAt = DateTime(2026, 11, 30, 14, 50);

      final incident = Incident(
        id: 'inc-desc',
        number: '20261130010',
        title: '示例厂房火灾',
        status: 'active',
        createdAt: receivedAt.millisecondsSinceEpoch,
        lastActivityAt: newerAt.millisecondsSinceEpoch,
        info: const <String, dynamic>{'location': '示例路10号'},
      );

      // 最新在前（降序）
      final descNotes = <Note>[
        Note(
          id: 'n-new',
          text: '复核确认起火部位为二楼成品仓库，过火面积约80平方米，明火已被扑灭。',
          category: NoteCategory.water,
          createdAt: newerAt.millisecondsSinceEpoch,
          updatedAt: newerAt.millisecondsSinceEpoch,
        ),
        Note(
          id: 'n-old',
          text: '初步判断起火部位为一楼大厅，过火面积约20平方米，明火已被扑灭。',
          category: NoteCategory.water,
          createdAt: olderAt.millisecondsSinceEpoch,
          updatedAt: olderAt.millisecondsSinceEpoch,
        ),
      ];

      final text = InfoSubmissionEngine.formatOfficialBulletin(
        incident: incident,
        forces: const <IncidentForce>[],
        entries: const <Entry>[],
        notes: descNotes,
        unitName: '示例县消防救援大队',
        generatedAt: DateTime(2026, 11, 30, 15, 0),
      );

      expect(text, contains('14时50分明火已被扑灭'));
      expect(text, contains('起火部位为二楼成品仓库'));
      expect(text, contains('过火面积约80平方米'));
      expect(text, isNot(contains('一楼大厅')));
      expect(text, isNot(contains('20平方米')));
    });

    test('支持「火势已控制」阶段识别且不与扑灭混淆', () {
      final receivedAt = DateTime(2026, 11, 30, 14, 0);
      final controlledAt = DateTime(2026, 11, 30, 14, 35);
      final incident = Incident(
        id: 'inc-ctrl',
        number: '20261130011',
        title: '示例商铺火灾',
        status: 'active',
        createdAt: receivedAt.millisecondsSinceEpoch,
        lastActivityAt: controlledAt.millisecondsSinceEpoch,
        info: const <String, dynamic>{'location': '示例路20号'},
      );

      final notes = <Note>[
        Note(
          id: 'n1',
          text: '火势已得到控制，内攻组正在清理阴燃点',
          category: NoteCategory.water,
          createdAt: controlledAt.millisecondsSinceEpoch,
          updatedAt: controlledAt.millisecondsSinceEpoch,
        ),
      ];

      final text = InfoSubmissionEngine.formatOfficialBulletin(
        incident: incident,
        forces: const <IncidentForce>[],
        entries: const <Entry>[],
        notes: notes,
        unitName: '示例县消防救援大队',
        generatedAt: DateTime(2026, 11, 30, 14, 40),
      );

      expect(text, contains('经消防救援力量全力扑救，14时35分火势已得到控制，目前正在清理残火。'));
      expect(text, isNot(contains('明火已被扑灭')));
      expect(text, isNot(contains('正在全力扑救中')));
    });

    test('非火灾警情（抢险救援/社会救助）按非火灾分支渲染，绝不出现起火部位/明火扑灭', () {
      final receivedAt = DateTime(2026, 11, 30, 16, 10);
      final doneAt = DateTime(2026, 11, 30, 16, 45);
      final rescueIncident = Incident(
        id: 'inc-rescue',
        number: '20261130012',
        title: '示例桥交通事故抢险救援',
        status: 'active',
        createdAt: receivedAt.millisecondsSinceEpoch,
        lastActivityAt: doneAt.millisecondsSinceEpoch,
        info: const <String, dynamic>{
          'location': '示例县示例桥南侧',
          'specific_type': '抢险救援',
          'situation': '小客车碰撞护栏，1名驾驶员腿部被卡',
        },
      );

      final activeText = InfoSubmissionEngine.formatOfficialBulletin(
        incident: rescueIncident,
        forces: const <IncidentForce>[],
        entries: const <Entry>[],
        notes: const <Note>[],
        unitName: '示例县消防救援大队',
        generatedAt: DateTime(2026, 11, 30, 16, 20),
      );

      expect(activeText, contains('位于示例县示例桥南侧发生抢险救援警情。'));
      expect(activeText, contains('目前，消防救援力量正在紧张处置中。'));
      expect(activeText, contains('目前，事件原因及后续情况正在进一步调查核实中。'));
      expect(activeText, isNot(contains('起火部位')));
      expect(activeText, isNot(contains('过火面积')));
      expect(activeText, isNot(contains('主要燃烧物质')));
      expect(activeText, isNot(contains('明火已被扑灭')));
      expect(activeText, isNot(contains('起火原因')));

      final completedText = InfoSubmissionEngine.formatOfficialBulletin(
        incident: rescueIncident,
        forces: const <IncidentForce>[],
        entries: const <Entry>[],
        notes: <Note>[
          Note(
            id: 'n1',
            text: '破拆车门救出被困驾驶员并移交120，现场已处置完毕。',
            category: NoteCategory.rescue,
            createdAt: doneAt.millisecondsSinceEpoch,
            updatedAt: doneAt.millisecondsSinceEpoch,
          ),
        ],
        unitName: '示例县消防救援大队',
        generatedAt: DateTime(2026, 11, 30, 16, 50),
      );

      expect(completedText, contains('经消防救援力量全力处置，16时45分现场已处置完毕。'));
      expect(completedText, isNot(contains('明火已被扑灭')));
    });

    test('hazardous_materials 不应被误用为主要燃烧物质', () {
      final receivedAt = DateTime(2026, 11, 30, 9, 0);
      final incident = Incident(
        id: 'inc-hazmat',
        number: '20261130013',
        title: '示例化工厂火灾',
        status: 'active',
        createdAt: receivedAt.millisecondsSinceEpoch,
        lastActivityAt: receivedAt.millisecondsSinceEpoch,
        info: const <String, dynamic>{
          'location': '示例化工园区',
          'hazardous_materials': '液氨储罐（邻近区域）',
        },
      );

      final text = InfoSubmissionEngine.formatOfficialBulletin(
        incident: incident,
        forces: const <IncidentForce>[],
        entries: const <Entry>[],
        notes: const <Note>[],
        unitName: '示例县消防救援大队',
        generatedAt: DateTime(2026, 11, 30, 9, 15),
      );

      expect(text, contains('主要燃烧物质为（请填写主要燃烧物质）'));
      expect(text, isNot(contains('主要燃烧物质为液氨储罐')));
    });

    test('标点与重复前缀清洗彻底杜绝「。。」「。，」「约约」「位于位于」', () {
      final receivedAt = DateTime(2026, 11, 30, 11, 0);
      final incident = Incident(
        id: 'inc-clean',
        number: '20261130014',
        title: '示例仓库火灾',
        status: 'active',
        createdAt: receivedAt.millisecondsSinceEpoch,
        lastActivityAt: receivedAt.millisecondsSinceEpoch,
        info: const <String, dynamic>{
          'location': '位于示例路88号。',
          'fire_part': '为三楼东侧仓库；',
          'burned_area': '约为50平方米。',
          'burning_material': '纸箱及塑料制品，',
          'trapped': '无人员被困。',
        },
      );

      final notes = <Note>[
        Note(
          id: 'n1',
          text: '现场安全疏散群众20人。',
          category: NoteCategory.rescue,
          createdAt: DateTime(2026, 11, 30, 11, 15).millisecondsSinceEpoch,
          updatedAt: DateTime(2026, 11, 30, 11, 15).millisecondsSinceEpoch,
        ),
      ];

      final text = InfoSubmissionEngine.formatOfficialBulletin(
        incident: incident,
        forces: const <IncidentForce>[],
        entries: const <Entry>[],
        notes: notes,
        unitName: '示例县消防救援大队。',
        generatedAt: DateTime(2026, 11, 30, 11, 20),
      );

      expect(text, contains('位于示例路88号发生火灾。'));
      expect(text, contains('起火部位为三楼东侧仓库，过火面积约50平方米，主要燃烧物质为纸箱及塑料制品。'));
      expect(text, contains('据现场初步记录：无人员被困，现场安全疏散群众20人（请最终核实确认人员伤亡及疏散人数）。'));
      expect(text, isNot(contains('。。')));
      expect(text, isNot(contains('。，')));
      expect(text, isNot(contains('约约')));
      expect(text, isNot(contains('位于位于')));
    });

    test('异常或多种格式的 received_at 安全解析且不崩溃', () {
      // 1. 14位 YYYYMMDDHHmmss
      final compact14 = InfoSubmissionEngine.formatOfficialBulletin(
        incident: const Incident(
          id: 'i1',
          number: '1',
          status: 'active',
          createdAt: 0,
          lastActivityAt: 0,
          info: <String, dynamic>{'received_at': '20261130142500'},
        ),
        forces: const <IncidentForce>[],
        entries: const <Entry>[],
        notes: const <Note>[],
        generatedAt: DateTime(2026, 11, 30, 15, 0),
      );
      expect(compact14, contains('2026年11月30日14时25分'));

      // 2. 10位秒级时间戳
      final secTs = DateTime(2026, 11, 30, 10, 5).millisecondsSinceEpoch ~/ 1000;
      final epoch10 = InfoSubmissionEngine.formatOfficialBulletin(
        incident: Incident(
          id: 'i2',
          number: '2',
          status: 'active',
          createdAt: 0,
          lastActivityAt: 0,
          info: <String, dynamic>{'received_at': secTs},
        ),
        forces: const <IncidentForce>[],
        entries: const <Entry>[],
        notes: const <Note>[],
        generatedAt: DateTime(2026, 11, 30, 15, 0),
      );
      expect(epoch10, contains('2026年11月30日10时05分'));

      // 3. 异常值（极小整数、超大溢出整数、非法日期 20260231、乱码字符串）均不崩溃并回退占位符
      for (final badValue in const <Object>[
        123,
        '99999999999999999999',
        '20260231120000',
        'not-a-valid-date',
      ]) {
        final fallback = InfoSubmissionEngine.formatOfficialBulletin(
          incident: Incident(
            id: 'i-bad',
            number: '3',
            status: 'active',
            createdAt: 1, // 非合理纪元 ms
            lastActivityAt: 1,
            info: <String, dynamic>{'received_at': badValue},
          ),
          forces: const <IncidentForce>[],
          entries: const <Entry>[],
          notes: const <Note>[],
          generatedAt: DateTime(2026, 11, 30, 15, 0),
        );
        expect(fallback, contains('（请填写接警时间，如2026年11月30日XX时XX分）'));
      }
    });

    test('正在扑救中且部分字段缺失时生成中文括号提示且不编造数据', () {
      final receivedAt = DateTime(2026, 11, 30, 9, 5);
      final incident = Incident(
        id: 'inc-partial',
        number: '20261130002',
        title: '示例工业园厂房火灾',
        status: 'active',
        createdAt: receivedAt.millisecondsSinceEpoch,
        lastActivityAt: receivedAt.millisecondsSinceEpoch,
        info: const <String, dynamic>{
          'location': '示例大道12号示例工业园',
          'specific_type': '火灾扑救',
        },
      );

      final text = InfoSubmissionEngine.formatOfficialBulletin(
        incident: incident,
        forces: const <IncidentForce>[],
        entries: const <Entry>[],
        notes: const <Note>[
          Note(
            id: 'n1',
            text: '东侧出水两支水枪压制火势',
            category: NoteCategory.water,
            createdAt: 1000,
            updatedAt: 1000,
          ),
        ],
        unitName: '示例市示例区消防救援大队',
        generatedAt: DateTime(2026, 11, 30, 9, 30),
      );

      expect(text, contains('2026年11月30日9时05分，示例市示例区消防救援大队指挥中心接到报警'));
      expect(text, contains('立即调派辖区消防救援力量赶赴现场处置。'));
      expect(text, contains('目前，消防救援力量正在全力扑救中。'));
      expect(text, contains('起火部位为（请填写起火部位/建筑楼层）'));
      expect(text, contains('过火面积约（请填写过火面积，如XX平方米）'));
      expect(text, contains('主要燃烧物质为（请填写主要燃烧物质）'));
      expect(
        text,
        contains('（请核实人员伤亡情况，如：火灾未造成人员伤亡 / 现场安全疏散群众X人，无人员伤亡）'),
      );
      expect(InfoSubmissionEngine.countPlaceholders(text), 4);
    });

    test('已归档但无扑灭时间日志时提示用户填写扑灭时间而不编造', () {
      final receivedAt = DateTime(2026, 11, 30, 10, 0);
      final incident = Incident(
        id: 'inc-archived',
        number: '20261130003',
        title: '示例仓库火灾',
        status: 'archived',
        createdAt: receivedAt.millisecondsSinceEpoch,
        lastActivityAt: receivedAt.millisecondsSinceEpoch,
        archivedAt: DateTime(2026, 11, 30, 12, 0).millisecondsSinceEpoch,
        info: const <String, dynamic>{
          'location': '示例路66号',
        },
      );

      final text = InfoSubmissionEngine.formatOfficialBulletin(
        incident: incident,
        forces: const <IncidentForce>[],
        entries: const <Entry>[],
        notes: const <Note>[],
        unitName: '示例县消防救援大队',
        generatedAt: DateTime(2026, 11, 30, 12, 10),
      );

      expect(
        text,
        contains('经消防救援力量全力扑救，（请填写明火扑灭时间，如XX时XX分）明火已被扑灭。'),
      );
      expect(text, isNot(contains('正在全力扑救中')));
    });

    test('空警情或最小数据时安全兜底并全部用中文括号提示', () {
      final text = InfoSubmissionEngine.formatOfficialBulletin(
        incident: null,
        forces: const <IncidentForce>[],
        entries: const <Entry>[],
        notes: const <Note>[],
        generatedAt: DateTime(2026, 11, 30, 20, 0),
      );

      expect(text, startsWith('警情通报\n\n'));
      expect(text, contains('（请填写接警时间，如2026年11月30日XX时XX分）'));
      expect(text, contains('（请填写接警单位，如XX县消防救援大队指挥中心）'));
      expect(text, contains('（请填写事发详细地点及场所名称）'));
      expect(text, contains('辖区消防救援力量'));
      expect(text, contains('（请填写发布单位全称，如XX市XX区消防救援大队）'));
      expect(text, endsWith('2026年11月30日'));
      expect(InfoSubmissionEngine.countPlaceholders(text), 8);
    });

    test('存在未知车数/人数的参战力量时不编造总数', () {
      final incident = Incident(
        id: 'inc-unk-force',
        number: '20261130005',
        title: '示例火灾',
        status: 'active',
        createdAt: DateTime(2026, 11, 30, 14, 0).millisecondsSinceEpoch,
        lastActivityAt: DateTime(2026, 11, 30, 14, 0).millisecondsSinceEpoch,
        info: const <String, dynamic>{'location': '示例路1号'},
      );

      final forces = <IncidentForce>[
        const IncidentForce(
          id: 'f1',
          incidentId: 'inc-unk-force',
          stationName: '示例路站',
          vehicleCount: 2,
          personnelCount: 0,
          vehicleCountKnown: true,
          personnelCountKnown: false,
          createdAt: 1000,
          updatedAt: 1000,
          version: 1,
        ),
      ];

      final text = InfoSubmissionEngine.formatOfficialBulletin(
        incident: incident,
        forces: forces,
        entries: const <Entry>[],
        notes: const <Note>[],
        unitName: '示例县消防救援大队',
        generatedAt: DateTime(2026, 11, 30, 14, 10),
      );

      expect(text, contains('2辆消防车及辖区消防救援力量'));
      expect(text, isNot(contains('0人')));
    });

    test('findPlaceholders 与 countPlaceholders 准确识别并计数中文括号提示', () {
      const sample =
          '位于（请填写地点）发生火灾，过火面积约（请填写面积），'
          '现场（注：非占位说明）无伤亡。';
      final list = InfoSubmissionEngine.findPlaceholders(sample);
      expect(list, <String>['（请填写地点）', '（请填写面积）']);
      expect(InfoSubmissionEngine.countPlaceholders(sample), 2);
      expect(InfoSubmissionEngine.countPlaceholders('已全部核实完成。'), 0);
    });
  });
}
