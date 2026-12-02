import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:watchdog/design_system/design_system.dart';
import 'package:watchdog/features/key_sites/data/models/key_sites.dart';
import 'package:watchdog/features/key_sites/ui/key_site_detail_page.dart';
import 'package:watchdog/features/key_sites/ui/key_site_document_page.dart';
import 'package:watchdog/features/key_sites/ui/key_site_gate.dart';
import 'package:watchdog/features/key_sites/ui/key_site_module_page.dart';
import 'package:watchdog/features/key_sites/ui/key_sites_page.dart';
import 'package:watchdog/services/key_site_recents.dart';

KeySiteVersion _sampleSite({int version = 1, bool active = true}) =>
    KeySiteVersion(
      siteId: 'one',
      version: version,
      latestVersion: 2,
      publishedAt: DateTime(2026, 6, 1, 14, 30).millisecondsSinceEpoch,
      active: active,
      profile: const <String, dynamic>{
        'name': '合成单位',
        'address': '合成地址',
        'district': '东区',
        'site_type': '化工企业',
      },
      content: const <String, List<KeySiteEntry>>{
        'cards': <KeySiteEntry>[
          KeySiteEntry(title: '已核对风险', body: '合成测试'),
        ],
        'plans': <KeySiteEntry>[
          KeySiteEntry(title: '储罐区初期火灾处置预案', body: '优先冷却邻近罐体'),
        ],
        'hazards': <KeySiteEntry>[
          KeySiteEntry(
            title: '乙醇',
            fields: <String, String>{'location': '合成仓库'},
          ),
        ],
      },
      attachments: const <Map<String, dynamic>>[],
    );

class _FakeKeySiteHarness extends ChangeNotifier {
  final KeySiteRecents recents = KeySiteRecents();
  bool allowed = true;
  int epoch = 0;
  int accessCalls = 0;
  bool failList = false;
  bool failImages = false;
  KeySiteVersion? fixture;
  List<Map<String, dynamic>> sitesList = <Map<String, dynamic>>[
    <String, dynamic>{
      'id': 'one',
      'name': '合成单位',
      'address': '合成地址',
      'district': '东区',
      'site_type': '化工企业',
      'published_version': 1,
    },
  ];
  final List<String> resources = <String>[];
  final List<(String, int?, String?)> reads = <(String, int?, String?)>[];

  late final KeySiteGateway gateway = KeySiteGateway(
    accessListenable: this,
    canReadKeySites: () => allowed,
    readProtectedDataEpoch: () => epoch,
    readServerBaseUrl: () => 'https://example.test',
    readClientIdentity: () => this,
    recents: recents,
    keySiteAccess: () async {
      accessCalls++;
      return const <String, dynamic>{'unitId': 'u', 'memberId': 'm'};
    },
    keySiteFilters: () async => const <String, dynamic>{
      'districts': <String>['东区'],
      'types': <String>['化工企业'],
    },
    fetchKeySites: ({
      String search = '',
      String district = '',
      String type = '',
      int offset = 0,
    }) async {
      if (failList) throw const SocketException('offline');
      return <String, dynamic>{'sites': sitesList, 'hasMore': false};
    },
    fetchRecentKeySites: (ids) async => const <KeySiteSummary>[],
    fetchKeySite: (id, {int? version, String? incident}) async {
      reads.add((id, version, incident));
      return fixture ?? _sampleSite(version: version ?? 2);
    },
    fetchKeySiteImage: (
      siteId,
      version,
      attachmentId, {
      required String resource,
      String? incident,
    }) async {
      resources.add(resource);
      if (failImages) throw const SocketException('synthetic offline');
      return Uint8List.fromList(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
        ),
      );
    },
  );

  void revoke() {
    allowed = false;
    epoch++;
    notifyListeners();
  }

  void bumpEpoch() {
    epoch++;
    notifyListeners();
  }
}

Widget _wrapDs(
  Widget home, {
  Brightness brightness = Brightness.light,
  double textScale = 1.0,
}) {
  return MaterialApp(
    theme: buildCommandTheme(brightness),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(textScale),
        disableAnimations: true,
      ),
      child: child!,
    ),
    home: home,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('KeySiteRecents 冻结服务契约', () {
    test('最近查看只保存标识时间，按成员隔离并阻止退出后的迟到写入', () async {
      final store = KeySiteRecents();
      final one = store.begin(server: 'test', unitId: 'u', memberId: 'm1');
      await store.viewed(one, 'a', at: 1);
      await store.viewed(one, 'b', at: 2);
      await store.viewed(one, 'a', at: 3);
      expect(await store.read(one), <String>['a', 'b']);

      final prefs = await SharedPreferences.getInstance();
      final decoded = jsonDecode(prefs.getString(one)!) as List;
      expect(
        (decoded.first as Map).keys,
        unorderedEquals(<String>['id', 'viewedAt']),
      );

      final two = store.begin(server: 'test', unitId: 'u', memberId: 'm2');
      expect(await store.read(two), isEmpty);

      final clearing = store.clearAll();
      await store.viewed(two, 'late');
      await clearing;
      expect(
        prefs.getKeys().where((k) => k.startsWith('key_site_recent_v1:')),
        isEmpty,
      );
    });

    test('最近查看最多二十条且并发写入顺序稳定', () async {
      final store = KeySiteRecents();
      final scope = store.begin(server: 'test', unitId: 'u', memberId: 'm');
      await Future.wait(
        List<Future<void>>.generate(25, (i) => store.viewed(scope, '$i', at: i)),
      );
      final result = await store.read(scope);
      expect(result.length, 20);
      expect(result.first, '24');
      expect(result.last, '5');
    });
  });

  group('KeySiteGate 与列表/详情/模块/文档交互', () {
    testWidgets('列表在线显示，认证撤销与代际递增立即销毁内容，普通通知不重复请求', (
      tester,
    ) async {
      final harness = _FakeKeySiteHarness();
      addTearDown(harness.dispose);

      await tester.pumpWidget(_wrapDs(KeySitesPage(gateway: harness.gateway)));
      await tester.pumpAndSettle();

      expect(find.text('合成单位'), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('site-group-东区')), findsOneWidget);

      // 普通状态通知不应重跑 keySiteAccess
      harness.notifyListeners();
      await tester.pump();
      expect(harness.accessCalls, 1);

      // protectedDataEpoch 递增会立即重建并重新校验权限
      harness.bumpEpoch();
      await tester.pumpAndSettle();
      expect(harness.accessCalls, 2);

      // 撤销权限立即销毁正文并切到游客拦截提示
      harness.revoke();
      await tester.pumpAndSettle();
      expect(find.text('合成单位'), findsNothing);
      expect(find.textContaining('仅已认证'), findsOneWidget);
    });

    testWidgets('断网独立提示并可重试', (tester) async {
      final harness = _FakeKeySiteHarness()..failList = true;
      addTearDown(harness.dispose);

      await tester.pumpWidget(_wrapDs(KeySitesPage(gateway: harness.gateway)));
      await tester.pumpAndSettle();

      expect(find.textContaining('网络未连接'), findsOneWidget);
      harness.failList = false;
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();

      expect(find.text('合成单位'), findsOneWidget);
    });

    testWidgets('警情绑定模式标题正确且点击返回选中摘要', (tester) async {
      final harness = _FakeKeySiteHarness();
      addTearDown(harness.dispose);
      KeySiteSummary? picked;

      await tester.pumpWidget(
        _wrapDs(
          Builder(
            builder: (context) => Scaffold(
              body: CommandButton(
                label: '打开选择',
                onPressed: () async {
                  picked = await Navigator.push<KeySiteSummary>(
                    context,
                    MaterialPageRoute<KeySiteSummary>(
                      builder: (_) => KeySitesPage(
                        gateway: harness.gateway,
                        selectForIncident: true,
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开选择'));
      await tester.pumpAndSettle();
      expect(find.text('绑定重点单位'), findsOneWidget);

      await tester.tap(find.text('合成单位'));
      await tester.pumpAndSettle();
      expect(picked?.id, 'one');
      expect(picked?.name, '合成单位');
    });

    testWidgets('警情及模块始终读取固定版本，认证撤销清除正文', (tester) async {
      final harness = _FakeKeySiteHarness();
      addTearDown(harness.dispose);

      await tester.pumpWidget(
        _wrapDs(
          KeySiteDetailPage(
            gateway: harness.gateway,
            siteId: 'one',
            version: 1,
            incidentId: 'inc-1',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(harness.reads.single, ('one', 1, 'inc-1'));
      expect(find.textContaining('本警情仍引用 v1'), findsOneWidget);

      await tester.tap(find.text('作战信息卡'));
      await tester.pumpAndSettle();

      expect(harness.reads.last, ('one', 1, 'inc-1'));
      expect(find.text('已核对风险'), findsOneWidget);
      expect(find.text('人工核对资料，未附原文来源'), findsNothing);
      expect(find.textContaining('原文出处'), findsNothing);

      harness.revoke();
      await tester.pumpAndSettle();
      expect(find.text('已核对风险'), findsNothing);
    });

    testWidgets('危险品按名称位置筛选，大字号横屏无溢出', (tester) async {
      tester.view.physicalSize = const Size(900, 420);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final harness = _FakeKeySiteHarness();
      addTearDown(harness.dispose);

      await tester.pumpWidget(
        _wrapDs(
          KeySiteModulePage(
            gateway: harness.gateway,
            site: _sampleSite(),
            module: 'hazards',
          ),
          textScale: 1.3,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('乙醇'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '仓库');
      await tester.pump();
      expect(find.text('乙醇'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '汽油');
      await tester.pump();
      expect(find.text('暂无资料'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('标准储罐显示中文字段且按编号搜索，设计容积不冒充实际储量', (tester) async {
      final harness = _FakeKeySiteHarness();
      addTearDown(harness.dispose);
      final tankSite = KeySiteVersion(
        siteId: 'one',
        version: 1,
        latestVersion: 1,
        publishedAt: 1,
        active: true,
        profile: const <String, dynamic>{'name': '合成单位'},
        content: <String, List<KeySiteEntry>>{
          'hazards': <KeySiteEntry>[
            KeySiteEntry.fromJson(const <String, dynamic>{
              'kind': 'storageTank',
              'title': '合成介质',
              'fields': <String, dynamic>{
                'tankNumber': 'T-TEST',
                'designVolume': '42',
                'designPressure': '-0.0005/0.008',
                'quantity': '',
              },
            }),
          ],
        },
        attachments: const <Map<String, dynamic>>[],
      );
      harness.fixture = tankSite;

      await tester.pumpWidget(
        _wrapDs(
          KeySiteModulePage(
            gateway: harness.gateway,
            site: tankSite,
            module: 'hazards',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('储罐档案'), findsOneWidget);
      expect(find.text('储罐编号'), findsOneWidget);
      expect(find.text('T-TEST'), findsOneWidget);
      expect(find.text('实际储量'), findsNothing);

      // 技术参数默认折叠，点击展开后显示设计容积与设计压力，仍不冒充实际储量
      await tester.tap(find.textContaining('展开详细技术参数'));
      await tester.pumpAndSettle();
      expect(find.text('设计容积'), findsOneWidget);
      expect(find.text('42'), findsOneWidget);
      expect(find.text('实际储量'), findsNothing);

      await tester.enterText(find.byType(TextField), 'T-TEST');
      await tester.pump();
      expect(find.text('合成介质'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('详情页展示火场红线与作战速览，并自动过滤空壳条目', (tester) async {
      final site = KeySiteVersion(
        siteId: 's-tactical',
        version: 3,
        latestVersion: 3,
        publishedAt: 1700000000000,
        active: true,
        profile: const <String, dynamic>{
          'name': '示例综合体',
          'address': '示例路 100 号',
          'site_type': '高层建筑/商业综合体',
        },
        content: <String, List<KeySiteEntry>>{
          'cards': <KeySiteEntry>[
            KeySiteEntry.fromJson(<String, dynamic>{
              'kind': 'tacticalBrief',
              'title': '作战速览与红线',
              'fields': <String, dynamic>{
                'fatalHazards': '地下二层有储能电池室；屋顶光伏白天持续带电',
                'extinguishingTaboo': '严禁直流水直射高压配电柜',
                'dutyPhone': '13800138000',
                'powerShutoff': 'B1 层西南角高压配电室',
                'staffOverview': '昼 1200 / 夜 80',
              },
            }),
            // 空壳条目：0 字段 0 正文 0 附件，不应计入模块总数
            KeySiteEntry.fromJson(<String, dynamic>{
              'kind': 'siteOverview',
              'title': '空壳卡片',
              'fields': <String, dynamic>{'dutyPhone': '  '},
            }),
            KeySiteEntry.fromJson(<String, dynamic>{
              'kind': 'buildingVertical',
              'title': '竖向结构与疏散',
              'fields': <String, dynamic>{
                'floorsAndHeight': '地上 28 层 / 98m',
                'refugeFloors': '15 层避难层',
              },
            }),
          ],
          'hazards': const <KeySiteEntry>[],
          'organization': const <KeySiteEntry>[],
          'maps': const <KeySiteEntry>[],
          'plans': const <KeySiteEntry>[],
        },
        attachments: const <Map<String, dynamic>>[],
      );

      await tester.pumpWidget(
        _wrapDs(
          Scaffold(
            body: KeySiteDetailContent(site: site, onOpenModule: (_) {}),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey<String>('key-site-redline-card')), findsOneWidget);
      expect(find.textContaining('屋顶光伏白天持续带电'), findsOneWidget);
      expect(find.textContaining('严禁直流水直射高压配电柜'), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('key-site-quick-brief-card')), findsOneWidget);
      expect(find.textContaining('B1 层西南角高压配电室'), findsOneWidget);
      // 3 条中过滤掉 1 条空壳，应显示 2 项已核对资料；其余 5 个模块（含 360° 全景）均为暂无资料
      expect(find.text('2 项已核对资料'), findsOneWidget);
      expect(find.text('暂无资料'), findsNWidgets(5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('作战信息卡支持按分项筛选，联系人紧凑展示且自动隐藏空壳', (tester) async {
      final harness = _FakeKeySiteHarness();
      addTearDown(harness.dispose);
      final site = KeySiteVersion(
        siteId: 's-cards',
        version: 2,
        latestVersion: 2,
        publishedAt: 1700000000000,
        active: true,
        profile: const <String, dynamic>{'name': '示例医院', 'site_type': '人员密集场所'},
        content: <String, List<KeySiteEntry>>{
          'cards': <KeySiteEntry>[
            KeySiteEntry.fromJson(<String, dynamic>{
              'kind': 'occupantProfile',
              'title': '人员分布与特殊群体',
              'fields': <String, dynamic>{
                'vulnerableGroups': '住院楼 3 层 ICU 重症监护 24 床',
                'nightLockStatus': '22:00 后南门电子门禁反锁',
              },
            }),
            KeySiteEntry.fromJson(<String, dynamic>{
              'kind': 'waterAndFireSystem',
              'title': '供水与固定设施',
              'fields': <String, dynamic>{
                'siameseConnections': '东大门北侧墙角 2 组消火栓接合器',
                'controlRoomLocation': '门诊楼 1 层西侧',
              },
            }),
            KeySiteEntry.fromJson(<String, dynamic>{
              'kind': 'siteOverview',
              'title': '不该显示的空壳',
              'fields': <String, dynamic>{},
            }),
          ],
          'organization': <KeySiteEntry>[
            KeySiteEntry.fromJson(<String, dynamic>{
              'kind': 'contact',
              'title': '消控室值班员',
              'fields': <String, dynamic>{
                'position': '消控室值班员',
                'contact': '张三',
                'phone': '13900139000',
                'location': '门诊楼 1 层消控室',
              },
            }),
          ],
          'hazards': const <KeySiteEntry>[],
          'maps': const <KeySiteEntry>[],
          'plans': const <KeySiteEntry>[],
        },
        attachments: const <Map<String, dynamic>>[],
      );
      harness.fixture = site;

      await tester.pumpWidget(
        _wrapDs(
          KeySiteModulePage(
            gateway: harness.gateway,
            site: site,
            module: 'cards',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('不该显示的空壳'), findsNothing);
      expect(find.text('全部（2）'), findsOneWidget);
      expect(find.textContaining('住院楼 3 层 ICU'), findsOneWidget);
      expect(find.textContaining('东大门北侧墙角'), findsOneWidget);

      // 点击筛选仅看「供水与固定设施」
      await tester.tap(find.text('供水与固定设施').first);
      await tester.pumpAndSettle();
      expect(find.textContaining('住院楼 3 层 ICU'), findsNothing);
      expect(find.textContaining('东大门北侧墙角'), findsOneWidget);

      // 切换验证联系人卡片
      await tester.pumpWidget(
        _wrapDs(
          KeySiteModulePage(
            gateway: harness.gateway,
            site: site,
            module: 'organization',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('张三'), findsOneWidget);
      expect(find.text('消控室值班员'), findsOneWidget);
      expect(find.text('实战联系人'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('已发布资料隐藏原文出处但地图保留查看入口，并走鉴权瓦片', (tester) async {
      final harness = _FakeKeySiteHarness();
      addTearDown(harness.dispose);
      final attachment = <String, dynamic>{
        'id': 'map',
        'filename': '合成分区图.pdf',
        'metadata': <String, dynamic>{
          'pages': 2,
          'mapPages': <String, dynamic>{
            '1': const <String, dynamic>{
              'width': 256,
              'height': 256,
              'maxZoom': 0,
            },
            '2': const <String, dynamic>{
              'width': 256,
              'height': 256,
              'maxZoom': 0,
            },
          },
        },
      };
      final site = KeySiteVersion(
        siteId: 'one',
        version: 1,
        latestVersion: 1,
        publishedAt: 1,
        active: true,
        profile: const <String, dynamic>{'name': '合成单位'},
        content: const <String, List<KeySiteEntry>>{
          'cards': <KeySiteEntry>[
            KeySiteEntry(
              title: '已核对风险',
              body: '只展示核对后的正文',
              sources: <KeySiteSource>[
                KeySiteSource(
                  attachmentId: 'map',
                  page: 1,
                  paragraph: '不应展示的段落',
                ),
              ],
            ),
          ],
          'maps': <KeySiteEntry>[
            KeySiteEntry(
              title: '合成分区图',
              sources: <KeySiteSource>[
                KeySiteSource(attachmentId: 'map', page: 2),
              ],
            ),
          ],
        },
        attachments: <Map<String, dynamic>>[attachment],
      );
      harness.fixture = site;

      await tester.pumpWidget(
        _wrapDs(
          KeySiteModulePage(
            gateway: harness.gateway,
            site: site,
            module: 'cards',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('只展示核对后的正文'), findsOneWidget);
      expect(find.textContaining('原文出处'), findsNothing);
      expect(find.textContaining('不应展示的段落'), findsNothing);

      await tester.pumpWidget(
        _wrapDs(
          KeySiteModulePage(
            gateway: harness.gateway,
            site: site,
            module: 'maps',
            incidentId: 'inc-1',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('查看地图'), findsOneWidget);

      await tester.tap(find.text('查看地图'));
      await tester.pumpAndSettle();
      expect(harness.resources, contains('maps/2/tiles/0/0/0.jpg'));
      expect(harness.resources.where((r) => r.startsWith('pages/')), isEmpty);

      await tester.tap(find.byTooltip('上一页'));
      await tester.pumpAndSettle();
      expect(harness.resources, contains('maps/1/tiles/0/0/0.jpg'));

      await tester.tap(find.text('恢复全图'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      harness.revoke();
      await tester.pumpAndSettle();
      expect(find.text('合成分区图.pdf'), findsNothing);
    });

    testWidgets('地图缩至全图时，加载错误和重试位于像素变换之外且触控高度 >= 48dp', (
      tester,
    ) async {
      final harness = _FakeKeySiteHarness()..failImages = true;
      addTearDown(harness.dispose);
      final attachment = <String, dynamic>{
        'id': 'map',
        'filename': '合成大图.pdf',
        'metadata': <String, dynamic>{
          'pages': 1,
          'mapPages': <String, dynamic>{
            '1': const <String, dynamic>{
              'width': 6000,
              'height': 3000,
              'maxZoom': 5,
            },
          },
        },
      };
      final site = KeySiteVersion(
        siteId: 'one',
        version: 1,
        latestVersion: 1,
        publishedAt: 1,
        active: true,
        profile: const <String, dynamic>{'name': '合成单位'},
        content: const <String, List<KeySiteEntry>>{},
        attachments: <Map<String, dynamic>>[attachment],
      );
      harness.fixture = site;

      await tester.pumpWidget(
        _wrapDs(
          KeySiteDocumentPage(
            gateway: harness.gateway,
            site: site,
            attachment: attachment,
            map: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('网络未连接'), findsOneWidget);
      final banner = find.byKey(const ValueKey<String>('key-site-map-error-banner'));
      expect(banner, findsOneWidget);
      // 错误横幅不在 InteractiveViewer 子树内部
      expect(
        find.descendant(of: find.byType(InteractiveViewer), matching: banner),
        findsNothing,
      );

      final retryBtn = find.widgetWithText(CommandButton, '重试地图');
      expect(tester.getSize(retryBtn).height, greaterThanOrEqualTo(48));

      final before = harness.resources.length;
      harness.failImages = false;
      await tester.tap(retryBtn);
      await tester.pumpAndSettle();
      expect(harness.resources.length, greaterThan(before));
      expect(find.text('重试地图'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('360dp @ 130% 字体缩放双主题零溢出门禁', () {
    testWidgets('列表页、详情页、模块页在 360dp @ 130% 昼白与暗曜均零溢出', (tester) async {
      tester.view.physicalSize = const Size(360, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final harness = _FakeKeySiteHarness();
      addTearDown(harness.dispose);

      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          _wrapDs(
            KeySitesPage(gateway: harness.gateway),
            brightness: brightness,
            textScale: 1.3,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('合成单位'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(
          _wrapDs(
            KeySiteDetailPage(
              gateway: harness.gateway,
              siteId: 'one',
              version: 1,
            ),
            brightness: brightness,
            textScale: 1.3,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('作战信息卡'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(
          _wrapDs(
            KeySiteModulePage(
              gateway: harness.gateway,
              site: _sampleSite(),
              module: 'plans',
            ),
            brightness: brightness,
            textScale: 1.3,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('预案目录'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });

    test('KeySiteSummary.fromJson 安全解析 panoramaCount 含缺省与非法值', () {
      expect(
        KeySiteSummary.fromJson(const <String, dynamic>{
          'id': 's0',
          'name': '无字段单位',
        }).panoramaCount,
        0,
      );
      expect(
        KeySiteSummary.fromJson(const <String, dynamic>{
          'id': 's-null',
          'name': '空值单位',
          'panoramaCount': null,
        }).panoramaCount,
        0,
      );
      expect(
        KeySiteSummary.fromJson(const <String, dynamic>{
          'id': 's-neg',
          'name': '负数单位',
          'panoramaCount': -3,
        }).panoramaCount,
        0,
      );
      expect(
        KeySiteSummary.fromJson(const <String, dynamic>{
          'id': 's-bad',
          'name': '非法字符串单位',
          'panoramaCount': 'not-a-number',
        }).panoramaCount,
        0,
      );
      expect(
        KeySiteSummary.fromJson(const <String, dynamic>{
          'id': 's-num',
          'name': '多机位单位',
          'panoramaCount': 3,
        }).panoramaCount,
        3,
      );
      expect(
        KeySiteSummary.fromJson(const <String, dynamic>{
          'id': 's-str',
          'name': '字符串数字单位',
          'panoramaCount': '2',
        }).panoramaCount,
        2,
      );
      expect(
        KeySiteSummary.fromJson(const <String, dynamic>{
          'id': 's-snake',
          'name': '下划线兼容单位',
          'panorama_count': 4,
        }).panoramaCount,
        4,
      );
    });

    testWidgets('列表页 360° 全景徽标按 panoramaCount 显隐，360dp @ 130% 双主题零溢出', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final harness = _FakeKeySiteHarness();
      addTearDown(harness.dispose);
      harness.sitesList = <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'site-0',
          'name': '无全景重点单位',
          'address': '示例路 1 号',
          'district': '东区',
          'site_type': '化工企业',
          'published_version': 1,
          'panoramaCount': 0,
        },
        <String, dynamic>{
          'id': 'site-1',
          'name': '单机位全景重点单位超长名称验证截断不溢出',
          'address': '示例高新区应急产业大道 108 号综合厂区',
          'district': '东区',
          'site_type': '化工企业',
          'published_version': 2,
          'panoramaCount': 1,
        },
        <String, dynamic>{
          'id': 'site-3',
          'name': '多机位全景重点单位',
          'address': '示例路 88 号',
          'district': '东区',
          'site_type': '化工企业',
          'published_version': 3,
          'panoramaCount': 3,
        },
      ];

      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          _wrapDs(
            KeySitesPage(gateway: harness.gateway),
            brightness: brightness,
            textScale: 1.3,
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('key-site-pano-badge-site-0')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('key-site-pano-badge-site-1')),
          findsOneWidget,
        );
        expect(find.text('360° 全景'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('key-site-pano-badge-site-3')),
          findsOneWidget,
        );
        expect(find.text('360° · 3'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('单位简介与防排烟/气体灭火卡片渲染', () {
    testWidgets('KeySiteDetailContent 有 profile.summary 时展示单位简介，无简介时不展示', (tester) async {
      final withoutSummary = _sampleSite();
      await tester.pumpWidget(
        _wrapDs(
          Scaffold(
            body: KeySiteDetailContent(
              site: withoutSummary,
              onOpenModule: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('单位简介'), findsNothing);

      final withSummary = KeySiteVersion(
        siteId: withoutSummary.siteId,
        version: withoutSummary.version,
        latestVersion: withoutSummary.latestVersion,
        active: withoutSummary.active,
        profile: <String, dynamic>{
          ...withoutSummary.profile,
          'summary': '示例化工厂主营精细化工溶剂储存与分装，分为南北两个生产罐区。',
        },
        content: withoutSummary.content,
        attachments: withoutSummary.attachments,
        publishedAt: withoutSummary.publishedAt,
      );
      await tester.pumpWidget(
        _wrapDs(
          Scaffold(
            body: KeySiteDetailContent(
              site: withSummary,
              onOpenModule: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('单位简介'), findsOneWidget);
      expect(find.text('示例化工厂主营精细化工溶剂储存与分装，分为南北两个生产罐区。'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('供水与固定设施卡片正确渲染 smokeExhaust 与 gasExtinguishing 字段', (tester) async {
      final base = _sampleSite();
      final siteWithFireSystems = KeySiteVersion(
        siteId: base.siteId,
        version: base.version,
        latestVersion: base.latestVersion,
        active: base.active,
        profile: base.profile,
        content: <String, List<KeySiteEntry>>{
          ...base.content,
          'cards': <KeySiteEntry>[
            const KeySiteEntry(
              kind: 'waterAndFireSystem',
              title: '供水与固定设施',
              body: '',
              fields: <String, String>{
                'fireAlarm': '有',
                'smokeExhaust': '有（屋顶机械排烟）',
                'gasExtinguishing': '无',
              },
              sources: <KeySiteSource>[],
            ),
          ],
        },
        attachments: base.attachments,
        publishedAt: base.publishedAt,
      );

      final harness = _FakeKeySiteHarness()..fixture = siteWithFireSystems;
      addTearDown(harness.dispose);

      await tester.pumpWidget(
        _wrapDs(
          KeySiteModulePage(
            gateway: harness.gateway,
            site: siteWithFireSystems,
            module: 'cards',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('防排烟系统', findRichText: true), findsOneWidget);
      expect(find.textContaining('有（屋顶机械排烟）', findRichText: true), findsOneWidget);
      expect(find.textContaining('气体灭火系统', findRichText: true), findsOneWidget);
      expect(find.textContaining('无', findRichText: true), findsAtLeastNWidgets(1));
      expect(tester.takeException(), isNull);
    });
  });
}
