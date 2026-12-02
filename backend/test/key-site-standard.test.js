const { test } = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const path = require('node:path');
const shape = require('../src/key-site-content');
const { validatePage, reviewSummary } = require('../src/key-site-extraction');
const entry = (kind, fields) => ({ kind, title: '合成验收记录', body: '', fields, sources: [] });

test('标准记录覆盖基本情况表各节，兼容五类通用资料且无隐式实值', () => {
  const data = shape.emptyContent();
  for (const [kind, spec] of Object.entries(shape.SCHEMA.kinds)) {
    data[spec.module].push(entry(kind, Object.fromEntries(spec.fields.map(key => [key, '/']))));
    for (const key of spec.fields) assert.ok(shape.SCHEMA.fieldLabels[key]);
  }
  const normalized = shape.content(data);
  assert.equal(Object.values(normalized).flat().length, Object.keys(shape.SCHEMA.kinds).length);
  const tank = normalized.hazards.find(item => item.kind === 'storageTank');
  assert.equal(tank.fields.designVolume, '/');
  assert.equal(tank.fields.quantity, '/');
  const legacy = shape.emptyContent(); legacy.cards.push({ title: '历史卡片', fields: { water: '原水源说明' } });
  const old = shape.content(legacy).cards[0]; assert.equal(old.kind, undefined); assert.equal(old.fields.water, '原水源说明');
});

test('储罐、库存不互串字段，非法类型及跨模块类型被拒绝', () => {
  for (const [module, kind, fields] of [['cards','storageTank',{}], ['hazards','unknown',{}], ['hazards','__proto__',{}], ['hazards','storageTank',{packageCapacity:'2L'}], ['cards','siteOverview',[]]]) {
    const data = shape.emptyContent(); data[module] = [entry(kind, fields)];
    assert.throws(() => shape.content(data), { code: 'KEY_SITE_INVALID' });
  }
});

test('原文约数、混合长度单位、负设计压力及容积均按字符串保留，不推断实际储量', () => {
  const data = shape.emptyContent();
  data.hazards.push(entry('storageTank', { diameterAndHeight:'直径2m 高度3500mm', designPressure:'-0.0005/0.008', designVolume:'42', quantity:'' }));
  data.cards.push(entry('siteOverview', { dayStaff:'约30人', nightStaff:'/', buildingArea:'1200㎡' }));
  const value = shape.content(data);
  assert.equal(value.hazards[0].fields.designVolume, '42'); assert.equal(value.hazards[0].fields.quantity, '');
  assert.equal(value.hazards[0].fields.diameterAndHeight, '直径2m 高度3500mm');
  assert.equal(value.cards[0].fields.dayStaff, '约30人'); assert.equal(value.cards[0].fields.nightStaff, '/');
});

function extracted(page, volume = '42') {
  return validatePage({ rawText:`合成介质 V-TEST 立式固定顶 ${volume} -0.0005/0.008`, classification:['hazards'], entries:[{
    module:'hazards', kind:'storageTank', title:'合成介质', fields:{tankNumber:'V-TEST',tankForm:'立式固定顶',designVolume:volume,designPressure:'-0.0005/0.008',quantity:'999吨'},
    evidence:{title:'合成介质', fields:{tankNumber:'V-TEST',tankForm:'立式固定顶',designVolume:volume,designPressure:'-0.0005/0.008',quantity:'999吨'}},
  }] }, {attachmentId:'synthetic-source',page});
}
test('AI标准记录字段仍逐项核实来源，原文未载实际储量留空', () => {
  const page = extracted(1), item = page.entries[0];
  assert.equal(item.entry.kind, 'storageTank'); assert.equal(item.entry.fields.designVolume, '42'); assert.equal(item.entry.fields.quantity, '');
  assert.equal(item.entry.sources[0].page, 1); assert.ok(item.toConfirm.some(text => text.includes('实际储量')));
  assert.throws(() => validatePage({ rawText:'合成',classification:['cards'],entries:[{module:'cards',kind:'storageTank',title:'合成',evidence:{title:'合成'}}] }, {attachmentId:'s',page:1}), {code:'KEY_SITE_AI_RESULT_INVALID'});
});
test('AI跨页储罐容积差异可核对且不与通用记录混为一条', () => {
  const summary=reviewSummary([{status:'succeeded',extraction:extracted(1)}, {status:'succeeded',extraction:extracted(2,'43')}]);
  assert.ok(summary.conflicts.some(c => c.field==='designVolume' && c.values.join(',')==='42,43'));
});
test('App标准字段标签由同一份定义生成，防止中英文字段漂移', () => {
  execFileSync(process.execPath, [path.join(__dirname,'../../scripts/generate-key-site-schema.mjs'),'--check']);
});
test('同名不同编号储罐分别核对，不产生伪容积冲突', () => {
  const one = extracted(1), two = extracted(2,'43');
  two.entries[0].entry.fields.tankNumber='OTHER-TEST';
  const result=reviewSummary([{status:'succeeded',extraction:one},{status:'succeeded',extraction:two}]);
  assert.equal(result.entries.length,2); assert.equal(result.conflicts.length,0);
});
test('4+1 单位类型模板均指向有效标准分项，且所有 displayLabels 均有对应字段', () => {
  assert.equal(Object.keys(shape.SCHEMA.siteTemplates).length, 5);
  for (const tpl of Object.values(shape.SCHEMA.siteTemplates)) {
    assert.ok(tpl.label);
    for (const kind of [...tpl.commonKinds, ...tpl.specificKinds]) {
      assert.ok(Object.hasOwn(shape.SCHEMA.kinds, kind), `未知分项 ${kind}`);
    }
  }
  for (const key of Object.keys(shape.SCHEMA.displayLabels || {})) {
    assert.ok(Object.hasOwn(shape.SCHEMA.fieldLabels, key), `displayLabels 包含未知字段 ${key}`);
  }
  for (const key of Object.keys(shape.SCHEMA.triStateFields || {})) {
    assert.ok(Object.hasOwn(shape.SCHEMA.fieldLabels, key), `triStateFields 包含未知字段 ${key}`);
  }
});

test('deprecatedFields 零破坏放行历史档案数据且 profile 支持 summary 校验', () => {
  const data = shape.emptyContent();
  data.cards.push(
    entry('waterAndFireSystem', {
      fireAlarm: '有',
      smokeExhaust: '有（屋顶机械排烟）',
      gasExtinguishing: '无',
      fixedSystems: '历史合并固定设施说明',
      pumpParams: '20L/s 0.8MPa',
      escapeRoutes: '历史避险区',
    }),
    entry('productionUnit', { location: '北侧', coolingAndFoam: '有', operatingParams: '120℃', fixedFireFacilities: '喷淋' }),
    entry('occupantProfile', { nightLockStatus: '无', staffOverview: '白班100人' }),
    entry('keyHazardArea', { location: 'B1', powerShutoff: '配电室' }),
    entry('generalProfile', { useAndZones: '机房', buildingStructure: '框架结构' }),
  );
  data.hazards.push(
    entry('storageTank', { tankNumber: 'T-01', designVolume: '50', designPressure: '0.6', diameterAndHeight: '3m×6m', composition: '乙醇' }),
    entry('warehouseStock', { warehouseName: '甲类库', packageCapacity: '200L/桶', buildingStructure: '单层砖混' }),
    entry('storageLogistics', { warehouseName: '物流库', fixedFireFacilities: '喷淋' }),
  );
  data.organization.push(entry('contact', { position: '消控员', contact: '张三', parent: '安保部', notes: '历史备注' }));
  const normalized = shape.content(data);
  assert.equal(normalized.cards[0].fields.smokeExhaust, '有（屋顶机械排烟）');
  assert.equal(normalized.cards[0].fields.fixedSystems, '历史合并固定设施说明');
  assert.equal(normalized.hazards[0].fields.designPressure, '0.6');
  assert.equal(normalized.hazards[1].fields.packageCapacity, '200L/桶');
  assert.equal(normalized.organization[0].fields.parent, '安保部');

  const prof = shape.profile({ name: '测试单位', address: '示例路1号', summary: '主营化工存储与配送' });
  assert.equal(prof.summary, '主营化工存储与配送');
  assert.throws(() => shape.profile({ name: '测试单位', address: '示例路1号', summary: 'a'.repeat(2001) }), { code: 'KEY_SITE_INVALID' });
});

test('重点单位条目支持 linkedHazmats 关联危化品库：保留、去重、兼容历史空值与严格校验', () => {
  const data = shape.emptyContent();
  data.hazards.push({
    kind: 'storageTank',
    title: '1号液氨储罐',
    body: '',
    fields: { tankNumber: 'T-101', composition: '液氨', quantity: '20吨' },
    sources: [],
    linkedHazmats: [
      { id: 'seed_nh3_1005', name: '液氨', unNumber: '1005', hazardClass: '2.3类有毒气体' },
      { id: 'seed_nh3_1005', name: '液氨（重复）', unNumber: '1005', hazardClass: '2.3类有毒气体' },
      { id: 'seed_cl2_1017', name: '液氯', unNumber: null, hazardClass: undefined },
    ],
  });
  data.hazards.push({
    kind: 'warehouseStock',
    title: '历史纯文本库存',
    body: '',
    fields: { warehouseName: '甲类库', composition: '乙醇' },
    sources: [],
  });
  const normalized = shape.content(data);
  assert.deepEqual(normalized.hazards[0].linkedHazmats, [
    { id: 'seed_nh3_1005', name: '液氨', unNumber: '1005', hazardClass: '2.3类有毒气体' },
    { id: 'seed_cl2_1017', name: '液氯', unNumber: '', hazardClass: '' },
  ]);
  assert.equal(Object.hasOwn(normalized.hazards[1], 'linkedHazmats'), false);

  // 非法 linkedHazmats 均被拒绝
  const invalidPayloads = [
    'not-array',
    Array.from({ length: 31 }, (_, i) => ({ id: `h_${i}`, name: `化学品${i}` })),
    [null],
    [{ id: '', name: '缺ID' }],
    [{ id: 'bad\nid', name: '含控制字符' }],
    [{ id: 'h_1', name: '' }],
    [{ id: 'h_1', name: '合法', unNumber: 1005 }],
  ];
  for (const linkedHazmats of invalidPayloads) {
    const bad = shape.emptyContent();
    bad.hazards.push({
      kind: 'storageTank',
      title: '测试罐',
      fields: {},
      sources: [],
      linkedHazmats,
    });
    assert.throws(() => shape.content(bad), { code: 'KEY_SITE_INVALID' });
  }
});
