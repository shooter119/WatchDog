const { sanitizeOfficialStatus, sanitizeCoordinates } = require('./police-api-service');
const {
  cleanStationName,
  isPollutedStationName,
  isValidFireStationName,
  canonicalStationKey,
} = require('./station-name-normalizer');

const ALWAYS_AUTHORITATIVE_FIELDS = [
  'incident_status',
  'dispatch_summary',
  'dispatch_vehicles',
  'dispatch_stations',
  'main_station',
];

const MERGEABLE_TEXT_FIELDS = [
  'level',
  'trapped',
  'injured',
  'hazardous_materials',
  'situation',
  'location',
  'administrative_area',
  'specific_type',
  'latitude',
  'longitude',
];

function cleanStr(value) {
  if (value == null) return '';
  return String(value).trim();
}

function stableJson(value) {
  if (value == null) return '';
  try {
    return JSON.stringify(value);
  } catch (_) {
    return '';
  }
}

/**
 * 将上游官方警情记录投影为与 incident_details.data 对齐的候选增量字段。
 */
function buildUpstreamDetailCandidates(item) {
  if (!item || typeof item !== 'object') return {};
  const coords = sanitizeCoordinates(item.latitude, item.longitude);
  const officialStatus =
    sanitizeOfficialStatus(item.official_status) ||
    sanitizeOfficialStatus(item.incident_status);
  const location = cleanStr(item.location_display || item.crime_address);
  const situation = cleanStr(item.situation_detail || item.incident_describe);
  const contacts = Array.isArray(item.contacts) && item.contacts.length > 0
    ? item.contacts
    : null;

  return {
    incident_status: officialStatus,
    dispatch_summary: cleanStr(item.dispatch_summary),
    dispatch_vehicles: cleanStr(item.dispatch_vehicle),
    dispatch_stations: cleanStr(item.dispatch_organization),
    main_station: cleanStr(item.squadron_name),
    level: cleanStr(item.incident_level),
    trapped: cleanStr(item.trapped),
    injured: cleanStr(item.injured),
    hazardous_materials: cleanStr(item.hazardous_materials),
    situation,
    location,
    administrative_area: cleanStr(item.district_name),
    specific_type: cleanStr(item.specific_type || item.disposal_object_name),
    latitude: cleanStr(coords.latitude),
    longitude: cleanStr(coords.longitude),
    contacts,
  };
}

/**
 * 计算上游警情变化到已建档 incident_details.data 的安全增量补丁。
 *
 * 合并原则（人工优先、绝不清空、增量演进）：
 * 1. `_manual_fields` 中记录的人工编辑字段永不被覆盖；
 * 2. 上游为空值时永不清空现有字段；
 * 3. `incident_status` 及派警汇总字段默认随上游权威演进；
 * 4. 其余灾情字段：现有为空则补齐；否则仅当「与上次同步基准一致（未被人工改过）」
 *    或「历史未记录基准但从未被人工编辑过（version <= 1 或上次也是 police_api_sync）」时更新。
 */
function computeExternalDetailSyncPatch(currentData = {}, upstreamItem = {}, meta = {}) {
  const current = currentData && typeof currentData === 'object' ? currentData : {};
  const candidates = buildUpstreamDetailCandidates(upstreamItem);
  const manualFields = new Set(
    Array.isArray(current._manual_fields)
      ? current._manual_fields.map((k) => String(k || '').trim()).filter(Boolean)
      : [],
  );
  const prevSynced =
    current._external_synced && typeof current._external_synced === 'object'
      ? current._external_synced
      : null;
  const hasPrevSynced = prevSynced !== null && Object.keys(prevSynced).length > 0;
  const version = Number(meta.version) || 0;
  const updatedBy = cleanStr(meta.updatedBy);
  const neverManuallyEdited = version <= 1 || updatedBy === 'police_api_sync';

  const nextData = { ...current };
  const nextSynced = { ...(prevSynced || {}) };
  const changedFields = [];

  for (const field of ALWAYS_AUTHORITATIVE_FIELDS) {
    const nextVal = candidates[field];
    if (!nextVal) continue;
    nextSynced[field] = nextVal;
    if (manualFields.has(field)) continue;
    const curVal = cleanStr(current[field]);
    if (nextVal !== curVal) {
      nextData[field] = nextVal;
      changedFields.push(field);
    }
  }

  for (const field of MERGEABLE_TEXT_FIELDS) {
    const nextVal = candidates[field];
    if (!nextVal) continue;
    const curVal = cleanStr(current[field]);
    const prevVal = hasPrevSynced ? cleanStr(prevSynced[field]) : '';
    const isUnchangedFromSync = hasPrevSynced && prevVal !== '' && curVal === prevVal;
    const canUpdate =
      !manualFields.has(field) &&
      (curVal === '' ||
        isUnchangedFromSync ||
        (!hasPrevSynced && neverManuallyEdited) ||
        (field === 'situation' && curVal !== '' && nextVal.length > curVal.length && nextVal.includes(curVal)));

    nextSynced[field] = nextVal;
    if (canUpdate && nextVal !== curVal) {
      nextData[field] = nextVal;
      changedFields.push(field);
    }
  }

  if (candidates.contacts && candidates.contacts.length > 0 && !manualFields.has('contacts')) {
    const curContacts = Array.isArray(current.contacts) ? current.contacts : [];
    const nextJson = stableJson(candidates.contacts);
    const curJson = stableJson(curContacts);
    const prevJson = hasPrevSynced ? cleanStr(prevSynced.contacts) : '';
    const canUpdateContacts =
      curContacts.length === 0 ||
      (hasPrevSynced && prevJson !== '' && curJson === prevJson) ||
      (!hasPrevSynced && neverManuallyEdited);
    nextSynced.contacts = nextJson;
    if (canUpdateContacts && nextJson !== curJson) {
      nextData.contacts = candidates.contacts;
      changedFields.push('contacts');
    }
  }

  if (changedFields.length === 0) {
    return { changed: false, changedFields: [], nextData: current };
  }

  nextData._external_synced = nextSynced;
  return {
    changed: true,
    changedFields,
    nextData,
  };
}

function parsePositiveIntOrNull(value) {
  if (value === null || value === undefined || value === '' || typeof value === 'boolean') return null;
  const n = Number(value);
  if (!Number.isInteger(n) || n <= 0 || n > 999) return null;
  return n;
}

function parseNonNegIntOrNull(value) {
  if (value === null || value === undefined || value === '' || typeof value === 'boolean') return null;
  const n = Number(value);
  if (!Number.isInteger(n) || n < 0 || n > 999) return null;
  return n;
}

/**
 * 计算上游出动力量到已建档 incident_forces 的双向安全对账计划（新增 + 安全演进更新）。
 *
 * 规则：
 * 1. 按 canonicalStationKey 归并上游列表并匹配已有行，拦截汇总伪站名与 0车0人 非队站单位名；
 * 2. 跳过 dismissedForceKeys 中的站点（防止指挥员手动删除后被轮询插回）；
 * 3. 人工优先权保护：凡 existing.information_source !== 'external_sync'（manual / import / null）绝不自动覆盖；
 * 4. 对 external_sync 行：
 *    - 上游给出有效正整数且与现有不同时更新（含补齐待补充、修正草稿误写）；
 *    - 上游为 null（未知）时绝不把已知数字冲回待补充；
 *    - 状态支持 dispatched -> mobilized 单向升级；
 *    - 存在动词污染站名或可命中标准预置站名时净化站名并回填 station_id / unit_station_id；
 *    - 始终保持 information_source = 'external_sync'。
 */
function computeExternalForceSyncPlan(existingForces = [], upstreamForces = [], options = {}) {
  const toInsert = [];
  const toUpdate = [];
  if (!Array.isArray(upstreamForces) || upstreamForces.length === 0) {
    return { toInsert, toUpdate };
  }

  const hints = {
    districtHint: options.districtHint || '',
    brigadeHint: options.brigadeHint || '',
  };
  const stationMatcher = typeof options.stationMatcher === 'function' ? options.stationMatcher : null;
  const dismissedSet = new Set(
    (Array.isArray(options.dismissedForceKeys) ? options.dismissedForceKeys : [])
      .map((k) => canonicalStationKey(k, hints) || cleanStr(k))
      .filter(Boolean),
  );

  const existingList = Array.isArray(existingForces) ? existingForces : [];
  const existingGroupsByKey = new Map();
  const occupiedExactNames = new Map();
  for (const force of existingList) {
    const exactName = cleanStr(force?.station_name);
    if (exactName && force?.id) occupiedExactNames.set(exactName, force.id);
    const key = canonicalStationKey(exactName, hints) || exactName;
    if (!key) continue;
    const group = existingGroupsByKey.get(key) || [];
    group.push(force);
    existingGroupsByKey.set(key, group);
  }

  // 先对上游力量做清洗、合法性过滤与同站归并
  const normalizedUpstream = new Map();
  for (const item of upstreamForces) {
    const cleanedName = cleanStationName(item?.station_name);
    const vehicleCount = parseNonNegIntOrNull(item?.vehicle_count);
    const personnelCount = parseNonNegIntOrNull(item?.personnel_count);
    if (!isValidFireStationName(cleanedName, { vehicleCount, personnelCount })) continue;
    const key = canonicalStationKey(cleanedName, hints);
    if (!key) continue;
    const depStatus = ['dispatched', 'mobilized', 'unknown'].includes(item?.deployment_status)
      ? item.deployment_status
      : 'dispatched';
    const prev = normalizedUpstream.get(key);
    if (!prev) {
      normalizedUpstream.set(key, {
        key,
        station_name: cleanedName,
        vehicle_count: vehicleCount,
        personnel_count: personnelCount,
        deployment_status: depStatus,
      });
    } else {
      if (cleanedName === key && prev.station_name !== key) {
        prev.station_name = cleanedName;
      }
      if (parsePositiveIntOrNull(vehicleCount) != null) {
        prev.vehicle_count = vehicleCount;
      }
      if (parsePositiveIntOrNull(personnelCount) != null) {
        prev.personnel_count = personnelCount;
      }
      if (depStatus === 'mobilized') {
        prev.deployment_status = 'mobilized';
      }
    }
  }

  for (const upstream of normalizedUpstream.values()) {
    const { key } = upstream;
    if (dismissedSet.has(key)) continue;

    const matchedStation = stationMatcher ? stationMatcher(upstream.station_name, key) : null;
    const preferredName = cleanStr(matchedStation?.matched_name) || upstream.station_name;
    const existingGroup = existingGroupsByKey.get(key);

    if (!existingGroup || existingGroup.length === 0) {
      toInsert.push({
        station_name: preferredName,
        station_id: matchedStation?.station_id || null,
        unit_station_id: matchedStation?.unit_station_id || null,
        vehicle_count: upstream.vehicle_count,
        personnel_count: upstream.personnel_count,
        deployment_status: upstream.deployment_status,
        canonical_key: key,
      });
      continue;
    }

    // 保护人工优先权：只要该站组存在非 external_sync 的行（manual / import / null），绝不自动覆盖
    if (existingGroup.some((f) => f?.information_source !== 'external_sync')) {
      continue;
    }

    // 选取最新的一条 external_sync 行进行安全演进
    const existing = [...existingGroup].sort((a, b) => (Number(b?.updated_at) || 0) - (Number(a?.updated_at) || 0))[0];
    if (!existing) continue;

    const curVKnown = existing.vehicle_count_known !== false && existing.vehicle_count_known !== 0;
    const curV = Number(existing.vehicle_count) || 0;
    const curPKnown = existing.personnel_count_known !== false && existing.personnel_count_known !== 0;
    const curP = Number(existing.personnel_count) || 0;

    let nextV = curV;
    let nextVKnown = curVKnown;
    let nextP = curP;
    let nextPKnown = curPKnown;
    let nextStatus = existing.deployment_status || 'dispatched';
    let nextStationName = cleanStr(existing.station_name);
    let nextStationId = existing.station_id ?? null;
    let nextUnitStationId = existing.unit_station_id ?? null;
    let changed = false;

    const upstreamV = parsePositiveIntOrNull(upstream.vehicle_count);
    if (upstreamV != null && (!curVKnown || curV !== upstreamV)) {
      nextV = upstreamV;
      nextVKnown = true;
      changed = true;
    }

    const upstreamP = parsePositiveIntOrNull(upstream.personnel_count);
    if (upstreamP != null && (!curPKnown || curP !== upstreamP)) {
      nextP = upstreamP;
      nextPKnown = true;
      changed = true;
    }

    if (nextStatus !== 'mobilized' && upstream.deployment_status === 'mobilized') {
      nextStatus = 'mobilized';
      changed = true;
    }

    // 站名净化与预置标准名升级
    const shouldNormalizeName =
      isPollutedStationName(existing.station_name) ||
      (matchedStation?.matched_name && nextStationName !== matchedStation.matched_name) ||
      (nextStationName !== key && preferredName === key);
    if (shouldNormalizeName && preferredName && preferredName !== nextStationName) {
      const occupiedBy = occupiedExactNames.get(preferredName);
      if (!occupiedBy || occupiedBy === existing.id) {
        occupiedExactNames.delete(nextStationName);
        occupiedExactNames.set(preferredName, existing.id);
        nextStationName = preferredName;
        changed = true;
      }
    }

    if (matchedStation?.station_id && !nextStationId) {
      nextStationId = matchedStation.station_id;
      changed = true;
    }
    if (matchedStation?.unit_station_id && !nextUnitStationId) {
      nextUnitStationId = matchedStation.unit_station_id;
      changed = true;
    }

    if (changed) {
      toUpdate.push({
        existing,
        id: existing.id,
        expected_version: existing.version,
        station_name: nextStationName,
        station_id: nextStationId,
        unit_station_id: nextUnitStationId,
        vehicle_count: nextV,
        vehicle_count_known: nextVKnown,
        personnel_count: nextP,
        personnel_count_known: nextPKnown,
        deployment_status: nextStatus,
        information_source: 'external_sync',
        canonical_key: key,
      });
    }
  }

  return { toInsert, toUpdate };
}

/**
 * 筛选出上游新增（当前档案尚未登记）的出动力量，绝不删除已有力量。
 * 向后兼容包装，内部委托 computeExternalForceSyncPlan。
 */
function findNewDispatchedForces(existingForces = [], upstreamForces = [], options = {}) {
  return computeExternalForceSyncPlan(existingForces, upstreamForces, options).toInsert;
}

/**
 * 记录人工编辑过的字段名，防止后续后台上游同步覆盖。
 */
function markManualEditedFields(beforeData = {}, patchSource = {}, afterData = {}) {
  const manual = new Set(
    Array.isArray(afterData._manual_fields)
      ? afterData._manual_fields.map((k) => String(k || '').trim()).filter(Boolean)
      : [],
  );
  const keys = Object.keys(patchSource && typeof patchSource === 'object' ? patchSource : {});
  for (const key of keys) {
    if (!key || key.startsWith('_')) continue;
    if (stableJson(beforeData?.[key]) !== stableJson(afterData?.[key])) {
      manual.add(key);
    }
  }
  if (manual.size === 0) return afterData;
  return {
    ...afterData,
    _manual_fields: [...manual],
  };
}

module.exports = {
  buildUpstreamDetailCandidates,
  computeExternalDetailSyncPatch,
  computeExternalForceSyncPlan,
  findNewDispatchedForces,
  markManualEditedFields,
};
