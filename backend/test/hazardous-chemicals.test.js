const fs = require('node:fs');
const path = require('node:path');
const { test, before, after } = require('node:test');
const assert = require('node:assert/strict');
const { Pool } = require('pg');
const express = require('express');
const xlsx = require('xlsx');

process.env.WATCHDOG_DB_DRIVER = 'postgres';
process.env.WATCHDOG_SKIP_SEED = '1';

const baseUrl = process.env.DATABASE_URL || 'postgresql:///watchdog_test';
const pool = new Pool({ connectionString: baseUrl });
const schema = `hazmat_test_${process.pid}_${Date.now()}`;
let store;
let hazmats;
let server;
let base;
let adminServer;
let adminBase;

const {
  createHazardousChemicals,
  cleanAliases,
  normalizeWaterReactivity,
  normalizeSignColor
} = require('../src/hazardous-chemicals');
const {
  createHazmatAdminRouter,
  createHazmatAppRouter
} = require('../src/hazmat-routes');

before(async () => {
  await pool.query(`CREATE SCHEMA "${schema}"`);
  const url = new URL(baseUrl);
  url.searchParams.set('options', `-c search_path=${schema}`);
  process.env.DATABASE_URL = url.toString();

  store = require('../src/postgres-store');
  await store.ready;

  await store.query(
    "INSERT INTO units(id,name,verification_code,created_at,updated_at) VALUES('unit_1','测试消防站','119',1,1)"
  );
  await store.query(
    "INSERT INTO unit_members(id,unit_id,real_name,role,created_at,updated_at) VALUES('admin_1','unit_1','测试管理员','admin',1,1)"
  );

  hazmats = createHazardousChemicals(store);

  // 模拟客户端查询 App
  const app = express();
  app.use(express.json());
  app.use('/api/hazmats', createHazmatAppRouter(hazmats));
  server = app.listen(0, '127.0.0.1');
  await new Promise((resolve) => server.once('listening', resolve));
  base = `http://127.0.0.1:${server.address().port}`;

  // 模拟后台管理 Admin App
  const adminApp = express();
  adminApp.use(express.json());
  adminApp.use((req, res, next) => {
    const role = req.headers['x-test-admin-role'] || 'platform_admin';
    req.admin = { id: 'admin_1', unit_id: 'unit_1', real_name: '测试管理员', admin_role: role };
    next();
  });
  adminApp.use('/api/admin/hazmats', createHazmatAdminRouter(hazmats, {
    audit: async () => {}
  }));
  adminServer = adminApp.listen(0, '127.0.0.1');
  await new Promise((resolve) => adminServer.once('listening', resolve));
  adminBase = `http://127.0.0.1:${adminServer.address().port}`;
});

after(async () => {
  if (server) await new Promise((resolve) => server.close(resolve));
  if (adminServer) await new Promise((resolve) => adminServer.close(resolve));
  await store?.close();
  await pool.query(`DROP SCHEMA IF EXISTS "${schema}" CASCADE`);
  await pool.end();
});

test('迁移挂载：准确导入 180 种 App 标准危化品、精准清理旧 5 条且重复执行幂等', async () => {
  const seedPath = path.resolve(__dirname, '..', '..', 'app', 'assets', 'data', 'hazmat_seed.json');
  const seed = JSON.parse(fs.readFileSync(seedPath, 'utf8'));
  assert.equal(seed.items.length, 180);

  // 1. 迁移后默认应精准包含 180 条记录
  const initialList = await hazmats.list({ limit: 200, offset: 0 });
  assert.equal(initialList.total, 180);
  assert.equal(initialList.items.length, 180);

  // 校验首条（液化石油气）与含 default 色标条目（液氮）的完整字段保真
  const lpg = await hazmats.getById('seed-1075');
  assert.ok(lpg);
  assert.equal(lpg.name_cn, '液化石油气');
  assert.equal(lpg.un_number, '1075');
  assert.equal(lpg.cas_number, '68476-85-7');
  assert.ok(lpg.firefighting_tips.includes('BLEVE'));
  assert.equal(typeof lpg.updated_at, 'number');

  const ln2 = await hazmats.getById('seed-1977');
  assert.ok(ln2);
  assert.equal(ln2.name_cn, '液氮');
  assert.equal(ln2.danger_sign_color, 'default');

  // 校验支持 UN 前缀搜索与新增类别筛选（2 含 seed-1950 气雾剂 / 2.2 / 9）
  const unPrefixRes = await hazmats.list({ query: 'UN 1075' });
  assert.ok(unPrefixRes.items.some((x) => x.id === 'seed-1075'));
  const cat2Res = await hazmats.list({ category: '2', limit: 200 });
  assert.ok(cat2Res.items.some((x) => x.id === 'seed-1950'));
  const cat22Res = await hazmats.list({ category: '2.2' });
  assert.ok(cat22Res.total >= 3);
  const cat9Res = await hazmats.list({ category: '9' });
  assert.ok(cat9Res.total >= 2);

  // 2. 模拟旧库存在 5 条早期测试占位数据 + 1 条管理员自定义危化品 + 对 seed-1075 的管理员修改
  const oldSamples = [
    ['legacy-1', '汽油', '1203', '86290-81-5'],
    ['legacy-2', '液化石油气', '1075', '68476-85-7'],
    ['legacy-3', '金属钠', '1428', '7440-23-5'],
    ['legacy-4', '液氨', '1005', '7664-41-7'],
    ['legacy-5', '浓硫酸', '1830', '7664-93-9'],
  ];
  for (const [id, nameCn, un, cas] of oldSamples) {
    await store.query(
      `INSERT INTO hazardous_chemicals (id, name_cn, un_number, cas_number, created_at, updated_at)
       VALUES ($1, $2, $3, $4, 100, 100)`,
      [id, nameCn, un, cas]
    );
  }
  const customItem = await hazmats.create({
    name_cn: '大队自建测试试剂',
    un_number: '9801',
    danger_category: '第3类 易燃液体',
    water_reactivity: 'normal',
  }, 'admin_1');
  const editedLpg = await hazmats.update('seed-1075', {
    notes: '管理员手工修订备注',
  }, 'admin_1');
  assert.equal(editedLpg.notes, '管理员手工修订备注');

  // 重新执行 022 迁移 SQL：旧 5 条应被软删除（供旧 App 同步下线），180 条无重复，管理员新增与修改完好保留
  const migrationSql = fs.readFileSync(
    path.resolve(__dirname, '..', 'migrations', '022_hazmat_180_seed.sql'),
    'utf8'
  );
  await store.query(migrationSql);

  for (const [id] of oldSamples) {
    const legacyRow = await hazmats.getById(id);
    assert.ok(legacyRow);
    assert.equal(legacyRow.active, false);
  }
  // 增量同步（包含 since=0 与 since=100）均可下发这 5 条旧占位 ID
  const syncAfterMigrate = await hazmats.listChanges({ since: 100, limit: 500 });
  for (const [id] of oldSamples) {
    assert.ok(syncAfterMigrate.deleted_ids.includes(id));
  }
  const afterRerun = await hazmats.list({ limit: 200, offset: 0 });
  assert.equal(afterRerun.total, 181); // 180 标准 + 1 管理员自建
  assert.ok(await hazmats.getById(customItem.id));
  assert.equal((await hazmats.getById('seed-1075')).notes, '管理员手工修订备注');

  // 还原测试数据，避免干扰后续用例
  await store.query(
    'DELETE FROM hazardous_chemicals WHERE id = ANY($1::text[])',
    [[customItem.id, ...oldSamples.map(([id]) => id)]]
  );
  await hazmats.update('seed-1075', { notes: seed.items[0].notes }, 'admin_1');
});

test('工具函数：多别名清洗、水反应性与色标自动推断', () => {
  const aliases1 = cleanAliases('氯仿; 三氯代甲烷, CHCl3 | 甲基氯仿 / 氯仿');
  assert.deepEqual(aliases1, ['氯仿', '三氯代甲烷', 'CHCl3', '甲基氯仿']);

  const aliases2 = cleanAliases(['钠 ', ' Na', '金属钠', '']);
  assert.deepEqual(aliases2, ['钠', 'Na', '金属钠']);

  assert.equal(normalizeWaterReactivity('forbidden'), 'forbidden');
  assert.equal(normalizeWaterReactivity('', '严禁用水、泡沫扑救'), 'forbidden');
  assert.equal(normalizeWaterReactivity('遇水剧烈反应'), 'reactive');
  assert.equal(normalizeWaterReactivity('normal'), 'normal');
  // 显式 normal 不应被 forbidden_agents 文案覆盖
  assert.equal(normalizeWaterReactivity('normal', '严禁向液池直接喷水，遇水易飞溅'), 'normal');

  assert.equal(normalizeSignColor('第3类 易燃液体'), 'red');
  assert.equal(normalizeSignColor('第4.3项 遇水放出易燃气体的物质'), 'blue');
  assert.equal(normalizeSignColor('第6.1项 毒性物质'), 'white');
  assert.equal(normalizeSignColor('第8类 腐蚀品'), 'black_white');
  assert.equal(normalizeSignColor('第5.1项 氧化性物质'), 'yellow');
  assert.equal(normalizeSignColor('第2.2类 不燃气体', 'default'), 'default');
});

test('核心业务：CRUD生命周期与多别名检索命中', async () => {
  const initialForbidden = (await hazmats.list({ water: 'forbidden', limit: 200 })).total;

  // 1. 创建（使用独立测试品名与 UN 号，避免与 180 条内置数据冲突）
  const created = await hazmats.create({
    name_cn: '特制氯代测试剂',
    name_en: 'Test Chloro Reagent',
    aliases: ['测试氯仿', 'TCL-9888', '特种溶剂A'],
    un_number: '9888',
    cas_number: '99999-88-8',
    danger_category: '第6.1项 毒性物质',
    water_reactivity: 'normal',
    danger_summary: '遇明火高温光解生成剧毒光气',
    forbidden_agents: '严禁直流水冲击液体飞溅',
    extinguishing_agents: '雾状水、二氧化碳、干粉、砂土',
    protective_level: '正压空呼 + 一级特级防化服',
    isolation_distance: '小泄漏隔离60m，大火下风向疏散300m'
  }, 'admin_1');

  assert.ok(created.id);
  assert.equal(created.name_cn, '特制氯代测试剂');
  assert.equal(created.un_number, '9888');
  assert.deepEqual(created.aliases, ['测试氯仿', 'TCL-9888', '特种溶剂A']);
  assert.equal(created.water_reactivity, 'normal');

  // 2. 根据 ID 查询
  const fetched = await hazmats.getById(created.id);
  assert.equal(fetched.name_cn, '特制氯代测试剂');

  // 3. 别名搜索（搜“测试氯仿”能搜出“特制氯代测试剂”并标记 matched_alias）
  const searchByAlias = await hazmats.list({ query: '测试氯仿' });
  assert.equal(searchByAlias.total, 1);
  assert.equal(searchByAlias.items[0].name_cn, '特制氯代测试剂');
  assert.equal(searchByAlias.items[0].matched_alias, '测试氯仿');

  // 4. UN号搜索
  const searchByUn = await hazmats.list({ query: '9888' });
  assert.equal(searchByUn.total, 1);
  assert.equal(searchByUn.items[0].un_number, '9888');

  // 5. 更新
  const updated = await hazmats.update(created.id, {
    isolation_distance: '小泄漏隔离100米，火灾警戒500米',
    water_reactivity: 'forbidden'
  }, 'admin_1');
  assert.equal(updated.isolation_distance, '小泄漏隔离100米，火灾警戒500米');
  assert.equal(updated.water_reactivity, 'forbidden');

  // 6. 按禁水属性筛选
  const forbiddenList = await hazmats.list({ water: 'forbidden', limit: 200 });
  assert.equal(forbiddenList.total, initialForbidden + 1);

  // 7. 软删除（且已软删除记录禁止再次修改，返回 404）
  await hazmats.remove(created.id, 'admin_1');
  const activeList = await hazmats.list({ query: '特制氯代测试剂' });
  assert.equal(activeList.total, 0);

  const deletedItem = await hazmats.getById(created.id);
  assert.equal(deletedItem.active, false);

  await assert.rejects(
    () => hazmats.update(created.id, { notes: '不应修改已删除记录' }, 'admin_1'),
    { status: 404, code: 'HAZMAT_NOT_FOUND' }
  );
});

test('批量导入：模板生成、XLSX与CSV解析、查重跳过与覆盖更新', async () => {
  // 生成 Excel 模板（含三氯甲烷 UN 1888 与金属钠 UN 1428，均已存在于 180 条标准库）
  const xlsxBuffer = hazmats.generateTemplate('xlsx');
  assert.ok(xlsxBuffer instanceof Buffer);
  assert.ok(xlsxBuffer.length > 0);

  // 不覆盖导入：2 条与 180 标准库匹配 -> 全部跳过
  const importSkip = await hazmats.importBatch(xlsxBuffer, 'template.xlsx', 'admin_1', { overwrite: false });
  assert.equal(importSkip.totalRows, 2);
  assert.equal(importSkip.imported, 0);
  assert.equal(importSkip.skipped, 2);

  // 覆盖更新导入 -> 全部 updated
  const importUpdate = await hazmats.importBatch(xlsxBuffer, 'template.xlsx', 'admin_1', { overwrite: true });
  assert.equal(importUpdate.imported, 0);
  assert.equal(importUpdate.updated, 2);

  // 验证金属钠（第4.3项遇水放出易燃气体）入库正确性
  const naList = await hazmats.list({ query: '金属钠' });
  assert.ok(naList.total >= 1);
  const na = naList.items.find((x) => x.un_number === '1428');
  assert.ok(na);
  assert.equal(na.water_reactivity, 'forbidden');
  assert.equal(na.danger_sign_color, 'blue');

  // 测试导入全新危化品（不在 180 条中）-> imported: 1
  const wb = xlsx.utils.book_new();
  const ws = xlsx.utils.json_to_sheet([
    { 中文名: '批量导入新试剂X', UN号: '9877', 危险类别: '第3类 易燃液体', 水反应性: 'normal' }
  ]);
  xlsx.utils.book_append_sheet(wb, ws, 'Sheet1');
  const newBuf = xlsx.write(wb, { type: 'buffer', bookType: 'xlsx' });
  const importNew = await hazmats.importBatch(newBuf, 'new.xlsx', 'admin_1', { overwrite: false });
  assert.equal(importNew.imported, 1);

  // 测试 CSV 覆盖导入
  const csvBuffer = hazmats.generateTemplate('csv');
  assert.ok(csvBuffer instanceof Buffer);
  const importCsvResult = await hazmats.importBatch(csvBuffer, 'template.csv', 'admin_1', { overwrite: true });
  assert.equal(importCsvResult.totalRows, 2);
  assert.equal(importCsvResult.updated, 2);
});

test('HTTP 接口测试：管理端 CRUD(POST/PUT/PATCH/DELETE)/模板下载 与 客户端只读检索', async () => {
  // 1. 管理端下载模板
  const tmplRes = await fetch(`${adminBase}/api/admin/hazmats/template?format=xlsx`);
  assert.equal(tmplRes.status, 200);
  assert.ok(tmplRes.headers.get('content-disposition').includes('attachment; filename='));

  // 2. 管理端手工新增
  const createRes = await fetch(`${adminBase}/api/admin/hazmats`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      name_cn: '测试环氧新介质',
      name_en: 'Test Epoxy Medium',
      aliases: ['特制恶烷', '测试氧烷'],
      un_number: '9840',
      danger_category: '第2.1项 易燃气体',
      water_reactivity: 'normal',
      forbidden_agents: '严禁直流水冲击'
    })
  });
  assert.equal(createRes.status, 201);
  const createData = await createRes.json();
  assert.equal(createData.item.name_cn, '测试环氧新介质');
  const eoId = createData.item.id;

  // 3. 客户端只读检索（支持搜别名“特制恶烷”）
  const clientRes = await fetch(`${base}/api/hazmats?q=特制恶烷`);
  assert.equal(clientRes.status, 200);
  const clientData = await clientRes.json();
  assert.equal(clientData.total, 1);
  assert.equal(clientData.items[0].name_cn, '测试环氧新介质');
  assert.equal(clientData.items[0].matched_alias, '特制恶烷');

  // 4. 管理端 PUT 与 PATCH 更新
  const updateRes = await fetch(`${adminBase}/api/admin/hazmats/${eoId}`, {
    method: 'PUT',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      isolation_distance: '起火警戒800米'
    })
  });
  assert.equal(updateRes.status, 200);
  const updateData = await updateRes.json();
  assert.equal(updateData.item.isolation_distance, '起火警戒800米');

  const patchRes = await fetch(`${adminBase}/api/admin/hazmats/${eoId}`, {
    method: 'PATCH',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      notes: 'PATCH 局部更新备注'
    })
  });
  assert.equal(patchRes.status, 200);
  const patchData = await patchRes.json();
  assert.equal(patchData.item.notes, 'PATCH 局部更新备注');
  assert.equal(patchData.item.isolation_distance, '起火警戒800米');

  // 5. 管理端删除
  const delRes = await fetch(`${adminBase}/api/admin/hazmats/${eoId}`, {
    method: 'DELETE'
  });
  assert.equal(delRes.status, 200);

  // 6. 删除后客户端再查返回空
  const clientAfterDel = await fetch(`${base}/api/hazmats?q=测试环氧新介质`);
  const clientAfterDelData = await clientAfterDel.json();
  assert.equal(clientAfterDelData.total, 0);
});

test('增量同步与 AI 战术卡接口：/sync、服务端精确优先、AI 提炼、防幻觉与限流', async () => {
  // 1. 先插入一条用于验证 /sync 与服务端优先命中的记录
  const created = await hazmats.create({
    name_cn: '碳化钙',
    name_en: 'Calcium carbide',
    aliases: ['电石'],
    un_number: '1402',
    danger_category: '第4.3项 遇水放出易燃气体的物质',
    water_reactivity: 'forbidden',
    forbidden_agents: '严禁用水、泡沫、二氧化碳',
    extinguishing_agents: '干砂、D类干粉',
    isolation_distance: '初期隔离60米，火灾疏散300米'
  }, 'admin_1');

  // 2. 初次全量同步 (since=0) 应支持分页 has_more/next_since 且不漏同步，同时返回已软删除记录
  const syncFullRes = await fetch(`${base}/api/hazmats/sync?since=0`);
  assert.equal(syncFullRes.status, 200);
  const syncFull = await syncFullRes.json();
  assert.ok(syncFull.items.some((item) => item.id === created.id && item.un_number === '1402'));
  assert.equal(syncFull.has_more, false);
  // 前序测试软删除的记录在 since=0 时也应返回，便于新装 App 下线已删条目
  assert.ok(Array.isArray(syncFull.deleted_ids));
  assert.ok(syncFull.deleted_ids.length >= 1);
  const checkpoint = syncFull.server_time;

  // 2b. 分页拉取（limit=60）：has_more=true 时 next_since 严禁跳过剩余页，全部拉完无遗漏
  const pagedIds = new Set();
  let pageSince = 0;
  let pageLoops = 0;
  while (pageLoops < 10) {
    pageLoops++;
    const pageRes = await fetch(`${base}/api/hazmats/sync?since=${pageSince}&limit=60`);
    assert.equal(pageRes.status, 200);
    const pageData = await pageRes.json();
    for (const it of pageData.items) pagedIds.add(it.id);
    if (!pageData.has_more) break;
    assert.ok(pageData.next_since > pageSince);
    assert.ok(pageData.next_since <= pageData.server_time);
    pageSince = pageData.next_since;
  }
  assert.ok(pageLoops >= 3);
  assert.equal(pagedIds.size, syncFull.items.length);

  // 2c. 同毫秒边界测试：3 条完全相同 updated_at 的记录在 limit=2 时不会在边界处漏同步
  const sameTs = Date.now() + 50000;
  await store.query(
    `INSERT INTO hazardous_chemicals (id, name_cn, un_number, active, created_at, updated_at)
     VALUES
       ('same-ts-a', '同毫秒A', '9701', true, $1, $1),
       ('same-ts-b', '同毫秒B', '9702', true, $1, $1),
       ('same-ts-c', '同毫秒C', '9703', true, $1, $1),
       ('same-ts-d', '同毫秒后D', '9704', true, $2, $2)`,
    [sameTs, sameTs + 10]
  );
  try {
    const p1 = await hazmats.listChanges({ since: sameTs - 1, limit: 2 });
    assert.equal(p1.has_more, true);
    assert.equal(p1.next_since, sameTs);
    const p1Ids = p1.items.map((x) => x.id);
    assert.ok(p1Ids.includes('same-ts-a') && p1Ids.includes('same-ts-b') && p1Ids.includes('same-ts-c'));
    const p2 = await hazmats.listChanges({ since: p1.next_since, limit: 2 });
    assert.equal(p2.has_more, false);
    assert.deepEqual(p2.items.map((x) => x.id), ['same-ts-d']);
  } finally {
    await store.query(
      "DELETE FROM hazardous_chemicals WHERE id IN ('same-ts-a','same-ts-b','same-ts-c','same-ts-d')"
    );
  }

  // 3. 软删除后增量同步应包含 deleted_ids
  await new Promise((r) => setTimeout(r, 15));
  await hazmats.remove(created.id, 'admin_1');
  const syncDeltaRes = await fetch(`${base}/api/hazmats/sync?since=${checkpoint}`);
  assert.equal(syncDeltaRes.status, 200);
  const syncDelta = await syncDeltaRes.json();
  assert.ok(syncDelta.deleted_ids.includes(created.id));

  // 4. 构造独立的 AI 路由实例测试各种分支
  const { MinuteRateLimiter } = require('../src/rate-limiter');
  let aiCallCount = 0;
  const mockFetch = async (_url, opts) => {
    aiCallCount++;
    const reqBody = JSON.parse(opts.body);
    const prompt = reqBody.input?.[0]?.content || reqBody.messages?.[1]?.content || '';
    if (prompt.includes('9999')) {
      return {
        ok: true,
        async json() {
          return {
            output_text: JSON.stringify({
              found: false,
              reason: '未核实到 UN 9999 对应化学品'
            })
          };
        }
      };
    }
    return {
      ok: true,
      async json() {
        return {
          output: [{
            type: 'message',
            content: [{
              type: 'output_text',
              text: JSON.stringify({
                found: true,
                name_cn: '三乙基铝测试样',
                name_en: 'Triethylaluminum Test',
                aliases: ['TEA-TEST'],
                un_number: 'UN 3399',
                cas_number: '97-93-8',
                danger_category: '第4.2项 易于自燃的物质',
                water_reactivity: '遇水剧烈反应并爆炸',
                danger_summary: '空气中自燃，遇水剧烈爆炸并放出乙烷气体',
                forbidden_agents: '严禁用水、泡沫及卤代烷灭火剂',
                extinguishing_agents: '干砂、干粉(D类)、石墨粉覆盖窒息',
                firefighting_tips: '绝对禁水，远离水源，使用干粉覆盖控制',
                protective_level: '正压空呼 + 隔热阻燃防化服',
                isolation_distance: '初期隔离100米，下风向疏散500米'
              })
            }]
          }]
        };
      }
    };
  };

  const aiApp = express();
  aiApp.use(express.json());
  aiApp.use('/api/hazmats', createHazmatAppRouter(hazmats, {
    llm: { apiKey: 'test-key', baseUrl: 'https://api.deepseek.com', chatModel: 'deepseek-flash', chatSearch: true },
    fetchImpl: mockFetch,
    rateLimiter: new MinuteRateLimiter({ maxEntries: 100 }),
    rateLimitPerMin: 4,
  }));
  const aiServer = aiApp.listen(0, '127.0.0.1');
  await new Promise((resolve) => aiServer.once('listening', resolve));
  const aiBase = `http://127.0.0.1:${aiServer.address().port}`;

  try {
    // 4a. 空查询 400
    const badRes = await fetch(`${aiBase}/api/hazmats/ai-card`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ query: '   ' })
    });
    assert.equal(badRes.status, 400);

    // 4b. 命中正式库（金属钠 UN 1428 此前已导入）：优先返回 server 且不触发 AI 调用
    const serverHitRes = await fetch(`${aiBase}/api/hazmats/ai-card`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ query: 'UN 1428' })
    });
    assert.equal(serverHitRes.status, 200);
    const serverHit = await serverHitRes.json();
    assert.equal(serverHit.found, true);
    assert.equal(serverHit.source, 'server');
    assert.equal(serverHit.item.name_cn, '金属钠');
    assert.equal(aiCallCount, 0);

    // 4c. 未命中正式库，调用 AI 提炼并归一化禁水与 UN 号
    const aiHitRes = await fetch(`${aiBase}/api/hazmats/ai-card`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ query: '3399' })
    });
    assert.equal(aiHitRes.status, 200);
    const aiHit = await aiHitRes.json();
    assert.equal(aiHit.found, true);
    assert.equal(aiHit.source, 'ai');
    assert.ok(aiHit.disclaimer.includes('核实'));
    assert.equal(aiHit.item.un_number, '3399');
    assert.equal(aiHit.item.water_reactivity, 'forbidden');
    assert.equal(aiCallCount, 1);

    // 4d. 未知编号防幻觉 (found: false)
    const notFoundRes = await fetch(`${aiBase}/api/hazmats/ai-card`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ query: '9999' })
    });
    assert.equal(notFoundRes.status, 200);
    const notFoundData = await notFoundRes.json();
    assert.equal(notFoundData.found, false);
    assert.ok(notFoundData.reason.includes('9999'));

    // 4e. 触发第 5 次请求应被限流 429
    await fetch(`${aiBase}/api/hazmats/ai-card`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ query: '丙酮' })
    });
    const limitedRes = await fetch(`${aiBase}/api/hazmats/ai-card`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ query: '乙醚' })
    });
    assert.equal(limitedRes.status, 429);
  } finally {
    await new Promise((resolve) => aiServer.close(resolve));
  }

  // 5. 未配置 LLM Key 时未命中本地库返回 503
  const noLlmRes = await fetch(`${base}/api/hazmats/ai-card`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ query: '未知溶剂XYZ' })
  });
  assert.equal(noLlmRes.status, 503);
});

test('危化品权限隔离与后端加固：unit_admin 写操作返回 403、强制 UUID 主键、长度校验与 Cache-Control', async () => {
  // 1. unit_admin 可读列表与详情
  const listRes = await fetch(`${adminBase}/api/admin/hazmats?limit=5`, {
    headers: { 'x-test-admin-role': 'unit_admin' },
  });
  assert.equal(listRes.status, 200);
  const { items } = await listRes.json();
  const sampleId = items[0].id;

  const detailRes = await fetch(`${adminBase}/api/admin/hazmats/${sampleId}`, {
    headers: { 'x-test-admin-role': 'unit_admin' },
  });
  assert.equal(detailRes.status, 200);

  // 2. unit_admin 所有写接口（新增/编辑/删除/导入）均返回 403 ADMIN_FORBIDDEN
  const unitPost = await fetch(`${adminBase}/api/admin/hazmats`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'x-test-admin-role': 'unit_admin' },
    body: JSON.stringify({ name_cn: '越权测试危化品' }),
  });
  assert.equal(unitPost.status, 403);
  assert.equal((await unitPost.json()).code, 'ADMIN_FORBIDDEN');

  const unitPut = await fetch(`${adminBase}/api/admin/hazmats/${sampleId}`, {
    method: 'PUT',
    headers: { 'Content-Type': 'application/json', 'x-test-admin-role': 'unit_admin' },
    body: JSON.stringify({ name_cn: '越权修改' }),
  });
  assert.equal(unitPut.status, 403);
  assert.equal((await unitPut.json()).code, 'ADMIN_FORBIDDEN');

  const unitDel = await fetch(`${adminBase}/api/admin/hazmats/${sampleId}`, {
    method: 'DELETE',
    headers: { 'x-test-admin-role': 'unit_admin' },
  });
  assert.equal(unitDel.status, 403);
  assert.equal((await unitDel.json()).code, 'ADMIN_FORBIDDEN');

  const unitImport = await fetch(`${adminBase}/api/admin/hazmats/import`, {
    method: 'POST',
    headers: { 'x-test-admin-role': 'unit_admin' },
  });
  assert.equal(unitImport.status, 403);
  assert.equal((await unitImport.json()).code, 'ADMIN_FORBIDDEN');

  // 3. platform_admin 新增正常返回 201，且忽略客户端传入 id 强制生成 UUID
  const platPost = await fetch(`${adminBase}/api/admin/hazmats`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'x-test-admin-role': 'platform_admin' },
    body: JSON.stringify({ id: 'forged-client-id', name_cn: '平台合规新增测试品' }),
  });
  assert.equal(platPost.status, 201);
  const { item: created } = await platPost.json();
  assert.notEqual(created.id, 'forged-client-id');

  // 4. 超长字段返回 400 HAZMAT_FIELD_TOO_LONG
  const tooLongRes = await fetch(`${adminBase}/api/admin/hazmats`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'x-test-admin-role': 'platform_admin' },
    body: JSON.stringify({ name_cn: '超'.repeat(121) }),
  });
  assert.equal(tooLongRes.status, 400);
  assert.equal((await tooLongRes.json()).code, 'HAZMAT_FIELD_TOO_LONG');

  // 5. App 端 /api/hazmats 响应带 Cache-Control: private, no-store
  const appRes = await fetch(`${base}/api/hazmats?limit=1`);
  assert.equal(appRes.status, 200);
  assert.equal(appRes.headers.get('cache-control'), 'private, no-store');

  // 清理测试记录
  await fetch(`${adminBase}/api/admin/hazmats/${created.id}`, {
    method: 'DELETE',
    headers: { 'x-test-admin-role': 'platform_admin' },
  });
});
