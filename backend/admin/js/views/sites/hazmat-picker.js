import { el } from '../../core/dom.js';
import { apiRequest } from '../../core/api.js';
import { normalizeLinkedHazmatList } from './model.js';

const PAGE_SIZE = 200;
const MAX_PAGES = 5;
const CACHE_TTL_MS = 5 * 60 * 1000;

let catalogCache = null;
let catalogFetchedAt = 0;
let catalogInflight = null;

export function resetHazmatCatalogCache() {
  catalogCache = null;
  catalogFetchedAt = 0;
  catalogInflight = null;
}

export async function fetchAdminHazmatCatalog({ force = false, request = apiRequest } = {}) {
  const now = Date.now();
  if (!force && Array.isArray(catalogCache) && now - catalogFetchedAt < CACHE_TTL_MS) {
    return catalogCache;
  }
  if (!force && catalogInflight) {
    return catalogInflight;
  }

  catalogInflight = (async () => {
    const all = [];
    const seen = new Set();
    for (let page = 0; page < MAX_PAGES; page++) {
      const offset = page * PAGE_SIZE;
      const { data } = await request(`/hazmats?limit=${PAGE_SIZE}&offset=${offset}`);
      const items = Array.isArray(data?.items) ? data.items : [];
      for (const item of items) {
        if (!item || !item.id || seen.has(item.id)) continue;
        seen.add(item.id);
        all.push(item);
      }
      const total = Number(data?.total ?? 0);
      if (items.length < PAGE_SIZE || (total > 0 && all.length >= total)) {
        break;
      }
    }
    catalogCache = all;
    catalogFetchedAt = Date.now();
    return all;
  })();

  try {
    return await catalogInflight;
  } finally {
    catalogInflight = null;
  }
}

function scoreHazmat(item, rawQ, noUnQ) {
  const nameCn = String(item?.name_cn ?? item?.name ?? '').trim().toLowerCase();
  const nameEn = String(item?.name_en ?? '').trim().toLowerCase();
  const un = String(item?.un_number ?? item?.unNumber ?? '').trim().toLowerCase();
  const cas = String(item?.cas_number ?? '').trim().toLowerCase();
  const aliases = Array.isArray(item?.aliases)
    ? item.aliases.map((a) => String(a || '').trim().toLowerCase()).filter(Boolean)
    : [];

  if (noUnQ && un && un === noUnQ) return 100;
  if (nameCn === rawQ || aliases.includes(rawQ)) return 95;
  if ((cas && cas === rawQ) || (nameEn && nameEn === rawQ)) return 90;
  if (noUnQ && un && un.startsWith(noUnQ)) return 80;
  if (nameCn.startsWith(rawQ) || aliases.some((a) => a.startsWith(rawQ))) return 70;
  if (noUnQ && un && un.includes(noUnQ)) return 60;
  if (
    nameCn.includes(rawQ)
    || aliases.some((a) => a.includes(rawQ))
    || (nameEn && nameEn.includes(rawQ))
    || (cas && cas.includes(rawQ))
  ) {
    return 50;
  }
  const cat = String(item?.danger_category ?? '').toLowerCase();
  if (cat && cat.includes(rawQ)) return 30;
  return 0;
}

export function filterHazmatCatalog(catalog, query, selectedIds = new Set(), limit = 12) {
  const list = Array.isArray(catalog) ? catalog : [];
  const selected = selectedIds instanceof Set ? selectedIds : new Set(selectedIds || []);
  const rawQ = String(query ?? '').trim().toLowerCase();
  const noUnQ = rawQ.replace(/^un[\s-]*/i, '').trim();

  if (!rawQ) {
    return list.filter((it) => it && it.id && !selected.has(String(it.id))).slice(0, limit);
  }

  const scored = [];
  for (let i = 0; i < list.length; i++) {
    const item = list[i];
    if (!item || !item.id || selected.has(String(item.id))) continue;
    const score = scoreHazmat(item, rawQ, noUnQ);
    if (score > 0) scored.push({ item, score, index: i });
  }
  scored.sort((a, b) => (b.score - a.score) || (a.index - b.index));
  return scored.slice(0, limit).map((x) => x.item);
}

export function createHazmatPicker({
  record,
  onSelect,
  onRemove,
  loadCatalog = fetchAdminHazmatCatalog,
}) {
  let catalog = null;
  let loadError = '';
  let loading = false;
  let dropdownOpen = false;

  const chipsEl = el('div', { className: 'hazmat-chip-list' });
  const dropdownEl = el('div', { className: 'hazmat-picker-dropdown', hidden: true });

  const searchInput = el('input', {
    type: 'search',
    className: 'field-control hazmat-picker-input',
    placeholder: '搜索危化品名称、别名或 UN 编号（如 1005、液氨）',
    autocomplete: 'off',
  });

  function renderChips() {
    const linked = normalizeLinkedHazmatList(record.linkedHazmats);
    if (!linked.length) {
      chipsEl.replaceChildren(
        el('span', { className: 'form-hint' }, '尚未关联标准危化品；关联后 App 端点击品名可直跳「危化速查」处置卡'),
      );
      return;
    }

    chipsEl.replaceChildren(
      ...linked.map((item) => el(
        'span',
        { className: 'hazmat-chip' },
        item.unNumber ? el('span', { className: 'hazmat-chip-un' }, `UN ${item.unNumber}`) : null,
        el('span', { className: 'hazmat-chip-name' }, item.name),
        item.hazardClass ? el('span', { className: 'hazmat-chip-class' }, item.hazardClass) : null,
        el('button', {
          type: 'button',
          className: 'hazmat-chip-remove',
          'aria-label': `移除关联危化品 ${item.name}`,
          title: '移除关联',
          onClick: () => {
            onRemove(item.id);
            renderChips();
            if (dropdownOpen) renderDropdown();
          },
        }, '×'),
      )),
    );
  }

  function renderDropdown() {
    if (!dropdownOpen) {
      dropdownEl.hidden = true;
      return;
    }
    dropdownEl.hidden = false;

    if (loading) {
      dropdownEl.replaceChildren(
        el('div', { className: 'hazmat-picker-status' }, '正在加载 180+ 种危化品信息库...'),
      );
      return;
    }
    if (loadError) {
      dropdownEl.replaceChildren(
        el('div', { className: 'hazmat-picker-status hazmat-picker-error' }, loadError),
      );
      return;
    }

    const selectedIds = new Set(normalizeLinkedHazmatList(record.linkedHazmats).map((x) => x.id));
    const matches = filterHazmatCatalog(catalog || [], searchInput.value, selectedIds, 12);
    if (!matches.length) {
      dropdownEl.replaceChildren(
        el('div', { className: 'hazmat-picker-status' }, searchInput.value.trim() ? '未找到匹配的危化品' : '所有危化品均已关联'),
      );
      return;
    }

    dropdownEl.replaceChildren(
      ...matches.map((item) => {
        const aliases = Array.isArray(item.aliases) && item.aliases.length
          ? `别名：${item.aliases.slice(0, 3).join('、')}`
          : '';
        const metaParts = [
          item.un_number ? `UN ${item.un_number}` : '',
          item.danger_category || '',
          aliases,
        ].filter(Boolean);

        return el(
          'button',
          {
            type: 'button',
            className: 'hazmat-picker-option',
            onMouseDown: (e) => {
              // 防止 blur 先于 click 关闭下拉菜单
              e.preventDefault();
            },
            onClick: () => {
              onSelect(item);
              searchInput.value = '';
              renderChips();
              renderDropdown();
            },
          },
          el(
            'div',
            { className: 'hazmat-picker-option-main' },
            el('strong', null, item.name_cn || ''),
            item.water_reactivity === 'forbidden'
              ? el('span', { className: 'pill pill-danger' }, '严禁用水')
              : item.water_reactivity === 'reactive'
                ? el('span', { className: 'pill pill-caution' }, '遇水反应')
                : null,
          ),
          metaParts.length
            ? el('div', { className: 'hazmat-picker-option-meta' }, metaParts.join(' · '))
            : null,
        );
      }),
    );
  }

  async function ensureCatalogLoaded() {
    if (Array.isArray(catalog) || loading) return;
    loading = true;
    loadError = '';
    renderDropdown();
    try {
      catalog = await loadCatalog();
    } catch (err) {
      loadError = err?.message || '加载危化品库失败，请稍后重试';
    } finally {
      loading = false;
      renderDropdown();
    }
  }

  const pickerRoot = el(
    'div',
    { className: 'form-field form-span-full hazmat-picker' },
    el('label', { className: 'form-label' }, '关联危化品信息库（可选，支持多选）'),
    chipsEl,
    el('div', { className: 'hazmat-picker-search-wrap' }, searchInput, dropdownEl),
  );

  let outsideListenerAttached = false;
  function handleOutsidePointerDown(event) {
    if (!pickerRoot.isConnected) {
      document.removeEventListener('pointerdown', handleOutsidePointerDown, true);
      outsideListenerAttached = false;
      return;
    }
    if (!pickerRoot.contains(event.target)) {
      dropdownOpen = false;
      renderDropdown();
      document.removeEventListener('pointerdown', handleOutsidePointerDown, true);
      outsideListenerAttached = false;
    }
  }

  function openDropdown() {
    dropdownOpen = true;
    renderDropdown();
    if (!outsideListenerAttached && typeof document !== 'undefined') {
      document.addEventListener('pointerdown', handleOutsidePointerDown, true);
      outsideListenerAttached = true;
    }
  }

  function closeDropdown() {
    dropdownOpen = false;
    renderDropdown();
    if (outsideListenerAttached && typeof document !== 'undefined') {
      document.removeEventListener('pointerdown', handleOutsidePointerDown, true);
      outsideListenerAttached = false;
    }
  }

  searchInput.addEventListener('focus', () => {
    openDropdown();
    ensureCatalogLoaded();
  });

  searchInput.addEventListener('input', () => {
    openDropdown();
    if (!Array.isArray(catalog) && !loading) {
      ensureCatalogLoaded();
    } else {
      renderDropdown();
    }
  });

  searchInput.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') {
      closeDropdown();
    }
  });

  renderChips();

  return pickerRoot;
}
