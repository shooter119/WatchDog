import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../design_system/design_system.dart';
import '../../../../services/info_submission_engine.dart';
import '../../../../services/tactical_brief_engine.dart';

typedef BriefClipboardWriter = Future<void> Function(String text);
typedef BriefTextRegenerator = String Function();

/// 弹出基于 [CommandSheet] 的「信息报送」（官方《警情通报》）编辑与复制抽屉。
///
/// 由外部调用 [InfoSubmissionEngine.formatOfficialBulletin] 生成初始草稿并传入，
/// 弹窗内部支持自由编辑、实时统计未修改括号提示、防误发复制确认及重新抓取现场数据。
Future<void> showTacticalBriefCommandSheet(
  BuildContext context, {
  required String briefText,
  BriefTextRegenerator? onRegenerate,
  BriefClipboardWriter? clipboardWriter,
  Duration copiedResetDelay = const Duration(seconds: 2),
}) {
  final capturedTheme = Theme.of(context);
  final capturedMediaQuery = MediaQuery.of(context);

  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black54,
    builder: (BuildContext routeContext) => Theme(
      data: capturedTheme,
      child: MediaQuery(
        data: capturedMediaQuery.copyWith(
          viewInsets: MediaQuery.viewInsetsOf(routeContext),
          padding: MediaQuery.paddingOf(routeContext),
          viewPadding: MediaQuery.viewPaddingOf(routeContext),
        ),
        child: TacticalBriefCommandSheet(
          briefText: briefText,
          onRegenerate: onRegenerate,
          clipboardWriter: clipboardWriter,
          copiedResetDelay: copiedResetDelay,
        ),
      ),
    ),
  );
}

/// 信息报送（官方《警情通报》）可编辑草稿与防误发复制面板（Design System v3.0）。
class TacticalBriefCommandSheet extends StatefulWidget {
  const TacticalBriefCommandSheet({
    super.key,
    required this.briefText,
    this.onRegenerate,
    this.clipboardWriter,
    this.copiedResetDelay = const Duration(seconds: 2),
  });

  final String briefText;
  final BriefTextRegenerator? onRegenerate;
  final BriefClipboardWriter? clipboardWriter;
  final Duration copiedResetDelay;

  @override
  State<TacticalBriefCommandSheet> createState() =>
      _TacticalBriefCommandSheetState();
}

class _TacticalBriefCommandSheetState extends State<TacticalBriefCommandSheet> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  late String _lastGeneratedText;
  bool _suppressTextListener = false;
  bool _copied = false;
  String? _inlineNotice;
  Timer? _resetTimer;
  Timer? _noticeTimer;

  @override
  void initState() {
    super.initState();
    _lastGeneratedText = TacticalBriefEngine.sanitizeBriefText(widget.briefText);
    _controller = TextEditingController(text: _lastGeneratedText);
    _focusNode = FocusNode();
    _controller.addListener(_onTextChanged);
  }

  @override
  void didUpdateWidget(covariant TacticalBriefCommandSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.briefText != widget.briefText) {
      final next = TacticalBriefEngine.sanitizeBriefText(widget.briefText);
      if (!_isEdited) {
        _lastGeneratedText = next;
        _setControllerTextSilently(next);
      }
    }
  }

  @override
  void dispose() {
    _resetTimer?.cancel();
    _noticeTimer?.cancel();
    _controller
      ..removeListener(_onTextChanged)
      ..dispose();
    _focusNode.dispose();
    super.dispose();
  }

  bool get _isEdited => _controller.text != _lastGeneratedText;

  int get _placeholderCount =>
      InfoSubmissionEngine.countPlaceholders(_controller.text);

  void _setControllerTextSilently(String text, {bool moveCursorToEnd = false}) {
    _suppressTextListener = true;
    try {
      if (moveCursorToEnd) {
        _controller.value = TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        );
      } else {
        _controller.text = text;
      }
    } finally {
      _suppressTextListener = false;
    }
  }

  void _onTextChanged() {
    if (_suppressTextListener || !mounted) return;
    if (_inlineNotice != null) {
      _noticeTimer?.cancel();
      _inlineNotice = null;
    }
    setState(() {});
  }

  Future<void> _handleCopyPressed() async {
    final sanitized = TacticalBriefEngine.sanitizeBriefText(_controller.text);
    final remaining = InfoSubmissionEngine.countPlaceholders(sanitized);

    if (remaining > 0) {
      HapticFeedback.mediumImpact();
      final confirmed = await showCommandSheet<bool>(
        context: context,
        title: '仍有待核实内容',
        subtitle: '检测到 $remaining 处括号提示尚未修改',
        builder: (BuildContext sheetContext) {
          final sheetDs = sheetContext.ds;
          return Text(
            '文本中还有 $remaining 处括号提示尚未修改，确定直接复制吗？',
            style: sheetDs.typography.body.copyWith(
              color: sheetDs.colors.textSecondary,
            ),
          );
        },
        actionsBuilder: (BuildContext sheetContext) => <Widget>[
          CommandButton(
            key: const Key('info-submission-copy-cancel-btn'),
            label: '返回修改',
            variant: CommandButtonVariant.secondary,
            size: CommandButtonSize.large,
            onPressed: () => Navigator.of(sheetContext).pop(false),
          ),
          CommandButton(
            key: const Key('info-submission-copy-confirm-btn'),
            label: '仍要复制',
            variant: CommandButtonVariant.primary,
            size: CommandButtonSize.large,
            onPressed: () => Navigator.of(sheetContext).pop(true),
          ),
        ],
      );
      if (confirmed != true || !mounted) return;
    }

    await _copyText(sanitized);
  }

  Future<void> _copyText(String sanitized) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final writer =
        widget.clipboardWriter ??
        (String text) => Clipboard.setData(ClipboardData(text: text));
    await writer(sanitized);
    HapticFeedback.mediumImpact();
    if (!mounted) return;
    _noticeTimer?.cancel();
    setState(() {
      _copied = true;
      _inlineNotice = null;
    });
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('已复制《警情通报》全文，可直接粘贴发送'),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
          backgroundColor: context.ds.colors.safeFill,
        ),
      );
    _resetTimer?.cancel();
    _resetTimer = Timer(widget.copiedResetDelay, () {
      if (mounted) setState(() => _copied = false);
    });
  }

  Future<void> _handleRegeneratePressed() async {
    final regenerator = widget.onRegenerate;
    if (regenerator == null) return;

    if (_isEdited) {
      HapticFeedback.mediumImpact();
      final confirmed = await showCommandSheet<bool>(
        context: context,
        title: '覆盖当前编辑内容？',
        subtitle: '重新抓取现场数据将重置已修改的文本',
        builder: (BuildContext sheetContext) {
          final sheetDs = sheetContext.ds;
          return Text(
            '您已手动编辑过报送内容，重新抓取现场数据将覆盖当前修改，确定继续吗？',
            style: sheetDs.typography.body.copyWith(
              color: sheetDs.colors.textSecondary,
            ),
          );
        },
        actionsBuilder: (BuildContext sheetContext) => <Widget>[
          CommandButton(
            key: const Key('info-submission-regen-cancel-btn'),
            label: '保留编辑',
            variant: CommandButtonVariant.secondary,
            size: CommandButtonSize.large,
            onPressed: () => Navigator.of(sheetContext).pop(false),
          ),
          CommandButton(
            key: const Key('info-submission-regen-confirm-btn'),
            label: '覆盖重抓',
            variant: CommandButtonVariant.dangerOutlined,
            size: CommandButtonSize.large,
            requireConfirmation: false,
            onPressed: () => Navigator.of(sheetContext).pop(true),
          ),
        ],
      );
      if (confirmed != true || !mounted) return;
    }

    final regenerated = TacticalBriefEngine.sanitizeBriefText(regenerator());
    _lastGeneratedText = regenerated;
    _setControllerTextSilently(regenerated, moveCursorToEnd: true);
    HapticFeedback.selectionClick();
    if (!mounted) return;
    _resetTimer?.cancel();
    _noticeTimer?.cancel();
    setState(() {
      _copied = false;
      _inlineNotice = '已重新抓取最新现场数据';
    });
    _noticeTimer = Timer(widget.copiedResetDelay, () {
      if (mounted) setState(() => _inlineNotice = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final colors = ds.colors;
    final typo = ds.typography;
    final pendingCount = _placeholderCount;
    final hasRegenerate = widget.onRegenerate != null;

    return CommandSheet(
      title: '信息报送',
      subtitle: '官方《警情通报》模板 · 自动抓取现场要素 · 可自由编辑',
      actions: <Widget>[
        if (hasRegenerate)
          CommandButton(
            key: const Key('info-submission-regenerate-btn'),
            label: '重新抓取',
            icon: DsIcons.refresh,
            variant: CommandButtonVariant.secondary,
            size: CommandButtonSize.large,
            expanded: true,
            onPressed: _handleRegeneratePressed,
          ),
        CommandButton(
          key: const Key('tactical-brief-copy-btn'),
          label: _copied ? '已复制' : (hasRegenerate ? '复制报送' : '一键复制报送全文'),
          icon: _copied ? DsIcons.checkCircleFill : DsIcons.copy,
          variant: CommandButtonVariant.primary,
          size: CommandButtonSize.large,
          expanded: true,
          onPressed: _handleCopyPressed,
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Wrap(
            spacing: DsSpacing.sm,
            runSpacing: DsSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              StatusPill(
                key: const Key('info-submission-placeholder-status'),
                status: pendingCount > 0 ? DsStatus.caution : DsStatus.safe,
                label: pendingCount > 0
                    ? '还有 $pendingCount 处括号提示待核实修改'
                    : '已核实完毕，可直接复制报送',
              ),
              if (_isEdited)
                StatusPill(
                  key: const Key('info-submission-edited-pill'),
                  status: DsStatus.neutral,
                  icon: DsIcons.edit,
                  label: '已手动编辑',
                ),
              if (_inlineNotice != null)
                StatusPill(
                  key: const Key('info-submission-regen-notice'),
                  status: DsStatus.safe,
                  icon: DsIcons.checkCircleFill,
                  label: _inlineNotice!,
                ),
            ],
          ),
          const SizedBox(height: DsSpacing.sm),
          SurfaceCard(
            level: DsSurfaceLevel.flat,
            padding: EdgeInsets.zero,
            borderColor: colors.border,
            borderRadius: DsRadius.borderMd,
            child: TextField(
              key: const Key('info-submission-editor'),
              controller: _controller,
              focusNode: _focusNode,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              minLines: 10,
              maxLines: null,
              style: typo.body.copyWith(
                color: colors.textPrimary,
                height: 1.55,
              ),
              onTapOutside: (_) =>
                  FocusManager.instance.primaryFocus?.unfocus(),
              decoration: InputDecoration(
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: const EdgeInsets.all(DsSpacing.md),
                hintText: '在此自由编辑《警情通报》正文内容…',
                hintStyle: typo.body.copyWith(color: colors.textTertiary),
              ),
            ),
          ),
          const SizedBox(height: DsSpacing.sm),
          Text(
            '点击正文可自由编辑修改 · 复制前自动脱敏过滤敏感标识',
            textAlign: TextAlign.center,
            style: typo.micro.copyWith(color: colors.textTertiary),
          ),
        ],
      ),
    );
  }
}
