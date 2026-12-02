'use strict';

// 叙事/动词/连接副词前置剥离正则（循环剥离直至稳定）
const NARRATIVE_PREFIX_RE = /^.*?(?:接到?(?:报警|转警|警情|指令|通知)后)/;
const VERB_PREFIX_RE = /^.*?(?:先期出动|立即出动|随后出动|已出动|共?出动|调派|调集|派出(?!所)|派往|增派|加派|增援|指令|通知|前往)/;
// 仅剥离多字连接副词；单字连接词（共/并/由/另/再/又）绝不裸剥行首（避免误伤「共和路站」「共青消防救援站」「并州路站」），
// 仅在动词短语组合（由 VERB_PREFIX_RE 处理）或紧跟标点/空白时剥离
const CONNECTOR_PREFIX_RE = /^(?:同时|立即|随后|随即|另外|以及|还有)+/;
const SINGLE_CONNECTOR_DELIM_RE = /^(?:共|并|由|另|再|又)(?=[，,、；;：:\s])/;
const LEADING_PUNCT_RE = /^[，,、；;：:\-—\s]+/;
const TRAILING_PUNCT_RE = /[，,、；;：:\s]+$/;

// 拦截明确汇总语境伪站名（含「共」/「个」量词或阿拉伯数字汇总，如「4站」「2站」「共3个站」「三个站」），
// 以及中文数字汇总词（如「三站」「两队」），同时保留「一中队」「二中队」「特勤一站」等真实番号队站不被误杀
const SUMMARY_PSEUDO_EXPLICIT_RE = /^(?:共[0-9一二三四五六七八九十两百千]+|[0-9一二三四五六七八九十两百千]+个|[0-9]+)(?:个)?(?:站|队|支队|大队|中队|车|人)$/;
const SUMMARY_PSEUDO_CN_UNIT_RE = /^(?:[一二三四五六七八九十两百千]+(?:站|支队|大队|车|人)|两队)$/;

// 队站特征后缀（用于 0车0人 条目的合法性判定与区划剥离保护）
const FIRE_STATION_SUFFIX_RE = /(?:消防救援站|消防救援大队|消防救援支队|特勤消防站|特勤站|战保站|消防站|专职消防队|专职队|微型消防站|义务消防队|应急救援队|救援队|消防队|中队|大队|支队|站|产业园|化工园|集聚区|园区)$/;
const CANONICAL_SUFFIX_STRIP_RE = /(?:消防救援站|消防救援大队|消防救援支队|特勤消防站|特勤站|战保站|消防站|专职消防队|专职队|微型消防站|义务消防队|应急救援队|救援队|消防队|中队|大队|支队|站)$/;

// 通用行政区划前缀兜底（无 hint 时兜底 XX省/XX市/XX区/XX县；有 hint 时仅允许剥离公共省/市上级，绝不盲剥他区/他县）
const GENERIC_ADMIN_PREFIX_RE = /^[\u4e00-\u9fa5]{2,4}(?:省|市|区|县)/;
const GENERIC_UPPER_ADMIN_PREFIX_RE = /^[\u4e00-\u9fa5]{2,4}(?:省|市)/;

function normalizeWhitespace(raw) {
  return String(raw == null ? '' : raw)
    .normalize('NFKC')
    .replace(/\s+/g, ' ')
    .trim();
}

/**
 * 判断清洗后的名称是否属于汇总量词/纯数字/空值等伪站名。
 */
function isSummaryPseudoStationName(name) {
  const compact = String(name || '').normalize('NFKC').replace(/\s+/g, '');
  if (!compact) return true;
  if (compact === '0' || compact.toLowerCase() === 'null' || compact.toLowerCase() === 'undefined') {
    return true;
  }
  if (/^\d+$/.test(compact)) return true;
  if (SUMMARY_PSEUDO_EXPLICIT_RE.test(compact)) return true;
  if (SUMMARY_PSEUDO_CN_UNIT_RE.test(compact)) return true;
  return false;
}

/**
 * 展示名清洗：
 * 1. Unicode NFKC 规范化与空白折叠；
 * 2. 循环剥离前置叙事/动词/连接副词短语至稳定；
 * 3. 拦截汇总伪站名（返回 ''）。
 */
function cleanStationName(raw) {
  let s = normalizeWhitespace(raw);
  if (!s) return '';

  for (let i = 0; i < 8; i++) {
    const prev = s;
    s = s.replace(LEADING_PUNCT_RE, '');
    s = s.replace(NARRATIVE_PREFIX_RE, '');
    s = s.replace(VERB_PREFIX_RE, '');
    s = s.replace(CONNECTOR_PREFIX_RE, '');
    s = s.replace(SINGLE_CONNECTOR_DELIM_RE, '');
    s = s.replace(LEADING_PUNCT_RE, '').replace(TRAILING_PUNCT_RE, '').trim();
    if (s === prev) break;
  }

  if (!s || isSummaryPseudoStationName(s)) {
    return '';
  }
  return s.slice(0, 80);
}

/**
 * 判断原始站名是否携带了前置叙事/动词污染。
 */
function isPollutedStationName(raw) {
  const original = normalizeWhitespace(raw);
  if (!original) return false;
  const cleaned = cleanStationName(original);
  return cleaned !== original;
}

/**
 * 判断是否为可入库的合法消防参战力量站名：
 * - 先通过 cleanStationName 清洗与汇总伪站名拦截；
 * - 当车辆和人数均为 null/undefined/0 时，必须以消防/救援/专职/特勤/战保/中队/站/大队/支队/园区等特征词结尾，
 *   防止社会单位、学校、企业名被误写入 incident_forces。
 */
function isValidFireStationName(name, { vehicleCount = null, personnelCount = null } = {}) {
  const cleaned = cleanStationName(name);
  if (!cleaned) return false;

  const vNum = typeof vehicleCount === 'number' && Number.isFinite(vehicleCount) ? vehicleCount : 0;
  const pNum = typeof personnelCount === 'number' && Number.isFinite(personnelCount) ? personnelCount : 0;
  if (vNum > 0 || pNum > 0) {
    return true;
  }

  const compact = cleaned.replace(/\s+/g, '');
  return FIRE_STATION_SUFFIX_RE.test(compact);
}

/**
 * 从 districtHint / brigadeHint 生成按长度降序排列的行政区划前缀候选列表。
 */
function buildAdminPrefixCandidates({ districtHint = '', brigadeHint = '' } = {}) {
  const candidates = new Set();

  const pushHint = (hint, isBrigade = false) => {
    if (!hint) return;
    const list = Array.isArray(hint) ? hint : [hint];
    for (const rawItem of list) {
      const text = String(rawItem || '').normalize('NFKC').replace(/\s+/g, '').trim();
      if (!text) continue;

      if (isBrigade) {
        const strippedBrigade = text.replace(/(?:消防救援大队|消防大队|消防救援支队|消防支队|大队|支队)$/, '');
        if (strippedBrigade.length >= 2) {
          candidates.add(strippedBrigade);
          const shortName = strippedBrigade.replace(/(?:自治县|新区|省|市|区|县)$/, '');
          if (shortName.length >= 2) candidates.add(shortName);
        }
        continue;
      }

      // 支持类似「示例省示例市青川县」或「青川县」
      const segments = text.match(/[\u4e00-\u9fa5]{2,8}?(?:自治县|新区|省|市|区|县)/g);
      if (segments && segments.length > 0) {
        for (const seg of segments) {
          if (seg.length >= 2) candidates.add(seg);
          const shortSeg = seg.replace(/(?:自治县|新区|省|市|区|县)$/, '');
          if (shortSeg.length >= 2) candidates.add(shortSeg);
        }
      } else if (text.length >= 2) {
        candidates.add(text);
        const shortText = text.replace(/(?:自治县|新区|省|市|区|县)$/, '');
        if (shortText.length >= 2) candidates.add(shortText);
      }
    }
  };

  pushHint(districtHint, false);
  pushHint(brigadeHint, true);

  return [...candidates].sort((a, b) => b.length - a.length);
}

/**
 * 校验剥离前缀后的剩余站名是否仍然构成有效独立队站（避免把「青川消防站」剥成「消防站」）。
 */
function isValidRemainderAfterPrefixStrip(remainder) {
  if (!remainder || remainder.length < 3) return false;
  if (!FIRE_STATION_SUFFIX_RE.test(remainder)) return false;
  const stem = remainder.replace(CANONICAL_SUFFIX_STRIP_RE, '');
  return stem.length >= 2;
}

/**
 * 同站归并核心键：
 * 1. 先执行 cleanStationName()；
 * 2. 动态剥离辖区行政区划前缀（districtHint / brigadeHint 优先，通用省市区县兜底）；
 * 3. 统一常见消防站后缀变体（仅用于匹配 key）：
 *    - (?:消防救援站|特勤消防站|消防站)$ -> 站
 *    - 专职消防队$ -> 专职队
 */
function canonicalStationKey(name, { districtHint = '', brigadeHint = '' } = {}) {
  const cleaned = cleanStationName(name);
  if (!cleaned) return '';

  let key = cleaned.replace(/\s+/g, '');

  // 1. 动态剥离辖区行政区划前缀：
  //    - 当存在 districtHint 或 brigadeHint 时，仅剥离匹配当前辖区（或公共省/市上级）的前缀，
  //      严禁再无条件盲剥其他区/县前缀（防止跨区增援时把「青川县高新站」与「邻水县高新站」误合并）；
  //    - 仅当无任何辖区 hint 时，才启用通用省/市/区/县前缀兜底。
  const prefixes = buildAdminPrefixCandidates({ districtHint, brigadeHint });
  if (prefixes.length > 0) {
    for (let pass = 0; pass < 3; pass++) {
      let stripped = false;
      for (const prefix of prefixes) {
        if (prefix && key.startsWith(prefix)) {
          const remainder = key.slice(prefix.length);
          if (isValidRemainderAfterPrefixStrip(remainder)) {
            key = remainder;
            stripped = true;
            break;
          }
        }
      }
      if (!stripped) {
        const upperMatch = key.match(GENERIC_UPPER_ADMIN_PREFIX_RE);
        if (upperMatch) {
          const remainder = key.slice(upperMatch[0].length);
          if (isValidRemainderAfterPrefixStrip(remainder)) {
            key = remainder;
            stripped = true;
          }
        }
      }
      if (!stripped) break;
    }
  } else {
    for (let pass = 0; pass < 2; pass++) {
      const match = key.match(GENERIC_ADMIN_PREFIX_RE);
      if (!match) break;
      const remainder = key.slice(match[0].length);
      if (!isValidRemainderAfterPrefixStrip(remainder)) break;
      key = remainder;
    }
  }

  // 3. 统一常见消防站后缀变体（要求剥除后缀后仍至少有 2 个字，避免把「消防站」变成「站」）
  const stationSuffixMatch = key.match(/(.{2,})(?:消防救援站|特勤消防站|消防站)$/);
  if (stationSuffixMatch) {
    key = `${stationSuffixMatch[1]}站`;
  } else {
    const volunteerMatch = key.match(/(.{2,})专职消防队$/);
    if (volunteerMatch) {
      key = `${volunteerMatch[1]}专职队`;
    }
  }

  return key;
}

module.exports = {
  cleanStationName,
  isPollutedStationName,
  isSummaryPseudoStationName,
  isValidFireStationName,
  canonicalStationKey,
};
