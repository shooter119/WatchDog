import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:watchdog/design_system/design_system.dart';
import 'package:watchdog/features/key_sites/data/models/key_site_panorama.dart';
import 'package:watchdog/features/key_sites/data/models/key_sites.dart';
import 'package:watchdog/features/key_sites/ui/key_site_detail_page.dart';
import 'package:watchdog/features/key_sites/ui/key_site_gate.dart';
import 'package:watchdog/features/key_sites/ui/key_site_module_page.dart';
import 'package:watchdog/features/key_sites/ui/key_site_panorama_list_page.dart';
import 'package:watchdog/features/key_sites/ui/key_site_panorama_page.dart';
import 'package:watchdog/services/key_site_recents.dart';

KeySiteVersion _siteWithPanoramas({
  bool includePanoramas = true,
  bool includeFlatMap = false,
  bool includeProcessingPano = false,
  bool includeMixedMapEntry = false,
}) {
  return KeySiteVersion(
    siteId: 'site-360',
    version: 3,
    latestVersion: 3,
    publishedAt: DateTime(2026, 10, 1, 9, 30).millisecondsSinceEpoch,
    active: true,
    profile: const <String, dynamic>{
      'name': '示例储罐区单位',
      'address': '示例路 119 号',
      'district': '东区',
      'site_type': '化工企业',
    },
    content: <String, List<KeySiteEntry>>{
      'maps': <KeySiteEntry>[
        if (includePanoramas)
          const KeySiteEntry(
            title: '厂区航拍全景漫游',
            fields: <String, String>{'area': '主装置区', 'capturedAt': '2026-09'},
            sources: <KeySiteSource>[
              KeySiteSource(
                attachmentId: 'pano-1',
                page: 1,
                paragraph: '北门机位',
              ),
              KeySiteSource(
                attachmentId: 'pano-2',
                page: 1,
                paragraph: '罐区东侧',
              ),
            ],
          ),
        if (includeProcessingPano)
          const KeySiteEntry(
            title: '新建航拍全景',
            sources: <KeySiteSource>[
              KeySiteSource(
                attachmentId: 'pano-processing',
                page: 1,
                paragraph: '南门机位',
              ),
              KeySiteSource(
                attachmentId: 'pano-failed',
                page: 1,
                paragraph: '西侧机位',
              ),
            ],
          ),
        if (includeFlatMap)
          const KeySiteEntry(
            title: '厂区总平面图',
            sources: <KeySiteSource>[
              KeySiteSource(attachmentId: 'flat-1', page: 1),
            ],
          ),
        if (includeMixedMapEntry)
          const KeySiteEntry(
            title: '综合平面与航拍图集',
            sources: <KeySiteSource>[
              KeySiteSource(attachmentId: 'flat-1', page: 1),
              KeySiteSource(
                attachmentId: 'pano-1',
                page: 1,
                paragraph: '北门机位',
              ),
            ],
          ),
      ],
    },
    attachments: <Map<String, dynamic>>[
      if (includePanoramas) ...<Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'pano-1',
          'module': 'maps',
          'filename': 'north.jpg',
          'mime': 'image/jpeg',
          'metadata': <String, dynamic>{
            'width': 8192,
            'height': 4096,
            'panorama': <String, dynamic>{
              'type': 'equirectangular',
              'width': 8192,
              'height': 4096,
              'hfov': 105,
            },
          },
        },
        <String, dynamic>{
          'id': 'pano-2',
          'module': 'maps',
          'filename': 'east.jpg',
          'mime': 'image/jpeg',
          'metadata': <String, dynamic>{
            'width': 4096,
            'height': 2048,
            'panorama': true,
          },
        },
      ],
      if (includeProcessingPano) ...<Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'pano-processing',
          'module': 'maps',
          'filename': 'south.jpg',
          'status': 'processing',
          'metadata': <String, dynamic>{'panorama': true},
        },
        <String, dynamic>{
          'id': 'pano-failed',
          'module': 'maps',
          'filename': 'broken.jpg',
          'status': 'failed',
          'metadata': <String, dynamic>{'panorama': true},
        },
      ],
      if (includeFlatMap)
        <String, dynamic>{
          'id': 'flat-1',
          'module': 'maps',
          'filename': 'plan.pdf',
          'metadata': <String, dynamic>{
            'pages': 1,
            'mapPages': <String, dynamic>{
              '1': const <String, dynamic>{
                'width': 256,
                'height': 256,
                'maxZoom': 0,
              },
            },
          },
        },
    ],
  );
}

class _PanoHarness extends ChangeNotifier {
  _PanoHarness({
    required this.site,
    this.baseUrl = 'https://api.example.test',
  });

  KeySiteVersion site;
  String baseUrl;
  String sessionToken = 'tok_test_123';
  bool allowed = true;
  int epoch = 0;
  final KeySiteRecents recents = KeySiteRecents();

  late final KeySiteGateway gateway = KeySiteGateway(
    accessListenable: this,
    canReadKeySites: () => allowed,
    readProtectedDataEpoch: () => epoch,
    readServerBaseUrl: () => baseUrl,
    readClientIdentity: () => this,
    readSessionToken: () => sessionToken,
    recents: recents,
    keySiteAccess: () async => const <String, dynamic>{
      'unitId': 'u1',
      'memberId': 'm1',
    },
    keySiteFilters: () async => const <String, dynamic>{},
    fetchKeySites: ({
      String search = '',
      String district = '',
      String type = '',
      int offset = 0,
    }) async => const <String, dynamic>{'sites': <dynamic>[], 'hasMore': false},
    fetchRecentKeySites: (_) async => const <KeySiteSummary>[],
    fetchKeySite: (_, {int? version, String? incident}) async => site,
    fetchKeySiteImage: (_, __, ___, {required String resource, String? incident}) async =>
        Uint8List(0),
  );

  void revoke() {
    allowed = false;
    epoch++;
    notifyListeners();
  }

  void bumpEpochWithSite(KeySiteVersion nextSite) {
    site = nextSite;
    epoch++;
    notifyListeners();
  }
}

Widget _wrap(
  Widget child, {
  Brightness brightness = Brightness.light,
  double textScale = 1.0,
}) {
  return MaterialApp(
    theme: buildCommandTheme(brightness),
    builder: (context, inner) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(textScale),
        disableAnimations: true,
      ),
      child: inner!,
    ),
    home: child,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('360° 全景场景解析与 URL 安全校验', () {
    test('extractKeySitePanoramas 正确过滤失败与非全景附件并保留顺序与标签', () {
      final site = _siteWithPanoramas(
        includePanoramas: true,
        includeFlatMap: true,
        includeProcessingPano: true,
      );
      final scenes = extractKeySitePanoramas(site);
      expect(scenes.length, 2);
      expect(scenes[0].attachmentId, 'pano-1');
      expect(scenes[0].label, '北门机位');
      expect(scenes[0].groupTitle, '厂区航拍全景漫游');
      expect(scenes[0].width, 8192);
      expect(scenes[0].resolutionLabel, '8192×4096');
      expect(scenes[0].isReady, isTrue);
      expect(scenes[1].attachmentId, 'pano-2');
      expect(scenes[1].label, '罐区东侧');

      final allScenes = extractKeySitePanoramas(site, includeUnavailable: true);
      expect(allScenes.length, 4);
      expect(allScenes[2].attachmentId, 'pano-processing');
      expect(allScenes[2].isProcessing, isTrue);
      expect(allScenes[2].isReady, isFalse);
      expect(allScenes[3].attachmentId, 'pano-failed');
      expect(allScenes[3].isFailed, isTrue);
      expect(allScenes[3].isReady, isFalse);

      // 仅关联全景附件的地图条目可被精准识别过滤
      final mapEntries = site.content['maps']!;
      expect(isKeySitePanoramaOnlyMapEntry(site, mapEntries[0]), isTrue);
      expect(isKeySitePanoramaOnlyMapEntry(site, mapEntries[1]), isTrue);
      expect(isKeySitePanoramaOnlyMapEntry(site, mapEntries[2]), isFalse);
    });

    test('防御性解析字符串宽高、拒绝空串/0 假值 panorama、支持孤立全景与显式 :443/:80 端口规范化', () {
      final edgeSite = KeySiteVersion(
        siteId: 'edge-1',
        version: 1,
        latestVersion: 1,
        publishedAt: 1,
        active: true,
        profile: const <String, dynamic>{'name': '边界测试单位'},
        content: const <String, List<KeySiteEntry>>{},
        attachments: const <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'str-dims',
            'filename': 'orphan_aerial.jpg',
            'metadata': <String, dynamic>{
              'width': '8192',
              'height': '4096',
              'panorama': <String, dynamic>{
                'width': '6000',
                'height': '3000',
              },
            },
          },
          <String, dynamic>{
            'id': 'empty-str-pano',
            'filename': 'bad1.jpg',
            'metadata': <String, dynamic>{'panorama': ''},
          },
          <String, dynamic>{
            'id': 'zero-pano',
            'filename': 'bad2.jpg',
            'metadata': <String, dynamic>{'panorama': 0},
          },
          <String, dynamic>{
            'id': 'false-pano',
            'filename': 'bad3.jpg',
            'metadata': <String, dynamic>{'panorama': false},
          },
        ],
      );

      final scenes = extractKeySitePanoramas(edgeSite);
      expect(scenes.length, 1);
      expect(scenes.single.attachmentId, 'str-dims');
      expect(scenes.single.label, 'orphan_aerial');
      expect(scenes.single.width, 6000);
      expect(scenes.single.height, 3000);

      // 显式默认端口 443 / 80 剥离与自定义端口保留
      expect(
        panoramaOriginOf(Uri.parse('https://fireman119.xyz:443/admin/pano.html')),
        'https://fireman119.xyz',
      );
      expect(
        panoramaOriginOf(Uri.parse('http://127.0.0.1:80/admin/pano.html')),
        'http://127.0.0.1',
      );
      expect(
        panoramaOriginOf(Uri.parse('https://fireman119.xyz:8443/admin/pano.html')),
        'https://fireman119.xyz:8443',
      );
    });

    test('无全景数据时 extractKeySitePanoramas 返回空列表', () {
      final site = _siteWithPanoramas(
        includePanoramas: false,
        includeFlatMap: true,
      );
      expect(extractKeySitePanoramas(site), isEmpty);
    });

    test('buildKeySitePanoramaUri 生成标准 App 全景链接并拒绝非 http/https 协议注入', () {
      final uri = buildKeySitePanoramaUri(
        serverBaseUrl: 'https://fireman119.xyz',
        siteId: 'site-1',
        version: 2,
        attachmentId: 'pano-1',
        incidentId: 'inc-9',
        sessionToken: 'abc+123',
      );
      expect(uri, isNotNull);
      expect(uri!.scheme, 'https');
      expect(uri.host, 'fireman119.xyz');
      expect(uri.path, '/admin/pano.html');
      expect(uri.queryParameters['mode'], 'app');
      expect(uri.queryParameters['siteId'], 'site-1');
      expect(uri.queryParameters['version'], '2');
      expect(uri.queryParameters['attachmentId'], 'pano-1');
      expect(uri.queryParameters['incidentId'], 'inc-9');
      expect(uri.fragment, 'token=abc%2B123');
      expect(panoramaOriginOf(uri), 'https://fireman119.xyz');

      // 防协议注入与非法地址
      for (final bad in const <String>[
        'javascript:alert(1)',
        'file:///etc/passwd',
        'data:text/html,<script>',
        'intent://scan/#Intent;end',
        '',
      ]) {
        expect(
          buildKeySitePanoramaUri(
            serverBaseUrl: bad,
            siteId: 's',
            version: 1,
          ),
          isNull,
        );
      }
      expect(
        buildKeySitePanoramaUri(
          serverBaseUrl: 'https://fireman119.xyz',
          siteId: 's',
          version: 0,
        ),
        isNull,
      );
    });
  });

  group('详情页独立小图标入口、地图模块去全景化与多影像选择清单页', () {
    testWidgets('详情页移除顶部宽卡片，在模块网格以一致小图标展示「360° 全景」及数量，地图计数排除纯全景条目', (
      tester,
    ) async {
      var opened = false;
      final withPanoOnly = _siteWithPanoramas(
        includePanoramas: true,
        includeFlatMap: false,
      );

      await tester.pumpWidget(
        _wrap(
          Scaffold(
            body: KeySiteDetailContent(
              site: withPanoOnly,
              onOpenModule: (_) {},
              onOpenPanorama: () => opened = true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 顶部独立宽横幅卡片已彻底移除
      expect(
        find.byKey(const ValueKey<String>('key-site-panorama-entry-card')),
        findsNothing,
      );
      expect(find.text('360° 全景漫游'), findsNothing);

      // 模块网格内以一致小图标呈现「360° 全景」
      final panoTile = find.byKey(
        const ValueKey<String>('key-site-module-panorama'),
      );
      final mapsTile = find.byKey(
        const ValueKey<String>('key-site-module-maps'),
      );
      expect(panoTile, findsOneWidget);
      expect(mapsTile, findsOneWidget);
      expect(
        find.descendant(of: panoTile, matching: find.text('360° 全景')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: panoTile, matching: find.text('2 个全景影像')),
        findsOneWidget,
      );
      // 地图模块仅含全景条目时，计数为 0（显示「暂无资料」）
      expect(
        find.descendant(of: mapsTile, matching: find.text('暂无资料')),
        findsOneWidget,
      );
      // 尺寸与同网格其他模块完全一致
      expect(tester.getSize(panoTile).width, closeTo(tester.getSize(mapsTile).width, 0.5));
      expect(tester.getSize(panoTile).height, greaterThanOrEqualTo(76));

      await tester.tap(panoTile);
      await tester.pump();
      expect(opened, isTrue);

      // 含 1 张平面图 + 0 张全景时：地图显示 1 项，360° 全景显示暂无资料（与空模块一致）
      final flatOnly = _siteWithPanoramas(
        includePanoramas: false,
        includeFlatMap: true,
      );
      await tester.pumpWidget(
        _wrap(
          Scaffold(
            body: KeySiteDetailContent(
              site: flatOnly,
              onOpenModule: (_) {},
              onOpenPanorama: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: mapsTile, matching: find.text('1 项已核对资料')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: panoTile, matching: find.text('暂无资料')),
        findsOneWidget,
      );
    });

    testWidgets('地图模块页完全移除 360° 全景入口与纯全景条目，仅保留平面图查看按钮', (
      tester,
    ) async {
      final site = _siteWithPanoramas(
        includePanoramas: true,
        includeFlatMap: true,
        includeProcessingPano: true,
        includeMixedMapEntry: true,
      );
      final harness = _PanoHarness(site: site);
      addTearDown(harness.dispose);

      await tester.pumpWidget(
        _wrap(
          KeySiteModulePage(
            gateway: harness.gateway,
            site: site,
            module: 'maps',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 纯全景条目与所有 360° 全景按钮均不再出现
      expect(find.textContaining('360° 全景'), findsNothing);
      expect(find.text('厂区航拍全景漫游'), findsNothing);
      expect(find.text('新建航拍全景'), findsNothing);
      // 平面地图与混合条目中的平面图按钮正常保留（共 2 个「查看地图」）
      expect(find.text('厂区总平面图'), findsOneWidget);
      expect(find.text('综合平面与航拍图集'), findsOneWidget);
      expect(find.text('查看地图'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('地图模块仅含 360° 全景且无平面图时正常显示空态', (tester) async {
      final site = _siteWithPanoramas(
        includePanoramas: true,
        includeFlatMap: false,
        includeProcessingPano: true,
      );
      final harness = _PanoHarness(site: site);
      addTearDown(harness.dispose);

      await tester.pumpWidget(
        _wrap(
          KeySiteModulePage(
            gateway: harness.gateway,
            site: site,
            module: 'maps',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('暂无资料'), findsOneWidget);
      expect(find.textContaining('360° 全景'), findsNothing);
      expect(find.text('查看地图'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('点击「360° 全景」小图标进入多影像选择清单，点选指定影像以对应 initialAttachmentId 打开', (
      tester,
    ) async {
      final site = _siteWithPanoramas(
        includePanoramas: true,
        includeFlatMap: true,
        includeProcessingPano: true,
      );
      final harness = _PanoHarness(site: site);
      addTearDown(harness.dispose);

      KeySitePanoramaSurfaceController? capturedCtrl;
      var readyFired = false;

      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (context) => Scaffold(
              body: KeySiteDetailContent(
                site: site,
                onOpenModule: (_) {},
                onOpenPanorama: () {
                  Navigator.push<void>(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => KeySitePanoramaListPage(
                        gateway: harness.gateway,
                        site: site,
                        incidentId: 'inc-88',
                        panoramaSurfaceBuilder: (ctx, ctrl, onReady, onBridge) {
                          capturedCtrl = ctrl;
                          ctrl.attach(
                            onLoadUrl: (_, __) async {},
                            onReload: () async {},
                          );
                          if (!readyFired) {
                            readyFired = true;
                            WidgetsBinding.instance.addPostFrameCallback(
                              (_) => onReady(),
                            );
                          }
                          return const ColoredBox(
                            key: ValueKey<String>('fake-pano-surface-from-list'),
                            color: Colors.black,
                          );
                        },
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 从详情页点击「360° 全景」模块小图标进入清单页
      await tester.tap(
        find.byKey(const ValueKey<String>('key-site-module-panorama')),
      );
      await tester.pumpAndSettle();

      expect(find.text('360° 全景影像'), findsOneWidget);
      expect(find.text('北门机位'), findsOneWidget);
      expect(find.text('罐区东侧'), findsOneWidget);
      expect(find.text('南门机位'), findsOneWidget);
      expect(find.text('西侧机位'), findsOneWidget);
      expect(find.text('8192×4096'), findsOneWidget);
      expect(find.text('4096×2048'), findsOneWidget);
      expect(find.text('可查看'), findsNWidgets(2));
      expect(find.text('处理中'), findsOneWidget);
      expect(find.text('处理失败'), findsOneWidget);

      // 点选处理中/失败项不发生跳转与崩溃
      await tester.tap(
        find.byKey(const ValueKey<String>('key-site-pano-item-pano-processing')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('fake-pano-surface-from-list')),
        findsNothing,
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('key-site-pano-item-pano-failed')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('fake-pano-surface-from-list')),
        findsNothing,
      );

      // 点选第 2 条已就绪影像「罐区东侧」，进入 KeySitePanoramaPage 并定位至 pano-2
      await tester.tap(
        find.byKey(const ValueKey<String>('key-site-pano-item-pano-2')),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump();

      expect(
        find.byKey(const ValueKey<String>('fake-pano-surface-from-list')),
        findsOneWidget,
      );
      expect(capturedCtrl?.lastLoadedUrl, contains('attachmentId=pano-2'));
      expect(capturedCtrl?.lastLoadedUrl, contains('incidentId=inc-88'));
      expect(capturedCtrl?.lastAllowedOrigin, 'https://api.example.test');
      expect(tester.takeException(), isNull);
    });

    testWidgets('全景影像选择清单页支持空态展示与 KeySiteGate 撤权即时销毁', (
      tester,
    ) async {
      final emptySite = _siteWithPanoramas(
        includePanoramas: false,
        includeFlatMap: true,
      );
      final emptyHarness = _PanoHarness(site: emptySite);
      addTearDown(emptyHarness.dispose);

      await tester.pumpWidget(
        _wrap(
          KeySitePanoramaListPage(
            gateway: emptyHarness.gateway,
            site: emptySite,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('暂无 360° 全景影像'), findsOneWidget);

      // 有全景时触发撤权，清单页立即销毁
      final fullSite = _siteWithPanoramas(includePanoramas: true);
      final authHarness = _PanoHarness(site: fullSite);
      addTearDown(authHarness.dispose);

      await tester.pumpWidget(
        _wrap(
          KeySitePanoramaListPage(
            gateway: authHarness.gateway,
            site: fullSite,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('北门机位'), findsOneWidget);

      authHarness.revoke();
      await tester.pumpAndSettle();
      expect(find.text('北门机位'), findsNothing);
      expect(find.textContaining('仅已认证'), findsOneWidget);
    });

    testWidgets('360dp @ 130% 字体缩放双主题下详情页小图标网格与全景清单页零溢出', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final site = _siteWithPanoramas(
        includePanoramas: true,
        includeFlatMap: true,
        includeProcessingPano: true,
      );
      final harness = _PanoHarness(site: site);
      addTearDown(harness.dispose);

      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          _wrap(
            Scaffold(
              body: KeySiteDetailContent(
                site: site,
                onOpenModule: (_) {},
                onOpenPanorama: () {},
              ),
            ),
            brightness: brightness,
            textScale: 1.3,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('360° 全景'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(
          _wrap(
            KeySitePanoramaListPage(
              gateway: harness.gateway,
              site: site,
            ),
            brightness: brightness,
            textScale: 1.3,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('360° 全景影像'), findsOneWidget);
        expect(find.text('北门机位'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('KeySitePanoramaPage 内嵌视图、全屏恢复、无外链传令牌与权限撤销', () {
    testWidgets('严禁暴露外链传令牌入口，支持全屏切换/左上角退出/撤权恢复 edgeToEdge', (
      tester,
    ) async {
      final uiModes = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'SystemChrome.setEnabledSystemUIMode') {
              uiModes.add(call.arguments.toString());
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      final site = _siteWithPanoramas(includePanoramas: true);
      final harness = _PanoHarness(site: site);
      addTearDown(harness.dispose);

      KeySitePanoramaSurfaceController? capturedCtrl;
      void Function(String, Map<String, dynamic>)? capturedBridge;
      var readyFired = false;

      await tester.pumpWidget(
        _wrap(
          KeySitePanoramaPage(
            gateway: harness.gateway,
            site: site,
            initialAttachmentId: 'pano-2',
            incidentId: 'inc-7',
            surfaceBuilder: (context, ctrl, onReady, onBridge) {
              capturedCtrl = ctrl;
              capturedBridge = onBridge;
              ctrl.attach(
                onLoadUrl: (_, __) async {},
                onReload: () async {},
              );
              if (!readyFired) {
                readyFired = true;
                WidgetsBinding.instance.addPostFrameCallback((_) => onReady());
              }
              return const ColoredBox(
                key: ValueKey<String>('fake-pano-surface'),
                color: Colors.black,
              );
            },
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump();

      expect(capturedCtrl?.lastAllowedOrigin, 'https://api.example.test');
      expect(
        capturedCtrl?.lastLoadedUrl,
        contains('/admin/pano.html?mode=app'),
      );
      expect(capturedCtrl?.lastLoadedUrl, contains('attachmentId=pano-2'));
      expect(capturedCtrl?.lastLoadedUrl, contains('incidentId=inc-7'));
      expect(capturedCtrl?.lastLoadedUrl, contains('#token=tok_test_123'));

      // 回归验证：严禁出现「在浏览器中打开」外链按钮
      expect(find.byTooltip('在浏览器中打开'), findsNothing);
      expect(find.text('在浏览器中打开'), findsNothing);

      // 加载完成
      capturedBridge?.call('pageFinished', const <String, dynamic>{});
      await tester.pumpAndSettle();

      // 进入全屏：触发 immersiveSticky，且退出全屏按钮位于左上角（避开右上角指南针）
      await tester.tap(
        find.byKey(const ValueKey<String>('key-site-pano-fullscreen-btn')),
      );
      await tester.pumpAndSettle();
      expect(uiModes.last, contains('immersiveSticky'));
      final exitBtn = find.byKey(
        const ValueKey<String>('key-site-pano-exit-fullscreen-btn'),
      );
      expect(exitBtn, findsOneWidget);
      final exitTopLeft = tester.getTopLeft(exitBtn);
      expect(exitTopLeft.dx, lessThan(100));

      // 在全屏态下触发权限撤销：立即销毁视图并恢复 edgeToEdge
      harness.revoke();
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('fake-pano-surface')),
        findsNothing,
      );
      expect(find.textContaining('仅已认证'), findsOneWidget);
      expect(uiModes.last, contains('edgeToEdge'));
    });

    testWidgets('加载错误时仅提供重试与后台提示（无浏览器传令牌），早返回空场景自动恢复 edgeToEdge', (
      tester,
    ) async {
      final uiModes = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'SystemChrome.setEnabledSystemUIMode') {
              uiModes.add(call.arguments.toString());
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      final site = _siteWithPanoramas(includePanoramas: true);
      final harness = _PanoHarness(site: site);
      addTearDown(harness.dispose);
      void Function(String, Map<String, dynamic>)? capturedBridge;
      var readyFired = false;

      await tester.pumpWidget(
        _wrap(
          KeySitePanoramaPage(
            gateway: harness.gateway,
            site: site,
            surfaceBuilder: (context, ctrl, onReady, onBridge) {
              capturedBridge = onBridge;
              ctrl.attach(
                onLoadUrl: (_, __) async {},
                onReload: () async {},
              );
              if (!readyFired) {
                readyFired = true;
                WidgetsBinding.instance.addPostFrameCallback((_) => onReady());
              }
              return const ColoredBox(color: Colors.black);
            },
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump();

      capturedBridge?.call('loadError', const <String, dynamic>{
        'message': 'WebGL 初始化失败',
      });
      await tester.pumpAndSettle();
      expect(find.textContaining('WebGL 初始化失败'), findsOneWidget);
      expect(find.textContaining('电脑端管理后台'), findsOneWidget);
      expect(find.text('在浏览器中打开'), findsNothing);

      // 进入全屏后，若版本刷新为空全景（早返回分支），必须恢复 edgeToEdge
      await tester.tap(
        find.byKey(const ValueKey<String>('key-site-pano-fullscreen-btn')),
      );
      await tester.pumpAndSettle();
      expect(uiModes.last, contains('immersiveSticky'));

      harness.bumpEpochWithSite(_siteWithPanoramas(includePanoramas: false));
      await tester.pumpAndSettle();
      expect(find.textContaining('暂无已发布的 360° 全景图'), findsOneWidget);
      expect(uiModes.last, contains('edgeToEdge'));
    });

    testWidgets('非法非 http/https 服务端地址时拒绝加载并提示错误', (tester) async {
      final site = _siteWithPanoramas(includePanoramas: true);
      final harness = _PanoHarness(
        site: site,
        baseUrl: 'javascript:alert(1)',
      );
      addTearDown(harness.dispose);
      var surfaceBuilt = false;

      await tester.pumpWidget(
        _wrap(
          KeySitePanoramaPage(
            gateway: harness.gateway,
            site: site,
            surfaceBuilder: (_, __, ___, ____) {
              surfaceBuilt = true;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(surfaceBuilt, isFalse);
      expect(find.text('全景地址无效'), findsOneWidget);
    });
  });
}
