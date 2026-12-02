const { randomUUID } = require('node:crypto');
const db = require('./postgres-store');
const { publicNoteMedia } = require('./note-media');
const { checkEntryVersion, entryError } = require('./entry-concurrency');
const { durationMinutes, exitAtMs: calculateExitAt, measuredConsumptionLpm } = require('./calc');
const { forceError, forceFields } = require('./force-fields');
const { resolveOrgSeed, normalizeStationName } = require('./org-seed');

function incidentNumberFor(timestamp) {
  const parts = Object.fromEntries(new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Asia/Shanghai',
    year: 'numeric', month: '2-digit', day: '2-digit',
    hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
  }).formatToParts(new Date(timestamp)).map(({ type, value }) => [type, value]));
  return `${parts.year}年${Number(parts.month)}月${Number(parts.day)}日${parts.hour}时${parts.minute}分`;
}

function parseJson(value) {
  if (value == null || value === '') return null;
  if (typeof value !== 'string') return value;
  try { return JSON.parse(value); } catch { return value; }
}

function eventWithPayload(row) {
  return row ? { ...row, payload: parseJson(row.payload) } : undefined;
}

function limitOf(value, fallback, maximum) {
  const parsed = Number(value);
  if (!Number.isFinite(parsed) || parsed <= 0) return fallback;
  return Math.min(Math.floor(parsed), maximum);
}

function rowOf(rows) {
  return Array.isArray(rows) ? rows[0] : rows;
}

async function insertOne(table, row, options = {}) {
  return rowOf(await db.insert(table, row, options));
}

async function initialize() {
  const seed = resolveOrgSeed();
  if (!seed) return;
  const now = Date.now();
  await db.insert('units', [{
    id: seed.id,
    name: seed.name,
    verification_code: seed.verificationCode,
    created_at: 1780000000000,
    updated_at: 1780000000000,
  }], { onConflict: 'id', ignoreDuplicates: true });
  if (seed.members.length > 0) {
    await Promise.all(seed.members.map((member) => db.insert('unit_members', [{
      id: randomUUID(), unit_id: seed.id, real_name: member.realName, role: member.role,
      status: 'active', created_at: now, updated_at: now,
    }], { onConflict: 'unit_id,real_name', ignoreDuplicates: true })));
  }
  for (const name of seed.stations) {
    await db.query(
      'UPDATE stations SET unit_id = $1 WHERE unit_id IS NULL AND normalized_name = $2',
      [seed.id, normalizeStationName(name)],
    );
  }
  const [unitHotwords, unitFirefighters, unitStations] = await Promise.all([
    db.select('hotwords', { select: 'id', filters: { unit_id: seed.id }, limit: 1 }),
    db.select('firefighters', { select: 'id', filters: { unit_id: seed.id }, limit: 1 }),
    db.select('stations', { select: 'id', filters: { unit_id: seed.id }, limit: 1 }),
  ]);
  // 只在该组织还没有词库时补齐，避免把用户已删除的内置词重新写回。
  if (unitHotwords.length === 0 && seed.hotwords.length > 0) {
    await db.insert('hotwords', seed.hotwords.map((word, index) => ({
      id: randomUUID(), unit_id: seed.id, word, source: 'builtin', created_at: now + index, updated_at: now + index,
    })), { onConflict: 'unit_id,word', ignoreDuplicates: true });
  }
  if (unitFirefighters.length === 0 && seed.firefighters.length > 0) {
    await db.insert('firefighters', seed.firefighters.map((person, index) => ({
      id: randomUUID(), unit_id: seed.id, name: person.name, source: 'builtin', created_at: now + index, updated_at: now + index,
    })), { onConflict: 'unit_id,name', ignoreDuplicates: true });
  }
  if (unitStations.length === 0 && seed.stations.length > 0) {
    await db.insert('stations', seed.stations.map((name) => ({
      id: randomUUID(), unit_id: seed.id, name, normalized_name: normalizeStationName(name), created_at: now, created_by: 'system',
    })), { onConflict: 'unit_id,normalized_name', ignoreDuplicates: true });
  }
}

const ready = db.ready.then(initialize);

async function listEntries(options = {}) {
  const opts = typeof options === 'string' ? { scene: options } : (options || {});
  const { activeOnly = false, limit = 500, scene = 'default' } = opts;
  const filters = { scene };
  if (activeOnly) filters.exited_at = { op: 'is', value: 'null' };
  return db.select('entries', { filters, order: 'entry_at.desc', limit: limitOf(limit, 500, 2000) });
}

async function getEntry(id) {
  return db.select('entries', { filters: { id }, single: true });
}

async function getUnit(id) {
  return db.select('units', { filters: { id: String(id || '') }, single: true });
}

async function findUnit(name, verificationCode) {
  return db.select('units', {
    filters: { name: String(name || '').trim(), verification_code: String(verificationCode || '').trim() },
    single: true,
  });
}

async function findUnitMember(unitId, realName) {
  return db.select('unit_members', {
    filters: { unit_id: String(unitId || ''), real_name: String(realName || '').trim(), status: 'active' },
    single: true,
  });
}

async function getUnitMemberByName(unitId, realName) {
  return db.select('unit_members', {
    filters: { unit_id: String(unitId || ''), real_name: String(realName || '').trim() },
    single: true,
  });
}

async function listUnitMembers(unitId) {
  return db.select('unit_members', {
    filters: { unit_id: String(unitId || '') }, order: 'real_name.asc',
  });
}

async function canReviewUnitMembers(memberId, unitId) {
  const result = await db.query(`SELECT m.id FROM unit_members m
    LEFT JOIN admin_grants g ON g.member_id=m.id
    WHERE m.id=$1 AND m.unit_id=$2 AND m.status='active' AND m.review_status='approved'
    AND (m.role IN ('manager','admin') OR g.role='platform_admin')`, [memberId, unitId]);
  return result.rows.length > 0;
}

async function listMemberReviewHistory(unitId, offset = 0) {
  return (await db.query(`SELECT id,member_id,real_name,review_status,reviewer_name,reviewed_at
    FROM member_review_history WHERE unit_id=$1 ORDER BY reviewed_at DESC,id LIMIT 50 OFFSET $2`,
  [unitId, Math.max(0, Math.min(100000, Math.trunc(Number(offset) || 0)))])).rows.map(row => ({ ...row, reviewed_at: Number(row.reviewed_at) }));
}

async function recordMemberReview(member, reviewerId, reviewerName = '') {
  await db.query(`INSERT INTO member_review_history
    (id,unit_id,member_id,real_name,review_status,reviewer_id,reviewer_name,reviewed_at)
    VALUES($1,$2,$3,$4,$5,$6,$7,$8)`, [randomUUID(),member.unit_id,member.id,member.real_name,
    member.review_status,reviewerId,reviewerName,member.reviewed_at]);
  await appendSyncEvent({ unitId: member.unit_id, eventType: 'members.applications_changed', payload: {} });
}

function reviewedConflict(member, reviewerName = '') {
  return Object.assign(new Error(`该申请已由${reviewerName || '其他管理员'}${member.review_status === 'approved' ? '同意' : '驳回'}，请刷新列表`), {
    status: 409, code: 'MEMBER_APPLICATION_ALREADY_REVIEWED',
    review: { review_status: member.review_status, reviewer_name: reviewerName, reviewed_at: member.reviewed_at == null ? null : Number(member.reviewed_at) },
  });
}

async function lockPendingMember(id, unitId) {
  const member = (await db.query('SELECT * FROM unit_members WHERE id=$1 AND unit_id=$2 FOR UPDATE', [id, unitId])).rows[0];
  if (!member) throw Object.assign(new Error('待审批成员不存在'), { status: 404, code: 'MEMBER_NOT_FOUND' });
  if (member.review_status !== 'pending') {
    const reviewer = member.reviewed_by ? await getUnitMember(member.reviewed_by, unitId) : null;
    throw reviewedConflict(member, reviewer?.real_name || '');
  }
  return member;
}

async function listPendingUnitMembers(unitId) {
  const result = await db.query(
    `SELECT m.*,
       EXISTS (
         SELECT 1 FROM firefighters f
         WHERE f.unit_id = m.unit_id AND f.name = m.real_name
       ) AS in_roster
     FROM unit_members m
     WHERE m.unit_id = $1 AND m.review_status = 'pending'
     ORDER BY m.created_at ASC`,
    [String(unitId || '')],
  );
  return result.rows.map((row) => ({
    ...row,
    created_at: row.created_at == null ? row.created_at : Number(row.created_at),
    updated_at: row.updated_at == null ? row.updated_at : Number(row.updated_at),
    reviewed_at: row.reviewed_at == null ? row.reviewed_at : Number(row.reviewed_at),
    in_roster: Boolean(row.in_roster),
  }));
}

async function applyUnitMember({ unitId, realName, stationName = '', phone = '', applyReason = '' }) {
  const name = String(realName || '').trim().slice(0, 32);
  const uid = String(unitId || '').trim();
  if (!uid || !name) throw new Error('单位和姓名不能为空');

  return db.transaction(async () => {
    await db.query('SELECT pg_advisory_xact_lock(hashtextextended($1, 119009))', [uid]);
    const duplicate = await getUnitMemberByName(uid, name);
    if (duplicate?.review_status === 'pending') return duplicate;
    const pendingCountResult = await db.query(
      'SELECT COUNT(*)::int AS count FROM unit_members WHERE unit_id = $1 AND review_status = $2',
      [uid, 'pending']
    );
    const pendingCount = pendingCountResult.rows[0]?.count || 0;
    if (pendingCount >= 50) {
      const err = new Error('当前单位待审批申请已达上限(50条)，请联系管理员处理后再试');
      err.code = 'PENDING_QUEUE_FULL';
      throw err;
    }

    const existing = await getUnitMemberByName(uid, name);
    const cleanStation = String(stationName || '').trim().slice(0, 64);
    const cleanPhone = String(phone || '').trim().slice(0, 32);
    const cleanReason = String(applyReason || '').trim().slice(0, 255);

    if (existing) {
      if (existing.review_status === 'approved' && existing.status === 'active') {
        const err = new Error('该成员已在单位名单中，可直接登录');
        err.code = 'MEMBER_EXISTS';
        throw err;
      }
      if (existing.review_status === 'pending') {
        return existing;
      }
      const values = {
        review_status: 'pending',
        status: 'disabled',
        station_name: cleanStation,
        phone: cleanPhone,
        apply_reason: cleanReason,
        reviewed_by: null,
        reviewed_at: null,
        updated_at: Date.now(),
      };
      const res = await db.update('unit_members', { id: existing.id, unit_id: uid }, values);
      const member = res.rows[0] || await getUnitMember(existing.id, uid);
      await appendSyncEvent({ unitId: uid, eventType: 'members.applications_changed', payload: {} });
      return member;
    }

    const member = await insertOne('unit_members', {
      id: randomUUID(),
      unit_id: uid,
      real_name: name,
      role: 'member',
      status: 'disabled',
      review_status: 'pending',
      station_name: cleanStation,
      phone: cleanPhone,
      apply_reason: cleanReason,
      created_at: Date.now(),
      updated_at: Date.now(),
  });
  await appendSyncEvent({ unitId: uid, eventType: 'members.applications_changed', payload: {} });
  return member;
  });
}

async function approveUnitMember(id, unitId, reviewerMemberId = null, { reviewerName = null, clientOpId = null } = {}) {
  const mid = String(id || '');
  const uid = String(unitId || '');
  return db.transaction(async () => {
    await db.query('SELECT pg_advisory_xact_lock(hashtextextended($1, 119009))', [uid]);
    const member = await lockPendingMember(mid, uid);
    const values = {
      review_status: 'approved',
      status: 'active',
      reviewed_by: reviewerMemberId ? String(reviewerMemberId) : null,
      reviewed_at: Date.now(),
      updated_at: Date.now(),
    };
    const updateRes = await db.update('unit_members', { id: mid, unit_id: uid }, values);
    const updatedMember = updateRes.rows[0] || (await getUnitMember(mid, uid));

    // 同步到 firefighters 名单并广播
    const ffId = randomUUID();
    const [ffRow] = await db.insert('firefighters', [{
      id: ffId,
      unit_id: uid,
      name: member.real_name,
      source: 'user',
      created_by_member_id: reviewerMemberId ? String(reviewerMemberId) : null,
      created_by_name: reviewerName || null,
      created_at: Date.now(),
      updated_at: Date.now(),
    }], { onConflict: 'unit_id,name', ignoreDuplicates: true });

    await db.query('UPDATE units SET roster_version = roster_version + 1, updated_at = $1 WHERE id = $2', [Date.now(), uid]);
    const eventPayload = ffRow || (await db.select('firefighters', { filters: { unit_id: uid, name: member.real_name }, limit: 1 }))[0];
    await appendRosterSyncEvent({
      unitId: uid,
      eventType: 'roster.firefighter_added',
      aggregateId: eventPayload.id,
      payload: eventPayload,
      clientOpId,
    });

    await recordMemberReview(updatedMember, reviewerMemberId, reviewerName || '');
    return updatedMember;
  });
}

async function rejectUnitMember(id, unitId, reviewerMemberId = null, reason = '') {
  return db.transaction(async () => {
    await db.query('SELECT pg_advisory_xact_lock(hashtextextended($1, 119009))', [unitId]);
    await lockPendingMember(id, unitId);
    const result = await db.update('unit_members', { id, unit_id: unitId }, {
      review_status: 'rejected', status: 'disabled', reviewed_by: reviewerMemberId,
      reviewed_at: Date.now(), updated_at: Date.now(),
    });
    const reviewer = reviewerMemberId ? await getUnitMember(reviewerMemberId, unitId) : null;
    await recordMemberReview(result.rows[0], reviewerMemberId, reviewer?.real_name || '');
    return result.rows[0];
  });
}

async function addUnitMember({ id = randomUUID(), unitId, realName, role = 'member', stationName = '', phone = '', createdByMemberId = null, createdByName = null, clientOpId = null }) {
  const name = String(realName || '').trim().slice(0, 32);
  const uid = String(unitId || '');
  if (!uid || !name) throw new Error('单位成员姓名不能为空');
  const cleanRole = ['member', 'manager', 'admin'].includes(role) ? role : 'member';
  const cleanStation = String(stationName || '').trim().slice(0, 64);
  const cleanPhone = String(phone || '').trim().slice(0, 32);

  return db.transaction(async () => {
    const member = await insertOne('unit_members', {
      id: String(id),
      unit_id: uid,
      real_name: name,
      role: cleanRole,
      status: 'active',
      review_status: 'approved',
      station_name: cleanStation,
      phone: cleanPhone,
      reviewed_by: createdByMemberId ? String(createdByMemberId) : null,
      reviewed_at: Date.now(),
      created_at: Date.now(),
      updated_at: Date.now(),
    });

    // 同步到 firefighters
    const ffId = randomUUID();
    const [ffRow] = await db.insert('firefighters', [{
      id: ffId,
      unit_id: uid,
      name,
      source: 'user',
      created_by_member_id: createdByMemberId ? String(createdByMemberId) : null,
      created_by_name: createdByName || null,
      created_at: Date.now(),
      updated_at: Date.now(),
    }], { onConflict: 'unit_id,name', ignoreDuplicates: true });

    await db.query('UPDATE units SET roster_version = roster_version + 1, updated_at = $1 WHERE id = $2', [Date.now(), uid]);
    const eventPayload = ffRow || { id: ffId, name, unit_id: uid, source: 'user' };
    await appendRosterSyncEvent({
      unitId: uid,
      eventType: 'roster.firefighter_added',
      aggregateId: eventPayload.id,
      payload: eventPayload,
      clientOpId,
    });

    return member;
  });
}

async function updateUnitMember(id, unitId, { role, status, stationName, phone } = {}) {
  const cleanRole = role == null ? null : (['member', 'manager', 'admin'].includes(role) ? role : null);
  const cleanStatus = status == null ? null : (['active', 'disabled'].includes(status) ? status : null);
  if (role != null && cleanRole == null) throw new Error('成员角色无效');
  if (status != null && cleanStatus == null) throw new Error('成员状态无效');
  const values = { updated_at: Date.now() };
  if (cleanRole != null) values.role = cleanRole;
  if (cleanStatus != null) values.status = cleanStatus;
  if (stationName != null) values.station_name = String(stationName).trim().slice(0, 64);
  if (phone != null) values.phone = String(phone).trim().slice(0, 32);
  const result = await db.update('unit_members', { id: String(id || ''), unit_id: String(unitId || '') }, values);
  if (result.rows[0]) await revokeAuthSessionsForMember(result.rows[0].id);
  return result.rows[0] || getUnitMember(id, unitId);
}

async function getUnitMember(id, unitId) {
  return db.select('unit_members', {
    filters: { id: String(id || ''), unit_id: String(unitId || '') }, single: true,
  });
}

async function createAuthSession({ id, tokenHash, unitId, memberId = null, deviceId = null, deviceName = '', platform = '', realName, role = 'member', createdAt = Date.now(), expiresAt }) {
  const created = Number(createdAt) || Date.now();
  const expires = Number(expiresAt);
  if (!id || !tokenHash || !unitId || !realName || !Number.isFinite(expires)) {
    throw new Error('认证会话参数不完整');
  }
  return insertOne('auth_sessions', {
    id: String(id), token_hash: String(tokenHash), unit_id: String(unitId), member_id: memberId ? String(memberId) : null,
    device_name: String(deviceName).slice(0, 80), platform: String(platform).slice(0, 32),
    device_id: deviceId ? String(deviceId) : null, real_name: String(realName).trim().slice(0, 32),
    role: ['member', 'manager', 'admin'].includes(role) ? role : 'member', created_at: created,
    expires_at: expires, last_seen_at: created, revoked_at: null,
  });
}

async function getAuthSession(tokenHash) {
  return db.select('auth_sessions', {
    filters: { token_hash: String(tokenHash || ''), revoked_at: { op: 'is', value: 'null' }, expires_at: { op: 'gt', value: Date.now() } },
    single: true,
  });
}

async function getAuthSessionRecord(tokenHash) {
  return db.select('auth_sessions', {
    filters: { token_hash: String(tokenHash || '') },
    single: true,
  });
}

async function refreshAuthSession(tokenHash, { expiresAt, lastSeenAt = Date.now() } = {}) {
  const now = Number(lastSeenAt) || Date.now();
  const expires = Number(expiresAt);
  if (!Number.isFinite(expires)) throw new Error('认证会话续期参数不完整');
  const result = await db.update('auth_sessions', {
    token_hash: String(tokenHash || ''),
    revoked_at: { op: 'is', value: 'null' },
    expires_at: { op: 'gt', value: now },
  }, { expires_at: expires, last_seen_at: now });
  return result.rows[0];
}

async function touchAuthSession(tokenHash, lastSeenAt = Date.now()) {
  const now = Number(lastSeenAt) || Date.now();
  return (await db.update('auth_sessions', {
    token_hash: String(tokenHash || ''),
    revoked_at: { op: 'is', value: 'null' },
    expires_at: { op: 'gt', value: now },
  }, { last_seen_at: now })).changes;
}

async function revokeAuthSession(tokenHash, revokedAt = Date.now()) {
  return (await db.update('auth_sessions', { token_hash: String(tokenHash || ''), revoked_at: { op: 'is', value: 'null' } }, {
    revoked_at: Number(revokedAt) || Date.now(),
  })).changes;
}

async function revokeAuthSessionsForMember(memberId, revokedAt = Date.now()) {
  return (await db.update('auth_sessions', { member_id: String(memberId || ''), revoked_at: { op: 'is', value: 'null' } }, {
    revoked_at: Number(revokedAt) || Date.now(),
  })).changes;
}

async function getOperation(unitId, clientOpId) {
  if (!clientOpId) return undefined;
  return db.select('operation_ledger', {
    filters: { unit_id: String(unitId || ''), client_op_id: String(clientOpId) }, single: true,
  });
}

async function beginOperation({ unitId = '', clientOpId, incidentId = null, operationType, requestHash, actorDeviceId = null, actorName = null, now = Date.now() } = {}) {
  if (!clientOpId || !operationType || !requestHash) throw new Error('操作账本参数不完整');
  const timestamp = Number(now) || Date.now();
  const leaseUntil = timestamp + 30 * 1000;
  const inserted = await db.insert('operation_ledger', {
    unit_id: String(unitId || ''), client_op_id: String(clientOpId), incident_id: incidentId ? String(incidentId) : null,
    operation_type: String(operationType), request_hash: String(requestHash), status: 'pending', result_json: null,
    response_status: null, event_id: null, actor_device_id: actorDeviceId ? String(actorDeviceId) : null,
    actor_name: actorName ? String(actorName).slice(0, 32) : null, created_at: timestamp, updated_at: timestamp, lease_until: leaseUntil,
    completed_at: null,
  }, { onConflict: 'unit_id,client_op_id', ignoreDuplicates: true });
  if (inserted.length === 0) {
    const reclaimed = await db.update('operation_ledger', {
      unit_id: String(unitId || ''), client_op_id: String(clientOpId), request_hash: String(requestHash), status: 'pending',
      lease_until: { op: 'lte', value: timestamp },
    }, {
      updated_at: timestamp, lease_until: leaseUntil,
      actor_device_id: actorDeviceId ? String(actorDeviceId) : null,
      actor_name: actorName ? String(actorName).slice(0, 32) : null,
    });
    if (reclaimed.rows.length > 0) {
      const operation = await getOperation(unitId, clientOpId);
      return operation ? { ...operation, created: true, reclaimed: true } : operation;
    }
  }
  const operation = await getOperation(unitId, clientOpId);
  return operation ? { ...operation, created: inserted.length > 0 } : operation;
}

async function completeOperation({ unitId = '', clientOpId, incidentId = null, requestHash, result, responseStatus = 200, eventId = null, now = Date.now() } = {}) {
  if (!clientOpId || !requestHash) return 0;
  const timestamp = Number(now) || Date.now();
  const updated = await db.update('operation_ledger', {
    unit_id: String(unitId || ''), client_op_id: String(clientOpId), request_hash: String(requestHash), status: 'pending',
  }, {
    incident_id: incidentId ? String(incidentId) : undefined, status: 'succeeded', result_json: result == null ? null : JSON.stringify(result), response_status: Number(responseStatus) || 200,
    event_id: eventId ? String(eventId) : null, updated_at: timestamp, lease_until: null, completed_at: timestamp,
  });
  return updated.changes;
}

async function releaseOperation({ unitId = '', clientOpId, requestHash } = {}) {
  if (!clientOpId || !requestHash) return 0;
  return (await db.remove('operation_ledger', {
    unit_id: String(unitId || ''), client_op_id: String(clientOpId), request_hash: String(requestHash), status: 'pending',
  })).changes;
}

async function createEntry({ id, scene = 'default', name, pressureMpa, durationMin, entryAtMs, exitAtMs, source = 'voice', rawText = null, cylinderVolL = null, consumptionLpm = null }) {
  const entry = await insertOne('entries', {
    id, scene, name, pressure_mpa: pressureMpa, duration_min: durationMin,
    entry_at: entryAtMs, exit_at: exitAtMs, source, raw_text: rawText,
    cylinder_vol_l: cylinderVolL, consumption_lpm: consumptionLpm, created_at: Date.now(),
  });
  if (pressureMpa != null) await addPressureSample({ entryId: id, scene, name, pressureMpa, reportedAtMs: entryAtMs });
  return entry || getEntry(id);
}

async function createEntryWithEvent({ entry, event, activityAt = null } = {}) {
  return db.transaction(async () => {
    await checkWritableIncident(entry.scene, event);
    await db.query('SELECT pg_advisory_xact_lock(hashtextextended($1, 0))', [entry.scene + ':' + entry.name.trim().normalize('NFKC')]);
    const existing = await findActiveByName(entry.scene, entry.name.trim());
    if (existing) throw Object.assign(entryError('ENTRY_ALREADY_ACTIVE', '该人员已在场，请核对已有记录', existing), { entry: existing });
    const created = await createEntry(entry);
    if (activityAt != null) await touchIncidentActivity(event.incidentId, activityAt);
    const recorded = await appendIncidentEvent({ ...event, payload: { ...event.payload, version: created.version } });
    return { entry: created, event: recorded };
  });
}

async function checkWritableIncident(incidentId, event) {
  const incident = (await db.query('SELECT status, archived_at FROM incidents WHERE id=$1 FOR UPDATE', [incidentId])).rows[0];
  if (!incident || incident.status === 'active') return;
  if (event?.source === 'offline' && Number(event.occurredAt) <= Number(incident.archived_at) && Date.now() <= Number(incident.archived_at) + 24 * 3600 * 1000) return;
  throw entryError('INCIDENT_ARCHIVED', '警情已归档，不能修改当前记录', null);
}

async function lockEntry(id) {
  await db.query('SELECT id FROM entries WHERE id=$1 FOR UPDATE', [id]);
  return getEntry(id);
}

async function markExited(id, exitedAtMs) {
  return (await markExitedIfActive(id, exitedAtMs)).entry;
}

async function markExitedIfActive(id, exitedAtMs, expectedVersion = null) {
  return db.transaction(async () => {
    const current = await lockEntry(id);
    checkEntryVersion(current, expectedVersion, { allowExited: true });
    if (current.exited_at != null) return { entry: await getEntry(id), changed: false };
    await db.query('UPDATE entries SET exited_at=$2, version=version+1 WHERE id=$1', [id, exitedAtMs]);
    return { entry: await getEntry(id), changed: true };
  });
}

async function exitEntryWithEvent({ entryId, exitedAtMs, incidentId, activityAt = null, event, expectedVersion = null } = {}) {
  return db.transaction(async () => {
    await checkWritableIncident(incidentId, event);
    const transition = await markExitedIfActive(entryId, exitedAtMs, expectedVersion);
    if (!transition.changed) return { entry: transition.entry, event: null, changed: false };
    if (activityAt != null) await touchIncidentActivity(incidentId, activityAt);
    const recorded = await appendIncidentEvent({ ...event, payload: { ...event.payload, version: transition.entry.version } });
    return { entry: transition.entry, event: recorded, changed: true };
  });
}

async function updatePressureWithEvent({ entryId, scene, name, pressureMpa, reportedAtMs, durationMin, exitAtMs, consumptionActualLpm = null, incidentId, activityAt = null, event, expectedVersion = null, calcConfig = null, newName = null } = {}) {
  return db.transaction(async () => {
    await checkWritableIncident(incidentId, event);
    const current = await lockEntry(entryId);
    checkEntryVersion(current, expectedVersion);
    if (Number(reportedAtMs) < Number(current.pressure_reported_at || current.entry_at)) {
      throw entryError('STALE_PRESSURE', '该压力记录早于当前读数，请现场核对', await getEntry(entryId));
    }
    if (calcConfig) {
      const previous = await lastPressureSample(entryId);
      consumptionActualLpm = previous && Number(previous.reported_at) < Number(reportedAtMs)
        ? measuredConsumptionLpm({ cylinderVolL: Number(current.cylinder_vol_l) || calcConfig.cylinderVolL, prevPressureMpa: previous.pressure_mpa, newPressureMpa: pressureMpa, intervalMs: reportedAtMs - Number(previous.reported_at) }) : null;
      const params = { ...calcConfig, pressureMpa, cylinderVolL: Number(current.cylinder_vol_l) || calcConfig.cylinderVolL, consumptionLpm: consumptionActualLpm ?? calcConfig.consumptionLpm, entryAtMs: reportedAtMs };
      durationMin = Math.round(durationMinutes(params));
      exitAtMs = calculateExitAt(params);
    }
    if (newName && newName !== current.name) await checkRename(current, newName);
    await addPressureSample({ entryId, scene, name: newName || current.name, pressureMpa, reportedAtMs });
    await db.query('UPDATE entries SET pressure_mpa=$2,duration_min=$3,exit_at=$4,consumption_actual_lpm=$5,pressure_reported_at=$6,name=$7,version=version+1 WHERE id=$1', [entryId, pressureMpa, durationMin, exitAtMs, consumptionActualLpm, reportedAtMs, newName || current.name]);
    const updated = await getEntry(entryId);
    if (activityAt != null) await touchIncidentActivity(incidentId, activityAt);
    const recorded = await appendIncidentEvent({ ...event, payload: { ...event.payload, version: updated.version, actual_consumption_lpm: consumptionActualLpm } });
    return { entry: updated, event: recorded };
  });
}

async function checkRename(current, name) {
  await db.query('SELECT pg_advisory_xact_lock(hashtextextended($1, 0))', [current.scene + ':' + name.trim().normalize('NFKC')]);
  const existing = await findActiveByName(current.scene, name);
  if (existing && existing.id !== current.id) throw entryError('ENTRY_ALREADY_ACTIVE', '该姓名已有在场记录', existing);
}

async function findActiveByName(scene, name) {
  const row = (await db.query('SELECT id FROM entries WHERE scene=$1 AND normalize(btrim(name), NFKC)=$2 AND exited_at IS NULL ORDER BY entry_at ASC LIMIT 1', [scene, String(name).trim().normalize('NFKC')])).rows[0];
  return row ? getEntry(row.id) : undefined;
}

async function updateEntry(id, { name, pressureMpa, durationMin, exitAtMs, consumptionActualLpm, expectedVersion = null, event = null }) {
  return db.transaction(async () => {
    const snapshot = await getEntry(id);
    if (snapshot) await checkWritableIncident(snapshot.scene, event);
    const current = await lockEntry(id);
    checkEntryVersion(current, expectedVersion);
    if (name && name !== current.name) await checkRename(current, name);
    const values = { version: Number(current.version) + 1 };
    if (name != null) values.name = name;
    if (pressureMpa != null) values.pressure_mpa = pressureMpa;
    if (durationMin != null) values.duration_min = durationMin;
    if (exitAtMs != null) values.exit_at = exitAtMs;
    if (consumptionActualLpm != null) values.consumption_actual_lpm = consumptionActualLpm;
    const updated = (await db.update('entries', { id }, values)).rows[0];
    if (event) await appendIncidentEvent({ ...event, payload: { ...event.payload, version: updated.version } });
    return updated;
  });
}

async function addPressureSample({ entryId, scene = 'default', name, pressureMpa, reportedAtMs }) {
  await insertOne('pressure_samples', {
    entry_id: entryId, scene, name, pressure_mpa: pressureMpa, reported_at: reportedAtMs,
  });
}

async function lastPressureSample(entryId) {
  return db.select('pressure_samples', { filters: { entry_id: entryId }, order: 'reported_at.desc', limit: 1, single: true });
}

async function listPressureSamples(entryId, { limit = 20 } = {}) {
  return db.select('pressure_samples', { filters: { entry_id: entryId }, order: 'reported_at.desc', limit: limitOf(limit, 20, 500) });
}

function rosterUnitId(unitId) {
  return String(unitId || 'legacy');
}

async function listFirefighters(unitId = null) {
  if (unitId == null || String(unitId).trim() === '') return [];
  return db.select('firefighters', {
    select: 'id,name,source,created_by_member_id,created_by_name',
    filters: { unit_id: String(unitId) }, order: 'created_at.asc',
  });
}

async function addFirefighter(id, name, unitId = null, { source = 'user', createdByMemberId = null, createdByName = null, clientOpId = null } = {}) {
  return db.transaction(async () => {
    const unit = rosterUnitId(unitId);
    const row = await insertOne('firefighters', {
      id, unit_id: unit, name, source: source === 'builtin' ? 'builtin' : 'user',
      created_by_member_id: createdByMemberId, created_by_name: createdByName,
      created_at: Date.now(), updated_at: Date.now(),
    });
    if (row && unitId) {
      await db.query('UPDATE units SET roster_version = roster_version + 1, updated_at = $1 WHERE id = $2', [Date.now(), unit]);
      const event = await appendRosterSyncEvent({ unitId: unit, eventType: 'roster.firefighter_added', aggregateId: row.id, payload: row, clientOpId });
      if (event) return { ...row, event_id: event.event_id, stream_sequence: event.sequence };
    }
    return row;
  });
}

async function removeFirefighter(id, unitId = null, { memberId = null, isManager = false, clientOpId = null } = {}) {
  const row = await db.select('firefighters', {
    select: 'id,name,source,created_by_member_id', filters: { id, unit_id: rosterUnitId(unitId) }, single: true,
  });
  if (!row || row.source === 'builtin') return 0;
  if (!isManager && !(unitId == null && memberId == null) && (!memberId || row.created_by_member_id !== memberId)) return 0;
  return db.transaction(async () => {
    const removed = (await db.remove('firefighters', { id, unit_id: rosterUnitId(unitId) })).changes;
    if (removed > 0 && unitId) {
      await db.query('UPDATE units SET roster_version = roster_version + 1, updated_at = $1 WHERE id = $2', [Date.now(), rosterUnitId(unitId)]);
      await appendRosterSyncEvent({ unitId: rosterUnitId(unitId), eventType: 'roster.firefighter_removed', aggregateId: row.id, clientOpId, payload: { id: row.id, name: row.name, deleted: true } });
    }
    return removed;
  });
}

async function listHotwords(unitId = null) {
  if (unitId == null || String(unitId).trim() === '') return [];
  return db.select('hotwords', {
    select: 'id,word,source,created_by_member_id,created_by_name',
    filters: { unit_id: String(unitId) }, order: 'created_at.asc',
  });
}

async function addHotword(id, word, unitId = null, { source = 'user', createdByMemberId = null, createdByName = null, clientOpId = null } = {}) {
  return db.transaction(async () => {
    const unit = rosterUnitId(unitId);
    const row = await insertOne('hotwords', {
      id, unit_id: unit, word, source: source === 'builtin' ? 'builtin' : 'user',
      created_by_member_id: createdByMemberId, created_by_name: createdByName,
      created_at: Date.now(), updated_at: Date.now(),
    });
    if (row && unitId) {
      await db.query('UPDATE units SET roster_version = roster_version + 1, updated_at = $1 WHERE id = $2', [Date.now(), unit]);
      const event = await appendRosterSyncEvent({ unitId: unit, eventType: 'roster.hotword_added', aggregateId: row.id, payload: row, clientOpId });
      if (event) return { ...row, event_id: event.event_id, stream_sequence: event.sequence };
    }
    return row;
  });
}

async function removeHotword(id, unitId = null, { memberId = null, isManager = false, clientOpId = null } = {}) {
  const row = await db.select('hotwords', {
    select: 'id,word,source,created_by_member_id', filters: { id, unit_id: rosterUnitId(unitId) }, single: true,
  });
  if (!row || row.source === 'builtin') return 0;
  if (!isManager && !(unitId == null && memberId == null) && (!memberId || row.created_by_member_id !== memberId)) return 0;
  return db.transaction(async () => {
    const removed = (await db.remove('hotwords', { id, unit_id: rosterUnitId(unitId) })).changes;
    if (removed > 0 && unitId) {
      await db.query('UPDATE units SET roster_version = roster_version + 1, updated_at = $1 WHERE id = $2', [Date.now(), rosterUnitId(unitId)]);
      await appendRosterSyncEvent({ unitId: rosterUnitId(unitId), eventType: 'roster.hotword_removed', aggregateId: row.id, clientOpId, payload: { id: row.id, word: row.word, deleted: true } });
    }
    return removed;
  });
}

async function purgeOldExited(days = 7) {
  const cutoff = Date.now() - days * 24 * 3600 * 1000;
  const old = await db.select('entries', { select: 'id', filters: { exited_at: { op: 'lt', value: cutoff } } });
  if (old.length === 0) return 0;
  const ids = old.map((row) => row.id);
  await db.remove('pressure_samples', { entry_id: { op: 'in', value: ids } });
  const removed = (await db.remove('entries', { id: { op: 'in', value: ids } })).changes;
  return removed;
}

async function addLog({ scene = 'default', device = null, opId = null, level = 'info', stage = '', msg = '', data = null }) {
  await insertOne('logs', {
    id: randomUUID(), scene, device, op_id: opId, level, stage,
    msg: String(msg).slice(0, 2000), data: data == null ? null : JSON.stringify(data), created_at: Date.now(),
  });
}

/** 批量上报只发一个数据库请求，保持一次提交语义。 */
async function addLogs(logs = []) {
  if (!Array.isArray(logs) || logs.length === 0) return 0;
  await db.insert('logs', logs.map((item) => ({
    id: randomUUID(),
    scene: item.scene || 'default',
    device: item.device || null,
    op_id: item.opId || null,
    level: item.level || 'info',
    stage: item.stage || '',
    msg: String(item.msg || '').slice(0, 2000),
    data: item.data == null ? null : JSON.stringify(item.data),
    created_at: Number(item.createdAt) || Date.now(),
  })), { select: 'id', retry: false });
  return logs.length;
}

async function listLogs({ scene = 'default', limit = 200, opId = null, device = null } = {}) {
  const filters = { scene };
  if (opId) filters.op_id = opId;
  if (device) filters.device = device;
  return (await db.select('logs', { filters, order: 'created_at.desc', limit: limitOf(limit, 200, 1000) })).map((row) => ({
    ...row, data: parseJson(row.data),
  }));
}

async function clearLogs({ scene = 'default', opId = null } = {}) {
  const filters = { scene };
  if (opId) filters.op_id = opId;
  return (await db.remove('logs', filters)).changes;
}

async function purgeOldLogs(days = 30) {
  return (await db.remove('logs', { created_at: { op: 'lt', value: Date.now() - days * 24 * 3600 * 1000 } })).changes;
}

async function purgeOldSyncEvents(days = 7) {
  return (await db.remove('sync_events', {
    created_at: { op: 'lt', value: Date.now() - days * 24 * 3600 * 1000 },
  })).changes;
}

async function attachNoteMedia(rows) {
  if (!Array.isArray(rows) || rows.length === 0) return [];
  const noteIds = rows.map((row) => row.id).filter(Boolean);
  if (noteIds.length === 0) return rows.map((row) => ({ ...row, media: [] }));
  const mediaRows = await db.select('note_media', {
    filters: { note_id: { op: 'in', value: noteIds } },
    order: 'created_at.asc',
  });
  const byNote = new Map();
  for (const mediaRow of mediaRows) {
    const formatted = publicNoteMedia(mediaRow);
    if (!formatted) continue;
    const list = byNote.get(mediaRow.note_id) || [];
    list.push(formatted);
    byNote.set(mediaRow.note_id, list);
  }
  return rows.map((row) => ({ ...row, media: byNote.get(row.id) || [] }));
}

async function listNotes(options = {}) {
  const opts = typeof options === 'string' ? { scene: options } : (options || {});
  const { scene = 'default', limit = 500 } = opts;
  const rows = await db.select('notes', { filters: { scene }, order: 'created_at.desc', limit: limitOf(limit, 500, 2000) });
  return attachNoteMedia(rows);
}

async function getNote(id) {
  const row = await db.select('notes', { filters: { id }, single: true });
  if (!row) return undefined;
  const [enriched] = await attachNoteMedia([row]);
  return enriched;
}

async function createNote({ id, scene = 'default', text, category = '其他', author = '', createdAt = Date.now() }) {
  const now = Number(createdAt) || Date.now();
  const created = await insertOne('notes', { id, scene, text, category, author, created_at: now, updated_at: now });
  return created ? { ...created, media: [] } : created;
}

async function getNoteMedia(id) {
  return db.select('note_media', { filters: { id: String(id || '') }, single: true });
}

async function listNoteMediaByNoteId(noteId) {
  if (!noteId) return [];
  return db.select('note_media', {
    filters: { note_id: String(noteId) },
    order: 'created_at.asc',
  });
}

async function hasIncidentObservationByMediaRef(incidentId, mediaRef) {
  if (!incidentId || !mediaRef) return false;
  const row = await db.select('incident_observations', {
    select: 'id',
    filters: { incident_id: String(incidentId), media_ref: String(mediaRef) },
    single: true,
  });
  return Boolean(row);
}

async function createNoteWithMediaAndEvent({ note, media, event = null, activityAt = null } = {}) {
  return db.transaction(async () => {
    const createdNote = await createNote(note);
    const createdMedia = await insertOne('note_media', media);
    if (activityAt != null) await touchIncidentActivity(event ? event.incidentId : note.scene, activityAt);
    const recorded = event ? await appendIncidentEvent(event) : null;
    const formatted = publicNoteMedia(createdMedia);
    return {
      note: { ...createdNote, media: formatted ? [formatted] : [] },
      media: createdMedia,
      event: recorded,
    };
  });
}

async function listIncidentObservations({ incidentId = '', limit = 20 } = {}) {
  if (!incidentId) return [];
  return db.select('incident_observations', {
    filters: { incident_id: incidentId },
    order: 'captured_at.desc',
    limit: limitOf(limit, 20, 100),
  });
}

async function createIncidentObservation({
  id, incidentId, unitId, sourceType = 'video', capturedAt = Date.now(),
  transcript = '', structured = {}, status = 'confirmed', mediaRef = '',
  createdBy = '', createdAt = Date.now(),
} = {}) {
  const now = Number(createdAt) || Date.now();
  return insertOne('incident_observations', {
    id,
    incident_id: incidentId,
    unit_id: unitId,
    source_type: sourceType,
    captured_at: Number(capturedAt) || now,
    transcript: String(transcript || ''),
    structured: structured || {},
    status,
    media_ref: mediaRef,
    created_by: createdBy,
    created_at: now,
  });
}

async function createNoteWithEvent({ note, event, activityAt = null } = {}) {
  return db.transaction(async () => {
    const created = await createNote(note);
    if (activityAt != null) await touchIncidentActivity(event.incidentId, activityAt);
    const recorded = await appendIncidentEvent(event);
    return { note: created, event: recorded };
  });
}

async function updateNote(id, { text, category }) {
  const current = await getNote(id);
  if (!current) return undefined;
  const values = { updated_at: Date.now() };
  if (text != null) values.text = text;
  if (category != null) values.category = category;
  const result = await db.update('notes', { id }, values);
  return result.rows[0] || getNote(id);
}

async function updateNoteWithEvent({ id, text, category, incidentId, event, activityAt = null } = {}) {
  return db.transaction(async () => {
    const updated = await updateNote(id, { text, category });
    if (!updated) return { note: null, event: null, changed: false };
    if (activityAt != null) await touchIncidentActivity(incidentId, activityAt);
    return { note: updated, event: event ? await appendIncidentEvent(event) : null, changed: true };
  });
}

async function deleteNote(id) {
  return (await db.remove('notes', { id })).changes;
}

async function deleteNoteWithEvent({ id, incidentId, event, activityAt = null } = {}) {
  return db.transaction(async () => {
    const changed = await deleteNote(id);
    if (changed > 0 && activityAt != null) await touchIncidentActivity(incidentId, activityAt);
    const recorded = changed > 0 && event ? await appendIncidentEvent(event) : null;
    return { changed: changed > 0, event: recorded };
  });
}

async function purgeOldNotes(days = 30) {
  return (await db.remove('notes', { created_at: { op: 'lt', value: Date.now() - days * 24 * 3600 * 1000 } })).changes;
}

async function listChatMessages({ scene = 'default', limit = 100 } = {}) {
  return db.select('chat_messages', { filters: { scene }, order: 'created_at.asc', limit: limitOf(limit, 100, 500) });
}

async function createChatMessage({ id, scene = 'default', role, content }) {
  return insertOne('chat_messages', { id, scene, role, content: String(content || '').slice(0, 4000), created_at: Date.now() });
}

async function clearChatMessages(scene = 'default') {
  return (await db.remove('chat_messages', { scene })).changes;
}

async function purgeOldChatMessages(days = 30) {
  return (await db.remove('chat_messages', { created_at: { op: 'lt', value: Date.now() - days * 24 * 3600 * 1000 } })).changes;
}

async function getUserSettings(userId, scene = 'default') {
  const rows = await db.select('user_settings', { filters: { user_id: userId, scene } });
  const settings = {};
  let updatedAt = 0;
  for (const row of rows) {
    settings[row.key] = parseJson(row.value);
    updatedAt = Math.max(updatedAt, Number(row.updated_at) || 0);
  }
  return { settings, updatedAt };
}

async function saveUserSettings(userId, scene = 'default', settings = {}) {
  const now = Date.now();
  const rows = Object.entries(settings).map(([key, value]) => ({
    user_id: userId, scene, key: String(key).slice(0, 64), value: JSON.stringify(value), updated_at: now,
  }));
  if (rows.length > 0) await db.upsert('user_settings', rows, { onConflict: 'user_id,scene,key', select: 'user_id,scene,key,value,updated_at' });
  return getUserSettings(userId, scene);
}

const compatibilityIncidentAliases = new Map();

async function getIncident(id, { unitId = null } = {}) {
  const filters = { id: String(id || '') };
  if (unitId) filters.unit_id = unitId;
  return db.select('incidents', { filters, single: true });
}

async function uniqueIncidentNumber(timestamp) {
  const base = incidentNumberFor(timestamp);
  for (let sequence = 1; sequence < 1000; sequence++) {
    const candidate = `${base}${sequence}#警情`;
    if (!await db.select('incidents', { filters: { number: candidate }, select: 'id', single: true })) return candidate;
  }
  throw new Error('无法生成唯一警情编号');
}

async function createIncident({ id = randomUUID(), unitId = null, createdAt = Date.now(), createdBy = null, number = null, title = null } = {}) {
  const created = Number(createdAt) || Date.now();
  let assignedNumber = number;
  if (!assignedNumber) {
    assignedNumber = await uniqueIncidentNumber(created);
  } else {
    const exists = await db.select('incidents', { filters: { number: assignedNumber }, select: 'id', single: true });
    if (exists) {
      assignedNumber = `${assignedNumber}-${Math.random().toString(36).slice(2, 6)}`;
    }
  }
  return insertOne('incidents', {
    id, unit_id: unitId, number: assignedNumber, title: title || null, status: 'active', created_at: created,
    last_activity_at: created, created_by: createdBy,
  });
}

async function createIncidentWithEvent({ id = randomUUID(), unitId = null, createdAt = Date.now(), createdBy = null, event = {} } = {}) {
  return db.transaction(async () => {
    const createdAtValue = Number(createdAt) || Date.now();
    const recent = await findRecentActiveIncident(createdAtValue - 60 * 1000, { unitId });
    if (recent) return { cooldown: true, recent };
    const incident = await createIncident({ id, unitId, createdAt: createdAtValue, createdBy });
    const recorded = await appendIncidentEvent({
      ...event,
      incidentId: incident.id,
      payload: { ...(event.payload || {}), number: incident.number },
    });
    return { incident, event: recorded, cooldown: false };
  });
}

async function ensureIncidentId(value) {
  const raw = String(value || '').trim();
  if (!raw) throw new Error('缺少警情 ID');
  if (await getIncident(raw)) return raw;
  const byNumber = await db.select('incidents', { filters: { number: raw }, select: 'id', single: true });
  if (byNumber) return byNumber.id;
  if (compatibilityIncidentAliases.has(raw)) return compatibilityIncidentAliases.get(raw);
  const incident = await createIncident({ createdBy: 'compatibility' });
  compatibilityIncidentAliases.set(raw, incident.id);
  return incident.id;
}

async function listIncidents(status = null, { unitId = null, limit = null, offset = 0 } = {}) {
  const filters = status ? { status } : {};
  if (unitId) filters.unit_id = unitId;
  const normalizedLimit = Number.isFinite(Number(limit)) && Number(limit) > 0
    ? Math.min(Math.floor(Number(limit)), 500)
    : null;
  const normalizedOffset = Number.isFinite(Number(offset)) && Number(offset) >= 0
    ? Math.min(Math.floor(Number(offset)), 10000)
    : 0;
  // 对按状态查询的列表，把排序和上限下推到 PostgreSQL，避免先读取整个警情表。
  // 混合状态仍需在 JS 中合并排序，以保持 active 优先的现有返回契约。
  const pushdownOrder = status === 'active'
    ? 'last_activity_at.desc,created_at.desc'
    : status === 'archived'
      ? 'archived_at.desc,created_at.desc'
      : null;
  const rows = await db.select('incidents', {
    filters,
    order: pushdownOrder,
    limit: pushdownOrder ? normalizedLimit : null,
    offset: pushdownOrder ? normalizedOffset : null,
  });
  const sorted = rows.sort((a, b) => {
    if (status === 'archived') return Number(b.archived_at || 0) - Number(a.archived_at || 0);
    if (status === 'active') return Number(b.last_activity_at || 0) - Number(a.last_activity_at || 0);
    const activeDiff = (a.status === 'active' ? 0 : 1) - (b.status === 'active' ? 0 : 1);
    return activeDiff || Number(b.archived_at || b.last_activity_at || 0) - Number(a.archived_at || a.last_activity_at || 0);
  });
  if (pushdownOrder) return sorted;
  return normalizedLimit == null
    ? (normalizedOffset > 0 ? sorted.slice(normalizedOffset) : sorted)
    : sorted.slice(normalizedOffset, normalizedOffset + normalizedLimit);
}

async function findRecentActiveIncident(createdAfter, { unitId = null } = {}) {
  const filters = { status: 'active', created_at: { op: 'gte', value: Number(createdAfter) || 0 } };
  if (unitId) filters.unit_id = unitId;
  const candidates = await db.select('incidents', {
    filters,
    order: 'created_at.desc', limit: 100,
  });
  for (const incident of candidates) {
    const event = await db.select('incident_events', {
      filters: { incident_id: incident.id, type: 'incident_created' }, select: 'id', limit: 1, single: true,
    });
    if (event) return incident;
  }
  return null;
}

async function updateIncidentTitle(id, title, { expectedVersion = null } = {}) {
  const current = await getIncident(id);
  if (!current) return null;
  if (expectedVersion != null && Number(expectedVersion) !== Number(current.version)) {
    const error = new Error('警情已被其他用户修改，请刷新后重试');
    error.code = 'VERSION_CONFLICT';
    throw error;
  }
  const clean = title == null ? null : String(title).trim().slice(0, 120) || null;
  const result = await db.update('incidents', { id, version: current.version }, { title: clean, version: Number(current.version) + 1 });
  if (result.rows.length === 0 && expectedVersion != null) {
    const error = new Error('警情已被其他用户修改，请刷新后重试');
    error.code = 'VERSION_CONFLICT';
    throw error;
  }
  return result.rows[0] || getIncident(id);
}

async function updateIncidentTitleWithEvent({ id, title, expectedVersion = null, event } = {}) {
  return db.transaction(async () => {
    const incident = await updateIncidentTitle(id, title, { expectedVersion });
    if (!incident || !event) return { incident, event: null, changed: Boolean(incident) };
    return { incident, event: await appendIncidentEvent(event), changed: true };
  });
}

async function setIncidentSuggestedTitle(id, title) {
  const clean = title == null ? null : String(title).trim().slice(0, 120) || null;
  const result = await db.update('incidents', { id }, { suggested_title: clean });
  return result.rows[0] || getIncident(id);
}

async function touchIncidentActivity(id, at = Date.now()) {
  const current = await getIncident(id);
  if (!current || current.status !== 'active') return current;
  const value = Math.max(Number(current.last_activity_at) || 0, Number(at) || Date.now());
  // 带条件更新避免两个设备的旧时间戳覆盖较新的现场活动时间。
  const result = value > Number(current.last_activity_at || 0)
    ? await db.update('incidents', { id, status: 'active', last_activity_at: { op: 'lt', value } }, { last_activity_at: value })
    : { rows: [] };
  return result.rows[0] || getIncident(id);
}

async function unresolvedActiveCount(id) {
  return (await db.select('entries', { filters: { scene: id, exited_at: { op: 'is', value: 'null' } }, select: 'id' })).length;
}

async function archiveIncident(id, { archivedBy = null, now = Date.now(), auto = false, returnMeta = false } = {}) {
  const current = await getIncident(id);
  if (!current) return returnMeta ? { incident: null, changed: false } : null;
  if (current.status === 'archived') return returnMeta ? { incident: current, changed: false } : current;
  const result = await db.update('incidents', { id, status: 'active' }, {
    status: 'archived', archived_at: now, archived_by: archivedBy, auto_archived: auto ? 1 : 0,
    unresolved_active_count: await unresolvedActiveCount(id), version: Number(current.version) + 1,
  });
  const archived = result.rows[0] || await getIncident(id);
  return returnMeta ? { incident: archived, changed: result.rows.length > 0 } : archived;
}

async function archiveIncidentWithEvent({ id, archivedBy = null, now = Date.now(), auto = false, event } = {}) {
  return db.transaction(async () => {
    const result = await archiveIncident(id, { archivedBy, now, auto, returnMeta: true });
    if (!result.incident || !result.changed || !event) return { ...result, event: null };
    return {
      ...result,
      event: await appendIncidentEvent({
        ...event,
        payload: { ...(event.payload || {}), unresolved_active_count: result.incident.unresolved_active_count },
      }),
    };
  });
}

async function archiveStaleIncidents({ now = Date.now(), inactivityMs = 12 * 3600 * 1000, unitId = null } = {}) {
  const stale = await db.select('incidents', {
    filters: {
      status: 'active',
      last_activity_at: { op: 'lte', value: now - inactivityMs },
      ...(unitId ? { unit_id: unitId } : {}),
    },
    select: 'id',
  });
  let archivedCount = 0;
  for (const row of stale) {
    const result = await archiveIncident(row.id, { archivedBy: 'system', now, auto: true, returnMeta: true });
    const archived = result.incident;
    // 只有本次调用完成了 active→archived 才能追加事件；并发轮询拿到的
    // 已归档结果不能再次制造一条相同的时间线记录。
    if (result.changed && archived?.status === 'archived' && Number(archived.archived_at) === now) {
      archivedCount += 1;
      await appendIncidentEvent({
        incidentId: row.id, type: 'incident_archived', occurredAt: now, recordedAt: now,
        actorName: '系统', source: 'online', payload: { auto: true, unresolved_active_count: archived.unresolved_active_count },
      });
    }
  }
  return archivedCount;
}

async function getIncidentEvent(id) {
  return eventWithPayload(await db.select('incident_events', { filters: { id }, single: true }));
}

async function getIncidentEventByClientOp(clientOpId) {
  if (!clientOpId) return undefined;
  const event = eventWithPayload(await db.select('incident_events', { filters: { client_op_id: clientOpId }, single: true }));
  if (!event) return undefined;
  const sync = await db.select('sync_events', { filters: { client_op_id: clientOpId }, single: true });
  return sync ? { ...event, sync: {
    event_id: sync.event_id,
    sequence: String(sync.sequence),
  } } : event;
}

function syncEventType(type) {
  return {
    incident_created: 'incident.created',
    incident_renamed: 'incident.updated',
    key_site_link_changed: 'incident.updated',
    incident_archived: 'incident.archived',
    entry: 'entry.created',
    entry_update: 'entry.pressure_updated',
    pressure: 'entry.pressure_updated',
    exit: 'entry.exited',
    note: 'note.created',
    note_updated: 'note.updated',
    note_voided: 'note.deleted',
    force_added: 'force.upserted',
    force_updated: 'force.upserted',
    force_removed: 'force.deleted',
  }[type] || null;
}

async function syncPayloadFor(eventType, payload, incidentId) {
  const id = payload?.entry_id || payload?.note_id || payload?.force_id;
  if (eventType.startsWith('entry.') && id) return getEntry(id);
  if (eventType.startsWith('note.') && id) {
    const note = await getNote(id);
    return note || { id, deleted: true };
  }
  if (eventType.startsWith('force.') && id) {
    const force = await getIncidentForce(id);
    return force || { id, incident_id: incidentId, deleted: true };
  }
  if (eventType.startsWith('incident.')) return getIncident(incidentId);
  return payload || {};
}

async function appendSyncEvent({ unitId, incidentId = null, eventType, aggregateId = null, clientOpId = null, payload = {}, occurredAt = Date.now() } = {}) {
  if (!unitId || !eventType) return null;
  const streamKey = incidentId ? `incident:${incidentId}` : `unit:${unitId}`;
  await db.insert('sync_streams', [{ stream_key: streamKey, last_sequence: 0 }], {
    onConflict: 'stream_key', ignoreDuplicates: true,
  });
  const sequenceResult = await db.query(
    'UPDATE sync_streams SET last_sequence = last_sequence + 1 WHERE stream_key = $1 RETURNING last_sequence',
    [streamKey],
  );
  const sequence = sequenceResult.rows[0].last_sequence;
  const eventId = randomUUID();
  const inserted = await db.insert('sync_events', [{
    stream_key: streamKey,
    sequence,
    event_id: eventId,
    unit_id: String(unitId),
    incident_id: incidentId ? String(incidentId) : null,
    event_type: String(eventType),
    aggregate_id: aggregateId ? String(aggregateId) : null,
    client_op_id: clientOpId ? String(clientOpId) : null,
    payload,
    occurred_at: Number(occurredAt) || Date.now(),
    created_at: Date.now(),
  }]);
  return inserted[0] ? {
    type: 'event',
    stream: incidentId ? 'incident' : 'unit',
    stream_key: streamKey,
    sequence: String(inserted[0].sequence),
    event_id: inserted[0].event_id,
    event_type: inserted[0].event_type,
    incident_id: inserted[0].incident_id,
    aggregate_id: inserted[0].aggregate_id,
    client_op_id: inserted[0].client_op_id,
    occurred_at: Number(inserted[0].occurred_at),
    payload: inserted[0].payload || {},
  } : null;
}

async function appendRosterSyncEvent({ unitId, eventType, aggregateId, payload, clientOpId = null } = {}) {
  const unit = await getUnit(unitId);
  if (!unit) return null;
  return appendSyncEvent({ unitId, eventType, aggregateId, payload, clientOpId });
}

async function listSyncEvents({ unitId, incidentId = null, unitSequence = 0, incidentSequence = 0, limit = 200 } = {}) {
  const rows = [];
  const max = limitOf(limit, 200, 500);
  const unitKey = `unit:${unitId}`;
  const unitRows = await db.select('sync_events', {
    filters: { stream_key: unitKey, sequence: { op: 'gt', value: Number(unitSequence) || 0 } },
    order: 'sequence.asc', limit: max,
  });
  rows.push(...unitRows);
  if (incidentId && rows.length < max) {
    const incidentRows = await db.select('sync_events', {
      filters: { stream_key: `incident:${incidentId}`, sequence: { op: 'gt', value: Number(incidentSequence) || 0 } },
      order: 'sequence.asc', limit: max - rows.length,
    });
    rows.push(...incidentRows);
  }
  return rows.map((row) => ({
    type: 'event',
    stream: row.incident_id ? 'incident' : 'unit',
    stream_key: row.stream_key,
    unit_id: row.unit_id,
    sequence: String(row.sequence),
    event_id: row.event_id,
    event_type: row.event_type,
    incident_id: row.incident_id,
    aggregate_id: row.aggregate_id,
    client_op_id: row.client_op_id,
    occurred_at: Number(row.occurred_at),
    payload: parseJson(row.payload) || {},
  }));
}

async function getSyncEvent(streamKey, sequence) {
  const row = await db.select('sync_events', {
    filters: { stream_key: String(streamKey || ''), sequence: Number(sequence) || 0 },
    single: true,
  });
  if (!row) return undefined;
  return {
    type: 'event',
    stream: row.incident_id ? 'incident' : 'unit',
    stream_key: row.stream_key,
    unit_id: row.unit_id,
    sequence: String(row.sequence),
    event_id: row.event_id,
    event_type: row.event_type,
    incident_id: row.incident_id,
    aggregate_id: row.aggregate_id,
    client_op_id: row.client_op_id,
    occurred_at: Number(row.occurred_at),
    payload: parseJson(row.payload) || {},
  };
}

async function getSyncEventByClientOp(clientOpId) {
  if (!clientOpId) return undefined;
  const row = await db.select('sync_events', {
    filters: { client_op_id: String(clientOpId) }, single: true,
  });
  return row ? {
    type: 'event',
    stream: row.incident_id ? 'incident' : 'unit',
    sequence: String(row.sequence),
    event_id: row.event_id,
    event_type: row.event_type,
    incident_id: row.incident_id,
    aggregate_id: row.aggregate_id,
    client_op_id: row.client_op_id,
  } : undefined;
}

async function getSyncCheckpoint(unitId, incidentId = null) {
  const keys = [`unit:${unitId}`];
  if (incidentId) keys.push(`incident:${incidentId}`);
  const result = await db.select('sync_streams', {
    filters: { stream_key: { op: 'in', value: keys } },
  });
  const cursors = { unit: '0', incident: '0' };
  for (const row of result) {
    if (row.stream_key === keys[0]) cursors.unit = String(row.last_sequence || 0);
    if (incidentId && row.stream_key === keys[1]) cursors.incident = String(row.last_sequence || 0);
  }
  return cursors;
}

async function oldestSyncSequence(streamKey) {
  const row = await db.select('sync_events', { filters: { stream_key: streamKey }, order: 'sequence.asc', limit: 1, single: true });
  return row ? String(row.sequence) : null;
}

async function appendIncidentEvent(options = {}) {
  return db.transaction(() => appendIncidentEventInTransaction(options));
}

async function appendIncidentEventInTransaction({
  id = randomUUID(), incidentId, type, occurredAt = Date.now(), recordedAt = Date.now(),
  actorDeviceId = null, actorName = null, source = 'online', clientOpId = null,
  payload = null, revisionOf = null, voidedAt = null,
} = {}) {
  if (clientOpId) {
    const duplicate = await getIncidentEventByClientOp(clientOpId);
    if (duplicate) return duplicate;
  }
  try {
    const row = await insertOne('incident_events', {
      id, incident_id: incidentId, type, occurred_at: Number(occurredAt) || Date.now(),
      recorded_at: Number(recordedAt) || Date.now(), actor_device_id: actorDeviceId, actor_name: actorName,
      source, client_op_id: clientOpId, payload: payload == null ? null : JSON.stringify(payload),
      revision_of: revisionOf, voided_at: voidedAt,
    });
    const event = eventWithPayload(row || await getIncidentEvent(id));
    if (!event) return event;
    const syncType = syncEventType(type);
    const incident = await getIncident(incidentId);
    const canonical = syncType ? await syncPayloadFor(syncType, event.payload, incidentId) : event.payload;
    const streamIncidentId = syncType?.startsWith('incident.') ? null : incidentId;
    const sync = syncType && incident?.unit_id
      ? await appendSyncEvent({
        unitId: incident.unit_id,
        incidentId: streamIncidentId,
        eventType: syncType,
        aggregateId: event.payload?.entry_id || event.payload?.note_id || event.payload?.force_id || incidentId,
        clientOpId,
        payload: canonical || {},
        occurredAt,
      })
      : null;
    return { ...event, sync };
  } catch (error) {
    if (clientOpId && error.status === 409) return getIncidentEventByClientOp(clientOpId);
    throw error;
  }
}

async function listIncidentEvents(incidentId, { limit = 2000 } = {}) {
  const rows = await db.select('incident_events', {
    filters: { incident_id: incidentId }, order: 'occurred_at.desc,recorded_at.desc', limit: limitOf(limit, 2000, 5000),
  });
  return rows.map(eventWithPayload);
}

async function listStations(unitId = null) {
  if (unitId == null || String(unitId).trim() === '') return [];
  return db.select('stations', {
    select: 'id,name,unit_id,created_at,created_by',
    filters: { unit_id: String(unitId) }, order: 'name.asc',
  });
}

async function addStation({ name, createdBy = null, unitId = null } = {}) {
  const unit = String(unitId || '').trim();
  if (!unit) throw Object.assign(new Error('消防站必须属于单位'), { status: 400, code: 'UNIT_REQUIRED' });
  const clean = String(name || '').trim().slice(0, 80);
  const normalized = normalizeStationName(clean);
  if (!normalized) throw new Error('消防站名称不能为空');
  return db.transaction(async () => {
    const existing = await db.select('stations', { filters: { unit_id: unit, normalized_name: normalized }, single: true });
    if (existing) return existing;
    const row = await insertOne('stations', {
      id: randomUUID(), unit_id: unit, name: clean, normalized_name: normalized, created_at: Date.now(), created_by: createdBy,
    });
    await db.query('UPDATE units SET roster_version = roster_version + 1, updated_at = $1 WHERE id = $2', [Date.now(), unit]);
    const event = await appendRosterSyncEvent({
      unitId: unit, eventType: 'roster.station_added', aggregateId: row.id,
      payload: { id: row.id, name: row.name, unit_id: unit },
    });
    return event ? { ...row, event_id: event.event_id, stream_sequence: event.sequence } : row;
  });
}

async function listIncidentForces(incidentId) {
  return db.select('incident_forces', { filters: { incident_id: incidentId }, order: 'station_name.asc' });
}

async function listIncidentForcesBatch(incidentIds = []) {
  const ids = [...new Set(incidentIds.map((id) => String(id || '')).filter(Boolean))];
  if (ids.length === 0) return [];
  return db.select('incident_forces', {
    filters: { incident_id: { op: 'in', value: ids } }, order: 'incident_id.asc,station_name.asc',
  });
}

async function getIncidentForce(id) {
  return db.select('incident_forces', { filters: { id }, single: true });
}

async function upsertIncidentForce(args = {}) {
  return db.transaction(async () => {
    const {
      id,
      incidentId,
      stationId,
      unitStationId,
      stationName,
      deploymentStatus,
      informationSource,
      expectedVersion = null,
      updateOnly = false,
    } = args;
    const cleanName = String(stationName || '').trim();
    if (!cleanName || cleanName.length > 80) throw forceError('消防站名称须为1至80字');
    const byId = id ? await getIncidentForce(id) : null;
    if (byId && byId.incident_id !== incidentId) throw forceError('参战力量不存在', 'FORCE_NOT_FOUND', 404);
    if (updateOnly && !byId) throw forceError('参战力量不存在', 'FORCE_NOT_FOUND', 404);
    const sameName = await db.select('incident_forces', { filters: { incident_id: incidentId, station_name: cleanName }, single: true });
    if (byId && sameName && byId.id !== sameName.id) throw forceError('当前警情已存在同名队伍，请核对后合并', 'FORCE_NAME_CONFLICT', 409);
    const current = byId || sameName;
    if (current && expectedVersion != null && Number(expectedVersion) !== Number(current.version)) {
      throw forceError('该消防站的参战力量已被其他用户修改，请刷新后重试', 'VERSION_CONFLICT', 409);
    }
    if (unitStationId) {
      const linked = await db.query('SELECT s.id FROM unit_stations s JOIN incidents i ON i.unit_id=s.unit_id WHERE i.id=$1 AND s.id=$2 AND s.active', [incidentId,unitStationId]);
      if (!linked.rowCount) throw forceError('常用队伍不存在或已停用', 'FORCE_NOT_FOUND', 404);
      const duplicate = await db.query('SELECT id FROM incident_forces WHERE incident_id=$1 AND unit_station_id=$2', [incidentId,unitStationId]);
      if (duplicate.rows.some((row) => row.id !== current?.id)) throw forceError('该常用队伍已登记，请选择已有记录', 'FORCE_NAME_CONFLICT', 409);
    }
    const fields = forceFields(args, current);
    if (current) {
      const patch = {
        station_id: stationId === undefined ? current.station_id : stationId,
        station_name: cleanName,
        unit_station_id: unitStationId === undefined ? current.unit_station_id : unitStationId,
        ...fields,
        updated_at: Date.now(),
        version: Number(current.version) + 1,
      };
      if (deploymentStatus !== undefined) patch.deployment_status = deploymentStatus;
      if (informationSource !== undefined) patch.information_source = informationSource;
      const result = await db.update('incident_forces', { id: current.id, incident_id: incidentId, version: current.version }, patch);
      if (result.rows.length === 0) throw forceError('参战力量已被其他用户修改，请刷新后重试', 'VERSION_CONFLICT', 409);
      return result.rows[0];
    }
    const now = Date.now();
    const record = {
      id: id || randomUUID(), incident_id: incidentId, station_id: stationId ?? null,
      station_name: cleanName, unit_station_id: unitStationId ?? null, ...fields, created_at: now, updated_at: now, version: 1,
    };
    if (deploymentStatus !== undefined) record.deployment_status = deploymentStatus;
    if (informationSource !== undefined) record.information_source = informationSource;
    return insertOne('incident_forces', record);
  });
}

async function deleteIncidentForce(id) {
  return (await db.remove('incident_forces', { id })).changes;
}

async function upsertIncidentForceWithEvent({ force, event, activityAt = null } = {}) {
  return db.transaction(async () => {
    const updated = await upsertIncidentForce(force);
    if (activityAt != null) await touchIncidentActivity(event.incidentId, activityAt);
    return { force: updated, event: await appendIncidentEvent(event) };
  });
}

async function deleteIncidentForceWithEvent({ id, incidentId, event, activityAt = null } = {}) {
  return db.transaction(async () => {
    const changed = await deleteIncidentForce(id);
    if (changed > 0 && activityAt != null) await touchIncidentActivity(incidentId, activityAt);
    const recorded = changed > 0 && event ? await appendIncidentEvent(event) : null;
    return { changed: changed > 0, event: recorded };
  });
}

async function getDeviceProfile(deviceId) {
  const id = String(deviceId || '');
  const row = await db.select('device_profiles', { filters: { device_id: id }, single: true });
  return row || { device_id: id, unit_id: null, real_name: '', updated_at: 0 };
}

async function saveDeviceProfile(deviceId, realName, unitId = null) {
  const id = String(deviceId || '');
  const name = String(realName || '').trim().slice(0, 32);
  const row = await insertOne('device_profiles', { device_id: id, unit_id: unitId, real_name: name, updated_at: Date.now() }, {
    onConflict: 'device_id',
  });
  return row || getDeviceProfile(id);
}

async function dedupeLegacyIncidentEvents() {
  // 标准 PostgreSQL 从空库开始，不导入旧 SQLite 事件。
  return 0;
}

module.exports = {
  getUnit, findUnit,
  findUnitMember, getUnitMemberByName, listUnitMembers, listPendingUnitMembers,
  applyUnitMember, approveUnitMember, rejectUnitMember, addUnitMember, updateUnitMember,
  createAuthSession, getAuthSession, getAuthSessionRecord, refreshAuthSession, touchAuthSession,
  revokeAuthSession, revokeAuthSessionsForMember,
  getOperation, beginOperation, completeOperation, releaseOperation,
  getIncident, createIncident, createIncidentWithEvent, listIncidents, findRecentActiveIncident, updateIncidentTitle, updateIncidentTitleWithEvent,
  setIncidentSuggestedTitle, touchIncidentActivity, archiveIncident, archiveIncidentWithEvent, archiveStaleIncidents,
  appendIncidentEvent, getIncidentEvent, getIncidentEventByClientOp, listIncidentEvents,
  canReviewUnitMembers, listMemberReviewHistory,
  appendSyncEvent, appendRosterSyncEvent, listSyncEvents, getSyncEvent, getSyncEventByClientOp, getSyncCheckpoint, oldestSyncSequence,
  listenSync: db.listenSync,
  dedupeLegacyIncidentEvents, listStations, addStation, listIncidentForces, getIncidentForce,
  upsertIncidentForce, upsertIncidentForceWithEvent, deleteIncidentForce, deleteIncidentForceWithEvent, listIncidentForcesBatch, getDeviceProfile, saveDeviceProfile, listEntries,
  getEntry, createEntry, createEntryWithEvent, markExited, markExitedIfActive, exitEntryWithEvent, updatePressureWithEvent, findActiveByName, updateEntry, addPressureSample,
  lastPressureSample, listPressureSamples, listFirefighters, addFirefighter, removeFirefighter,
  listHotwords, addHotword, removeHotword, purgeOldExited, addLog, addLogs, listLogs, clearLogs,
  purgeOldLogs, purgeOldSyncEvents, listNotes, getNote, createNote, createNoteWithEvent, createNoteWithMediaAndEvent,
  getNoteMedia, listNoteMediaByNoteId, hasIncidentObservationByMediaRef,
  listIncidentObservations, createIncidentObservation, updateNote, updateNoteWithEvent, deleteNote, deleteNoteWithEvent, purgeOldNotes,
  listChatMessages, createChatMessage, clearChatMessages, purgeOldChatMessages, getUserSettings,
  saveUserSettings, ready,
};
