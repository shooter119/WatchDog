const { test, before, after } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { Pool } = require('pg');
const express = require('express');
const xlsx = require('xlsx');

process.env.WATCHDOG_DB_DRIVER = 'postgres';
process.env.WATCHDOG_SKIP_SEED = '1';

const baseUrl = process.env.DATABASE_URL || 'postgresql:///watchdog_test';
const pool = new Pool({ connectionString: baseUrl });
const schema = `admin_web_${process.pid}_${Date.now()}`;
const adminDir = path.join(__dirname, '..', 'admin');

let store;
let auth;
let hazmats;
let server;
let base;
let now = Date.now();

const { createAdminAuth } = require('../src/admin-auth');
const { createAdminRouter } = require('../src/admin-router');
const {
  createHazardousChemicals,
  normalizeSignColor,
  escapeIlike,
} = require('../src/hazardous-chemicals');
const { createHazmatAdminRouter } = require('../src/hazmat-routes');

function walkFiles(dir, ext) {
  const out = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) out.push(...walkFiles(full, ext));
    else if (!ext || full.endsWith(ext)) out.push(full);
  }
  return out;
}

before(async () => {
  await pool.query(`CREATE SCHEMA "${schema}"`);
  const url = new URL(baseUrl);
  url.searchParams.set('options', `-c search_path=${schema}`);
  process.env.DATABASE_URL = url.toString();

  store = require('../src/postgres-store');
  await store.ready;

  await store.query(
    "INSERT INTO units(id,name,verification_code,created_at,updated_at) VALUES('unit_a','示例市消防救援大队','119',1,1)",
  );
  await store.query(
    "INSERT INTO unit_members(id,unit_id,real_name,role,created_at,updated_at) VALUES('platform_1','unit_a','张三','admin',1,1)",
  );

  auth = createAdminAuth(store, () => now);
  await auth.setGrant(null, 'platform_1', 'platform_admin', { bootstrap: true });
  hazmats = createHazardousChemicals(store);

  const app = express();
  app.use((req, res, next) => {
    const isAdminRoute = req.path === '/admin' || req.path.startsWith('/admin/') || req.path === '/api/admin' || req.path.startsWith('/api/admin/');
    if (isAdminRoute) {
      if (req.method === 'OPTIONS') return res.status(403).end();
      return next();
    }
    res.setHeader('Access-Control-Allow-Origin', '*');
    next();
  });
  app.use(express.json());
  app.use('/api/admin', createAdminRouter(auth, {
    origin: 'https://fireman119.xyz',
  }));
  app.use('/api/admin-hazmats-test', (req, _res, next) => {
    req.admin = { id: 'platform_1', unit_id: 'unit_a', real_name: '张三', admin_role: 'platform_admin' };
    next();
  }, createHazmatAdminRouter(hazmats, { audit: async () => {} }));

  server = app.listen(0, '127.0.0.1');
  await new Promise((resolve) => server.once('listening', resolve));
  base = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  if (server) await new Promise((resolve) => server.close(resolve));
  await store?.close();
  await pool.query(`DROP SCHEMA IF EXISTS "${schema}" CASCADE`);
  await pool.end();
});

test('CSS 与 HTML 壳体强约束：[hidden] 显式隐藏、扫码落地页存在、ES 模块零内联 HTML 拼接', () => {
  const baseCss = fs.readFileSync(path.join(adminDir, 'css', 'base.css'), 'utf8');
  const panoCss = fs.readFileSync(path.join(adminDir, 'css', 'pano.css'), 'utf8');
  assert.match(baseCss, /\[hidden\]\s*\{[^}]*display:\s*none\s*!important/i);
  assert.match(panoCss, /\[hidden\]\s*\{[^}]*display:\s*none\s*!important/i);

  const indexHtml = fs.readFileSync(path.join(adminDir, 'index.html'), 'utf8');
  assert.match(indexHtml, /href="\/admin\/css\/main\.css"/);
  assert.match(indexHtml, /href="\/admin\/assets\/fire-control-mark\.svg"/);
  assert.match(indexHtml, /<script type="module" src="\/admin\/js\/main\.js"><\/script>/);
  assert.match(indexHtml, /id="login"/);
  assert.match(indexHtml, /id="workspace"[^>]*hidden/);
  assert.match(baseCss, /prefers-reduced-motion:\s*reduce/i);
  const componentsCss = fs.readFileSync(path.join(adminDir, 'css', 'components.css'), 'utf8');
  assert.match(componentsCss, /overscroll-behavior:\s*contain/i);
  assert.equal(fs.existsSync(path.join(adminDir, 'assets', 'fire-control-mark.svg')), true);

  const scanHtml = fs.readFileSync(path.join(adminDir, 'scan.html'), 'utf8');
  assert.match(scanHtml, /火场智控/);
  assert.match(scanHtml, /扫一扫/);

  const jsFiles = walkFiles(path.join(adminDir, 'js'), '.js');
  assert.ok(jsFiles.length >= 18, `expected modular admin JS files, found ${jsFiles.length}`);
  for (const file of jsFiles) {
    const content = fs.readFileSync(file, 'utf8');
    assert.doesNotMatch(content, /\b(innerHTML|outerHTML|insertAdjacentHTML|document\.write)\b/, `unsafe HTML sink in ${file}`);
  }

  for (const legacy of ['app.js', 'sites.js', 'hazmats.js', 'pano.js', 'style.css', 'pano.css']) {
    assert.equal(fs.existsSync(path.join(adminDir, legacy)), false, `legacy file ${legacy} should be removed`);
  }
});

test('后端鉴权路由：返回 expiresInMs、空请求体安全兜底、CORS 隔离与拆分限流', async () => {
  const TRUSTED_ORIGIN = 'https://fireman119.xyz';
  const preflight = await fetch(`${base}/api/admin/me`, { method: 'OPTIONS' });
  assert.equal(preflight.status, 403);
  assert.equal(preflight.headers.get('access-control-allow-origin'), null);

  // Mismatched Origin must be rejected with 403 ADMIN_ORIGIN_INVALID
  const badOriginRes = await fetch(`${base}/api/admin/login/challenges`, {
    method: 'POST',
    headers: { Origin: base },
  });
  assert.equal(badOriginRes.status, 403);
  assert.equal((await badOriginRes.json()).code, 'ADMIN_ORIGIN_INVALID');

  const res = await fetch(`${base}/api/admin/login/challenges`, {
    method: 'POST',
    headers: { Origin: TRUSTED_ORIGIN },
  });
  assert.equal(res.status, 200);
  const data = await res.json();
  assert.ok(data.expiresInMs > 100000 && data.expiresInMs <= 120000);
  assert.match(data.qrPayload, /^https:\/\/fireman119\.xyz\/admin\/scan#/);

  // Empty/missing JSON body on claim must return clean 409 rather than 500 TypeError
  const emptyClaim = await fetch(`${base}/api/admin/login/claim`, {
    method: 'POST',
    headers: { Origin: TRUSTED_ORIGIN },
  });
  assert.equal(emptyClaim.status, 409);
  assert.equal((await emptyClaim.json()).code, 'ADMIN_CHALLENGE_INVALID');

  // Claim polling limit (240/min) is independent from challenge creation limit (30/min)
  const cookie = res.headers.getSetCookie().find((c) => c.startsWith('__Host-watchdog_browser=') || c.startsWith('watchdog_browser='));
  assert.ok(cookie);
  const cookiePair = cookie.split(';')[0];
  for (let i = 0; i < 35; i += 1) {
    const poll = await fetch(`${base}/api/admin/login/claim`, {
      method: 'POST',
      headers: { Origin: TRUSTED_ORIGIN, 'Content-Type': 'application/json', Cookie: cookiePair },
      body: JSON.stringify({ id: data.id }),
    });
    assert.equal(poll.status, 202, `claim poll #${i + 1} should not be rate limited by challenge limiter`);
  }

  // Fast-fail empty token in admin-auth session()
  await assert.rejects(() => auth.session(''), { code: 'ADMIN_SESSION_INVALID' });
});

test('危化品后端加固：2.3类有毒气体颜色、精准类别匹配、ILIKE 转义、更新重算色标与批量导入去重/上限', async () => {
  // Class 2.3 toxic gas MUST be white, not red!
  assert.equal(normalizeSignColor('2.3 有毒气体'), 'white');
  assert.equal(normalizeSignColor('6.1 毒害品'), 'white');
  assert.equal(normalizeSignColor('3 易燃液体'), 'red');
  assert.equal(normalizeSignColor('4.3 遇湿易燃物品'), 'blue');
  assert.equal(escapeIlike('50%_硫酸\\液'), '50\\%\\_硫酸\\\\液');

  const gas = await hazmats.create({
    name_cn: '氯气测试样',
    un_number: '9917',
    danger_category: '2.3 有毒气体',
    water_reactivity: 'normal',
  }, 'platform_1');
  assert.equal(gas.danger_sign_color, 'white');

  const liq = await hazmats.create({
    name_cn: '乙醇测试样',
    un_number: '9970',
    danger_category: '3 易燃液体',
    water_reactivity: 'normal',
  }, 'platform_1');
  assert.equal(liq.danger_sign_color, 'red');

  const wet = await hazmats.create({
    name_cn: '金属钠测试样',
    un_number: '9928',
    danger_category: '4.3 遇湿易燃物品',
    water_reactivity: 'forbidden',
  }, 'platform_1');
  assert.equal(wet.danger_sign_color, 'blue');

  await hazmats.create({
    name_cn: '100%_特异介质',
    un_number: '9991',
    danger_category: '8 腐蚀品',
    water_reactivity: 'reactive',
  }, 'platform_1');

  // Filtering by category '3' must include '乙醇测试样', and MUST NOT match '2.3' or '4.3'
  const cat3 = await hazmats.list({ category: '3', limit: 200 });
  const cat3Names = cat3.items.map((x) => x.name_cn);
  assert.ok(cat3Names.includes('乙醇测试样'));
  assert.ok(!cat3Names.includes('氯气测试样'));
  assert.ok(!cat3Names.includes('金属钠测试样'));

  // ILIKE wildcard '%' must NOT match unrelated rows
  const pctSearch = await hazmats.list({ query: '%_' });
  assert.deepEqual(pctSearch.items.map((x) => x.name_cn), ['100%_特异介质']);

  // Updating danger_category without explicit danger_sign_color auto-recalculates color
  const updated = await hazmats.update(liq.id, { danger_category: '8 腐蚀品' }, 'platform_1');
  assert.equal(updated.danger_sign_color, 'black_white');

  // importBatch matches existing by UN number & accepts both 蒸气密度 / 蒸汽密度
  const mkXlsx = (rows) => {
    const wb = xlsx.utils.book_new();
    const ws = xlsx.utils.json_to_sheet(rows);
    xlsx.utils.book_append_sheet(wb, ws, 'Sheet1');
    return xlsx.write(wb, { type: 'buffer', bookType: 'xlsx' });
  };
  const imported = await hazmats.importBatch(
    mkXlsx([
      {
        中文名: '氯气（别名更新）',
        UN号: '9917',
        危险类别: '2.3 有毒气体',
        蒸汽密度: '2.49 (相对空气)',
      },
    ]),
    'update.xlsx',
    'platform_1',
    { overwrite: true },
  );
  assert.equal(imported.updated, 1);
  assert.equal(imported.imported, 0);
  const reloadedGas = await hazmats.getById(gas.id);
  assert.equal(reloadedGas.vapor_density, '2.49 (相对空气)');

  // Batch size cap (>2000 rows) throws 400 HAZMAT_IMPORT_TOO_MANY_ROWS
  const tooManyBuf = mkXlsx(Array.from({ length: 2001 }, (_, i) => ({ 中文名: `介质_${i}` })));
  await assert.rejects(
    () => hazmats.importBatch(tooManyBuf, 'huge.xlsx', 'platform_1'),
    { code: 'HAZMAT_IMPORT_TOO_MANY_ROWS' },
  );

  // Route sanitizes NaN / negative limit & offset cleanly
  const routeRes = await fetch(`${base}/api/admin-hazmats-test?limit=notanumber&offset=-10`);
  assert.equal(routeRes.status, 200);
  const routeJson = await routeRes.json();
  assert.ok(Array.isArray(routeJson.items));
  assert.equal(routeJson.offset, 0);

  // Route handles valid xlsx import cleanly and rejects missing file with 400 JSON
  const missingFile = await fetch(`${base}/api/admin-hazmats-test/import`, { method: 'POST' });
  assert.equal(missingFile.status, 400);
  const buf = mkXlsx([{ 中文名: '氨气导入测试', UN号: '9905', 危险类别: '2.3 有毒气体' }]);
  const form = new FormData();
  form.append('file', new Blob([buf], { type: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' }), 'hazmats.xlsx');
  const importRes = await fetch(`${base}/api/admin-hazmats-test/import`, { method: 'POST', body: form });
  assert.equal(importRes.status, 200);
  const importData = await importRes.json();
  assert.equal(importData.imported, 1);

  // Web admin hazmats view covers all 180-item categories (incl. class 2 for seed-1950),
  // page-size selector, remainingAliases count, page reset on add & default sign color
  const hazmatIndexSrc = fs.readFileSync(path.join(adminDir, 'js', 'views', 'hazmats', 'index.js'), 'utf8');
  const hazmatModalSrc = fs.readFileSync(path.join(adminDir, 'js', 'views', 'hazmats', 'form-modal.js'), 'utf8');
  for (const cat of ['2', '2.1', '2.2', '2.3', '4.1', '4.2', '4.3', '9']) {
    assert.ok(hazmatIndexSrc.includes(`value: '${cat}'`), `missing category filter ${cat}`);
  }
  assert.ok(hazmatIndexSrc.includes('PAGE_SIZE_OPTIONS'));
  assert.ok(hazmatIndexSrc.includes('remainingAliases'));
  assert.ok(hazmatModalSrc.includes("value: 'default'"));
});

test('前端 ES 模块纯函数：出处保留、地图互斥、危化品无兜底用水、全景场景构造与会话草稿恢复', async () => {
  const sitesModel = await import(pathToFileURL(path.join(adminDir, 'js', 'views', 'sites', 'model.js')).href);
  const hazmatDrawer = await import(pathToFileURL(path.join(adminDir, 'js', 'views', 'hazmats', 'drawer.js')).href);
  const panoMain = await import(pathToFileURL(path.join(adminDir, 'js', 'pano', 'main.js')).href);
  const draftStore = await import(pathToFileURL(path.join(adminDir, 'js', 'core', 'draft-store.js')).href);

  // 1. Non-maps modules MUST preserve originalSources (fixes legacy data-loss bug)
  const serializedCards = sitesModel.serializeModuleEntries('cards', [
    {
      kind: 'siteOverview',
      title: '厂区概况',
      body: '',
      fields: { address: '示例大道 1 号', ignoredBlank: '   ' },
      originalSources: [{ attachmentId: 'att-pdf-1', page: 2, paragraph: '第 2 页' }],
      removed: false,
      isBlankTemplate: false,
    },
  ]);
  assert.equal(serializedCards.length, 1);
  assert.deepEqual(serializedCards[0].sources, [{ attachmentId: 'att-pdf-1', page: 2, paragraph: '第 2 页' }]);
  assert.deepEqual(serializedCards[0].fields, { address: '示例大道 1 号' });

  // 1b. Empty shell entries (0 fields, 0 body, 0 sources) are always stripped even if title was edited
  const strippedEmpty = sitesModel.serializeModuleEntries('cards', [
    { kind: 'siteOverview', title: '被误触的空壳标题', body: '  ', fields: { dutyPhone: '   ' }, originalSources: [], removed: false, isBlankTemplate: false },
  ]);
  assert.equal(strippedEmpty.length, 0);

  // 1c. Dynamic 4+1 outline groups switch by site_type and preserve legacy/other filled kinds
  const schemaJson = JSON.parse(fs.readFileSync(path.join(adminDir, 'key-site-schema.json'), 'utf8'));
  const highriseGroups = sitesModel.buildOutlineGroups(
    '高层建筑/商业综合体',
    { cards: [{ kind: 'siteOverview', title: '旧概况', fields: { dutyPhone: '000-119' } }], hazards: [{ title: '未分类旧危化品', fields: { location: '东仓' } }] },
    schemaJson,
  );
  const highriseIds = highriseGroups.flatMap(g => g.items.map(i => i.id));
  assert.ok(highriseIds.includes('kind:tacticalBrief'));
  assert.ok(highriseIds.includes('kind:buildingVertical'));
  assert.ok(!highriseIds.includes('kind:storageTank'));
  assert.ok(highriseIds.includes('kind:siteOverview'), '已录入的旧版分项必须防丢保留在大纲中');
  assert.ok(highriseIds.includes('legacy:hazards'), '无 kind 历史条目必须兜底可见便于清理');

  // 1d. Draft save & publish payload builders must strictly match backend key-site-content & publish contract
  const keySiteContent = require('../src/key-site-content');
  const draftPayload = sitesModel.buildDraftSavePayload({
    currentContent: {
      maps: [{ title: '总平面图', body: '', fields: {}, sources: [] }],
      plans: [{ title: '初期处置预案', body: '先断电后灭火', fields: {}, sources: [] }],
      cards: [{ kind: 'tacticalBrief', title: '旧战术速览', body: '', fields: { fatalHazards: '旧风险' }, sources: [] }],
      organization: [{ kind: 'contact', title: '值班长', body: '', fields: { contact: '张三', phone: '13800000000' }, sources: [] }],
      hazards: [],
      strayUnknownModule: [{ title: '应被自动剔除的非法模块' }],
    },
    activeModule: 'cards',
    records: [
      {
        kind: 'tacticalBrief',
        title: '火场战术速览',
        body: '',
        fields: { fatalHazards: '屋顶光伏板带电', dutyPhone: '010-11900000' },
        originalSources: [],
        removed: false,
        isBlankTemplate: false,
      },
    ],
    revision: 4,
  });
  assert.equal(draftPayload.revision, 4);
  assert.deepEqual(Object.keys(draftPayload.content).sort(), [...keySiteContent.MODULES].sort());
  const validatedContent = keySiteContent.content(draftPayload.content);
  assert.equal(validatedContent.cards.length, 1);
  assert.equal(validatedContent.cards[0].fields.fatalHazards, '屋顶光伏板带电');
  assert.equal(validatedContent.maps.length, 1, '保存 cards 模块时必须保留 maps 等其他模块已有草稿');
  assert.equal(validatedContent.plans[0].body, '先断电后灭火');
  assert.equal(validatedContent.organization[0].fields.contact, '张三');

  const publishPayload = sitesModel.buildPublishPayload({
    revision: 5,
    profileRevision: 2,
    confirmPlatformSharing: true,
  });
  assert.deepEqual(publishPayload, {
    revision: 5,
    profileRevision: 2,
    confirmPlatformSharing: true,
  });

  const editorJs = fs.readFileSync(path.join(adminDir, 'js', 'views', 'sites', 'editor.js'), 'utf8');
  assert.match(editorJs, /buildDraftSavePayload\(/, 'editor.js 保存草稿必须使用 buildDraftSavePayload 构造 content 对象');
  assert.match(editorJs, /buildPublishPayload\(/, 'editor.js 发布必须使用 buildPublishPayload 携带 profileRevision 与 confirmPlatformSharing');

  // 2. Maps module enforces mutual exclusion (selectedPanos wins over flatMap) & preserves plans body
  const serializedMaps = sitesModel.serializeModuleEntries('maps', [
    {
      kind: null,
      title: '罐区全景',
      body: '',
      fields: { area: '南罐区' },
      selectedPanos: [{ attachmentId: 'pano-1', paragraph: '北门机位' }],
      flatMapAttachmentId: 'flat-1',
      flatMapPage: 1,
      preservedSources: [],
      removed: false,
      isBlankTemplate: false,
    },
  ]);
  assert.deepEqual(serializedMaps[0].sources, [{ attachmentId: 'pano-1', page: 1, paragraph: '北门机位' }]);

  const serializedPlans = sitesModel.serializeModuleEntries('plans', [
    {
      kind: null,
      title: '储罐泄漏专项预案',
      body: '1. 划定 300 米警戒区\n2. 优先关阀断料',
      fields: {},
      originalSources: [{ attachmentId: 'plan-doc-1' }],
      removed: false,
      isBlankTemplate: false,
    },
  ]);
  assert.equal(serializedPlans[0].body, '1. 划定 300 米警戒区\n2. 优先关阀断料');
  assert.deepEqual(serializedPlans[0].sources, [{ attachmentId: 'plan-doc-1' }]);

  // 3. Profile payload sanitization
  const cleanProfile = sitesModel.sanitizeSiteProfilePayload(
    {
      name: '  示例化工园  ',
      short_name: ' 化工园 ',
      address: '  北环路 88 号 ',
      district: ' 高新区 ',
      site_type: ' 化工企业 ',
      owner_unit_id: 'unit_a',
      active: true,
      revision: 3,
    },
    { active: false },
  );
  assert.equal(cleanProfile.name, '示例化工园');
  assert.equal(cleanProfile.short_name, '化工园');
  assert.equal(cleanProfile.address, '北环路 88 号');
  assert.equal(cleanProfile.active, false);
  assert.equal(cleanProfile.revision, 3);

  // 4. Hazmat tactical field MUST NEVER fabricate water/foam recommendations when blank
  const blankField = hazmatDrawer.formatTacticalField('   ');
  assert.equal(blankField.empty, true);
  assert.equal(blankField.text, '未录入（请核对 SDS / ERG）');
  assert.doesNotMatch(blankField.text, /水|泡沫|干粉|冲洗/);

  // 5. Pano buildScenesFromSite produces ordered scenes + fallback preview URLs
  const scenes = panoMain.buildScenesFromSite(
    '示例储罐区',
    [{ title: '东门全景', fields: { area: '东门' }, sources: [{ attachmentId: 'p1', paragraph: '主入口' }] }],
    [
      { id: 'p1', filename: 'east.jpg', status: 'ready', metadata: { width: 8192, panorama: { hfov: 100 } } },
      { id: 'p2', filename: 'unlinked.jpg', status: 'ready', metadata: { width: 4096, panorama: true } },
      { id: 'p3', filename: 'failed.jpg', status: 'failed', metadata: { panorama: true } },
    ],
    (id) => `/pano/${id}.jpg`,
    (id) => `/preview/${id}.jpg`,
  );
  assert.equal(scenes.length, 2);
  assert.equal(scenes[0].label, '主入口');
  assert.equal(scenes[0].imageUrl, '/pano/p1.jpg');
  assert.equal(scenes[0].fallbackImageUrl, '/preview/p1.jpg');
  assert.equal(scenes[0].width, 8192);
  assert.equal(scenes[1].attachmentId, 'p2');

  // 5b. Pano fallback URLs MUST match /pages/1.jpg route (not /page-1.jpg),
  // mode=app MUST NOT persist token into sessionStorage, and hides H5 fullscreen button
  const panoMainSource = fs.readFileSync(path.join(adminDir, 'js', 'pano', 'main.js'), 'utf8');
  assert.doesNotMatch(panoMainSource, /\/page-1\.jpg/);
  assert.match(panoMainSource, /\/pages\/1\.jpg/);
  assert.doesNotMatch(panoMainSource, /sessionStorage\.setItem\(\s*PANO_TOKEN_STORAGE_KEY/);
  assert.match(panoMainSource, /sessionStorage\.removeItem\(\s*PANO_TOKEN_STORAGE_KEY/);
  assert.match(panoMainSource, /btn-fullscreen[\s\S]*hidden\s*=\s*true/);

  // 5c. buildScenesFromSite defensively handles missing/null filename
  const nullNameScenes = panoMain.buildScenesFromSite(
    '示例单位',
    [{ title: '', fields: {}, sources: [{ attachmentId: 'p-null' }] }],
    [{ id: 'p-null', filename: null, status: 'ready', metadata: { panorama: true } }],
    (id) => `/pano/${id}.jpg`,
  );
  assert.equal(nullNameScenes.length, 1);
  assert.match(nullNameScenes[0].label, /全景机位/);

  // 6. SessionStorage draft-store save/load/revision-mismatch/clear
  const mem = new Map();
  globalThis.sessionStorage = {
    get length() { return mem.size; },
    key: (i) => Array.from(mem.keys())[i] ?? null,
    getItem: (k) => (mem.has(k) ? mem.get(k) : null),
    setItem: (k, v) => { mem.set(k, String(v)); },
    removeItem: (k) => { mem.delete(k); },
  };
  draftStore.saveLocalDraft('site-1', 'cards', 5, [{ title: '草稿条目' }]);
  const restored = draftStore.loadLocalDraft('site-1', 'cards', 5);
  assert.deepEqual(restored.records, [{ title: '草稿条目' }]);
  assert.equal(draftStore.loadLocalDraft('site-1', 'cards', 6), null);
  assert.equal(mem.size, 0);
  draftStore.saveLocalDraft('site-1', 'plans', 2, [{ title: '预案' }]);
  draftStore.clearAllLocalDrafts();
  assert.equal(mem.size, 0);
  delete globalThis.sessionStorage;
});

test('危化品表格排版 CSS 与交互纯函数：列宽防折行、两行摘要截断、浮层边界适配与行点击防误触', async () => {
  const viewsCss = fs.readFileSync(path.join(adminDir, 'css', 'views.css'), 'utf8');
  assert.match(viewsCss, /\.hazmat-table\s*\{[^}]*table-layout:\s*fixed/i);
  assert.match(viewsCss, /\.hazmat-table\s+\.col-un-cas\s*\{[^}]*white-space:\s*nowrap/i);
  assert.match(viewsCss, /\.hazmat-category-pill\s*\{[^}]*white-space:\s*normal/i);
  assert.match(viewsCss, /\.hazmat-risk-summary\s*\{[^}]*-webkit-line-clamp:\s*2/i);
  assert.match(viewsCss, /\.hazmat-risk-popover\s*\{[^}]*position:\s*fixed/i);

  const hazmatsView = await import(pathToFileURL(path.join(adminDir, 'js', 'views', 'hazmats', 'table-helpers.js')).href);

  // 普通单元格点击应打开处置卡抽屉
  assert.equal(
    hazmatsView.shouldOpenDrawerFromRowClick({ target: { closest: () => null } }, () => ''),
    true,
  );
  // 点击按钮/表单控件时不触发行点击
  assert.equal(
    hazmatsView.shouldOpenDrawerFromRowClick({ target: { closest: () => ({ tagName: 'BUTTON' }) } }, () => ''),
    false,
  );
  // 划词复制文本时不触发行点击
  assert.equal(
    hazmatsView.shouldOpenDrawerFromRowClick({ target: { closest: () => null } }, () => '7664-93-9'),
    false,
  );

  // 浮层默认位于锚点下方
  const below = hazmatsView.computeRiskPopoverPosition(
    { left: 200, top: 120, bottom: 160 },
    { width: 300, height: 100 },
    { width: 1280, height: 800 },
  );
  assert.deepEqual(below, { left: 200, top: 168 });

  // 底部空间不足时自动翻转至上方，右侧溢出时钳制到视口内
  const flipped = hazmatsView.computeRiskPopoverPosition(
    { left: 1080, top: 700, bottom: 740 },
    { width: 320, height: 120 },
    { width: 1280, height: 800 },
  );
  assert.deepEqual(flipped, { left: 948, top: 572 });
});

test('手机一键登录前端与 P0 移动端兜底适配：#handoff 解析、URL 擦除、错误文案、审计标签与窄屏 CSS', async () => {
  const routerMod = await import(pathToFileURL(path.join(adminDir, 'js', 'core', 'router.js')).href);
  const apiMod = await import(pathToFileURL(path.join(adminDir, 'js', 'core', 'api.js')).href);

  assert.equal(routerMod.extractHandoffTicket('#/sites'), null);
  assert.equal(routerMod.extractHandoffTicket(''), null);
  assert.equal(routerMod.extractHandoffTicket('#handoff='), '');
  assert.equal(routerMod.extractHandoffTicket('#handoff=abc_123-XYZ'), 'abc_123-XYZ');
  assert.equal(routerMod.extractHandoffTicket('#handoff=abc%2D123'), 'abc-123');

  assert.ok(apiMod.ERROR_MESSAGES.ADMIN_HANDOFF_INVALID);
  assert.match(apiMod.ERROR_MESSAGES.ADMIN_HANDOFF_INVALID, /火场智控 App/);

  const mainJs = fs.readFileSync(path.join(adminDir, 'js', 'main.js'), 'utf8');
  assert.match(mainJs, /createHandoffConsumer/);
  assert.match(mainJs, /window\.addEventListener\('hashchange'/);
  assert.match(mainJs, /\/login\/handoff/);
  assert.ok(
    mainJs.indexOf("window.addEventListener('hashchange'") < mainJs.indexOf('createRouter('),
    'handoff hashchange listener must be registered before createRouter',
  );

  // Simulate same-tab reuse via hashchange: handoff listener scrubs URL before POST and router skips #handoff=
  const hashListeners = [];
  const origWindow = globalThis.window;
  const origHistory = globalThis.history;
  let currentHash = '#/sites';
  const callLog = [];
  let resolveExchange;
  globalThis.window = {
    location: {
      get hash() { return currentHash; },
      set hash(v) { currentHash = v; },
    },
    addEventListener(event, fn) {
      if (event === 'hashchange') hashListeners.push(fn);
    },
  };
  globalThis.history = {
    replaceState(_state, _title, url) {
      callLog.push(`replace:${url}`);
      const idx = String(url).indexOf('#');
      currentHash = idx >= 0 ? String(url).slice(idx) : '';
    },
    pushState(_state, _title, url) {
      callLog.push(`push:${url}`);
    },
  };
  try {
    const successes = [];
    const failures = [];
    const consumeHandoff = routerMod.createHandoffConsumer({
      exchangeTicket: (ticket) => {
        callLog.push(`exchange:${ticket}`);
        return new Promise((resolve) => {
          resolveExchange = () => resolve({ member: { id: 'p1', real_name: '张三' }, csrf: 'csrf-1' });
        });
      },
      onSuccess: (member, csrf) => successes.push({ member, csrf }),
      onFailure: (msg) => failures.push(msg),
    });
    globalThis.window.addEventListener('hashchange', () => { void consumeHandoff(); });
    routerMod.createRouter({
      getMember: () => ({ id: 'p1', admin_role: 'platform_admin' }),
      onRouteChange: (route) => callLog.push(`route:${route}`),
    });

    // Trigger hashchange with #handoff=ticket-abc while already logged in
    currentHash = '#handoff=ticket-abc';
    for (const fn of hashListeners) fn();
    // Immediately scrubbed before POST resolves, and router did NOT navigate
    assert.deepEqual(callLog, ['replace:/admin/#/sites', 'exchange:ticket-abc']);
    assert.equal(currentHash, '#/sites');

    // Re-entrant hashchange while in-flight still scrubs URL without duplicating exchange
    currentHash = '#handoff=ticket-dup';
    for (const fn of hashListeners) fn();
    assert.deepEqual(callLog, ['replace:/admin/#/sites', 'exchange:ticket-abc', 'replace:/admin/#/sites']);
    assert.equal(currentHash, '#/sites');

    resolveExchange();
    await new Promise((r) => setTimeout(r, 0));
    assert.equal(successes.length, 1);
    assert.equal(successes[0].csrf, 'csrf-1');
    assert.equal(failures.length, 0);

    // Empty #handoff= scrubs URL and reports failure without calling exchange
    currentHash = '#handoff=';
    await consumeHandoff();
    assert.equal(currentHash, '#/sites');
    assert.equal(failures.length, 1);
  } finally {
    if (origWindow === undefined) delete globalThis.window;
    else globalThis.window = origWindow;
    if (origHistory === undefined) delete globalThis.history;
    else globalThis.history = origHistory;
  }

  const accessJs = fs.readFileSync(path.join(adminDir, 'js', 'views', 'access', 'index.js'), 'utf8');
  assert.match(accessJs, /mobile_handoff_issued:/);
  assert.match(accessJs, /mobile_handoff_login:/);

  const indexHtml = fs.readFileSync(path.join(adminDir, 'index.html'), 'utf8');
  assert.match(indexHtml, /id="login-mobile-guide"/);
  assert.match(indexHtml, /火场智控 App/);

  const layoutCss = fs.readFileSync(path.join(adminDir, 'css', 'layout.css'), 'utf8');
  assert.match(layoutCss, /\.login-mobile-guide\s*\{[^}]*display:\s*none/i);

  const componentsCss = fs.readFileSync(path.join(adminDir, 'css', 'components.css'), 'utf8');
  assert.match(componentsCss, /@media\s*\(max-width:\s*640px\)/i);
  assert.match(componentsCss, /font-size:\s*16px/i);
  assert.match(componentsCss, /padding:\s*8px/i);

  const viewsCss = fs.readFileSync(path.join(adminDir, 'css', 'views.css'), 'utf8');
  assert.match(viewsCss, /minmax\(min\(100%,\s*280px\),\s*1fr\)/i);
  assert.match(viewsCss, /@media\s*\(hover:\s*none\)/i);
});

test('后台 360° 全景防呆检测、一键关联构造与窄屏弹窗适配', async () => {
  const sitesModel = await import(pathToFileURL(path.join(adminDir, 'js', 'views', 'sites', 'model.js')).href);

  const attachments = [
    { id: 'p-linked', module: 'maps', status: 'ready', filename: '东门航拍.jpg', metadata: { panorama: { type: 'equirectangular' } } },
    { id: 'p-unlinked', module: 'maps', status: 'ready', filename: '罐区高空.PNG', metadata: { panorama: { type: 'equirectangular' } } },
    { id: 'p-queued', module: 'maps', status: 'queued', filename: '处理中.jpg', metadata: { panorama: true } },
    { id: 'p-failed', module: 'maps', status: 'failed', filename: '失败.jpg', metadata: { panorama: true } },
    { id: 'flat-map', module: 'maps', status: 'ready', filename: '总平面图.pdf', metadata: { pages: 2, map: true } },
    { id: 'plan-doc', module: 'plans', status: 'ready', filename: '预案.pdf', metadata: { panorama: true } },
  ];
  const mapsEntries = [
    { title: '东门全景', sources: [{ attachmentId: 'p-linked', page: 1, paragraph: '东门' }] },
  ];

  const linkedIds = sitesModel.extractLinkedMapAttachmentIds(mapsEntries);
  assert.deepEqual([...linkedIds], ['p-linked']);

  const unlinked = sitesModel.findUnlinkedReadyPanoramas(attachments, mapsEntries);
  assert.deepEqual(unlinked.map((f) => f.id), ['p-unlinked']);

  // 文件名标题推导：去扩展名 + 空值兜底
  assert.equal(sitesModel.derivePanoramaEntryTitle('罐区高空.PNG'), '罐区高空');
  assert.equal(sitesModel.derivePanoramaEntryTitle('  north-scene.jpeg  '), 'north-scene');
  assert.equal(sitesModel.derivePanoramaEntryTitle(''), '360° 全景');
  assert.equal(sitesModel.derivePanoramaEntryTitle(null), '360° 全景');

  // 一键添加后序列化应自动消除未关联告警
  const quickRec = sitesModel.createPanoramaRecordFromAttachment(unlinked[0]);
  assert.equal(quickRec.title, '罐区高空');
  assert.deepEqual(quickRec.selectedPanos, [{ attachmentId: 'p-unlinked', paragraph: '罐区高空' }]);
  const nextMaps = [...mapsEntries, ...sitesModel.serializeModuleEntries('maps', [quickRec])];
  assert.equal(sitesModel.findUnlinkedReadyPanoramas(attachments, nextMaps).length, 0);

  // 校验界面防呆提示文案、一键关联入口与窄屏样式规则
  const attachmentsJs = fs.readFileSync(path.join(adminDir, 'js', 'views', 'sites', 'attachments.js'), 'utf8');
  assert.match(attachmentsJs, /未关联条目（App 不可见）/);
  assert.match(attachmentsJs, /一键添加为全景条目/);
  assert.match(attachmentsJs, /已关联条目/);

  const editorJs = fs.readFileSync(path.join(adminDir, 'js', 'views', 'sites', 'editor.js'), 'utf8');
  assert.match(editorJs, /findUnlinkedReadyPanoramas\(/);
  assert.match(editorJs, /直接发布将不会在 App 端显示/);
  assert.match(editorJs, /仍要发布/);
  assert.match(editorJs, /取消并去关联/);

  const componentsCss = fs.readFileSync(path.join(adminDir, 'css', 'components.css'), 'utf8');
  assert.match(componentsCss, /\.modal-footer\s*\{[^}]*flex-wrap:\s*wrap/i);
});

test('移动端深度优化回归：汉堡导航抽屉、宽表移动卡片视图、触屏上传文案与窄屏防挤压样式', async () => {
  const indexHtml = fs.readFileSync(path.join(adminDir, 'index.html'), 'utf8');
  assert.match(indexHtml, /id="nav-toggle"/);
  assert.match(indexHtml, /id="nav-close"/);
  assert.match(indexHtml, /id="nav-backdrop"/);
  assert.match(indexHtml, /id="mobile-welcome"/);
  assert.match(indexHtml, /id="mobile-logout"/);

  const mainJs = fs.readFileSync(path.join(adminDir, 'js', 'main.js'), 'utf8');
  assert.match(mainJs, /setMobileNavOpen/);
  assert.match(mainJs, /nav-open/);

  const layoutCss = fs.readFileSync(path.join(adminDir, 'css', 'layout.css'), 'utf8');
  assert.match(layoutCss, /@media\s*\(max-width:\s*768px\)/i);
  assert.match(layoutCss, /\.workspace-layout\.nav-open\s+\.sidebar/);

  const componentsCss = fs.readFileSync(path.join(adminDir, 'css', 'components.css'), 'utf8');
  assert.match(componentsCss, /\.mobile-card-list/);
  assert.match(componentsCss, /\.data-table-container:has\(>\s*\.mobile-card-list\)\s*>\s*\.data-table/);

  const viewsCss = fs.readFileSync(path.join(adminDir, 'css', 'views.css'), 'utf8');
  assert.match(viewsCss, /\.toolbar-card\s*\{[^}]*flex-direction:\s*column/i);
  assert.match(viewsCss, /\.water-stats-grid\s*\{[^}]*repeat\(3,\s*minmax\(0,\s*1fr\)\)/i);

  const hazmatsJs = fs.readFileSync(path.join(adminDir, 'js', 'views', 'hazmats', 'index.js'), 'utf8');
  assert.match(hazmatsJs, /mobile-card-list hazmat-card-list/);

  const waterJs = fs.readFileSync(path.join(adminDir, 'js', 'views', 'water-sources', 'index.js'), 'utf8');
  assert.match(waterJs, /mobile-card-list water-card-list/);

  const dropzoneMod = await import(pathToFileURL(path.join(adminDir, 'js', 'ui', 'dropzone.js')).href);
  assert.equal(
    dropzoneMod.resolveDropzoneTitle('上传 360° 全景图（支持多选与拖拽）', '点击选择手机全景照片（支持多选）', false),
    '上传 360° 全景图（支持多选与拖拽）',
  );
  assert.equal(
    dropzoneMod.resolveDropzoneTitle('上传 360° 全景图（支持多选与拖拽）', '点击选择手机全景照片（支持多选）', true),
    '点击选择手机全景照片（支持多选）',
  );
  assert.doesNotMatch(
    dropzoneMod.resolveDropzoneTitle('点击选择文件，或将文件拖拽到此处', '', true),
    /拖拽/,
  );
});

test('重点单位九大模块精简、三态单选、合并简介、更名指挥资料平台与 P0/P1 修复回归', async () => {
  // 1. 全仓 index.html 3 处「中台」全部更名为「指挥资料平台」
  const indexHtml = fs.readFileSync(path.join(adminDir, 'index.html'), 'utf8');
  assert.doesNotMatch(indexHtml, /中台/);
  assert.match(indexHtml, /<title>火场智控 · 指挥资料平台<\/title>/);
  assert.match(indexHtml, /重点单位与危化品指挥资料平台/);
  assert.match(indexHtml, /<span class="sidebar-tag">指挥资料平台<\/span>/);

  // 2. 三态单选解析与序列化：未核实 / 有 / 无 + 历史纯文本无损回显
  const sitesModel = await import(pathToFileURL(path.join(adminDir, 'js', 'views', 'sites', 'model.js')).href);
  const schemaJson = JSON.parse(fs.readFileSync(path.join(adminDir, 'key-site-schema.json'), 'utf8'));

  assert.deepEqual(sitesModel.parseTriStateValue(''), { state: 'unset', note: '' });
  assert.deepEqual(sitesModel.parseTriStateValue('无'), { state: 'no', note: '' });
  assert.deepEqual(sitesModel.parseTriStateValue('没有'), { state: 'no', note: '' });
  assert.deepEqual(sitesModel.parseTriStateValue('无（待建）'), { state: 'no', note: '' });
  assert.deepEqual(sitesModel.parseTriStateValue('没有（尚未安装）'), { state: 'no', note: '' });
  assert.deepEqual(sitesModel.parseTriStateValue('暂无：未配备'), { state: 'no', note: '' });
  assert.deepEqual(sitesModel.parseTriStateValue('有'), { state: 'yes', note: '' });
  assert.deepEqual(sitesModel.parseTriStateValue('有（500m³，南侧门卫室）'), { state: 'yes', note: '500m³，南侧门卫室' });
  assert.deepEqual(sitesModel.parseTriStateValue('室外消火栓6具，环形管网'), { state: 'yes', note: '室外消火栓6具，环形管网' });

  assert.equal(sitesModel.formatTriStateValue('unset', '忽略'), '');
  assert.equal(sitesModel.formatTriStateValue('no', '忽略'), '无');
  assert.equal(sitesModel.formatTriStateValue('yes', ''), '有');
  assert.equal(sitesModel.formatTriStateValue('yes', '500m³'), '有（500m³）');
  assert.equal(sitesModel.formatTriStateValue('yes', '测'.repeat(5000)).length, 5000);

  // 3. 单例自动补标准标题、contact 自动合成 position · contact、语义化可重复标题
  assert.equal(sitesModel.getTitleMeta('cards', 'tacticalBrief', schemaJson).hidden, true);
  assert.equal(sitesModel.getTitleMeta('organization', 'contact', schemaJson).hidden, true);
  assert.equal(sitesModel.getTitleMeta('hazards', 'storageTank', schemaJson).label, '介质与储罐名称');
  assert.equal(sitesModel.getTitleMeta('hazards', 'warehouseStock', schemaJson).label, '危化品名称');

  const serializedSingleton = sitesModel.serializeModuleEntries('cards', [{
    kind: 'waterAndFireSystem',
    title: '',
    defaultTitle: '供水与固定设施',
    fields: { fireAlarm: '有', smokeExhaust: '无' },
    originalSources: [],
    removed: false,
  }], schemaJson);
  assert.equal(serializedSingleton.length, 1);
  assert.equal(serializedSingleton[0].title, '供水与固定设施');

  const serializedContact = sitesModel.serializeModuleEntries('organization', [{
    kind: 'contact',
    title: '',
    defaultTitle: '实战联系人',
    fields: { position: '消控员', contact: '张三', phone: '13800138000' },
    originalSources: [],
    removed: false,
  }], schemaJson);
  assert.equal(serializedContact.length, 1);
  assert.equal(serializedContact[0].title, '消控员 · 张三');

  // 4. 一键合并历史 siteOverview 到单位简介 summary（含电话/人数/正文）+ sanitizeSiteProfilePayload 透传 summary
  const mergedSummary = sitesModel.buildSiteOverviewMergeSummary('原有简介', [{
    body: '厂区24小时三班倒运行',
    fields: {
      useAndZones: '化工生产与仓储',
      buildingStructure: '钢混结构',
      siteArea: '12000㎡',
      buildingArea: '8500㎡',
      dutyPhone: '0571-88881119',
      totalStaff: '120人',
      dayStaff: '90人',
      nightStaff: '30人',
      notes: '东侧为罐区',
    },
    removed: false,
  }]);
  assert.match(mergedSummary, /原有简介/);
  assert.match(mergedSummary, /使用性质及功能分区：化工生产与仓储/);
  assert.match(mergedSummary, /建筑结构：钢混结构/);
  assert.match(mergedSummary, /占地面积：12000㎡/);
  assert.match(mergedSummary, /建筑面积：8500㎡/);
  assert.match(mergedSummary, /24h消控\/值班电话：0571-88881119/);
  assert.match(mergedSummary, /人员总数：120人/);
  assert.match(mergedSummary, /白班人数：90人/);
  assert.match(mergedSummary, /夜班人数：30人/);
  assert.match(mergedSummary, /补充说明：东侧为罐区/);
  assert.match(mergedSummary, /补充正文：厂区24小时三班倒运行/);

  const sanitizedProfile = sitesModel.sanitizeSiteProfilePayload({ name: '示例厂', address: '示例路1号', summary: ' 简介内容 ' });
  assert.equal(sanitizedProfile.summary, '简介内容');

  // 5. deprecatedFields 仅在需要时由模型返回，maps 默认隐藏 versionLabel
  assert.ok(sitesModel.getDeprecatedFieldsForRecord(schemaJson, 'hazards', 'storageTank').includes('designPressure'));
  assert.equal(sitesModel.getFieldsForRecord(schemaJson, 'maps', null).includes('versionLabel'), false);
  assert.deepEqual(sitesModel.getDeprecatedFieldsForRecord(schemaJson, 'maps', null), ['versionLabel']);

  // 6. P0/P1 管理台静态契约检查：地址必填、列表按钮文案、上传不含 .doc、审计与错误码映射完整
  const profileJs = fs.readFileSync(path.join(adminDir, 'js', 'views', 'sites', 'profile.js'), 'utf8');
  assert.match(profileJs, /单位地址不能为空/);
  assert.match(profileJs, /单位简介/);

  const listJs = fs.readFileSync(path.join(adminDir, 'js', 'views', 'sites', 'list.js'), 'utf8');
  assert.doesNotMatch(listJs, /维护九大分项/);
  assert.match(listJs, /编辑实战档案/);
  assert.match(listJs, /全部类型/);

  const attachmentsJs = fs.readFileSync(path.join(adminDir, 'js', 'views', 'sites', 'attachments.js'), 'utf8');
  assert.doesNotMatch(attachmentsJs, /\.doc,/);

  const apiMod = await import(pathToFileURL(path.join(adminDir, 'js', 'core', 'api.js')).href);
  assert.ok(apiMod.ERROR_MESSAGES.KEY_SITE_PANO_RATIO_INVALID);
  assert.ok(apiMod.ERROR_MESSAGES.KEY_SITE_FILE_INVALID);
  assert.ok(apiMod.ERROR_MESSAGES.KEY_SITE_PAGE_LIMIT);
  assert.ok(apiMod.ERROR_MESSAGES.KEY_SITE_INTERRUPTED);
  assert.ok(apiMod.ERROR_MESSAGES.KEY_SITE_LEASE_LOST);

  const editorJs = fs.readFileSync(path.join(adminDir, 'js', 'views', 'sites', 'editor.js'), 'utf8');
  assert.match(editorJs, /maxLength:\s*4997/);
  assert.match(editorJs, /if\s*\(currentState === opt\.key\)\s*return;/);
  assert.match(editorJs, /if\s*\(profileUpdated\)\s*\{[^}]*onReloadSite\(site\.id,\s*activeOutline\.id\)/);
  assert.match(editorJs, /overviewSet\.has\(rec\)\s*\?\s*\{\s*\.\.\.rec,\s*removed:\s*true\s*\}\s*:\s*rec/);

  const accessJs = fs.readFileSync(path.join(adminDir, 'js', 'views', 'access', 'index.js'), 'utf8');
  assert.match(accessJs, /key_site_published:/);
  assert.match(accessJs, /water_source_created:/);
});

test('重点单位管理台关联危化品库：模型序列化、智能辅助填充不覆盖手写、候选检索与去重', async () => {
  const modelMod = await import(pathToFileURL(path.join(adminDir, 'js', 'views', 'sites', 'model.js')).href);
  const pickerMod = await import(pathToFileURL(path.join(adminDir, 'js', 'views', 'sites', 'hazmat-picker.js')).href);

  assert.equal(modelMod.isHazmatLinkableSection('hazards', 'storageTank'), true);
  assert.equal(modelMod.isHazmatLinkableSection('hazards', null), true);
  assert.equal(modelMod.isHazmatLinkableSection('cards', 'productionUnit'), true);
  assert.equal(modelMod.isHazmatLinkableSection('cards', 'keyHazardArea'), true);
  assert.equal(modelMod.isHazmatLinkableSection('organization', 'contact'), false);

  const nh3 = {
    id: 'seed_nh3_1005',
    name_cn: '液氨',
    aliases: ['无水氨', '氨气'],
    un_number: '1005',
    danger_category: '2.3类有毒气体',
    forbidden_agents: '严禁向液氨池直接喷射直流水',
    danger_summary: '有毒、腐蚀性、易燃气体',
  };
  const na = {
    id: 'seed_na_1428',
    name_cn: '金属钠',
    aliases: ['钠'],
    un_number: '1428',
    danger_category: '4.3类遇湿易燃物品',
  };

  let linked = modelMod.addLinkedHazmat([], nh3);
  linked = modelMod.addLinkedHazmat(linked, nh3); // 去重
  assert.equal(linked.length, 1);
  assert.deepEqual(linked[0], {
    id: 'seed_nh3_1005',
    name: '液氨',
    unNumber: '1005',
    hazardClass: '2.3类有毒气体',
  });

  // 辅助填充：仅填空白字段，绝不覆盖已有手写内容
  const recBlank = { title: '', fields: {} };
  const filledBlank = modelMod.applyHazmatAutofill(recBlank, nh3, ['composition', 'extinguishingTaboo', 'risk']);
  assert.equal(filledBlank.title, true);
  assert.deepEqual(filledBlank.fields, ['composition', 'extinguishingTaboo', 'risk']);
  assert.equal(recBlank.title, '液氨');
  assert.equal(recBlank.fields.composition, '液氨');
  assert.equal(recBlank.fields.extinguishingTaboo, nh3.forbidden_agents);

  const recCustom = { title: '东区1号氨罐', fields: { composition: '高纯液氨', risk: '自写风险' } };
  const filledCustom = modelMod.applyHazmatAutofill(recCustom, nh3, ['composition', 'extinguishingTaboo', 'risk']);
  assert.equal(filledCustom.title, false);
  assert.deepEqual(filledCustom.fields, ['extinguishingTaboo']);
  assert.equal(recCustom.title, '东区1号氨罐');
  assert.equal(recCustom.fields.composition, '高纯液氨');
  assert.equal(recCustom.fields.risk, '自写风险');

  // 序列化：仅有关联危化品的条目也不视为空壳
  const serialized = modelMod.serializeModuleEntries('hazards', [{
    kind: 'storageTank',
    title: '',
    body: '',
    fields: {},
    linkedHazmats: linked,
    originalSources: [],
    removed: false,
  }]);
  assert.equal(serialized.length, 1);
  assert.equal(serialized[0].title, '液氨');
  assert.deepEqual(serialized[0].linkedHazmats, linked);

  // 移除关联
  assert.deepEqual(modelMod.removeLinkedHazmat(linked, 'seed_nh3_1005'), []);

  // 候选过滤：按 UN、别名检索并排除已选
  const catalog = [nh3, na];
  assert.equal(pickerMod.filterHazmatCatalog(catalog, 'UN1428', new Set())[0].id, 'seed_na_1428');
  assert.equal(pickerMod.filterHazmatCatalog(catalog, '无水氨', new Set())[0].id, 'seed_nh3_1005');
  assert.equal(pickerMod.filterHazmatCatalog(catalog, '液氨', new Set(['seed_nh3_1005'])).length, 0);

  // P2 样式与交互回归：不裁切下拉框、窄屏芯片折行与省略、外部点击关闭、30项上限提示
  const viewsCss = fs.readFileSync(path.join(adminDir, 'css', 'views.css'), 'utf8');
  assert.match(viewsCss, /\.record-card\s*\{[^}]*overflow:\s*visible/i);
  assert.match(viewsCss, /\.hazmat-chip-class\s*\{[^}]*text-overflow:\s*ellipsis/i);
  assert.match(viewsCss, /@media\s*\(max-width:\s*640px\)\s*\{[\s\S]*?\.hazmat-chip\s*\{[^}]*flex-wrap:\s*wrap/i);

  const pickerJs = fs.readFileSync(path.join(adminDir, 'js', 'views', 'sites', 'hazmat-picker.js'), 'utf8');
  assert.match(pickerJs, /addEventListener\('pointerdown'/);
  assert.doesNotMatch(pickerJs, /addEventListener\('blur'/);

  const editorJs = fs.readFileSync(path.join(adminDir, 'js', 'views', 'sites', 'editor.js'), 'utf8');
  assert.match(editorJs, /单个条目最多关联 30 种危化品/);
});
