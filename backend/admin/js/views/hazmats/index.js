import { $, createAsyncButton, debounce, el, encodePath } from '../../core/dom.js';
import { apiDownload, apiRequest } from '../../core/api.js';
import { confirmDialog, closeAllModals } from '../../ui/modal.js';
import { closeDrawer } from '../../ui/drawer.js';
import { toast } from '../../ui/toast.js';
import { openHazmatDrawer, signColorClass, waterReactivityMeta } from './drawer.js';
import { openHazmatFormModal } from './form-modal.js';
import { openHazmatImportModal } from './import-modal.js';
import { computeRiskPopoverPosition, shouldOpenDrawerFromRowClick } from './table-helpers.js';

export { computeRiskPopoverPosition, shouldOpenDrawerFromRowClick };

const DEFAULT_PAGE_SIZE = 20;
const PAGE_SIZE_OPTIONS = [20, 50, 100];

export function createHazmatsView({ getMember } = {}) {
  const canWrite = () => getMember?.()?.admin_role === 'platform_admin';
  let mounted = false;
  let currentQuery = '';
  let currentCategory = '';
  let currentWater = '';
  let currentPage = 0;
  let pageSize = DEFAULT_PAGE_SIZE;
  let totalCount = 0;
  let loadSeq = 0;
  let loadAbort = null;
  let activePopover = null;
  let scrollCleanupBound = false;

  let searchInput = null;
  let waterSelect = null;
  let categorySelect = null;
  let resetFilterBtn = null;
  let toolbarActionsEl = null;
  let tableContainer = null;
  let paginationContainer = null;

  function hideRiskPopover() {
    if (activePopover) {
      activePopover.remove();
      activePopover = null;
    }
  }

  function showRiskPopover(anchorEl, text) {
    const clean = String(text || '').trim();
    if (!clean || !anchorEl || typeof document === 'undefined') return;
    hideRiskPopover();
    const overlayRoot = $('overlay-root') || document.body;
    const popover = el('div', { className: 'hazmat-risk-popover', role: 'tooltip' }, clean);
    popover.style.visibility = 'hidden';
    overlayRoot.appendChild(popover);

    const anchorRect = anchorEl.getBoundingClientRect();
    const popoverRect = popover.getBoundingClientRect();
    const pos = computeRiskPopoverPosition(
      anchorRect,
      { width: popoverRect.width, height: popoverRect.height },
      { width: window.innerWidth, height: window.innerHeight },
    );
    popover.style.left = `${pos.left}px`;
    popover.style.top = `${pos.top}px`;
    popover.style.visibility = 'visible';
    activePopover = popover;
  }

  const debouncedSearch = debounce(() => {
    currentPage = 0;
    loadList();
  }, 260);

  function mount() {
    const root = $('hazmat-manager');
    if (!root || mounted) return;
    mounted = true;
    if (!scrollCleanupBound && typeof window !== 'undefined') {
      window.addEventListener('scroll', hideRiskPopover, true);
      window.addEventListener('resize', hideRiskPopover);
      scrollCleanupBound = true;
    }

    searchInput = el('input', {
      type: 'search',
      className: 'field-control',
      placeholder: '搜索中文名、英文名、俗名、UN（如 1075）或 CAS 号…',
      value: currentQuery,
      onInput: () => {
        currentQuery = searchInput.value.trim();
        updateResetButtonState();
        debouncedSearch();
      },
    });

    waterSelect = el(
      'select',
      {
        className: 'select-control',
        'aria-label': '按水反应性筛选',
        onChange: () => {
          currentWater = waterSelect.value;
          currentPage = 0;
          updateResetButtonState();
          loadList();
        },
      },
      el('option', { value: '' }, '全部水反应性'),
      el('option', { value: 'forbidden' }, '严禁用水'),
      el('option', { value: 'reactive' }, '遇水剧烈反应'),
      el('option', { value: 'normal' }, '常规水反应性'),
    );
    waterSelect.value = currentWater;

    categorySelect = el(
      'select',
      {
        className: 'select-control',
        'aria-label': '按危险性类别筛选',
        onChange: () => {
          currentCategory = categorySelect.value;
          currentPage = 0;
          updateResetButtonState();
          loadList();
        },
      },
      el('option', { value: '' }, '全部危险类别'),
      el('option', { value: '2' }, '第2类 气体（含气雾剂）'),
      el('option', { value: '2.1' }, '第2.1类 易燃气体'),
      el('option', { value: '2.2' }, '第2.2类 不燃/氧化气体'),
      el('option', { value: '2.3' }, '第2.3类 毒性气体'),
      el('option', { value: '3' }, '第3类 易燃液体'),
      el('option', { value: '4.1' }, '第4.1项 易燃固体'),
      el('option', { value: '4.2' }, '第4.2项 自燃物质'),
      el('option', { value: '4.3' }, '第4.3项 遇水放易燃气体'),
      el('option', { value: '5' }, '第5类 氧化性/过氧化物'),
      el('option', { value: '6' }, '第6类 毒性物质'),
      el('option', { value: '8' }, '第8类 腐蚀品'),
      el('option', { value: '9' }, '第9类 杂项危险物质'),
    );
    categorySelect.value = currentCategory;

    resetFilterBtn = el('button', {
      type: 'button',
      className: 'btn btn-subtle btn-sm',
      hidden: true,
      onClick: () => {
        currentQuery = '';
        currentWater = '';
        currentCategory = '';
        currentPage = 0;
        if (searchInput) searchInput.value = '';
        if (waterSelect) waterSelect.value = '';
        if (categorySelect) categorySelect.value = '';
        updateResetButtonState();
        loadList();
      },
    }, '清空筛选');

    const addBtn = el('button', {
      type: 'button',
      className: 'btn btn-primary btn-sm',
      onClick: () => openHazmatFormModal(null, {
        onSaved: () => {
          currentPage = 0;
          return loadList();
        },
      }),
    }, '+ 新增危化品');

    const importBtn = el('button', {
      type: 'button',
      className: 'btn btn-secondary btn-sm',
      onClick: () => openHazmatImportModal({ onImported: () => loadList() }),
    }, '批量导入');

    const templateBtn = createAsyncButton('下载模板', 'btn btn-subtle btn-sm', async () => {
      try {
        await apiDownload('/hazmats/template?format=xlsx', 'hazmat_template.xlsx');
      } catch (err) {
        toast.error(err?.message || '模板下载失败');
      }
    });

    toolbarActionsEl = el('div', { className: 'toolbar-actions', hidden: !canWrite() }, templateBtn, importBtn, addBtn);

    const toolbar = el(
      'div',
      { className: 'toolbar-card' },
      el('div', { className: 'filter-group' }, searchInput, waterSelect, categorySelect, resetFilterBtn),
      toolbarActionsEl,
    );

    tableContainer = el('div', { className: 'data-table-container' });
    paginationContainer = el('div', { className: 'pagination-bar' });

    root.replaceChildren(toolbar, tableContainer, paginationContainer);
    updateResetButtonState();
  }

  function updateResetButtonState() {
    if (!resetFilterBtn) return;
    resetFilterBtn.hidden = !(currentQuery || currentWater || currentCategory);
  }

  async function handleDelete(item) {
    const confirmed = await confirmDialog({
      title: '确认删除危化品',
      message: `确认将「${item.name_cn}」从速查库中移除吗？移除后 App 端增量同步将同步下线该记录。`,
      confirmText: '确认删除',
      danger: true,
    });
    if (!confirmed) return false;
    try {
      await apiRequest(`/hazmats/${encodePath(item.id)}`, { method: 'DELETE' });
      toast.success(`已删除「${item.name_cn}」`);
      await loadList();
      return true;
    } catch (err) {
      toast.error(err?.message || '删除失败');
      return false;
    }
  }

  function renderTable(items) {
    if (!tableContainer) return;
    hideRiskPopover();
    if (!items.length) {
      tableContainer.replaceChildren(
        el(
          'div',
          { className: 'empty-state' },
          el('strong', null, '未检索到匹配的危化品记录'),
          el('span', null, '可清空筛选条件、手工录入或通过 Excel/CSV 批量导入'),
        ),
      );
      return;
    }

    const thead = el(
      'thead',
      null,
      el(
        'tr',
        null,
        el('th', { className: 'col-name' }, '危化品名称 / 别名'),
        el('th', { className: 'col-un-cas' }, 'UN / CAS'),
        el('th', { className: 'col-category' }, '危险类别'),
        el('th', { className: 'col-water' }, '水反应性'),
        el('th', { className: 'col-risk' }, '核心风险'),
        el('th', { className: 'col-actions' }, '操作'),
      ),
    );

    const writable = canWrite();
    const openDrawerFor = (item) => openHazmatDrawer(item, writable
      ? {
        onEdit: (target) => openHazmatFormModal(target, { onSaved: () => loadList() }),
        onDelete: handleDelete,
      }
      : {});

    const tbody = el(
      'tbody',
      null,
      ...items.map((item) => {
        const water = waterReactivityMeta(item.water_reactivity);
        const aliases = Array.isArray(item.aliases) ? item.aliases : [];
        const aliasNodes = [];
        if (item.matched_alias) {
          aliasNodes.push(el('span', { className: 'alias-hit-tag' }, `命中别名：${item.matched_alias}`));
        }
        const remainingAliases = aliases.filter((a) => a !== item.matched_alias);
        remainingAliases.slice(0, 3).forEach((a) => {
          aliasNodes.push(el('span', { className: 'alias-tag' }, a));
        });
        if (remainingAliases.length > 3) {
          aliasNodes.push(el('span', { className: 'alias-tag' }, `+${remainingAliases.length - 3}`));
        }

        const viewBtn = el('button', {
          type: 'button',
          className: 'btn btn-secondary btn-xs',
          onClick: () => openDrawerFor(item),
        }, '处置卡');

        const editBtn = writable
          ? el('button', {
            type: 'button',
            className: 'btn btn-subtle btn-xs',
            onClick: () => openHazmatFormModal(item, { onSaved: () => loadList() }),
          }, '编辑')
          : null;

        const delBtn = writable
          ? createAsyncButton('删除', 'btn btn-danger-outline btn-xs', () => handleDelete(item))
          : null;

        const riskSummaryText = String(item.danger_summary || '').trim();
        const riskNode = riskSummaryText
          ? el('div', {
              className: 'hazmat-risk-summary',
              tabIndex: 0,
              onMouseEnter: (ev) => showRiskPopover(ev.currentTarget, riskSummaryText),
              onMouseLeave: hideRiskPopover,
              onFocus: (ev) => showRiskPopover(ev.currentTarget, riskSummaryText),
              onBlur: hideRiskPopover,
            }, riskSummaryText)
          : el('span', { className: 'muted' }, '未录入');

        return el(
          'tr',
          {
            className: 'hazmat-row',
            onClick: (ev) => {
              if (!shouldOpenDrawerFromRowClick(ev)) return;
              hideRiskPopover();
              openDrawerFor(item);
            },
          },
          el(
            'td',
            { className: 'col-name' },
            el(
              'div',
              { className: 'hazmat-name-cell' },
              el('span', { className: 'hazmat-name-main' }, item.name_cn || '—'),
              item.name_en ? el('span', { className: 'hazmat-name-sub', title: item.name_en }, item.name_en) : null,
              aliasNodes.length ? el('div', { className: 'alias-badges' }, ...aliasNodes) : null,
            ),
          ),
          el(
            'td',
            { className: 'mono col-un-cas' },
            el('div', null, item.un_number ? `UN ${item.un_number}` : '—'),
            item.cas_number ? el('div', { className: 'muted', style: { fontSize: '12px' } }, item.cas_number) : null,
          ),
          el(
            'td',
            { className: 'col-category' },
            item.danger_category
              ? el('span', { className: `pill hazmat-category-pill ${signColorClass(item.danger_sign_color)}` }, item.danger_category)
              : el('span', { className: 'muted' }, '未标注'),
          ),
          el('td', { className: 'col-water' }, el('span', { className: `pill ${water.pillClass}` }, water.label)),
          el('td', { className: 'col-risk' }, riskNode),
          el('td', { className: 'col-actions' }, el('div', { className: 'table-actions' }, viewBtn, editBtn, delBtn)),
        );
      }),
    );

    const mobileCards = el(
      'div',
      { className: 'mobile-card-list hazmat-card-list', 'aria-label': '危化品移动卡片列表' },
      ...items.map((item) => {
        const water = waterReactivityMeta(item.water_reactivity);
        const aliases = Array.isArray(item.aliases) ? item.aliases : [];
        const aliasNodes = [];
        if (item.matched_alias) {
          aliasNodes.push(el('span', { className: 'alias-hit-tag' }, `命中：${item.matched_alias}`));
        }
        const remainingAliases = aliases.filter((a) => a !== item.matched_alias);
        remainingAliases.slice(0, 3).forEach((a) => {
          aliasNodes.push(el('span', { className: 'alias-tag' }, a));
        });
        if (remainingAliases.length > 3) {
          aliasNodes.push(el('span', { className: 'alias-tag' }, `+${remainingAliases.length - 3}`));
        }

        const codeParts = [];
        if (item.un_number) codeParts.push(`UN ${item.un_number}`);
        if (item.cas_number) codeParts.push(`CAS ${item.cas_number}`);

        const cardViewBtn = el('button', {
          type: 'button',
          className: 'btn btn-secondary btn-xs',
          onClick: () => openDrawerFor(item),
        }, '处置卡');
        const cardEditBtn = writable
          ? el('button', {
            type: 'button',
            className: 'btn btn-subtle btn-xs',
            onClick: () => openHazmatFormModal(item, { onSaved: () => loadList() }),
          }, '编辑')
          : null;
        const cardDelBtn = writable
          ? createAsyncButton('删除', 'btn btn-danger-outline btn-xs', () => handleDelete(item))
          : null;

        return el(
          'article',
          {
            className: 'mobile-data-card hazmat-mobile-card',
            onClick: (ev) => {
              if (!shouldOpenDrawerFromRowClick(ev)) return;
              openDrawerFor(item);
            },
          },
          el(
            'div',
            { className: 'mobile-card-head' },
            el(
              'div',
              { className: 'mobile-card-title-wrap' },
              el('strong', { className: 'mobile-card-title' }, item.name_cn || '—'),
              item.name_en ? el('span', { className: 'mobile-card-subtitle' }, item.name_en) : null,
            ),
            el('span', { className: `pill ${water.pillClass}` }, water.label),
          ),
          el(
            'div',
            { className: 'mobile-card-badges' },
            item.danger_category
              ? el('span', { className: `pill hazmat-category-pill ${signColorClass(item.danger_sign_color)}` }, item.danger_category)
              : el('span', { className: 'pill pill-neutral' }, '未标注类别'),
            codeParts.length ? el('span', { className: 'mobile-card-code mono' }, codeParts.join(' · ')) : null,
          ),
          aliasNodes.length ? el('div', { className: 'alias-badges' }, ...aliasNodes) : null,
          item.danger_summary
            ? el('p', { className: 'hazmat-risk-summary mobile-card-summary' }, String(item.danger_summary).trim())
            : el('p', { className: 'mobile-card-summary muted' }, '暂未录入核心风险概述'),
          el('div', { className: 'mobile-card-actions' }, cardViewBtn, cardEditBtn, cardDelBtn),
        );
      }),
    );

    tableContainer.replaceChildren(
      el('table', { className: 'data-table hazmat-table' }, thead, tbody),
      mobileCards,
    );
  }

  function renderPagination() {
    if (!paginationContainer) return;
    const totalPages = Math.max(1, Math.ceil(totalCount / pageSize));
    const pageSizeSelect = el(
      'select',
      {
        className: 'select-control hazmat-page-size-select',
        'aria-label': '每页显示条数',
        onChange: () => {
          pageSize = Number(pageSizeSelect.value) || DEFAULT_PAGE_SIZE;
          currentPage = 0;
          loadList();
        },
      },
      ...PAGE_SIZE_OPTIONS.map((size) => el('option', { value: String(size) }, `每页 ${size} 条`)),
    );
    pageSizeSelect.value = String(pageSize);

    const prevBtn = el('button', {
      type: 'button',
      className: 'btn btn-secondary btn-sm',
      disabled: currentPage <= 0,
      onClick: () => {
        if (currentPage > 0) {
          currentPage -= 1;
          loadList();
        }
      },
    }, '上一页');

    const nextBtn = el('button', {
      type: 'button',
      className: 'btn btn-secondary btn-sm',
      disabled: currentPage + 1 >= totalPages,
      onClick: () => {
        if (currentPage + 1 < totalPages) {
          currentPage += 1;
          loadList();
        }
      },
    }, '下一页');

    paginationContainer.replaceChildren(
      el('span', { className: 'pagination-info' }, `共 ${totalCount} 条危化品 · 第 ${currentPage + 1} / ${totalPages} 页`),
      el('div', { className: 'pagination-controls' }, pageSizeSelect, prevBtn, nextBtn),
    );
  }

  async function loadList() {
    if (!tableContainer) return;
    hideRiskPopover();
    const seq = ++loadSeq;
    loadAbort?.abort();
    loadAbort = new AbortController();

    tableContainer.replaceChildren(
      el('div', { className: 'skeleton-list', style: { padding: '16px' } }, el('div', { className: 'skeleton-bar' }), el('div', { className: 'skeleton-bar' }), el('div', { className: 'skeleton-bar' })),
    );

    const params = new URLSearchParams();
    params.set('limit', String(pageSize));
    params.set('offset', String(currentPage * pageSize));
    if (currentQuery) params.set('q', currentQuery);
    if (currentCategory) params.set('category', currentCategory);
    if (currentWater) params.set('water', currentWater);

    try {
      const { data } = await apiRequest(`/hazmats?${params.toString()}`, { signal: loadAbort.signal });
      if (seq !== loadSeq) return;
      totalCount = Number(data.total || 0);
      const maxPage = Math.max(0, Math.ceil(totalCount / pageSize) - 1);
      if (currentPage > maxPage) {
        currentPage = maxPage;
        await loadList();
        return;
      }
      renderTable(data.items || []);
      renderPagination();
    } catch (err) {
      if (err?.name === 'AbortError' || seq !== loadSeq) return;
      tableContainer.replaceChildren(
        el(
          'div',
          { style: { padding: '16px' } },
          el('div', { className: 'inline-alert inline-alert-danger' }, err?.message || '危化品列表加载失败'),
        ),
      );
      paginationContainer?.replaceChildren();
    }
  }

  async function activate() {
    mount();
    if (toolbarActionsEl) toolbarActionsEl.hidden = !canWrite();
    if (searchInput) searchInput.value = currentQuery;
    if (waterSelect) waterSelect.value = currentWater;
    if (categorySelect) categorySelect.value = currentCategory;
    updateResetButtonState();
    await loadList();
  }

  function reset() {
    debouncedSearch.cancel();
    loadAbort?.abort();
    loadSeq += 1;
    hideRiskPopover();
    if (scrollCleanupBound && typeof window !== 'undefined') {
      window.removeEventListener('scroll', hideRiskPopover, true);
      window.removeEventListener('resize', hideRiskPopover);
      scrollCleanupBound = false;
    }
    closeDrawer();
    closeAllModals();
    mounted = false;
    currentQuery = '';
    currentCategory = '';
    currentWater = '';
    currentPage = 0;
    pageSize = DEFAULT_PAGE_SIZE;
    totalCount = 0;
    searchInput = null;
    waterSelect = null;
    categorySelect = null;
    resetFilterBtn = null;
    tableContainer = null;
    paginationContainer = null;
    $('hazmat-manager')?.replaceChildren();
  }

  return {
    activate,
    reset,
  };
}
