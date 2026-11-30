import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../design_system/design_system.dart';
import '../data/models/key_site_panorama.dart';
import '../data/models/key_sites.dart';
import 'key_site_gate.dart';

/// 360° 全景原生 WebView 桥接控制器（支持单测观测加载地址与重载指令）。
class KeySitePanoramaSurfaceController {
  String? lastLoadedUrl;
  String? lastAllowedOrigin;
  int reloadCount = 0;

  Future<void> Function(String url, String allowedOrigin)? _onLoadUrl;
  Future<void> Function()? _onReload;

  void attach({
    required Future<void> Function(String url, String allowedOrigin) onLoadUrl,
    required Future<void> Function() onReload,
  }) {
    _onLoadUrl = onLoadUrl;
    _onReload = onReload;
  }

  void detach() {
    _onLoadUrl = null;
    _onReload = null;
  }

  Future<void> loadUrl(String url, String allowedOrigin) async {
    lastLoadedUrl = url;
    lastAllowedOrigin = allowedOrigin;
    final fn = _onLoadUrl;
    if (fn != null) {
      await fn(url, allowedOrigin);
    }
  }

  Future<void> reload() async {
    reloadCount++;
    final fn = _onReload;
    if (fn != null) {
      await fn();
    }
  }
}

/// 360° 全景视图构建器（便于单测在非 Android 环境下注入占位视图）。
typedef KeySitePanoramaSurfaceBuilder =
    Widget Function(
      BuildContext context,
      KeySitePanoramaSurfaceController controller,
      VoidCallback onReady,
      void Function(String type, Map<String, dynamic> data) onBridgeEvent,
    );

/// 重点单位 360° 云全景漫游页：
///
/// - 始终经由 [KeySiteGate] 与 [KeySitePublishedSnapshot] 校验成员权限，认证撤销时立即销毁 WebView；
/// - 通过 App 内嵌同源原生 WebView（`watchdog/pano_view`）直接承载自托管 Pannellum 2.5.7 渲染引擎，
///   严禁将长期 App 主会话令牌传出至系统外部浏览器；
/// - 支持沉浸全屏、物理返回键优先退出全屏以及系统栏状态可靠恢复。
class KeySitePanoramaPage extends StatelessWidget {
  const KeySitePanoramaPage({
    super.key,
    required this.gateway,
    required this.site,
    this.initialAttachmentId,
    this.incidentId,
    this.surfaceBuilder,
  });

  final KeySiteGateway gateway;
  final KeySiteVersion site;
  final String? initialAttachmentId;
  final String? incidentId;
  final KeySitePanoramaSurfaceBuilder? surfaceBuilder;

  @override
  Widget build(BuildContext context) => KeySiteGate(
    gateway: gateway,
    builder: (_) => KeySitePublishedSnapshot(
      gateway: gateway,
      site: site,
      incidentId: incidentId,
      builder: (current) => _KeySitePanoramaViewer(
        gateway: gateway,
        site: current,
        initialAttachmentId: initialAttachmentId,
        incidentId: incidentId,
        surfaceBuilder: surfaceBuilder,
      ),
    ),
  );
}

class _KeySitePanoramaViewer extends StatefulWidget {
  const _KeySitePanoramaViewer({
    required this.gateway,
    required this.site,
    this.initialAttachmentId,
    this.incidentId,
    this.surfaceBuilder,
  });

  final KeySiteGateway gateway;
  final KeySiteVersion site;
  final String? initialAttachmentId;
  final String? incidentId;
  final KeySitePanoramaSurfaceBuilder? surfaceBuilder;

  @override
  State<_KeySitePanoramaViewer> createState() => _KeySitePanoramaViewerState();
}

class _KeySitePanoramaViewerState extends State<_KeySitePanoramaViewer>
    with WidgetsBindingObserver {
  final KeySitePanoramaSurfaceController _surfaceController =
      KeySitePanoramaSurfaceController();
  bool _surfaceReady = false;
  bool _pageLoading = true;
  bool _fullscreen = false;
  bool _systemUiModified = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _restoreSystemUi();
    _surfaceController.detach();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (_fullscreen) {
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      } else if (_systemUiModified) {
        _restoreSystemUi();
      }
    } else if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      if (_systemUiModified) {
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      }
    }
  }

  void _restoreSystemUi() {
    if (!_systemUiModified && !_fullscreen) return;
    _fullscreen = false;
    _systemUiModified = false;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  Future<void> _setFullscreen(bool enable) async {
    if (_fullscreen == enable) return;
    setState(() {
      _fullscreen = enable;
      if (enable) _systemUiModified = true;
    });
    if (enable) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      _systemUiModified = false;
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  Uri? _resolveViewerUri() {
    final token = widget.gateway.readSessionToken?.call() ?? '';
    return buildKeySitePanoramaUri(
      serverBaseUrl: widget.gateway.readServerBaseUrl(),
      siteId: widget.site.siteId,
      version: widget.site.version,
      attachmentId: widget.initialAttachmentId,
      incidentId: widget.incidentId,
      sessionToken: token,
    );
  }

  void _onSurfaceReady() {
    _surfaceReady = true;
    _loadPanorama();
  }

  Future<void> _loadPanorama() async {
    final uri = _resolveViewerUri();
    final origin = panoramaOriginOf(uri);
    if (uri == null || origin == null) {
      if (!mounted) return;
      setState(() {
        _pageLoading = false;
        _loadError = '全景服务地址无效，请检查服务器配置';
      });
      return;
    }
    if (!mounted) return;
    setState(() {
      _pageLoading = true;
      _loadError = null;
    });
    try {
      await _surfaceController.loadUrl(uri.toString(), origin);
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _pageLoading = false;
        _loadError = '无法打开 360° 全景视图，请重试或通过电脑端管理后台查看（$err）';
      });
    }
  }

  void _onBridgeEvent(String type, Map<String, dynamic> data) {
    if (!mounted) return;
    switch (type) {
      case 'pageStarted':
        setState(() {
          _pageLoading = true;
          _loadError = null;
        });
      case 'pageFinished':
        setState(() {
          _pageLoading = false;
        });
      case 'loadError':
        setState(() {
          _pageLoading = false;
          _loadError = data['message']?.toString().trim().isNotEmpty == true
              ? data['message'].toString().trim()
              : '360° 全景页面加载失败，请重试或通过电脑端管理后台查看';
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scenes = extractKeySitePanoramas(widget.site);
    final viewerUri = _resolveViewerUri();
    final hasValidUri = isSafePanoramaHttpUri(viewerUri);
    final ds = context.ds;

    if (scenes.isEmpty) {
      _restoreSystemUi();
      return CommandScaffold(
        appBar: AppBar(title: Text('${widget.site.name} · 360° 全景')),
        body: const StatePlaceholder.empty(
          icon: DsIcons.compass,
          message: '该重点单位暂无已发布的 360° 全景图',
        ),
      );
    }

    if (!hasValidUri) {
      _restoreSystemUi();
      return CommandScaffold(
        appBar: AppBar(title: Text('${widget.site.name} · 360° 全景')),
        body: const StatePlaceholder.error(
          title: '全景地址无效',
          reason: '当前服务端地址不符合 http/https 安全协议要求，请检查服务器配置',
        ),
      );
    }

    final surface = widget.surfaceBuilder != null
        ? widget.surfaceBuilder!(
            context,
            _surfaceController,
            _onSurfaceReady,
            _onBridgeEvent,
          )
        : _KeySitePanoramaAndroidSurface(
            controller: _surfaceController,
            onReady: _onSurfaceReady,
            onBridgeEvent: _onBridgeEvent,
          );

    return PopScope(
      canPop: !_fullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _fullscreen) {
          _setFullscreen(false);
        }
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF0C0F14),
        appBar: _fullscreen
            ? null
            : AppBar(
                title: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      widget.site.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      '360° 全景 · 共 ${scenes.length} 个机位',
                      style: ds.typography.captionTabular.copyWith(
                        color: ds.colors.textTertiary,
                      ),
                    ),
                  ],
                ),
                actions: <Widget>[
                  IconButton(
                    key: const ValueKey<String>(
                      'key-site-pano-fullscreen-btn',
                    ),
                    tooltip: '沉浸全屏',
                    onPressed: () => _setFullscreen(true),
                    icon: const Icon(DsIcons.fullscreen),
                  ),
                  IconButton(
                    key: const ValueKey<String>('key-site-pano-reload-btn'),
                    tooltip: '重新加载',
                    onPressed: () {
                      if (_surfaceReady) {
                        _loadPanorama();
                      }
                    },
                    icon: const Icon(DsIcons.refresh),
                  ),
                ],
              ),
        body: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            surface,
            if (_pageLoading && _loadError == null)
              const IgnorePointer(
                child: Center(child: CircularProgressIndicator()),
              ),
            if (_loadError != null)
              Positioned.fill(
                child: ColoredBox(
                  color: ds.colors.canvas.withValues(alpha: 0.94),
                  child: Padding(
                    padding: const EdgeInsets.all(DsSpacing.lg),
                    child: Center(
                      child: StatePlaceholder.error(
                        title: '360° 全景加载失败',
                        reason: '$_loadError\n请重试或通过电脑端管理后台查看',
                        retryLabel: '重试加载',
                        onRetry: _loadPanorama,
                      ),
                    ),
                  ),
                ),
              ),
            // 全屏悬浮按钮置左上角，避开右上角 Pannellum 指南针（.pnlm-compass）。
            if (_fullscreen)
              Positioned(
                top: MediaQuery.paddingOf(context).top + DsSpacing.sm,
                left: DsSpacing.md,
                child: Material(
                  color: const Color(0xCC0C0F14),
                  borderRadius: DsRadius.borderPill,
                  child: InkWell(
                    key: const ValueKey<String>(
                      'key-site-pano-exit-fullscreen-btn',
                    ),
                    borderRadius: DsRadius.borderPill,
                    onTap: () => _setFullscreen(false),
                    child: Container(
                      constraints: const BoxConstraints(
                        minHeight: DsSizes.touchTarget,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: DsSpacing.md,
                        vertical: DsSpacing.sm,
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(
                            DsIcons.fullscreenExit,
                            size: DsSizes.iconSm,
                            color: Colors.white,
                          ),
                          SizedBox(width: DsSpacing.xs),
                          Text(
                            '退出全屏',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _KeySitePanoramaAndroidSurface extends StatefulWidget {
  const _KeySitePanoramaAndroidSurface({
    required this.controller,
    required this.onReady,
    required this.onBridgeEvent,
  });

  final KeySitePanoramaSurfaceController controller;
  final VoidCallback onReady;
  final void Function(String type, Map<String, dynamic> data) onBridgeEvent;

  @override
  State<_KeySitePanoramaAndroidSurface> createState() =>
      _KeySitePanoramaAndroidSurfaceState();
}

class _KeySitePanoramaAndroidSurfaceState
    extends State<_KeySitePanoramaAndroidSurface> {
  MethodChannel? _channel;

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    widget.controller.detach();
    super.dispose();
  }

  void _onPlatformViewCreated(int viewId) {
    final channel = MethodChannel('watchdog/pano_view_$viewId');
    _channel = channel;
    channel.setMethodCallHandler((call) async {
      if (call.method == 'onBridgeMessage') {
        final raw = call.arguments as String? ?? '';
        try {
          final parsed = jsonDecode(raw);
          if (parsed is Map) {
            final type = parsed['type']?.toString() ?? '';
            final data = Map<String, dynamic>.from(parsed);
            widget.onBridgeEvent(type, data);
          }
        } catch (_) {}
      }
      return null;
    });
    widget.controller.attach(
      onLoadUrl: (url, allowedOrigin) => channel.invokeMethod<void>(
        'loadUrl',
        <String, String>{'url': url, 'allowedOrigin': allowedOrigin},
      ),
      onReload: () => channel.invokeMethod<void>('reload'),
    );
    widget.onReady();
  }

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(DsSpacing.lg),
          child: Text(
            '当前平台暂不支持内置 360° 全景视图，请通过电脑端管理后台查看',
            textAlign: TextAlign.center,
            style: ds.typography.body.copyWith(color: Colors.white70),
          ),
        ),
      );
    }
    return AndroidView(
      viewType: 'watchdog/pano_view',
      creationParams: const <String, Object>{'backgroundColor': 0xFF0C0F14},
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: _onPlatformViewCreated,
    );
  }
}
