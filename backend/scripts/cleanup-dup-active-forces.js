#!/usr/bin/env node
'use strict';

const {
  cleanStationName,
  isPollutedStationName,
  canonicalStationKey,
} = require('../src/station-name-normalizer');

function extractBrigadeHint(detailData = {}) {
  if (!detailData || typeof detailData !== 'object') return '';
  if (typeof detailData.brigade_name === 'string' && detailData.brigade_name.trim()) {
    return detailData.brigade_name.trim();
  }
  const combined = `${detailData.situation || ''} ${detailData.raw_merged_text || ''}`;
  const match = combined.match(/([\u4e00-\u9fa5]{2,8}(?:消防救援大队|消防大队|消防救援支队|消防支队|大队|支队))/);
  return match ? match[1] : '';
}

function isKnownFlag(val) {
  return val !== false && val !== 0;
}

function scoreForceForKeep(force, canonicalKey) {
  let score = 0;
  const vKnown = isKnownFlag(force.vehicle_count_known) && Number(force.vehicle_count) > 0;
  const pKnown = isKnownFlag(force.personnel_count_known) && Number(force.personnel_count) > 0;
  if (vKnown) score += 20;
  if (pKnown) score += 30;
  if (!isPollutedStationName(force.station_name)) score += 15;
  if (cleanStationName(force.station_name) === canonicalKey) score += 10;
  if (force.station_id || force.unit_station_id) score += 5;
  return score;
}

/**
 * 针对单起 active 警情的 forces 列表计算重复冲突组合并计划（纯函数，便于单测）。
 *
 * 严格红线：
 * - 仅处理同一 canonicalStationKey 下数量 >= 2 的冲突组；
 * - 冲突组内所有行必须全部满足 information_source === 'external_sync'，
 *   只要存在任何人工编辑/手动新增/导入行（manual / import / null），整组跳过不动。
 */
function planActiveIncidentForceCleanup(forces = [], {
  districtHint = '',
  brigadeHint = '',
  presetStations = [],
} = {}) {
  const hints = { districtHint, brigadeHint };
  const presetByKey = new Map();
  for (const s of Array.isArray(presetStations) ? presetStations : []) {
    const name = cleanStationName(s?.name || s?.station_name);
    const key = canonicalStationKey(name, hints);
    if (key && !presetByKey.has(key)) {
      presetByKey.set(key, {
        name,
        station_id: s?.station_id || (s?.kind === 'system' ? s.id : null) || null,
        unit_station_id: s?.unit_station_id || (s?.kind === 'unit' ? s.id : null) || null,
      });
    }
  }

  const groups = new Map();
  for (const force of Array.isArray(forces) ? forces : []) {
    const key = canonicalStationKey(force?.station_name, hints);
    if (!key) continue;
    const list = groups.get(key) || [];
    list.push(force);
    groups.set(key, list);
  }

  const mergeGroups = [];
  const skippedGroups = [];

  // 记录同警情内已被所有行占用的 unit_station_id（映射为持有的 force.id 集合），
  // 回填 preset.unit_station_id 前校验不与其他组冲突，防止触发唯一约束
  const unitStationOwners = new Map();
  for (const f of Array.isArray(forces) ? forces : []) {
    if (f?.unit_station_id) {
      const owners = unitStationOwners.get(f.unit_station_id) || new Set();
      owners.add(f.id);
      unitStationOwners.set(f.unit_station_id, owners);
    }
  }
  const claimedUnitStationIds = new Set();

  for (const [canonicalKey, group] of groups.entries()) {
    if (group.length < 2) continue;

    // 红线校验：冲突组内所有行均必须为 external_sync
    if (group.some((f) => f?.information_source !== 'external_sync')) {
      skippedGroups.push({
        canonical_key: canonicalKey,
        reason: 'contains_non_external_sync',
        force_ids: group.map((f) => f.id),
      });
      continue;
    }

    // 选出最适合保留的主行（信息最完整、更新最新）
    const sortedForKeep = [...group].sort((a, b) => {
      const scoreDiff = scoreForceForKeep(b, canonicalKey) - scoreForceForKeep(a, canonicalKey);
      if (scoreDiff !== 0) return scoreDiff;
      const updatedDiff = (Number(b.updated_at) || 0) - (Number(a.updated_at) || 0);
      if (updatedDiff !== 0) return updatedDiff;
      return (Number(b.created_at) || 0) - (Number(a.created_at) || 0);
    });
    const keep = sortedForKeep[0];
    const remove = sortedForKeep.slice(1);
    const groupIds = new Set(group.map((f) => f.id));

    // 按更新时间降序挑选最新有效车次与人数
    const byRecency = [...group].sort((a, b) => {
      const updatedDiff = (Number(b.updated_at) || 0) - (Number(a.updated_at) || 0);
      if (updatedDiff !== 0) return updatedDiff;
      return (Number(b.created_at) || 0) - (Number(a.created_at) || 0);
    });

    const latestKnownVehicle = byRecency.find((f) => isKnownFlag(f.vehicle_count_known) && Number(f.vehicle_count) > 0)
      || byRecency.find((f) => isKnownFlag(f.vehicle_count_known));
    const latestKnownPersonnel = byRecency.find((f) => isKnownFlag(f.personnel_count_known) && Number(f.personnel_count) > 0)
      || byRecency.find((f) => isKnownFlag(f.personnel_count_known));

    const vehicleCountKnown = Boolean(latestKnownVehicle);
    const vehicleCount = vehicleCountKnown ? Number(latestKnownVehicle.vehicle_count) || 0 : 0;
    const personnelCountKnown = Boolean(latestKnownPersonnel);
    const personnelCount = personnelCountKnown ? Number(latestKnownPersonnel.personnel_count) || 0 : 0;

    const preset = presetByKey.get(canonicalKey) || null;
    const cleanCandidates = group
      .map((f) => cleanStationName(f.station_name))
      .filter(Boolean);
    const preferredName =
      preset?.name ||
      cleanCandidates.find((n) => n === canonicalKey) ||
      cleanCandidates.sort((a, b) => a.length - b.length)[0] ||
      canonicalKey;

    const deploymentStatus = group.some((f) => f.deployment_status === 'mobilized')
      ? 'mobilized'
      : (keep.deployment_status || 'dispatched');

    const stationId = group.find((f) => f.station_id)?.station_id || preset?.station_id || null;
    const existingGroupUnitStationId = group.find((f) => f.unit_station_id)?.unit_station_id || null;
    let unitStationId = existingGroupUnitStationId;
    if (!unitStationId && preset?.unit_station_id) {
      const owners = unitStationOwners.get(preset.unit_station_id);
      const ownedByOtherGroup = owners && [...owners].some((id) => !groupIds.has(id));
      if (!ownedByOtherGroup && !claimedUnitStationIds.has(preset.unit_station_id)) {
        unitStationId = preset.unit_station_id;
      }
    }
    if (unitStationId) {
      claimedUnitStationIds.add(unitStationId);
    }

    mergeGroups.push({
      canonical_key: canonicalKey,
      keep,
      remove,
      merged: {
        id: keep.id,
        station_name: preferredName,
        station_id: stationId,
        unit_station_id: unitStationId,
        vehicle_count: vehicleCount,
        vehicle_count_known: vehicleCountKnown,
        personnel_count: personnelCount,
        personnel_count_known: personnelCountKnown,
        deployment_status: deploymentStatus,
        information_source: 'external_sync',
      },
    });
  }

  return { mergeGroups, skippedGroups };
}

async function runCleanupCli(argv = process.argv.slice(2)) {
  const apply = argv.includes('--apply');
  const dryRun = !apply;
  const incidentArgIdx = argv.indexOf('--incident-id');
  const onlyIncidentId = incidentArgIdx >= 0 ? String(argv[incidentArgIdx + 1] || '').trim() : '';

  const store = require('../src/postgres-store');
  const db = require('../src/db-postgres');

  await db.ready;

  const { rows: activeIncidents } = onlyIncidentId
    ? await store.query("SELECT * FROM incidents WHERE status = 'active' AND id = $1 ORDER BY created_at DESC", [onlyIncidentId])
    : await store.query("SELECT * FROM incidents WHERE status = 'active' ORDER BY created_at DESC");

  console.log(`[cleanup-dup-active-forces] mode=${dryRun ? 'DRY-RUN' : 'APPLY'} active_incidents=${activeIncidents.length}`);

  let affectedIncidents = 0;
  let totalGroupsMerged = 0;
  let totalRowsRemoved = 0;

  for (const incident of activeIncidents) {
    const forces = await db.listIncidentForces(incident.id);
    if (forces.length < 2) continue;

    const { rows: detailRows } = await store.query(
      'SELECT data FROM incident_details WHERE incident_id = $1 LIMIT 1',
      [incident.id],
    );
    const detailData = detailRows[0]?.data || {};
    const districtHint = detailData.administrative_area || '';
    const brigadeHint = extractBrigadeHint(detailData);

    let presetStations = [];
    if (incident.unit_id) {
      const systemStations = await db.listStations(incident.unit_id);
      const { rows: unitStations } = await store.query(
        'SELECT id, name FROM unit_stations WHERE unit_id = $1 AND active = TRUE',
        [incident.unit_id],
      );
      presetStations = [
        ...unitStations.map((s) => ({ id: s.id, name: s.name, kind: 'unit' })),
        ...systemStations.map((s) => ({ id: s.id, name: s.name, kind: 'system' })),
      ];
    }

    const { mergeGroups, skippedGroups } = planActiveIncidentForceCleanup(forces, {
      districtHint,
      brigadeHint,
      presetStations,
    });

    if (skippedGroups.length > 0) {
      console.log(`  [skip] incident=${incident.id} skipped_non_external_groups=${skippedGroups.length}`);
    }
    if (mergeGroups.length === 0) continue;

    affectedIncidents++;
    console.log(`\n[incident] id=${incident.id} title=${incident.title || incident.number || ''} groups=${mergeGroups.length}`);
    for (const g of mergeGroups) {
      console.log(`  - key=${g.canonical_key}`);
      console.log(`    keep:   id=${g.keep.id} "${g.keep.station_name}" (${g.keep.vehicle_count}车/${g.keep.personnel_count_known ? g.keep.personnel_count + '人' : '待补充'}) -> "${g.merged.station_name}" (${g.merged.vehicle_count}车/${g.merged.personnel_count_known ? g.merged.personnel_count + '人' : '待补充'})`);
      for (const r of g.remove) {
        console.log(`    remove: id=${r.id} "${r.station_name}" (${r.vehicle_count}车/${r.personnel_count_known ? r.personnel_count + '人' : '待补充'})`);
      }
    }

    if (dryRun) {
      totalGroupsMerged += mergeGroups.length;
      totalRowsRemoved += mergeGroups.reduce((sum, g) => sum + g.remove.length, 0);
      continue;
    }

    // 事务执行：先删冗余行再更新保留行，写 forces_merged 审计事件并广播同步事件
    await store.transaction(async () => {
      const { rows: lockedInc } = await store.query(
        "SELECT id, unit_id, status FROM incidents WHERE id = $1 FOR UPDATE",
        [incident.id],
      );
      if (!lockedInc[0] || lockedInc[0].status !== 'active') {
        console.log(`  [abort] incident=${incident.id} is no longer active`);
        return;
      }

      const now = Date.now();
      for (const g of mergeGroups) {
        const removeIds = g.remove.map((r) => r.id);
        // 二次校验红线：确保数据库最新状态仍全为 external_sync
        const { rows: currentGroupRows } = await store.query(
          'SELECT * FROM incident_forces WHERE incident_id = $1 AND id = ANY($2::text[]) FOR UPDATE',
          [incident.id, [g.keep.id, ...removeIds]],
        );
        if (currentGroupRows.length < 2 || currentGroupRows.some((row) => row.information_source !== 'external_sync')) {
          console.log(`  [skip-tx] incident=${incident.id} key=${g.canonical_key} changed during transaction`);
          continue;
        }

        await store.query(
          'DELETE FROM incident_forces WHERE incident_id = $1 AND id = ANY($2::text[])',
          [incident.id, removeIds],
        );

        const { rows: updatedRows } = await store.query(
          `UPDATE incident_forces
           SET station_name = $2,
               station_id = $3,
               unit_station_id = $4,
               vehicle_count = $5,
               vehicle_count_known = $6,
               personnel_count = $7,
               personnel_count_known = $8,
               deployment_status = $9,
               information_source = 'external_sync',
               updated_at = $10,
               version = version + 1
           WHERE id = $1 AND incident_id = $11
           RETURNING *`,
          [
            g.keep.id,
            g.merged.station_name,
            g.merged.station_id,
            g.merged.unit_station_id,
            g.merged.vehicle_count,
            g.merged.vehicle_count_known,
            g.merged.personnel_count,
            g.merged.personnel_count_known,
            g.merged.deployment_status,
            now,
            incident.id,
          ],
        );
        const afterRow = updatedRows[0];

        await db.appendIncidentEvent({
          incidentId: incident.id,
          type: 'forces_merged',
          occurredAt: now,
          recordedAt: now,
          actorDeviceId: 'cleanup_dup_active_forces',
          actorName: '系统清理脚本',
          source: 'online',
          payload: {
            canonical_key: g.canonical_key,
            target_id: g.keep.id,
            removed_ids: removeIds,
            before: [g.keep, ...g.remove],
            after: afterRow,
          },
        });

        if (incident.unit_id && typeof db.appendSyncEvent === 'function') {
          for (const removedId of removeIds) {
            await db.appendSyncEvent({
              unitId: incident.unit_id,
              incidentId: incident.id,
              eventType: 'force.deleted',
              aggregateId: removedId,
              payload: { id: removedId },
            });
          }
          await db.appendSyncEvent({
            unitId: incident.unit_id,
            incidentId: incident.id,
            eventType: 'force.upserted',
            aggregateId: g.keep.id,
            payload: afterRow,
          });
        }

        totalGroupsMerged++;
        totalRowsRemoved += removeIds.length;
      }

      await db.touchIncidentActivity(incident.id, now);
    });
  }

  console.log(`\n[cleanup-dup-active-forces] summary mode=${dryRun ? 'DRY-RUN' : 'APPLY'} affected_incidents=${affectedIncidents} groups=${totalGroupsMerged} removed_rows=${totalRowsRemoved}`);
  if (typeof store.close === 'function') {
    await store.close();
  }
}

if (require.main === module) {
  runCleanupCli().catch((err) => {
    console.error('[cleanup-dup-active-forces] failed:', err);
    process.exit(1);
  });
}

module.exports = {
  extractBrigadeHint,
  planActiveIncidentForceCleanup,
  runCleanupCli,
};
