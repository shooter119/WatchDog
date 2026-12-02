export const REPEATABLE_KINDS = new Set([
  'productionUnit',
  'warehouseStock',
  'storageTank',
  'contact',
  'plantStructure',
  'keyHazardArea',
  'storageLogistics',
]);

export const HAZMAT_LINKABLE_KINDS = new Set([
  'storageTank',
  'warehouseStock',
  'storageLogistics',
  'productionUnit',
  'keyHazardArea',
]);

export function isHazmatLinkableSection(module, kind) {
  if (module === 'hazards') return true;
  return Boolean(kind && HAZMAT_LINKABLE_KINDS.has(kind));
}

export function normalizeLinkedHazmatList(list) {
  if (!Array.isArray(list)) return [];
  const seen = new Set();
  const out = [];
  for (const raw of list) {
    if (!raw || typeof raw !== 'object') continue;
    const id = String(raw.id ?? '').trim();
    const name = String(raw.name ?? raw.name_cn ?? '').trim();
    if (!id || !name || seen.has(id)) continue;
    seen.add(id);
    const unNumber = String(raw.unNumber ?? raw.un_number ?? '').trim().slice(0, 32);
    const hazardClass = String(raw.hazardClass ?? raw.danger_category ?? '').trim().slice(0, 120);
    out.push({ id: id.slice(0, 128), name: name.slice(0, 160), unNumber, hazardClass });
    if (out.length >= 30) break;
  }
  return out;
}

export function addLinkedHazmat(list, item) {
  const current = normalizeLinkedHazmatList(list);
  const candidate = normalizeLinkedHazmatList([item])[0];
  if (!candidate) return current;
  if (current.some((x) => x.id === candidate.id)) return current;
  if (current.length >= 30) return current;
  return [...current, candidate];
}

export function removeLinkedHazmat(list, id) {
  const target = String(id ?? '').trim();
  return normalizeLinkedHazmatList(list).filter((x) => x.id !== target);
}

/**
 * 关联危化品后，仅在对应字段为空时自动辅助填充，绝不覆盖管理员已手写的内容。
 * 返回本次发生自动填充的字段集合（如 { title: true, fields: ['composition', 'risk'] }）。
 */
export function applyHazmatAutofill(rec, hazmat, fieldKeys = []) {
  const changed = { title: false, fields: [] };
  if (!rec || !hazmat) return changed;
  const name = String(hazmat.name_cn ?? hazmat.name ?? '').trim();
  const forbidden = String(hazmat.forbidden_agents ?? '').trim();
  const dangerSummary = String(hazmat.danger_summary ?? '').trim();
  const keySet = new Set(fieldKeys || []);
  rec.fields = rec.fields && typeof rec.fields === 'object' ? rec.fields : {};

  if (name && !String(rec.title ?? '').trim()) {
    rec.title = name;
    changed.title = true;
  }
  if (name && keySet.has('composition') && !String(rec.fields.composition ?? '').trim()) {
    rec.fields.composition = name;
    changed.fields.push('composition');
  }
  if (name && keySet.has('chemicals') && !String(rec.fields.chemicals ?? '').trim()) {
    rec.fields.chemicals = name;
    changed.fields.push('chemicals');
  }
  if (forbidden && keySet.has('extinguishingTaboo') && !String(rec.fields.extinguishingTaboo ?? '').trim()) {
    rec.fields.extinguishingTaboo = forbidden;
    changed.fields.push('extinguishingTaboo');
  }
  if (dangerSummary && keySet.has('risk') && !String(rec.fields.risk ?? '').trim()) {
    rec.fields.risk = dangerSummary;
    changed.fields.push('risk');
  }
  return changed;
}

export const CONTENT_MODULES = ['maps', 'plans', 'cards', 'organization', 'hazards'];

export const MODULE_META = {
  cards: { key: 'cards', label: '作战信息卡', group: '火场实战档案' },
  hazards: { key: 'hazards', label: '危险品与仓储', group: '火场实战档案' },
  organization: { key: 'organization', label: '实战联系人', group: '火场实战档案' },
  maps: { key: 'maps', label: '地图与 360° 全景', group: '图纸与预案' },
  plans: { key: 'plans', label: '应急预案', group: '图纸与预案' },
};

const DEFAULT_TEMPLATES = {
  chemical: {
    label: '化工/易燃易爆',
    description: '石油化工、危化品生产储存、油库、燃气/加气站等',
    keywords: ['化工', '石化', '危化', '油库', '燃气', '加油', '气站', '炼油', '烟花', '炸药'],
    commonKinds: ['tacticalBrief', 'accessAndSurroundings', 'waterAndFireSystem', 'contact'],
    specificKinds: ['productionUnit', 'storageTank', 'warehouseStock'],
  },
  highrise_commercial: {
    label: '高层建筑/商业综合体',
    description: '高层写字楼、超高层、大型商场、城市综合体等',
    keywords: ['高层', '综合体', '商场', '商业', '写字楼', '超高层', '购物中心', '大厦'],
    commonKinds: ['tacticalBrief', 'accessAndSurroundings', 'waterAndFireSystem', 'contact'],
    specificKinds: ['buildingVertical', 'keyHazardArea'],
  },
  public_assembly: {
    label: '人员密集场所',
    description: '医院、学校、养老院、酒店宾馆、影院、公共娱乐场所等',
    keywords: ['医院', '学校', '酒店', '宾馆', '养老', '幼儿园', '托育', '影院', '娱乐', '人员密集', '体育馆', '车站'],
    commonKinds: ['tacticalBrief', 'accessAndSurroundings', 'waterAndFireSystem', 'contact'],
    specificKinds: ['occupantProfile', 'keyHazardArea'],
  },
  industrial_warehouse: {
    label: '工业厂房/物流仓储',
    description: '大跨度钢结构厂房、物流园、冷库、劳动密集型加工企业等',
    keywords: ['厂房', '工业', '仓储', '物流', '仓库', '制造', '加工', '冷库', '园区'],
    commonKinds: ['tacticalBrief', 'accessAndSurroundings', 'waterAndFireSystem', 'contact'],
    specificKinds: ['plantStructure', 'storageLogistics'],
  },
  general: {
    label: '其他重点单位',
    description: '文保古建、重要机关、精密机房、地下空间及其他重点单位',
    keywords: [],
    commonKinds: ['tacticalBrief', 'accessAndSurroundings', 'waterAndFireSystem', 'contact'],
    specificKinds: ['generalProfile', 'keyHazardArea'],
  },
};

export function getSiteTemplates(schema) {
  return (schema?.siteTemplates && Object.keys(schema.siteTemplates).length > 0)
    ? schema.siteTemplates
    : DEFAULT_TEMPLATES;
}

export function resolveSiteTemplateKey(siteType, schema) {
  const templates = getSiteTemplates(schema);
  const raw = String(siteType || '').trim();
  if (!raw) return 'general';
  if (Object.hasOwn(templates, raw)) return raw;
  for (const [key, tpl] of Object.entries(templates)) {
    if (tpl.label === raw) return key;
  }
  const lower = raw.toLowerCase();
  for (const [key, tpl] of Object.entries(templates)) {
    const keywords = Array.isArray(tpl.keywords) ? tpl.keywords : [];
    if (keywords.some((kw) => lower.includes(String(kw).toLowerCase()))) {
      return key;
    }
  }
  return 'general';
}

export function isKindRepeatable(kind, schema) {
  if (!kind) return true;
  if (typeof schema?.kinds?.[kind]?.repeatable === 'boolean') {
    return schema.kinds[kind].repeatable;
  }
  return REPEATABLE_KINDS.has(kind);
}

export function isEntryMeaningful(entry) {
  if (!entry || typeof entry !== 'object') return false;
  const body = String(entry.body ?? '').trim();
  if (body) return true;
  const fields = entry.fields && typeof entry.fields === 'object' ? entry.fields : {};
  if (Object.values(fields).some((v) => String(v ?? '').trim().length > 0)) return true;
  if (Array.isArray(entry.sources) && entry.sources.length > 0) return true;
  if (Array.isArray(entry.linkedHazmats) && entry.linkedHazmats.length > 0) return true;
  return false;
}

function makeKindItem(kind, schema) {
  const spec = schema?.kinds?.[kind];
  if (!spec) return null;
  return {
    id: `kind:${kind}`,
    module: spec.module,
    kind,
    label: spec.label || kind,
    legacy: Boolean(spec.legacy),
  };
}

/**
 * 动态构建左侧大纲：
 * 1. 通用火场战术底座（所有重点单位共享）
 * 2. 当前单位类型专属实战分项
 * 3. 图纸、全景与预案
 * 4. 历史/其他已录入分项（仅当存在非当前模板的已填数据或无 kind 历史条目时展示，防切换类型丢数据）
 */
export function buildOutlineGroups(siteType, content, schema) {
  const templates = getSiteTemplates(schema);
  const tplKey = resolveSiteTemplateKey(siteType, schema);
  const tpl = templates[tplKey] || templates.general || DEFAULT_TEMPLATES.general;

  const shownKinds = new Set();
  const commonItems = (tpl.commonKinds || [])
    .map((k) => {
      shownKinds.add(k);
      return makeKindItem(k, schema);
    })
    .filter(Boolean);

  const specificItems = (tpl.specificKinds || [])
    .map((k) => {
      shownKinds.add(k);
      return makeKindItem(k, schema);
    })
    .filter(Boolean);

  const groups = [];
  if (commonItems.length) {
    groups.push({ label: `通用战术底座（${commonItems.length}项）`, items: commonItems });
  }
  if (specificItems.length) {
    groups.push({ label: `${tpl.label}专属（${specificItems.length}项）`, items: specificItems });
  }
  groups.push({
    label: '图纸、全景与预案',
    items: [
      { id: 'module:maps', module: 'maps', kind: null, label: '地图与 360° 全景' },
      { id: 'module:plans', module: 'plans', kind: null, label: '应急预案' },
    ],
  });

  // 兜底保留：其他模板或历史 legacy 分项中已有有效数据的条目，避免切换类型或升级后“隐身”
  const extraItems = [];
  const allKinds = Object.keys(schema?.kinds || {});
  for (const kind of allKinds) {
    if (shownKinds.has(kind)) continue;
    const spec = schema.kinds[kind];
    const entries = Array.isArray(content?.[spec.module]) ? content[spec.module] : [];
    const hasExisting = entries.some((e) => e.kind === kind && isEntryMeaningful(e));
    if (hasExisting) {
      extraItems.push(makeKindItem(kind, schema));
    }
  }
  for (const mod of ['cards', 'hazards', 'organization']) {
    const entries = Array.isArray(content?.[mod]) ? content[mod] : [];
    const hasUntyped = entries.some((e) => !e.kind && isEntryMeaningful(e));
    if (hasUntyped) {
      extraItems.push({
        id: `legacy:${mod}`,
        module: mod,
        kind: null,
        legacyOnly: true,
        label: `未归类历史条目（${MODULE_META[mod]?.label || mod}）`,
      });
    }
  }
  if (extraItems.length) {
    groups.push({ label: '其他/历史已录入分项', items: extraItems });
  }

  return groups;
}

export const OUTLINE_GROUPS = buildOutlineGroups('化工/易燃易爆', {}, null);

export function getFieldsForRecord(schema, module, kind) {
  if (kind && schema?.kinds?.[kind]?.fields) {
    return schema.kinds[kind].fields;
  }
  return schema?.legacyFields?.[module] || [];
}

export function getFieldLabel(schema, field) {
  return schema?.fieldLabels?.[field] || field;
}

export function countOutlineSection(item, content, schema) {
  const entries = Array.isArray(content?.[item.module]) ? content[item.module] : [];
  if (item.legacyOnly) {
    const matching = entries.filter((e) => !e.kind && isEntryMeaningful(e));
    return `${matching.length}项`;
  }
  if (item.kind) {
    const matching = entries.filter((e) => e.kind === item.kind && isEntryMeaningful(e));
    if (isKindRepeatable(item.kind, schema)) {
      return `${matching.length}项`;
    }
    const specFields = schema?.kinds?.[item.kind]?.fields || [];
    const filled = matching.reduce((acc, entry) => {
      const f = entry.fields || {};
      return acc + specFields.filter((k) => String(f[k] || '').trim()).length;
    }, 0);
    return `${filled}/${specFields.length}`;
  }
  return `${entries.filter(isEntryMeaningful).length}项`;
}

export function sanitizeSiteProfilePayload(site, overrides = {}) {
  const base = site || {};
  const merged = { ...base, ...overrides };
  return {
    name: String(merged.name ?? '').trim(),
    short_name: String(merged.short_name ?? '').trim(),
    address: String(merged.address ?? '').trim(),
    district: String(merged.district ?? '').trim(),
    site_type: String(merged.site_type ?? '').trim(),
    owner_unit_id: merged.owner_unit_id || undefined,
    active: merged.active !== undefined ? Boolean(merged.active) : true,
    revision: base.revision !== undefined ? base.revision : undefined,
  };
}

/**
 * Pure serializer for module records — guarantees non-maps modules NEVER lose entry.sources,
 * maps module cleanly resolves mutual exclusion between 360 panos and flat maps,
 * and empty shell records (0 fields, 0 body, 0 sources) are automatically stripped.
 */
export function serializeModuleEntries(module, records) {
  const output = [];
  for (const rec of records || []) {
    if (rec.removed) continue;

    const title = String(rec.title ?? '').trim();
    const body = String(rec.body ?? '').trim();
    const fields = {};
    let hasFieldValue = false;
    for (const [k, rawVal] of Object.entries(rec.fields || {})) {
      const val = String(rawVal ?? '').trim();
      if (val) {
        fields[k] = val;
        hasFieldValue = true;
      }
    }

    let sources = [];
    if (module === 'maps') {
      const selectedPanos = (rec.selectedPanos || [])
        .filter((p) => p.attachmentId)
        .slice(0, 30)
        .map((p) => ({
          attachmentId: String(p.attachmentId),
          page: 1,
          paragraph: String(p.paragraph ?? '').trim(),
        }));

      if (selectedPanos.length > 0) {
        sources = selectedPanos;
      } else if (rec.flatMapAttachmentId) {
        const prevFlat = (rec.originalSources || []).find(
          (s) => s.attachmentId === rec.flatMapAttachmentId,
        );
        sources = [{
          attachmentId: String(rec.flatMapAttachmentId),
          page: Math.max(1, Number.parseInt(rec.flatMapPage, 10) || 1),
          paragraph: String(prevFlat?.paragraph ?? ''),
        }];
      } else {
        sources = (rec.preservedSources || []).slice(0, 30);
      }
    } else {
      sources = Array.isArray(rec.originalSources) ? rec.originalSources.slice(0, 30) : [];
    }

    const linkedHazmats = normalizeLinkedHazmatList(rec.linkedHazmats);

    // 彻底拦截空壳条目：既无任何有效字段、又无正文、又无附件来源、又无关联危化品时不序列化入库
    if (!hasFieldValue && !body && sources.length === 0 && linkedHazmats.length === 0) {
      continue;
    }

    const entry = {
      title: title || rec.defaultTitle || linkedHazmats[0]?.name || '未命名条目',
      body,
      fields,
      sources,
    };
    if (rec.kind) entry.kind = rec.kind;
    if (linkedHazmats.length > 0) entry.linkedHazmats = linkedHazmats;
    output.push(entry);
  }
  return output;
}

/**
 * 构造 PUT /api/admin/key-sites/:id/draft 请求体：
 * 仅保留后端允许的 5 个标准资料模块键，用当前编辑模块的最新序列化条目覆盖对应模块，
 * 同时完整保留其余 4 个模块已有草稿内容，防止报「资料模块无效」或误清空其他模块。
 */
export function buildDraftSavePayload({ currentContent, activeModule, records, revision }) {
  const source = currentContent && typeof currentContent === 'object' && !Array.isArray(currentContent)
    ? currentContent
    : {};
  const nextContent = {};
  for (const mod of CONTENT_MODULES) {
    nextContent[mod] = Array.isArray(source[mod]) ? source[mod] : [];
  }
  if (CONTENT_MODULES.includes(activeModule)) {
    nextContent[activeModule] = serializeModuleEntries(activeModule, records);
  }
  return {
    revision,
    content: nextContent,
  };
}

/**
 * 构造 POST /api/admin/key-sites/:id/publish 请求体，
 * 对齐后端 publish() 必填的 revision、profileRevision 与 confirmPlatformSharing 字段。
 */
export function buildPublishPayload({ revision, profileRevision, confirmPlatformSharing = true }) {
  return {
    revision,
    profileRevision,
    confirmPlatformSharing: Boolean(confirmPlatformSharing),
  };
}

/**
 * 提取 maps 条目中全部已关联的附件 ID 集合。
 */
export function extractLinkedMapAttachmentIds(mapsEntries) {
  const ids = new Set();
  for (const entry of mapsEntries || []) {
    if (!entry || typeof entry !== 'object') continue;
    for (const src of entry.sources || []) {
      const id = String(src?.attachmentId ?? '').trim();
      if (id) ids.add(id);
    }
  }
  return ids;
}

/**
 * 查找当前单位中已就绪（status === 'ready'）且含 metadata.panorama、
 * 但尚未被 maps 任何条目引用的 360° 全景附件。
 */
export function findUnlinkedReadyPanoramas(attachments, mapsEntries) {
  const linkedIds = extractLinkedMapAttachmentIds(mapsEntries);
  return (attachments || []).filter(
    (file) => file
      && file.module === 'maps'
      && file.status === 'ready'
      && Boolean(file.metadata?.panorama)
      && !linkedIds.has(String(file.id || '')),
  );
}

/**
 * 由全景文件名推导默认条目标题与机位名（去扩展名，空则回退「360° 全景」）。
 */
export function derivePanoramaEntryTitle(filename) {
  const raw = String(filename ?? '').trim();
  if (!raw) return '360° 全景';
  const base = raw.replace(/\.[^.\s/\\]+$/, '').trim();
  return base || raw;
}

/**
 * 根据全景附件构造一条已关联该全景的编辑器 maps 记录模型。
 */
export function createPanoramaRecordFromAttachment(attachment) {
  const title = derivePanoramaEntryTitle(attachment?.filename);
  return {
    kind: null,
    title,
    defaultTitle: '360° 全景',
    body: '',
    fields: {},
    originalSources: [],
    selectedPanos: [{ attachmentId: String(attachment?.id || ''), paragraph: title }],
    flatMapAttachmentId: '',
    flatMapPage: 1,
    preservedSources: [],
    removed: false,
    isBlankTemplate: false,
  };
}
