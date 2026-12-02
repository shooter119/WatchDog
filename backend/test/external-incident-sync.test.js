const test = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');

const {
  computeExternalDetailSyncPatch,
  computeExternalForceSyncPlan,
  findNewDispatchedForces,
  markManualEditedFields,
} = require('../src/external-incident-sync');
const { buildRuleFallbackStructured } = require('../src/external-incident-organizer');
const policeApiService = require('../src/police-api-service');
const app = require('../src/server');

async function startTestServer() {
  const server = http.createServer(app);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();
  return { server, base: `http://127.0.0.1:${port}` };
}

test('computeExternalDetailSyncPatch: 状态演进与灾情增量字段自动合并，不清空已有值', () => {
  const initial = {
    external_id: 'ext-sync-1',
    incident_status: '出动',
    level: '一级',
    dispatch_summary: '2车 1站 (主调: 示例一站)',
    location: '示例县工业路18号',
    situation: '厂房冒烟',
  };

  const upstream1 = {
    incident_status: '到场',
    incident_level: '二级',
    dispatch_summary: '4车 2站 (主调: 示例一站)',
    dispatch_vehicle: '4',
    dispatch_organization: '2',
    squadron_name: '示例一站',
    trapped: '1人被困',
    situation_detail: '厂房冒烟，二层堆垛起火，1人被困',
    crime_address: '', // 上游空值不应清空已有 location
  };

  const res1 = computeExternalDetailSyncPatch(initial, upstream1, { version: 1, updatedBy: 'device-1' });
  assert.equal(res1.changed, true);
  assert.equal(res1.nextData.incident_status, '到场');
  assert.equal(res1.nextData.level, '二级');
  assert.equal(res1.nextData.trapped, '1人被困');
  assert.equal(res1.nextData.dispatch_summary, '4车 2站 (主调: 示例一站)');
  assert.equal(res1.nextData.location, '示例县工业路18号', '上游空值绝不清空现有地址');
  assert.equal(res1.nextData.situation, '厂房冒烟，二层堆垛起火，1人被困');
  assert.ok(res1.nextData._external_synced);

  // 二次无变化时返回 changed=false（幂等不刷写）
  const resSame = computeExternalDetailSyncPatch(res1.nextData, upstream1, { version: 2, updatedBy: 'police_api_sync' });
  assert.equal(resSame.changed, false);
});

test('computeExternalDetailSyncPatch: 人工编辑过的字段（_manual_fields）绝不被上游同步覆盖', () => {
  const before = {
    external_id: 'ext-sync-2',
    incident_status: '出动',
    location: '示例路旧地址',
    level: '一级',
    situation: '初始报警描述',
    _external_synced: {
      incident_status: '出动',
      location: '示例路旧地址',
      level: '一级',
      situation: '初始报警描述',
    },
  };
  const afterManual = markManualEditedFields(
    before,
    { location: '示例路88号西门仓库（人工核实）', situation: '现场核实为配电箱起火' },
    {
      ...before,
      location: '示例路88号西门仓库（人工核实）',
      situation: '现场核实为配电箱起火',
    },
  );
  assert.deepEqual(afterManual._manual_fields.sort(), ['location', 'situation']);

  const upstream = {
    incident_status: '到场',
    incident_level: '二级',
    crime_address: '示例路粗略地址',
    incident_describe: '上游旧描述补充',
  };

  const synced = computeExternalDetailSyncPatch(afterManual, upstream, { version: 2, updatedBy: 'device-human' });
  assert.equal(synced.changed, true);
  assert.equal(synced.nextData.incident_status, '到场', '官方状态正常同步');
  assert.equal(synced.nextData.level, '二级', '未人工改过的等级随上游升级');
  assert.equal(synced.nextData.location, '示例路88号西门仓库（人工核实）', '人工核实地址不被覆盖');
  assert.equal(synced.nextData.situation, '现场核实为配电箱起火', '人工核实情况不被覆盖');
});

test('findNewDispatchedForces: 仅追加新队站、同名规范化去重、绝不删除已有力量', () => {
  const existing = [
    { id: 'f1', station_name: '示例一站', vehicle_count: 2 },
    { id: 'f2', station_name: '现场手动补充队', vehicle_count: 1 },
  ];
  const upstream = [
    { station_name: '示例一站', vehicle_count: 2 },
    { station_name: '示例二站', vehicle_count: 3 },
    { station_name: '示例二站', vehicle_count: 3 },
  ];
  const additions = findNewDispatchedForces(existing, upstream);
  assert.equal(additions.length, 1);
  assert.equal(additions[0].station_name, '示例二站');
});

test('后台轮询 syncActiveIncidentsFromExternal: 建档时为出动，上游演进到场并新增增援队站后自动更新档案', async () => {
  const { server, base } = await startTestServer();
  try {
    const ts = Date.now();
    const extId = `ext-dyn-${ts}`;
    const extNum = `POL-DYN-${ts}`;
    const initialExt = {
      external_id: extId,
      incident_number: extNum,
      crime_address: '示例省示例市示例县示范大道66号',
      district_name: '示例县',
      incident_type: '火灾扑救',
      incident_status: '出动',
      incident_level: '一级',
      incident_describe: '厂房外墙起火',
      squadron_name: '示例一站',
      dispatch_vehicle: '2',
      dispatch_organization: '1',
      dispatched_forces: [{ station_name: '示例一站', vehicle_count: 2, deployment_status: 'dispatched' }],
      register_time: ts - 600000,
    };

    // 1. 10 分钟前以「出动」状态建档进入
    const claimRes = await fetch(`${base}/api/incidents/claim-external`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'X-Device-Id': 'device-dyn-1',
        'X-Unit-Id': 'example-county-fire-rescue',
        'X-Unit-Code': '1001',
        'X-Op-Id': `claim-dyn-${ts}`,
      },
      body: JSON.stringify({ external_incident: initialExt, actor_name: '张三' }),
    });
    assert.equal(claimRes.status, 201);
    const created = await claimRes.json();
    assert.equal(created.info.incident_status, '出动');
    assert.equal(created.forces.length, 1);

    // 2. 10 分钟后后台轮询抓到上游最新动态：到场 + 二级 + 增援示例二站
    const updatedExt = {
      ...initialExt,
      incident_status: '到场',
      official_status: '到场',
      incident_level: '二级',
      dispatch_vehicle: '5',
      dispatch_organization: '2',
      dispatch_summary: '5车 2站 (主调: 示例一站)',
      dispatched_forces: [
        { station_name: '示例一站', vehicle_count: 2, deployment_status: 'dispatched' },
        { station_name: '示例二站', vehicle_count: 3, deployment_status: 'dispatched' },
      ],
    };
    policeApiService._setCacheForTest({ data: [updatedExt], fetchedAt: Date.now() });

    const summary = await app._syncActiveIncidentsFromExternalForTest([updatedExt]);
    assert.equal(summary.synced, 1);
    assert.equal(summary.updated, 1);
    assert.equal(summary.forcesAdded, 1);

    // 3. 校验档案详情与参战力量已动态更新（无需任何人打开选警情页）
    const viewRes = await fetch(`${base}/api/incidents/${created.id}`, {
      headers: {
        'X-Device-Id': 'device-dyn-1',
        'X-Unit-Id': 'example-county-fire-rescue',
        'X-Unit-Code': '1001',
      },
    });
    assert.equal(viewRes.status, 200);
    const refreshed = await viewRes.json();
    assert.equal(refreshed.info.incident_status, '到场');
    assert.equal(refreshed.info.level, '二级');
    assert.equal(refreshed.info.dispatch_summary, '5车 2站 (主调: 示例一站)');
    assert.equal(refreshed.forces.length, 2);
    assert.ok(refreshed.forces.some((f) => f.station_name === '示例二站'));
  } finally {
    policeApiService._resetCacheForTest();
    server.close();
  }
});

test('computeExternalForceSyncPlan: 上游返回 null 不冲掉已知人数，人工行与已删站点受严格保护', () => {
  const existing = [
    {
      id: 'f-sync-1',
      station_name: '青川星河路站',
      vehicle_count: 3,
      vehicle_count_known: true,
      personnel_count: 15,
      personnel_count_known: true,
      deployment_status: 'dispatched',
      information_source: 'external_sync',
      version: 1,
    },
    {
      id: 'f-manual-1',
      station_name: '滨江路站',
      vehicle_count: 2,
      vehicle_count_known: true,
      personnel_count: 10,
      personnel_count_known: true,
      deployment_status: 'mobilized',
      information_source: 'manual',
      version: 2,
    },
  ];
  const upstream = [
    // 上游人数未知(null)但状态升级为 mobilized，且名称为简洁简称
    { station_name: '星河路站', vehicle_count: 3, personnel_count: null, deployment_status: 'mobilized' },
    // 试图改写人工行 -> 应被拦截跳过
    { station_name: '青川滨江路站', vehicle_count: 4, personnel_count: 18, deployment_status: 'mobilized' },
    // 已被人工删除的站点 -> 应被跳过
    { station_name: '高新站', vehicle_count: 1, personnel_count: 4, deployment_status: 'mobilized' },
    // 汇总伪站名 -> 应被拦截
    { station_name: '出动4站', vehicle_count: 9, personnel_count: 42, deployment_status: 'mobilized' },
  ];

  const plan = computeExternalForceSyncPlan(existing, upstream, {
    districtHint: '青川县',
    dismissedForceKeys: ['高新站'],
  });

  assert.equal(plan.toInsert.length, 0);
  assert.equal(plan.toUpdate.length, 1);
  assert.equal(plan.toUpdate[0].id, 'f-sync-1');
  assert.equal(plan.toUpdate[0].station_name, '星河路站');
  assert.equal(plan.toUpdate[0].vehicle_count, 3);
  assert.equal(plan.toUpdate[0].personnel_count, 15, '上游为 null 绝不把已知人数冲回待补充');
  assert.equal(plan.toUpdate[0].personnel_count_known, true);
  assert.equal(plan.toUpdate[0].deployment_status, 'mobilized');
  assert.equal(plan.toUpdate[0].information_source, 'external_sync');
});

test('端到端 3 轮真实场景还原: homeinfo -> 草稿误写 -> 终稿修正，最终精确收敛为 4 支队伍 9 车 42 人', async () => {
  const { server, base } = await startTestServer();
  try {
    const ts = Date.now();
    const extId = `ext-3round-${ts}`;
    const extNum = `POL-3ROUND-${ts}`;

    // 第 1 轮（20:29）：认领建档，模拟 homeinfo 返回带辖区前缀的 2 支队伍（星河路站人数待补充、滨江路站4车4人）
    const round1Ext = {
      external_id: extId,
      incident_number: extNum,
      crime_address: '青川县开发区示范大道18号某厂区',
      district_name: '青川县',
      incident_type: '火灾扑救',
      incident_status: '出动',
      incident_describe: '房子起火',
      squadron_name: '青川星河路站',
      dispatch_vehicle: '7',
      dispatch_organization: '2',
      dispatched_forces: [
        { station_name: '青川星河路站', vehicle_count: 3, personnel_count: null, deployment_status: 'dispatched' },
        { station_name: '青川滨江路站', vehicle_count: 4, personnel_count: 4, deployment_status: 'dispatched' },
      ],
      register_time: ts - 3600000,
    };

    const claimRes = await fetch(`${base}/api/incidents/claim-external`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'X-Device-Id': 'device-3round-1',
        'X-Unit-Id': 'example-county-fire-rescue',
        'X-Unit-Code': '1001',
        'X-Op-Id': `claim-3round-${ts}`,
      },
      body: JSON.stringify({ external_incident: round1Ext, actor_name: '张三' }),
    });
    assert.equal(claimRes.status, 201);
    const created = await claimRes.json();
    assert.equal(created.forces.length, 2);

    // 第 2 轮（20:50）：接警员草稿误写「出动星河路站4车18人，滨江路站」
    const round2Organized = buildRuleFallbackStructured({
      ...round1Ext,
      incident_status: '到场',
      dispatch_vehicle: '8',
      dispatch_organization: '3',
      incident_describe: '2026年12月1日，青川大队指挥中心接到报警称某厂区堆垛起火，出动星河路站4车18人，滨江路站',
      dispatched_forces: null,
    });
    const sync2 = await app._syncActiveIncidentsFromExternalForTest([round2Organized]);
    assert.equal(sync2.forcesAdded, 0, '同站异名绝不重复插入');
    assert.equal(sync2.forcesUpdated, 1, '星河路站应就地演进更新并净化站名');

    // 第 3 轮（21:07）：接警员终稿修正「出动星河路站3车15人，滨江路站4车18人，南山专职队1车5人，高新站1车4人」
    const round3Organized = buildRuleFallbackStructured({
      ...round1Ext,
      incident_status: '出水',
      squadron_name: '青川滨江路站',
      dispatch_vehicle: '9',
      dispatch_organization: '4',
      incident_describe: '2026年12月1日，青川大队指挥中心接到报警称某厂区堆垛起火，出动星河路站3车15人，滨江路站4车18人，南山专职队1车5人，高新站1车4人前往处置，20时50分滨江路站到场',
      dispatched_forces: null,
    });
    const sync3 = await app._syncActiveIncidentsFromExternalForTest([round3Organized]);
    assert.equal(sync3.forcesAdded, 2, '仅新增南山专职队与高新站');
    assert.equal(sync3.forcesUpdated, 2, '星河路站由 4车18人 修正为 3车15人，滨江路站由 4车4人 更新为 4车18人');

    const viewRes = await fetch(`${base}/api/incidents/${created.id}`, {
      headers: {
        'X-Device-Id': 'device-3round-1',
        'X-Unit-Id': 'example-county-fire-rescue',
        'X-Unit-Code': '1001',
      },
    });
    assert.equal(viewRes.status, 200);
    const view = await viewRes.json();

    assert.equal(view.forces.length, 4, '精确收敛为 4 支队伍，零重复');
    const byName = Object.fromEntries(view.forces.map((f) => [f.station_name, f]));
    assert.equal(byName['星河路站'].vehicle_count, 3);
    assert.equal(byName['星河路站'].personnel_count, 15);
    assert.equal(byName['滨江路站'].vehicle_count, 4);
    assert.equal(byName['滨江路站'].personnel_count, 18);
    assert.equal(byName['南山专职队'].vehicle_count, 1);
    assert.equal(byName['南山专职队'].personnel_count, 5);
    assert.equal(byName['高新站'].vehicle_count, 1);
    assert.equal(byName['高新站'].personnel_count, 4);
    assert.equal(view.force_station_count, 4);
    assert.equal(view.vehicle_count, 9);
    assert.equal(view.personnel_count, 42);
    assert.equal(view.unknown_personnel_station_count, 0);

    // 额外校验：上游后续推送 personnel_count=null 时绝不把已知 15 人冲回待补充
    const round4Unknown = {
      ...round3Organized,
      dispatched_forces: [
        { station_name: '星河路站', vehicle_count: 3, personnel_count: null, deployment_status: 'mobilized' },
      ],
    };
    const sync4 = await app._syncActiveIncidentsFromExternalForTest([round4Unknown]);
    assert.equal(sync4.forcesUpdated, 0);

    // 人工优先权校验：指挥员 PATCH 修改星河路站为 5车22人 -> 下一轮同步绝不覆盖
    const patchRes = await fetch(`${base}/api/incidents/${created.id}/forces/${byName['星河路站'].id}`, {
      method: 'PATCH',
      headers: {
        'Content-Type': 'application/json',
        'X-Device-Id': 'device-3round-1',
        'X-Unit-Id': 'example-county-fire-rescue',
        'X-Unit-Code': '1001',
        'X-Actor-Name': 'tester',
        'X-Op-Id': `patch-manual-${ts}`,
      },
      body: JSON.stringify({
        vehicle_count: 5,
        personnel_count: 22,
        vehicle_count_known: true,
        personnel_count_known: true,
        expected_version: byName['星河路站'].version,
      }),
    });
    assert.equal(patchRes.status, 200);
    const patchedForce = await patchRes.json();
    assert.equal(patchedForce.information_source, 'manual');

    // 指挥员 DELETE 删除高新站 -> 下一轮同步绝不再插回
    const delRes = await fetch(`${base}/api/incidents/${created.id}/forces/${byName['高新站'].id}`, {
      method: 'DELETE',
      headers: {
        'X-Device-Id': 'device-3round-1',
        'X-Unit-Id': 'example-county-fire-rescue',
        'X-Unit-Code': '1001',
        'X-Actor-Name': 'tester',
        'X-Op-Id': `del-manual-${ts}`,
      },
    });
    assert.equal(delRes.status, 200);

    // 再次执行上游轮询（仍含 星河路站 3车15人 与 高新站 1车4人）
    const sync5 = await app._syncActiveIncidentsFromExternalForTest([round3Organized]);
    assert.equal(sync5.forcesAdded, 0, '人工删除的站点不再被轮询插回');
    assert.equal(sync5.forcesUpdated, 0, '人工编辑的站点不再被上游覆盖');

    const finalRes = await fetch(`${base}/api/incidents/${created.id}`, {
      headers: {
        'X-Device-Id': 'device-3round-1',
        'X-Unit-Id': 'example-county-fire-rescue',
        'X-Unit-Code': '1001',
      },
    });
    const finalView = await finalRes.json();
    assert.equal(finalView.forces.length, 3);
    const finalStar = finalView.forces.find((f) => f.station_name === '星河路站');
    assert.equal(finalStar.vehicle_count, 5);
    assert.equal(finalStar.personnel_count, 22);
    assert.ok(!finalView.forces.some((f) => f.station_name === '高新站'));

    // 恢复清理验证：手动 POST 重新添加曾删除的「高新站」后，_dismissed_force_keys 被清除且保留人工优先权
    const reAddRes = await fetch(`${base}/api/incidents/${created.id}/forces`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'X-Device-Id': 'device-3round-1',
        'X-Unit-Id': 'example-county-fire-rescue',
        'X-Unit-Code': '1001',
        'X-Actor-Name': 'tester',
        'X-Op-Id': `readd-manual-${ts}`,
      },
      body: JSON.stringify({
        station_name: '高新站',
        vehicle_count: 2,
        personnel_count: 8,
        vehicle_count_known: true,
        personnel_count_known: true,
      }),
    });
    assert.equal(reAddRes.status, 201);
    const reAddedForce = await reAddRes.json();
    assert.equal(reAddedForce.information_source, 'manual');

    // 同步确认：人工恢复的高新站不会被上游改写也不重复插入
    const syncAfterReAdd = await app._syncActiveIncidentsFromExternalForTest([round3Organized]);
    assert.equal(syncAfterReAdd.forcesAdded, 0);
    assert.equal(syncAfterReAdd.forcesUpdated, 0);

    // 并发 DELETE 两个站点，验证 _dismissed_force_keys 均被保留、无丢更新（下一轮轮询均不再插回）
    const targetB = finalView.forces.find((f) => f.station_name === '滨江路站');
    const targetN = finalView.forces.find((f) => f.station_name === '南山专职队');
    const [delB, delN] = await Promise.all([
      fetch(`${base}/api/incidents/${created.id}/forces/${targetB.id}`, {
        method: 'DELETE',
        headers: {
          'X-Device-Id': 'device-3round-1',
          'X-Unit-Id': 'example-county-fire-rescue',
          'X-Unit-Code': '1001',
          'X-Actor-Name': 'tester',
          'X-Op-Id': `del-concurrent-b-${ts}`,
        },
      }),
      fetch(`${base}/api/incidents/${created.id}/forces/${targetN.id}`, {
        method: 'DELETE',
        headers: {
          'X-Device-Id': 'device-3round-1',
          'X-Unit-Id': 'example-county-fire-rescue',
          'X-Unit-Code': '1001',
          'X-Actor-Name': 'tester',
          'X-Op-Id': `del-concurrent-n-${ts}`,
        },
      }),
    ]);
    assert.equal(delB.status, 200);
    assert.equal(delN.status, 200);

    const syncAfterConcurrentDel = await app._syncActiveIncidentsFromExternalForTest([round3Organized]);
    assert.equal(syncAfterConcurrentDel.forcesAdded, 0, '并发删除的两个站点均应保留在 _dismissed_force_keys 中不被插回');
    const afterConcurrentView = await (await fetch(`${base}/api/incidents/${created.id}`, {
      headers: {
        'X-Device-Id': 'device-3round-1',
        'X-Unit-Id': 'example-county-fire-rescue',
        'X-Unit-Code': '1001',
      },
    })).json();
    assert.ok(!afterConcurrentView.forces.some((f) => f.station_name === '滨江路站'));
    assert.ok(!afterConcurrentView.forces.some((f) => f.station_name === '南山专职队'));
    assert.ok(afterConcurrentView.forces.some((f) => f.station_name === '高新站'));
  } finally {
    policeApiService._resetCacheForTest();
    server.close();
  }
});
