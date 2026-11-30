import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:watchdog/api/api_client.dart';
import 'package:watchdog/models/hazmat.dart';
import 'package:watchdog/services/hazmat_local_store.dart';

class _FakeSyncApi extends ApiClient {
  final List<int> requestedSince = [];
  HazmatSyncResult Function(int since)? onSync;

  _FakeSyncApi() : super(baseUrl: 'http://localhost', incidentId: 'test-inc');

  @override
  Future<HazmatSyncResult> syncHazmats({
    int since = 0,
    int limit = 500,
  }) async {
    requestedSince.add(since);
    if (onSync != null) {
      return onSync!(since);
    }
    return const HazmatSyncResult();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory dir;
  late Database db;
  late HazmatLocalStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hazmat_store_test_');
    db = await databaseFactoryFfi.openDatabase('${dir.path}/hazmat.db');
    store = HazmatLocalStore.forDatabase(db);
  });

  tearDown(() async {
    await db.close();
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  test('初始化内置种子库准确包含 180 种常见危化品及核心 UN 编号', () async {
    final total = await store.countAll();
    expect(total, 180);

    final un1075 = await store.search(query: '1075');
    expect(un1075, isNotEmpty);
    expect(un1075.first.unNumber, '1075');
    expect(un1075.first.nameCn, '液化石油气');
    expect(un1075.first.vaporDensityHint, contains('重于空气'));

    final un1017 = await store.search(query: '1017');
    expect(un1017, isNotEmpty);
    expect(un1017.first.unNumber, '1017');
    expect(un1017.first.nameCn, '氯气');

    final un1428 = await store.search(query: '1428');
    expect(un1428, isNotEmpty);
    expect(un1428.first.unNumber, '1428');
    expect(un1428.first.isWaterForbidden, isTrue);
    expect(un1428.first.forbiddenAgents, contains('水'));
  });

  test('支持 UN 前缀、中文俗名与禁水条件检索排序', () async {
    final withPrefix = await store.search(query: 'UN 1428');
    expect(withPrefix.first.unNumber, '1428');

    final withHyphen = await store.search(query: 'un-1428');
    expect(withHyphen.first.unNumber, '1428');

    final byAlias = await store.search(query: '金属钠');
    expect(byAlias, isNotEmpty);
    expect(byAlias.first.unNumber, '1428');

    final forbiddenList = await store.search(water: 'forbidden');
    expect(forbiddenList, isNotEmpty);
    expect(forbiddenList.every((e) => e.isWaterForbidden), isTrue);
  });

  test('服务端增量同步覆盖同 UN 种子记录并处理软删除', () async {
    final api = _FakeSyncApi();
    api.onSync = (since) {
      expect(since, 0);
      return HazmatSyncResult(
        serverTime: 1700000100000,
        items: [
          HazmatItem(
            id: 'srv-1075',
            nameCn: '液化石油气（云端核准版）',
            unNumber: '1075',
            dangerCategory: '第2.1类 易燃气体',
            waterReactivity: 'normal',
            forbiddenAgents: '断源前严禁盲目灭火',
            extinguishingAgents: '大流量水幕冷却 + 干粉',
            updatedAt: 1700000100000,
            source: 'server',
          ),
          HazmatItem(
            id: 'srv-custom-999',
            nameCn: '示例厂区特制试剂',
            unNumber: '9999',
            dangerCategory: '第3类 易燃液体',
            waterReactivity: 'normal',
            forbiddenAgents: '严禁直流水冲散',
            updatedAt: 1700000100000,
            source: 'server',
          ),
        ],
      );
    };

    final summary1 = await store.syncFromServer(api);
    expect(summary1.upserted, 2);
    expect(summary1.serverTime, 1700000100000);
    expect(await store.getLastSyncAt(), 1700000100000);

    // 搜索 1075 时去重，只返回云端核准版，不出现两条 1075
    final hits1075 = await store.search(query: '1075');
    expect(hits1075.where((e) => e.unNumber == '1075').length, 1);
    expect(hits1075.first.nameCn, '液化石油气（云端核准版）');
    expect(hits1075.first.source, 'server');

    // 搜索自定义试剂可命中
    final customHits = await store.search(query: '9999');
    expect(customHits.length, 1);
    expect(customHits.first.nameCn, '示例厂区特制试剂');

    // 二次同步携带 since=1700000100000 并软删除 srv-custom-999
    api.onSync = (since) {
      expect(since, 1700000100000);
      return const HazmatSyncResult(
        serverTime: 1700000200000,
        deletedIds: ['srv-custom-999'],
      );
    };
    final summary2 = await store.syncFromServer(api);
    expect(summary2.deleted, 1);
    expect(await store.getLastSyncAt(), 1700000200000);
    expect(await store.search(query: '9999'), isEmpty);
  });

  test('后台修改同 ID 种子记录并新增危化品后，同步覆盖生效且总数递增', () async {
    final api = _FakeSyncApi();
    api.onSync = (since) {
      return HazmatSyncResult(
        serverTime: 1700000300000,
        items: const [
          HazmatItem(
            id: 'seed-1075',
            nameCn: '液化石油气',
            unNumber: '1075',
            dangerCategory: '第2.1类 易燃气体',
            waterReactivity: 'normal',
            isolationDistance: '后台修订：初期隔离 150m，BLEVE 疏散 1800m',
            updatedAt: 1700000300000,
            source: 'server',
          ),
          HazmatItem(
            id: 'custom-new-181',
            nameCn: '大队新增特种溶剂',
            unNumber: '9981',
            dangerCategory: '第3类 易燃液体',
            waterReactivity: 'normal',
            updatedAt: 1700000300001,
            source: 'server',
          ),
        ],
      );
    };

    await store.syncFromServer(api);
    expect(await store.countAll(), 181);

    final hits1075 = await store.search(query: '1075');
    expect(hits1075.first.isolationDistance, contains('后台修订'));
    expect(hits1075.first.source, 'server');

    final customHits = await store.search(query: '9981');
    expect(customHits.length, 1);
    expect(customHits.first.nameCn, '大队新增特种溶剂');
  });

  test('首次同步下发软删除的 seed-* 持久生效，种子升级重载时绝不误复活', () async {
    final api = _FakeSyncApi();
    api.onSync = (since) {
      expect(since, 0);
      return const HazmatSyncResult(
        serverTime: 1700000400000,
        deletedIds: ['seed-1075'],
        hasMore: false,
      );
    };

    await store.syncFromServer(api);
    expect(await store.countAll(), 179);
    expect(await store.search(query: '1075'), isEmpty);

    // 模拟未来 App 升级种子版本号触发重载：将 seed_version 置 0 后新建 store 实例
    await db.update(
      'hazmat_meta',
      {'value': '0'},
      where: 'key = ?',
      whereArgs: ['seed_version'],
    );
    final reloadedStore = HazmatLocalStore.forDatabase(db);
    expect(await reloadedStore.countAll(), 179);
    expect(await reloadedStore.search(query: '1075'), isEmpty);
  });

  test('多页增量同步在 hasMore=true 时使用 nextSince 续拉，绝不提前推进到 serverTime', () async {
    final api = _FakeSyncApi();
    var callCount = 0;
    api.onSync = (since) {
      callCount++;
      if (callCount == 1) {
        expect(since, 0);
        return const HazmatSyncResult(
          serverTime: 1700000900000,
          hasMore: true,
          nextSince: 1700000100000,
          items: [
            HazmatItem(
              id: 'page-1-item',
              nameCn: '分页测试剂一',
              unNumber: '9911',
              updatedAt: 1700000100000,
              source: 'server',
            ),
          ],
        );
      }
      expect(since, 1700000100000);
      return const HazmatSyncResult(
        serverTime: 1700000900000,
        hasMore: false,
        nextSince: 1700000900000,
        items: [
          HazmatItem(
            id: 'page-2-item',
            nameCn: '分页测试剂二',
            unNumber: '9912',
            updatedAt: 1700000200000,
            source: 'server',
          ),
        ],
      );
    };

    final summary = await store.syncFromServer(api, pageSize: 1);
    expect(callCount, 2);
    expect(api.requestedSince, [0, 1700000100000]);
    expect(summary.upserted, 2);
    expect(await store.getLastSyncAt(), 1700000900000);
    expect((await store.search(query: '9911')).first.nameCn, '分页测试剂一');
    expect((await store.search(query: '9912')).first.nameCn, '分页测试剂二');
  });

  test('formatShareText 输出纯文本处置要点并在 AI 来源时附带警示', () {
    const seedItem = HazmatItem(
      id: 'seed-1428',
      nameCn: '钠',
      unNumber: '1428',
      dangerCategory: '第4.3项 遇水放出易燃气体的物质',
      waterReactivity: 'forbidden',
      forbiddenAgents: '严禁使用水、泡沫及二氧化碳！',
      extinguishingAgents: 'D类金属干粉、干燥砂土',
      isolationDistance: '初期隔离 50m',
      source: 'seed',
    );
    final seedText = seedItem.formatShareText();
    expect(seedText, contains('UN 1428 钠'));
    expect(seedText, contains('遇水属性：严禁用水'));
    expect(seedText, contains('绝对禁忌：严禁使用水、泡沫及二氧化碳！'));
    expect(seedText, isNot(contains('AI 辅助提炼')));

    final aiItem = seedItem.copyWith(source: 'ai');
    final aiText = aiItem.formatShareText(
      aiDisclaimer: 'AI 辅助提炼，请核对随车运单',
    );
    expect(aiText, contains('AI 辅助提炼，请核对随车运单'));
  });
}
