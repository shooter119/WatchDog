'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');

const {
  cleanStationName,
  isPollutedStationName,
  isValidFireStationName,
  canonicalStationKey,
} = require('../src/station-name-normalizer');
const {
  parseStructuredForces,
  extractForcesFromHomeInfo,
  mergeHomeInfoIntoIncident,
  ORGANIZE_SYSTEM_PROMPT,
} = require('../src/external-incident-organizer');
const {
  validateExtraction,
  mergeExtractions,
} = require('../src/incident-extraction');
const {
  extractBrigadeHint,
  planActiveIncidentForceCleanup,
} = require('../scripts/cleanup-dup-active-forces');

test('cleanStationName: 剥离叙事/动词/连接副词前缀并拦截汇总伪站名', () => {
  assert.equal(cleanStationName('出动星河路站'), '星河路站');
  assert.equal(cleanStationName('先期出动星河路站'), '星河路站');
  assert.equal(cleanStationName('接到报警后立即出动星河路站'), '星河路站');
  assert.equal(cleanStationName('同时增派并前往滨江路站'), '滨江路站');
  assert.equal(cleanStationName('调派南山专职队'), '南山专职队');
  assert.equal(cleanStationName('  星河路站  '), '星河路站');

  // 汇总伪站名全部拦截为空
  assert.equal(cleanStationName('出动4站'), '');
  assert.equal(cleanStationName('出动2站'), '');
  assert.equal(cleanStationName('三站'), '');
  assert.equal(cleanStationName('共3个站'), '');
  assert.equal(cleanStationName('两队'), '');
  assert.equal(cleanStationName('0'), '');
  assert.equal(cleanStationName('null'), '');

  // 不误杀合法队站名（含单字连接词开头与真实番号队站）
  assert.equal(cleanStationName('示例一站'), '示例一站');
  assert.equal(cleanStationName('特勤一站'), '特勤一站');
  assert.equal(cleanStationName('第一消防站'), '第一消防站');
  assert.equal(cleanStationName('共和路站'), '共和路站');
  assert.equal(cleanStationName('共青消防救援站'), '共青消防救援站');
  assert.equal(cleanStationName('并州路站'), '并州路站');
  assert.equal(cleanStationName('一中队'), '一中队');
  assert.equal(cleanStationName('二中队'), '二中队');
  assert.equal(cleanStationName('出动一中队'), '一中队');
  assert.equal(cleanStationName('并调派星河路站'), '星河路站');
  assert.equal(cleanStationName('共出动星河路站'), '星河路站');
  assert.equal(cleanStationName('并、星河路站'), '星河路站');

  // 污染识别
  assert.equal(isPollutedStationName('出动星河路站'), true);
  assert.equal(isPollutedStationName('星河路站'), false);
  assert.equal(isPollutedStationName('共和路站'), false);
});

test('isValidFireStationName: 拦截 0车0人 社会单位/学校名，保留合法消防队站', () => {
  assert.equal(isValidFireStationName('示例第一中学', { vehicleCount: null, personnelCount: null }), false);
  assert.equal(isValidFireStationName('示例精密制造有限公司', { vehicleCount: 0, personnelCount: 0 }), false);
  assert.equal(isValidFireStationName('出动4站', { vehicleCount: 12, personnelCount: 50 }), false);
  assert.equal(isValidFireStationName('三站', { vehicleCount: null, personnelCount: null }), false);

  assert.equal(isValidFireStationName('星河路站', { vehicleCount: null, personnelCount: null }), true);
  assert.equal(isValidFireStationName('南山专职队', { vehicleCount: 0, personnelCount: 0 }), true);
  assert.equal(isValidFireStationName('示范产业园', { vehicleCount: null, personnelCount: null }), true);
  assert.equal(isValidFireStationName('高新消防救援站', { vehicleCount: null, personnelCount: null }), true);
});

test('canonicalStationKey: 辖区前缀与常见后缀归一化，保证同站异名完全归并', () => {
  const hints = { districtHint: '青川县', brigadeHint: '青川大队' };

  assert.equal(canonicalStationKey('青川星河路站', hints), '星河路站');
  assert.equal(canonicalStationKey('出动星河路站', hints), '星河路站');
  assert.equal(canonicalStationKey('星河路站', hints), '星河路站');
  assert.equal(canonicalStationKey('青川县星河路消防救援站', hints), '星河路站');

  assert.equal(canonicalStationKey('青川滨江路站', hints), '滨江路站');
  assert.equal(canonicalStationKey('滨江路站', hints), '滨江路站');

  assert.equal(canonicalStationKey('青川高新消防站', hints), '高新站');
  assert.equal(canonicalStationKey('高新站', hints), '高新站');

  assert.equal(canonicalStationKey('青川南山专职队', hints), '南山专职队');
  assert.equal(canonicalStationKey('青川南山专职消防队', hints), '南山专职队');
  assert.equal(canonicalStationKey('南山专职队', hints), '南山专职队');

  // 无 hint 时通用省市区县兜底
  assert.equal(canonicalStationKey('示范县东城消防站'), '东城站');
  assert.equal(canonicalStationKey('东城站'), '东城站');

  // 汇总词被拦截
  assert.equal(canonicalStationKey('出动4站', hints), '');
  assert.equal(canonicalStationKey('出动2站', hints), '');
  assert.equal(canonicalStationKey('三站', hints), '');

  // 避免把单区划名消防站过度剥离成纯后缀「站」
  assert.equal(canonicalStationKey('青川消防站', hints), '青川站');
  assert.notEqual(canonicalStationKey('林山专职队'), canonicalStationKey('灵山专职队'));

  // 跨区增援保护：存在 districtHint 时，仅剥离本辖区及公共省/市前缀，严禁盲剥其他区/县前缀
  assert.equal(canonicalStationKey('青川县高新站', { districtHint: '青川县' }), '高新站');
  assert.equal(canonicalStationKey('示例市青川县高新站', { districtHint: '青川县' }), '高新站');
  assert.equal(canonicalStationKey('邻水县高新站', { districtHint: '青川县' }), '邻水县高新站');
  assert.notEqual(
    canonicalStationKey('青川县高新站', { districtHint: '青川县' }),
    canonicalStationKey('邻水县高新站', { districtHint: '青川县' }),
  );
});

test('parseStructuredForces & mergeHomeInfoIntoIncident: 净化动词前缀、拦截汇总伪站名并按核心键去重合并', () => {
  const textForces = parseStructuredForces({
    district_name: '青川县',
    squadron_name: '青川星河路站',
    incident_status: '到场',
    incident_describe: '2026年12月1日，青川大队指挥中心接到报警称某厂区堆垛起火，共出动4站9车42人，出动星河路站3车15人，滨江路站4车18人，南山专职队1车5人，高新站1车4人前往处置。',
  });

  assert.equal(textForces.length, 4);
  assert.deepEqual(
    textForces.map((f) => ({ name: f.station_name, v: f.vehicle_count, p: f.personnel_count })),
    [
      { name: '星河路站', v: 3, p: 15 },
      { name: '滨江路站', v: 4, p: 18 },
      { name: '南山专职队', v: 1, p: 5 },
      { name: '高新站', v: 1, p: 4 },
    ],
  );

  // homeInfo 中混入 0车0人学校名与带辖区前缀全称，合并后零重复零污染
  const homeForces = extractForcesFromHomeInfo({
    handleOrganizationVehicleList: [
      { organizationName: '青川星河路站', vehicleId: 'v1', personNumber: 5, vehicleStatusName: '出动' },
      { organizationName: '青川星河路站', vehicleId: 'v2', personNumber: 0, vehicleStatusName: '出动' },
      { organizationName: '青川星河路站', vehicleId: 'v3', personNumber: 5, vehicleStatusName: '出动' },
      { organizationName: '青川高新消防站', vehicleId: 'v4', personNumber: 4, vehicleStatusName: '出动' },
    ],
    dpqk: [
      { organizationName: '示例第一中学' },
      { organizationName: '出动2站' },
    ],
  }, 'dispatched', { districtHint: '青川县' });

  assert.equal(homeForces.length, 2);
  assert.ok(!homeForces.some((f) => f.station_name.includes('中学')));
  assert.ok(!homeForces.some((f) => f.station_name.includes('2站')));

  const merged = mergeHomeInfoIntoIncident({
    district_name: '青川县',
    incident_status: '出动',
    incident_describe: '出动星河路站3车15人，高新站1车4人',
    dispatched_forces: [
      { station_name: '青川星河路站', vehicle_count: 3, personnel_count: null, deployment_status: 'dispatched' },
    ],
  }, {
    handleOrganizationVehicleList: [
      { organizationName: '青川星河路站', vehicleId: 'v1', personNumber: 5 },
      { organizationName: '青川星河路站', vehicleId: 'v2', personNumber: 5 },
      { organizationName: '青川星河路站', vehicleId: 'v3', personNumber: 5 },
      { organizationName: '青川高新消防站', vehicleId: 'v4', personNumber: 4 },
    ],
    dpqk: [{ organizationName: '示例第一中学' }],
  });

  assert.equal(merged.dispatched_forces.length, 2);
  assert.equal(merged.dispatched_forces[0].station_name, '星河路站');
  assert.equal(merged.dispatched_forces[0].vehicle_count, 3);
  assert.equal(merged.dispatched_forces[0].personnel_count, 15);
  assert.equal(merged.dispatched_forces[1].station_name, '高新站');

  assert.ok(ORGANIZE_SYSTEM_PROMPT.includes('严禁包含“出动/调派/增援/前往”'));
});

test('incident-extraction: validateExtraction 与 mergeExtractions 复用统一清洗与核心键去重', () => {
  const page1 = validateExtraction({
    raw_text: '出动星河路站3车15人',
    administrative_area: '青川县',
    forces: [
      { station_name: '出动星河路站', vehicle_count: 3, personnel_count: 15, deployment_status: 'mobilized' },
      { station_name: '出动4站', vehicle_count: 9, personnel_count: 42, deployment_status: 'mobilized' },
    ],
  });
  assert.equal(page1.forces.length, 1);
  assert.equal(page1.forces[0].station_name, '星河路站');

  const page2 = validateExtraction({
    raw_text: '青川星河路消防救援站到场',
    administrative_area: '青川县',
    forces: [
      { station_name: '青川星河路消防救援站', vehicle_count: 3, personnel_count: 15, deployment_status: 'mobilized' },
    ],
  });
  const merged = mergeExtractions([
    { index: 1, status: 'succeeded', result: page1 },
    { index: 2, status: 'succeeded', result: page2 },
  ]);
  assert.equal(merged.forces.length, 1);
  assert.deepEqual(merged.forces[0].source_pages, [1, 2]);
});

test('cleanup-dup-active-forces: 仅合并全 external_sync 冲突组，保留最新有效数量与干净站名，绝不碰人工行', () => {
  const forces = [
    // 星河路站冲突组（全 external_sync）：旧 homeinfo 待补充 + 20:50 草稿误写 + 21:07 终稿
    {
      id: 'f1',
      station_name: '青川星河路站',
      vehicle_count: 3,
      vehicle_count_known: true,
      personnel_count: 0,
      personnel_count_known: false,
      deployment_status: 'dispatched',
      information_source: 'external_sync',
      updated_at: 1000,
    },
    {
      id: 'f2',
      station_name: '出动星河路站',
      vehicle_count: 4,
      vehicle_count_known: true,
      personnel_count: 18,
      personnel_count_known: true,
      deployment_status: 'mobilized',
      information_source: 'external_sync',
      updated_at: 2000,
    },
    // 滨江路站冲突组（全 external_sync）
    {
      id: 'f3',
      station_name: '青川滨江路站',
      vehicle_count: 4,
      vehicle_count_known: true,
      personnel_count: 4,
      personnel_count_known: true,
      deployment_status: 'dispatched',
      information_source: 'external_sync',
      updated_at: 1000,
    },
    {
      id: 'f4',
      station_name: '滨江路站',
      vehicle_count: 4,
      vehicle_count_known: true,
      personnel_count: 18,
      personnel_count_known: true,
      deployment_status: 'mobilized',
      information_source: 'external_sync',
      updated_at: 3000,
    },
    // 高新站冲突组（包含人工编辑行 -> 必须整组跳过）
    {
      id: 'f5',
      station_name: '青川高新消防站',
      vehicle_count: 1,
      vehicle_count_known: true,
      personnel_count: 4,
      personnel_count_known: true,
      deployment_status: 'dispatched',
      information_source: 'external_sync',
      updated_at: 1000,
    },
    {
      id: 'f6',
      station_name: '高新站',
      vehicle_count: 2,
      vehicle_count_known: true,
      personnel_count: 8,
      personnel_count_known: true,
      deployment_status: 'mobilized',
      information_source: 'manual',
      updated_at: 2500,
    },
    // 无冲突单行
    {
      id: 'f7',
      station_name: '南山专职队',
      vehicle_count: 1,
      vehicle_count_known: true,
      personnel_count: 5,
      personnel_count_known: true,
      deployment_status: 'mobilized',
      information_source: 'external_sync',
      updated_at: 3000,
    },
  ];

  const plan = planActiveIncidentForceCleanup(forces, {
    districtHint: '青川县',
    presetStations: [
      { id: 'st-1', name: '星河路站', kind: 'system' },
      { id: 'st-2', name: '滨江路站', kind: 'system' },
    ],
  });

  assert.equal(plan.mergeGroups.length, 2);
  assert.equal(plan.skippedGroups.length, 1);
  assert.equal(plan.skippedGroups[0].canonical_key, '高新站');
  assert.equal(plan.skippedGroups[0].reason, 'contains_non_external_sync');

  const g1 = plan.mergeGroups.find((g) => g.canonical_key === '星河路站');
  assert.ok(g1);
  assert.equal(g1.merged.station_name, '星河路站');
  assert.equal(g1.merged.station_id, 'st-1');
  assert.equal(g1.merged.vehicle_count, 4);
  assert.equal(g1.merged.personnel_count, 18);
  assert.equal(g1.merged.personnel_count_known, true);
  assert.equal(g1.merged.deployment_status, 'mobilized');
  assert.equal(g1.remove.length, 1);

  const g2 = plan.mergeGroups.find((g) => g.canonical_key === '滨江路站');
  assert.ok(g2);
  assert.equal(g2.merged.station_name, '滨江路站');
  assert.equal(g2.merged.station_id, 'st-2');
  assert.equal(g2.merged.vehicle_count, 4);
  assert.equal(g2.merged.personnel_count, 18);
  assert.equal(g2.remove.length, 1);
});

test('parseStructuredForces: 同站 0 车/0 人占位可被后续正整数覆盖', () => {
  const res = parseStructuredForces({
    district_name: '青川县',
    dispatched_forces: [
      { station_name: '青川星河路站', vehicle_count: 0, personnel_count: 0, deployment_status: 'dispatched' },
      { station_name: '星河路站', vehicle_count: 3, personnel_count: 15, deployment_status: 'mobilized' },
    ],
  });
  assert.equal(res.length, 1);
  assert.equal(res[0].station_name, '星河路站');
  assert.equal(res[0].vehicle_count, 3);
  assert.equal(res[0].personnel_count, 15);
  assert.equal(res[0].deployment_status, 'mobilized');
});

test('cleanup-dup-active-forces: extractBrigadeHint 与 unit_station_id 跨组唯一约束防护', () => {
  assert.equal(extractBrigadeHint({ situation: '青川大队指挥中心接到报警称厂房起火' }), '青川大队');
  assert.equal(extractBrigadeHint({ brigade_name: '青川县消防救援大队' }), '青川县消防救援大队');

  // 若某个 preset.unit_station_id 已被本警情其他未合并行占用，则合并组回填时不得复用该 unit_station_id
  const plan = planActiveIncidentForceCleanup([
    {
      id: 'f-other',
      station_name: '南山专职队',
      unit_station_id: 'us-shared',
      vehicle_count: 1,
      vehicle_count_known: true,
      personnel_count: 5,
      personnel_count_known: true,
      information_source: 'manual',
      updated_at: 1000,
    },
    {
      id: 'f-dup-1',
      station_name: '青川星河路站',
      unit_station_id: null,
      vehicle_count: 3,
      vehicle_count_known: true,
      personnel_count: 0,
      personnel_count_known: false,
      information_source: 'external_sync',
      updated_at: 1000,
    },
    {
      id: 'f-dup-2',
      station_name: '星河路站',
      unit_station_id: null,
      vehicle_count: 3,
      vehicle_count_known: true,
      personnel_count: 15,
      personnel_count_known: true,
      information_source: 'external_sync',
      updated_at: 2000,
    },
  ], {
    brigadeHint: '青川大队',
    presetStations: [
      { id: 'us-shared', name: '星河路站', kind: 'unit' },
    ],
  });

  assert.equal(plan.mergeGroups.length, 1);
  assert.equal(plan.mergeGroups[0].merged.station_name, '星河路站');
  assert.equal(plan.mergeGroups[0].merged.unit_station_id, null, '已被其他行占用的 unit_station_id 不得重复回填');
});
