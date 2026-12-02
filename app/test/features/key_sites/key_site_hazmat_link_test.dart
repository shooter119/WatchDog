import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watchdog/design_system/design_system.dart';
import 'package:watchdog/features/hazmat/ui/hazmat_detail_page.dart';
import 'package:watchdog/features/key_sites/data/models/key_sites.dart';
import 'package:watchdog/features/key_sites/ui/key_site_detail_page.dart';
import 'package:watchdog/features/key_sites/ui/key_site_entry_cards.dart';
import 'package:watchdog/features/key_sites/ui/key_site_hazmat_resolver.dart';
import 'package:watchdog/features/key_sites/ui/key_site_hazmat_widgets.dart';
import 'package:watchdog/models/hazmat.dart';

const HazmatItem _nh3 = HazmatItem(
  id: 'seed_nh3_1005',
  nameCn: '液氨',
  aliases: <String>['无水氨', '氨气'],
  unNumber: '1005',
  dangerCategory: '2.3类有毒气体',
  waterReactivity: 'reactive',
  dangerSummary: '有毒、腐蚀性、易燃气体，遇水放热形成腐蚀性氨水',
  forbiddenAgents: '严禁向液氨池直接喷射直流水',
  extinguishingAgents: '雾状水稀释吸收、干粉、抗溶性泡沫',
  protectiveLevel: '内置式重型防化服+正压式空气呼吸器',
  isolationDistance: '初始隔离 100m，下风向疏散 800m',
);

const HazmatItem _sodium = HazmatItem(
  id: 'seed_na_1428',
  nameCn: '金属钠',
  aliases: <String>['钠'],
  unNumber: '1428',
  dangerCategory: '4.3类遇湿易燃物品',
  waterReactivity: 'forbidden',
  dangerSummary: '遇水剧烈反应放出氢气并自燃爆炸',
  forbiddenAgents: '严禁用水、泡沫、二氧化碳灭火',
  extinguishingAgents: '干砂、干燥石墨粉、D类专用干粉',
);

const HazmatItem _naoh = HazmatItem(
  id: 'seed_naoh_1823',
  nameCn: '氢氧化钠',
  aliases: <String>['烧碱', '火碱'],
  unNumber: '1823',
  dangerCategory: '8类腐蚀品',
  waterReactivity: 'reactive',
  dangerSummary: '强碱性腐蚀品，遇水大量放热',
);

void main() {
  group('重点单位关联危化品模型与双轨解析', () {
    test('KeySiteEntry.fromJson 正确解析 linkedHazmats 并兼容无该字段的历史数据', () {
      final withLinks = KeySiteEntry.fromJson(<String, dynamic>{
        'kind': 'storageTank',
        'title': '1号液氨球罐',
        'fields': <String, dynamic>{'tankNumber': 'T-01'},
        'sources': const <dynamic>[],
        'linkedHazmats': <dynamic>[
          <String, dynamic>{
            'id': 'seed_nh3_1005',
            'name': '液氨',
            'unNumber': '1005',
            'hazardClass': '2.3类有毒气体',
          },
          <String, dynamic>{'id': '', 'name': '无效缺ID'},
        ],
      });
      expect(withLinks.linkedHazmats.length, 1);
      expect(withLinks.linkedHazmats.first.id, 'seed_nh3_1005');
      expect(withLinks.linkedHazmats.first.unNumber, '1005');

      final legacy = KeySiteEntry.fromJson(<String, dynamic>{
        'kind': 'warehouseStock',
        'title': '历史库存',
        'fields': <String, dynamic>{'composition': '无水氨'},
        'sources': const <dynamic>[],
      });
      expect(legacy.linkedHazmats, isEmpty);
    });

    test('双轨解析：显式 ID 优先 + 存量纯文本名称/别名/UN 编号自动识别 + 长词优先防误报', () {
      final catalog = KeySiteHazmatCatalog(const <HazmatItem>[
        _nh3,
        _sodium,
        _naoh,
      ]);

      // 1. 显式关联 + 存量纯文本混合
      const explicitEntry = KeySiteEntry(
        kind: 'storageTank',
        title: '1号球罐',
        fields: <String, String>{'composition': '液氨与 UN 1428'},
        linkedHazmats: <KeySiteLinkedHazmat>[
          KeySiteLinkedHazmat(
            id: 'seed_nh3_1005',
            name: '液氨',
            unNumber: '1005',
          ),
        ],
      );
      final resolved1 = catalog.resolveForEntry(
        explicitEntry,
        module: 'hazards',
      );
      expect(resolved1.map((e) => e.id).toList(), <String>[
        'seed_nh3_1005',
        'seed_na_1428',
      ]);
      expect(resolved1.first.isExplicit, isTrue);
      expect(resolved1.last.isExplicit, isFalse);

      // 2. 存量纯文本别名匹配（无水氨 -> 液氨）
      const aliasEntry = KeySiteEntry(
        kind: 'warehouseStock',
        title: '冷库制冷间',
        fields: <String, String>{'composition': '无水氨钢瓶'},
      );
      final resolved2 = catalog.resolveForEntry(aliasEntry, module: 'hazards');
      expect(resolved2.map((e) => e.id).toList(), <String>['seed_nh3_1005']);

      // 3. 长词优先防误报：氢氧化钠不会误匹配单字别名“钠”
      const longTermEntry = KeySiteEntry(
        kind: 'warehouseStock',
        title: '碱液库',
        fields: <String, String>{'composition': '固体氢氧化钠'},
      );
      final resolved3 = catalog.resolveForEntry(
        longTermEntry,
        module: 'hazards',
      );
      expect(resolved3.map((e) => e.id).toList(), <String>['seed_naoh_1823']);

      // 4. 已下线/删除的显式关联 ID 保留下线占位
      const offlineEntry = KeySiteEntry(
        kind: 'storageTank',
        title: '旧介质罐',
        linkedHazmats: <KeySiteLinkedHazmat>[
          KeySiteLinkedHazmat(
            id: 'deleted_hazmat_999',
            name: '已下线测试介质',
            unNumber: '9999',
          ),
        ],
      );
      final resolved4 = catalog.resolveForEntry(
        offlineEntry,
        module: 'hazards',
      );
      expect(resolved4.length, 1);
      expect(resolved4.first.isAvailable, isFalse);
      expect(resolved4.first.item, isNull);
    });
  });

  group('重点单位危化品芯片交互与 360dp @ 130% 双主题门禁', () {
    testWidgets('点击危化品芯片直跳 HazmatDetailPage，点击已下线芯片弹出友好中文提示', (
      WidgetTester tester,
    ) async {
      final catalog = KeySiteHazmatCatalog(const <HazmatItem>[_nh3, _sodium]);
      const site = KeySiteVersion(
        siteId: 'site_chem_1',
        version: 1,
        latestVersion: 1,
        publishedAt: 1700000000000,
        active: true,
        profile: <String, dynamic>{
          'name': '示例化工有限公司',
          'address': '示例市示例路88号',
          'district': '示例区',
          'site_type': '化工/易燃易爆',
        },
        content: <String, List<KeySiteEntry>>{
          'cards': <KeySiteEntry>[],
          'hazards': <KeySiteEntry>[
            KeySiteEntry(
              kind: 'storageTank',
              title: '1号储罐',
              fields: <String, String>{
                'tankNumber': 'T-01',
                'quantity': '20吨',
                'composition': '无水氨',
              },
              linkedHazmats: <KeySiteLinkedHazmat>[
                KeySiteLinkedHazmat(
                  id: 'seed_na_1428',
                  name: '金属钠',
                  unNumber: '1428',
                ),
                KeySiteLinkedHazmat(
                  id: 'removed_id_1',
                  name: '已下线试剂',
                  unNumber: '8888',
                ),
              ],
            ),
          ],
          'maps': <KeySiteEntry>[],
          'plans': <KeySiteEntry>[],
          'organization': <KeySiteEntry>[],
        },
        attachments: <Map<String, dynamic>>[],
      );

      final resolvedSite = catalog.resolveForSite(site);
      expect(resolvedSite.length, 3);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildCommandTheme(Brightness.light),
          home: CommandScaffold(
            appBar: AppBar(title: const Text('单位资料')),
            body: Builder(
              builder: (BuildContext ctx) => KeySiteDetailContent(
                site: site,
                resolvedHazmats: resolvedSite,
                onOpenModule: (_) {},
                onTapHazmat: (target) => handleKeySiteHazmatTap(
                  ctx,
                  target,
                  sourceSiteName: site.name,
                  onOpenHazmat: (context, item, {String sourceSiteName = ''}) {
                    Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(
                        builder: (_) => HazmatDetailPage(
                          item: item,
                          sourceSiteName: sourceSiteName,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. 先点已下线危化品：弹出友好中文提示，停留在原页面不崩溃
      final offlineChip = find.byKey(
        const ValueKey<String>('key-site-hazmat-chip-removed_id_1'),
      );
      expect(offlineChip, findsOneWidget);
      await tester.ensureVisible(offlineChip);
      await tester.tap(offlineChip);
      await tester.pumpAndSettle();
      expect(find.textContaining('已从危化品信息库下线'), findsOneWidget);
      expect(find.byType(HazmatDetailPage), findsNothing);

      // 2. 再点有效危化品（金属钠）：直跳 HazmatDetailPage 展示战术处置卡
      final sodiumChip = find.byKey(
        const ValueKey<String>('key-site-hazmat-chip-seed_na_1428'),
      );
      expect(sodiumChip, findsOneWidget);
      await tester.ensureVisible(sodiumChip);
      await tester.tap(sodiumChip);
      await tester.pumpAndSettle();

      expect(find.byType(HazmatDetailPage), findsOneWidget);
      expect(find.text('金属钠'), findsWidgets);
      expect(find.textContaining('严禁用水'), findsWidgets);
      expect(find.textContaining('关联重点单位：示例化工有限公司'), findsOneWidget);
    });

    for (final brightness in Brightness.values) {
      final label = brightness == Brightness.light ? '昼白' : '暗曜';
      testWidgets('360dp @ 130% 字体缩放零溢出（$label）', (WidgetTester tester) async {
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final resolved = <ResolvedKeySiteHazmat>[
          const ResolvedKeySiteHazmat(
            id: 'seed_na_1428',
            name: '金属钠',
            unNumber: '1428',
            hazardClass: '4.3类遇湿易燃物品',
            item: _sodium,
            isExplicit: true,
          ),
          const ResolvedKeySiteHazmat(
            id: 'seed_nh3_1005',
            name: '液氨',
            unNumber: '1005',
            hazardClass: '2.3类有毒气体',
            item: _nh3,
            isExplicit: false,
          ),
          const ResolvedKeySiteHazmat(
            id: 'removed_id_1',
            name: '超长名称的已下线测试危化品用于验证窄屏大字号自动换行与截断',
            unNumber: '9999',
            item: null,
            isExplicit: true,
          ),
        ];

        const entry = KeySiteEntry(
          kind: 'storageTank',
          title: '1号液氨与金属钠综合储罐区',
          fields: <String, String>{
            'tankNumber': 'T-101',
            'quantity': '30吨',
            'location': '厂区东南角',
            'extinguishingTaboo': '严禁使用直流水扑救',
          },
        );

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 780),
              textScaler: TextScaler.linear(1.3),
            ),
            child: MaterialApp(
              theme: buildCommandTheme(brightness),
              home: CommandScaffold(
                appBar: AppBar(title: const Text('危险品信息')),
                body: ListView(
                  padding: const EdgeInsets.all(DsSpacing.pageMargin),
                  children: <Widget>[
                    KeySiteHazmatSummaryCard(
                      hazmats: resolved,
                      onTapHazmat: (_) {},
                    ),
                    const SizedBox(height: DsSpacing.md),
                    KeySiteEntryCard(
                      entry: entry,
                      module: 'hazards',
                      resolvedHazmats: resolved,
                      onTapHazmat: (_) {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey<String>('key-site-hazmat-summary-card')),
          findsOneWidget,
        );
      });
    }
  });
}
