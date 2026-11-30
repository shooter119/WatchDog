import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watchdog/core/sync/sync_store.dart';
import 'package:watchdog/design_system/design_system.dart';
import 'package:watchdog/features/command_home/ui/sheets/connection_detail_sheet.dart';
import 'package:watchdog/features/command_home/ui/sheets/tactical_brief_command_sheet.dart';
import 'package:watchdog/features/incident/data/models/incident.dart';
import 'package:watchdog/features/incident/data/models/incident_force.dart';
import 'package:watchdog/features/monitor/data/models/entry.dart';
import 'package:watchdog/features/notes/data/models/note.dart';
import 'package:watchdog/features/notes/data/models/note_category.dart';
import 'package:watchdog/services/info_submission_engine.dart';

Widget _wrap(
  Widget child, {
  Brightness brightness = Brightness.light,
  double textScale = 1.0,
  EdgeInsets viewInsets = EdgeInsets.zero,
}) {
  return MaterialApp(
    theme: buildCommandTheme(brightness),
    builder: (BuildContext context, Widget? w) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(textScale),
        viewInsets: viewInsets,
        disableAnimations: true,
      ),
      child: w!,
    ),
    home: Scaffold(body: child),
  );
}

void main() {
  group('TacticalBriefCommandSheet (信息报送) & ConnectionDetailSheet', () {
    testWidgets('展示官方《警情通报》模板、支持自由编辑并实时更新括号提示计数', (
      WidgetTester tester,
    ) async {
      String? copied;
      final brief = InfoSubmissionEngine.formatOfficialBulletin(
        incident: Incident(
          id: 'inc-brief',
          number: '2026-11-30-01',
          title: '示例商业广场火灾',
          info: const <String, dynamic>{
            'original_category': '一级火灾扑救',
            'location': '示例路88号',
          },
          status: 'active',
          createdAt: DateTime(2026, 11, 30, 14, 25).millisecondsSinceEpoch,
          lastActivityAt: DateTime(2026, 11, 30, 14, 30).millisecondsSinceEpoch,
        ),
        forces: const <IncidentForce>[
          IncidentForce(
            id: 'f1',
            incidentId: 'inc-brief',
            stationName: '示例路站',
            vehicleCount: 2,
            personnelCount: 10,
            createdAt: 1,
            updatedAt: 1,
            version: 1,
          ),
        ],
        entries: const <Entry>[],
        notes: const <Note>[
          Note(
            id: 'n1',
            text: '一号水枪阵地出水控制火势',
            category: NoteCategory.water,
            createdAt: 1000,
            updatedAt: 1000,
          ),
        ],
        unitName: '示例县消防救援大队',
        generatedAt: DateTime(2026, 11, 30, 14, 30),
      );

      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (BuildContext context) => ElevatedButton(
              onPressed: () => showTacticalBriefCommandSheet(
                context,
                briefText: brief,
                clipboardWriter: (String text) async => copied = text,
                copiedResetDelay: const Duration(milliseconds: 500),
              ),
              child: const Text('打开信息报送'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开信息报送'));
      await tester.pumpAndSettle();

      expect(find.text('信息报送'), findsOneWidget);
      expect(find.byKey(const Key('info-submission-editor')), findsOneWidget);
      expect(find.text('还有 4 处括号提示待核实修改'), findsOneWidget);

      // 手动编辑为全部已核实的文本
      const editedText =
          '警情通报\n\n2026年11月30日14时25分，示例县消防救援大队指挥中心接到报警：'
          '位于示例路88号发生火灾。无人员伤亡。';
      await tester.enterText(
        find.byKey(const Key('info-submission-editor')),
        editedText,
      );
      await tester.pump();

      expect(find.text('已核实完毕，可直接复制报送'), findsOneWidget);
      expect(find.byKey(const Key('info-submission-edited-pill')), findsOneWidget);

      // 无残留括号提示，点击直接复制不弹确认框
      await tester.tap(find.byKey(const Key('tactical-brief-copy-btn')));
      await tester.pump();

      expect(copied, editedText);
      expect(find.text('已复制'), findsOneWidget);
      expect(
        find.text('已复制《警情通报》全文，可直接粘贴发送'),
        findsOneWidget,
      );

      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('一键复制报送全文'), findsOneWidget);
    });

    testWidgets('文本中仍有未修改括号提示时，复制触发二次确认并可取消或仍要复制', (
      WidgetTester tester,
    ) async {
      String? copied;
      const draftWithPlaceholders =
          '警情通报\n\n位于示例路88号发生火灾，起火部位为（请填写起火部位/建筑楼层），'
          '过火面积约（请填写过火面积，如XX平方米）。';

      await tester.pumpWidget(
        _wrap(
          TacticalBriefCommandSheet(
            briefText: draftWithPlaceholders,
            clipboardWriter: (String text) async => copied = text,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('还有 2 处括号提示待核实修改'), findsOneWidget);

      // 第一次点击复制 -> 弹出二次确认 -> 选择「返回修改」
      await tester.tap(find.byKey(const Key('tactical-brief-copy-btn')));
      await tester.pumpAndSettle();

      expect(find.text('仍有待核实内容'), findsOneWidget);
      expect(
        find.text('文本中还有 2 处括号提示尚未修改，确定直接复制吗？'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('info-submission-copy-cancel-btn')));
      await tester.pumpAndSettle();
      expect(copied, isNull);

      // 第二次点击复制 -> 选择「仍要复制」
      await tester.tap(find.byKey(const Key('tactical-brief-copy-btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('info-submission-copy-confirm-btn')));
      await tester.pumpAndSettle();
      expect(copied, draftWithPlaceholders);
    });

    testWidgets('重新抓取现场数据：未编辑时直接刷新并展示内联反馈，已编辑时触发防覆盖二次确认', (
      WidgetTester tester,
    ) async {
      var version = 1;
      String generate() => '警情通报 v${++version}：现场正在扑救中。';

      await tester.pumpWidget(
        _wrap(
          TacticalBriefCommandSheet(
            briefText: '警情通报 v1：初始草稿。',
            onRegenerate: generate,
            copiedResetDelay: const Duration(milliseconds: 400),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. 未手动编辑 -> 直接刷新为 v2 并展示内联反馈胶囊（避免被 BottomSheet 遮挡）
      await tester.tap(find.byKey(const Key('info-submission-regenerate-btn')));
      await tester.pump();
      final editor = tester.widget<TextField>(
        find.byKey(const Key('info-submission-editor')),
      );
      expect(editor.controller?.text, '警情通报 v2：现场正在扑救中。');
      expect(find.byKey(const Key('info-submission-regen-notice')), findsOneWidget);
      expect(find.text('已重新抓取最新现场数据'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const Key('info-submission-regen-notice')), findsNothing);

      // 2. 手动编辑后点击重新抓取 -> 弹出覆盖确认 -> 选「保留编辑」
      await tester.enterText(
        find.byKey(const Key('info-submission-editor')),
        '警情通报：用户自定义编辑内容',
      );
      await tester.pump();

      await tester.tap(find.byKey(const Key('info-submission-regenerate-btn')));
      await tester.pumpAndSettle();
      expect(find.text('覆盖当前编辑内容？'), findsOneWidget);

      await tester.tap(find.byKey(const Key('info-submission-regen-cancel-btn')));
      await tester.pumpAndSettle();
      expect(editor.controller?.text, '警情通报：用户自定义编辑内容');

      // 3. 再次点击重新抓取 -> 选「覆盖重抓」 -> 更新为 v3
      await tester.tap(find.byKey(const Key('info-submission-regenerate-btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('info-submission-regen-confirm-btn')));
      await tester.pump();
      expect(editor.controller?.text, '警情通报 v3：现场正在扑救中。');
      expect(find.byKey(const Key('info-submission-regen-notice')), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 500));
    });

    testWidgets('didUpdateWidget 变更 briefText 时安全静默更新且不触发 build 期 setState，已编辑时保留修改', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          const TacticalBriefCommandSheet(
            briefText: '警情通报：版本A（请填写起火部位）',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 未编辑时父组件更新 briefText -> 静默更新且无异常
      await tester.pumpWidget(
        _wrap(
          const TacticalBriefCommandSheet(
            briefText: '警情通报：版本B，已核实完成。',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final editor = tester.widget<TextField>(
        find.byKey(const Key('info-submission-editor')),
      );
      expect(editor.controller?.text, '警情通报：版本B，已核实完成。');
      expect(find.text('已核实完毕，可直接复制报送'), findsOneWidget);

      // 手动编辑后再变更 briefText -> 保留用户手动编辑
      await tester.enterText(
        find.byKey(const Key('info-submission-editor')),
        '警情通报：用户手动修改后的内容',
      );
      await tester.pump();

      await tester.pumpWidget(
        _wrap(
          const TacticalBriefCommandSheet(
            briefText: '警情通报：版本C',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(editor.controller?.text, '警情通报：用户手动修改后的内容');
    });

    testWidgets('自动脱敏过滤正文中的验证码与 token 字段', (WidgetTester tester) async {
      await tester.pumpWidget(
        _wrap(
          const TacticalBriefCommandSheet(
            briefText: '警情通报：内部验证码: abc998811，阵地正常。',
          ),
        ),
      );
      await tester.pumpAndSettle();

      final editor = tester.widget<TextField>(
        find.byKey(const Key('info-submission-editor')),
      );
      expect(editor.controller?.text, isNot(contains('abc998811')));
      expect(editor.controller?.text, contains('验证码: ****'));
    });

    testWidgets('ConnectionDetailSheet 展示断线提示并可触发重试同步', (
      WidgetTester tester,
    ) async {
      var retried = 0;
      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (BuildContext context) => ElevatedButton(
              onPressed: () => showConnectionDetailSheet(
                context,
                snapshotProvider: () => const ConnectionDetailSnapshot(
                  isGuest: false,
                  syncing: false,
                  connectionLost: true,
                  syncConnectionState: SyncConnectionState.reconnecting,
                  serverUrl: 'https://api.example.invalid',
                  pendingSyncCount: 3,
                ),
                onRetrySync: () async => retried++,
              ),
              child: const Text('连接详情'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('连接详情'));
      await tester.pumpAndSettle();

      expect(find.text('连接与同步状态'), findsOneWidget);
      expect(find.text('状态：连接已中断'), findsOneWidget);
      expect(find.textContaining('待补传离线操作：3 条'), findsOneWidget);
      expect(find.text('服务地址：https://api.example.invalid'), findsOneWidget);

      await tester.tap(find.byKey(const Key('connection-retry-sync-btn')));
      await tester.pumpAndSettle();
      expect(retried, 1);
    });

    testWidgets('ConnectionDetailSheet 游客模式禁用重试同步按钮', (
      WidgetTester tester,
    ) async {
      var retried = 0;
      await tester.pumpWidget(
        _wrap(
          ConnectionDetailSheet(
            snapshotProvider: () => const ConnectionDetailSnapshot(
              isGuest: true,
              syncing: false,
              connectionLost: false,
              syncConnectionState: SyncConnectionState.stopped,
              serverUrl: '',
            ),
            onRetrySync: () async => retried++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('模式：游客模式（单机演练）'), findsOneWidget);
      await tester.tap(find.byKey(const Key('connection-retry-sync-btn')));
      await tester.pump();
      expect(retried, 0);
    });

    testWidgets('360dp @ 130% 昼白与暗曜双主题及键盘弹出(viewInsets>0)下零溢出', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const sampleDraft =
          '警情通报\n\n2026年11月30日14时25分，示例县消防救援大队指挥中心接到报警：'
          '位于示例路88号发生火灾。接警后，立即调派辖区消防救援力量赶赴现场处置。\n\n'
          '目前，消防救援力量正在全力扑救中。经初步核查，起火部位为（请填写起火部位/建筑楼层），'
          '过火面积约（请填写过火面积，如XX平方米），主要燃烧物质为（请填写主要燃烧物质）。';

      for (final brightness in const <Brightness>[
        Brightness.light,
        Brightness.dark,
      ]) {
        for (final insets in const <EdgeInsets>[
          EdgeInsets.zero,
          EdgeInsets.only(bottom: 280),
        ]) {
          await tester.pumpWidget(
            _wrap(
              TacticalBriefCommandSheet(
                briefText: sampleDraft,
                onRegenerate: () => sampleDraft,
              ),
              brightness: brightness,
              textScale: 1.3,
              viewInsets: insets,
            ),
          );
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: '360dp @ 130% $brightness viewInsets=$insets 不应溢出',
          );
        }
      }
    });
  });
}
