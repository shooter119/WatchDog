import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:watchdog/design_system/design_system.dart';
import 'package:watchdog/features/key_sites/data/models/key_site_panorama.dart';
import 'package:watchdog/features/key_sites/data/models/key_sites.dart';
import 'package:watchdog/features/key_sites/ui/key_site_detail_page.dart';
import 'package:watchdog/features/key_sites/ui/key_site_gate.dart';
import 'package:watchdog/features/key_sites/ui/key_site_module_page.dart';
import 'package:watchdog/features/key_sites/ui/key_site_panorama_page.dart';
import 'package:watchdog/services/key_site_recents.dart';

KeySiteVersion _siteWithPanoramas({
  bool includePanoramas = true,
  bool includeFlatMap = false,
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
        if (includeFlatMap)
          const KeySiteEntry(
            title: '厂区总平面图',
            sources: <KeySiteSource>[
              KeySiteSource(attachmentId: 'flat-1', page: 1),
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

  final KeySiteVersion site;
  String baseUrl;
  String sessionToken = 'tok_test_123';
  bool allowed = true;
  final List<Uri> launchedUris = <Uri>[];
  final KeySiteRecents recents = KeySiteRecents();

  late final KeySiteGateway gateway = KeySiteGateway(
    accessListenable: this,
    canReadKeySites: () => allowed,
    readProtectedDataEpoch: () => 0,
    readServerBaseUrl: () => baseUrl,
    readClientIdentity: () => this,
    readSessionToken: () => sessionToken,
    launchExternalUrl: (Uri uri) async {
      launchedUris.add(uri);
      return true;
    },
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
      );
      final scenes = extractKeySitePanoramas(site);
      expect(scenes.length, 2);
      expect(scenes[0].attachmentId, 'pano-1');
      expect(scenes[0].label, '北门机位');
      expect(scenes[0].width, 8192);
      expect(scenes[1].attachmentId, 'pano-2');
      expect(scenes[1].label, '罐区东侧');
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
      expect(
        buildKeySitePanoramaUri(
          serverBaseUrl: 'javascript:alert(1)',
          siteId: 's',
          version: 1,
        ),
        isNull,
      );
      expect(
        buildKeySitePanoramaUri(
          serverBaseUrl: 'file:///etc/passwd',
          siteId: 's',
          version: 1,
        ),
        isNull,
      );
      expect(
        buildKeySitePanoramaUri(
          serverBaseUrl: 'data:text/html,<script>',
          siteId: 's',
          version: 1,
        ),
        isNull,
      );
      expect(
        buildKeySitePanoramaUri(
          serverBaseUrl: '',
          siteId: 's',
          version: 1,
        ),
        isNull,
      );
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

  group('详情页与地图模块页 360° 全景入口展示', () {
    testWidgets('有 360° 全景时详情页展示快捷入口卡片，无全景时自动隐藏', (tester) async {
      var opened = false;
      final withPano = _siteWithPanoramas(includePanoramas: true);

      await tester.pumpWidget(
        _wrap(
          Scaffold(
            body: KeySiteDetailContent(
              site: withPano,
              onOpenModule: (_) {},
              onOpenPanorama: () => opened = true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final card = find.byKey(
        const ValueKey<String>('key-site-panorama-entry-card'),
      );
      expect(card, findsOneWidget);
      expect(find.text('360° 全景漫游'), findsOneWidget);
      expect(find.text('2 个机位'), findsOneWidget);
      expect(tester.getSize(card).height, greaterThanOrEqualTo(56));

      await tester.tap(card);
      await tester.pump();
      expect(opened, isTrue);

      // 无全景数据时隐藏入口
      final withoutPano = _siteWithPanoramas(includePanoramas: false);
      await tester.pumpWidget(
        _wrap(
          Scaffold(
            body: KeySiteDetailContent(
              site: withoutPano,
              onOpenModule: (_) {},
              onOpenPanorama: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(card, findsNothing);
    });

    testWidgets('地图模块页按附件类型自动区分「查看 360° 全景」与「查看地图」', (tester) async {
      final site = _siteWithPanoramas(
        includePanoramas: true,
        includeFlatMap: true,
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

      expect(find.text('查看 360° 全景 · 北门机位'), findsOneWidget);
      expect(find.text('查看 360° 全景 · 罐区东侧'), findsOneWidget);
      expect(find.text('查看地图'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('360dp @ 130% 字体缩放双主题下全景入口卡片零溢出', (tester) async {
      tester.view.physicalSize = const Size(360, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final site = _siteWithPanoramas(includePanoramas: true);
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
        expect(find.text('360° 全景漫游'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('KeySitePanoramaPage 内嵌视图、全屏、浏览器兜底与权限撤销', () {
    testWidgets('正常加载内嵌全景、支持全屏切换与外链浏览器兜底，权限撤销立即销毁', (
      tester,
    ) async {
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

      // 模拟加载完成
      capturedBridge?.call('pageFinished', const <String, dynamic>{});
      await tester.pumpAndSettle();

      // 浏览器兜底按钮
      await tester.tap(
        find.byKey(const ValueKey<String>('key-site-pano-browser-btn')),
      );
      await tester.pumpAndSettle();
      expect(harness.launchedUris.length, 1);
      expect(harness.launchedUris.single.scheme, 'https');
      expect(harness.launchedUris.single.path, '/admin/pano.html');

      // 沉浸全屏切换
      await tester.tap(
        find.byKey(const ValueKey<String>('key-site-pano-fullscreen-btn')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('key-site-pano-exit-fullscreen-btn')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('key-site-pano-exit-fullscreen-btn')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('key-site-pano-fullscreen-btn')),
        findsOneWidget,
      );

      // 加载错误时提供重试与浏览器兜底
      capturedBridge?.call('loadError', const <String, dynamic>{
        'message': 'WebGL 初始化失败',
      });
      await tester.pumpAndSettle();
      expect(find.textContaining('WebGL 初始化失败'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('key-site-pano-error-browser-btn')),
        findsOneWidget,
      );

      // 认证撤销立即销毁全景视图
      harness.revoke();
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('fake-pano-surface')),
        findsNothing,
      );
      expect(find.textContaining('仅已认证'), findsOneWidget);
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
      expect(harness.launchedUris, isEmpty);
    });
  });
}
