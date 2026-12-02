import { createAsyncButton, el, encodePath, formatDate } from '../../core/dom.js';
import { apiRequest } from '../../core/api.js';
import { clearLocalDraft, loadLocalDraft, saveLocalDraft } from '../../core/draft-store.js';
import { confirmDialog, openModal } from '../../ui/modal.js';
import { toast } from '../../ui/toast.js';
import { createAttachmentsPanel } from './attachments.js';
import { createHazmatPicker } from './hazmat-picker.js';
import { openSiteHistoryModal } from './history.js';
import {
  addLinkedHazmat,
  applyHazmatAutofill,
  buildDraftSavePayload,
  buildOutlineGroups,
  buildPublishPayload,
  buildSiteOverviewMergeSummary,
  composeContactTitle,
  countOutlineSection,
  createPanoramaRecordFromAttachment,
  extractLinkedMapAttachmentIds,
  findUnlinkedReadyPanoramas,
  formatTriStateValue,
  getDeprecatedFieldsForRecord,
  getFieldLabel,
  getFieldsForRecord,
  getTitleMeta,
  getTriStateNotePlaceholder,
  isHazmatLinkableSection,
  isKindRepeatable,
  isTriStateField,
  MODULE_META,
  normalizeLinkedHazmatList,
  parseTriStateValue,
  removeLinkedHazmat,
  sanitizeSiteProfilePayload,
  serializeModuleEntries,
} from './model.js';

export function renderSiteEditorView({
  root,
  current,
  schema,
  limits,
  activeSectionId,
  dirty,
  onSetDirty,
  onSelectSection,
  onBackToList,
  onEditProfile,
  onReloadSite,
}) {
  const site = current.site;
  const draft = current.draft || { revision: 0, content: {} };
  const content = draft.content && typeof draft.content === 'object' ? draft.content : {};

  const outlineGroups = buildOutlineGroups(site.site_type, content, schema);
  let activeOutline = null;
  for (const grp of outlineGroups) {
    const found = grp.items.find((it) => it.id === activeSectionId);
    if (found) {
      activeOutline = found;
      break;
    }
  }
  if (!activeOutline) {
    activeOutline = outlineGroups[0].items[0];
  }

  const activeModule = activeOutline.module;
  const activeKind = activeOutline.kind;
  const isLegacyOnly = Boolean(activeOutline.legacyOnly);
  const moduleEntries = Array.isArray(content[activeModule]) ? content[activeModule] : [];

  let attachmentsPanel = null;
  let keydownHandler = null;

  function buildRecordModels(rawEntries) {
    const attachments = current.attachments || [];
    const readyPanos = attachments.filter((f) => f.module === 'maps' && f.status === 'ready' && f.metadata?.panorama);
    const readyFlatMaps = attachments.filter((f) => f.module === 'maps' && f.status === 'ready' && !f.metadata?.panorama);
    const readyPanoIds = new Set(readyPanos.map((f) => f.id));
    const readyFlatIds = new Set(readyFlatMaps.map((f) => f.id));

    return (rawEntries || []).map((entry) => {
      const origSources = Array.isArray(entry.sources) ? entry.sources : [];
      const selectedPanos = origSources
        .filter((s) => readyPanoIds.has(s.attachmentId))
        .map((s) => ({ attachmentId: s.attachmentId, paragraph: s.paragraph || '' }));
      const flatSource = !selectedPanos.length
        ? origSources.find((s) => readyFlatIds.has(s.attachmentId))
        : null;
      const preservedSources = origSources.filter(
        (s) => !readyPanoIds.has(s.attachmentId) && !readyFlatIds.has(s.attachmentId),
      );

      return {
        kind: entry.kind || null,
        title: entry.title || '',
        defaultTitle: entry.kind ? (schema?.kinds?.[entry.kind]?.label || '') : '',
        body: entry.body || '',
        fields: { ...(entry.fields || {}) },
        linkedHazmats: normalizeLinkedHazmatList(entry.linkedHazmats),
        originalSources: origSources,
        selectedPanos,
        flatMapAttachmentId: flatSource?.attachmentId || '',
        flatMapPage: flatSource?.page || 1,
        preservedSources,
        removed: false,
        isBlankTemplate: false,
      };
    });
  }

  let allModuleRecords = buildRecordModels(moduleEntries);

  function ensureSingletonTemplate() {
    if (!activeKind || isKindRepeatable(activeKind, schema) || schema?.kinds?.[activeKind]?.legacy) return;
    const exists = allModuleRecords.some((r) => !r.removed && r.kind === activeKind);
    if (!exists) {
      allModuleRecords.push({
        kind: activeKind,
        title: schema?.kinds?.[activeKind]?.label || activeOutline.label,
        defaultTitle: schema?.kinds?.[activeKind]?.label || activeOutline.label,
        body: '',
        fields: {},
        linkedHazmats: [],
        originalSources: [],
        selectedPanos: [],
        flatMapAttachmentId: '',
        flatMapPage: 1,
        preservedSources: [],
        removed: false,
        isBlankTemplate: true,
      });
    }
  }

  ensureSingletonTemplate();

  let isDirty = Boolean(dirty);

  function setLocalDirty(nextDirty) {
    isDirty = Boolean(nextDirty);
    onSetDirty(isDirty);
  }

  function getEffectiveMapsEntries() {
    if (activeModule === 'maps') {
      return serializeModuleEntries('maps', allModuleRecords, schema);
    }
    return Array.isArray(content.maps) ? content.maps : [];
  }

  function markDirtyAndPersist() {
    setLocalDirty(true);
    saveLocalDraft(site.id, activeModule, draft.revision, serializeModuleEntries(activeModule, allModuleRecords, schema));
    updateStickyStatus();
    if (activeModule === 'maps') {
      attachmentsPanel?.refresh();
    }
  }

  // Header
  const toggleActiveBtn = createAsyncButton(
    site.active ? '停用单位' : '恢复启用',
    site.active ? 'btn btn-danger-outline btn-sm' : 'btn btn-secondary btn-sm',
    async () => {
      if (isDirty) {
        const leave = await confirmDialog({
          title: '有未保存的编辑',
          message: '切换单位启停状态将重新加载页面，未保存的草稿更改将丢失。确认继续吗？',
          confirmText: '放弃编辑并继续',
          danger: true,
        });
        if (!leave) return;
      }
      const nextActive = !site.active;
      const confirmed = await confirmDialog({
        title: nextActive ? '恢复重点单位' : '停用重点单位',
        message: nextActive
          ? `确认恢复启用「${site.name}」吗？`
          : `确认停用「${site.name}」吗？停用后将不再向移动端推送。`,
        confirmText: nextActive ? '确认恢复' : '确认停用',
        danger: !nextActive,
      });
      if (!confirmed) return;
      try {
        await apiRequest(`/key-sites/${encodePath(site.id)}`, {
          method: 'PUT',
          body: sanitizeSiteProfilePayload(site, { active: nextActive }),
        });
        onSetDirty(false);
        toast.success(nextActive ? '已恢复启用该重点单位' : '已停用该重点单位');
        await onReloadSite(site.id, activeOutline.id);
      } catch (err) {
        toast.error(err?.message || '状态更新失败');
      }
    },
  );

  const headerEl = el(
    'header',
    { className: 'site-detail-header' },
    el(
      'div',
      null,
      el(
        'div',
        { className: 'site-breadcrumb' },
        el('button', { type: 'button', className: 'btn btn-subtle btn-xs', onClick: onBackToList }, '← 返回单位列表'),
        el('span', null, '/'),
        el('span', null, MODULE_META[activeModule]?.label || activeModule),
      ),
      el(
        'div',
        { className: 'site-detail-title' },
        el('h2', null, site.name || '重点单位'),
        site.active ? el('span', { className: 'pill pill-safe' }, '启用中') : el('span', { className: 'pill pill-danger' }, '已停用'),
        site.published_version
          ? el('span', { className: 'pill pill-info' }, `已发布 v${site.published_version}`)
          : el('span', { className: 'pill pill-caution' }, '尚未发布到 App'),
        el('span', { className: 'pill pill-neutral' }, `草稿修订 #${draft.revision ?? 0}`),
      ),
      el(
        'p',
        { className: 'site-detail-meta' },
        [site.address || '未填写地址', site.district, site.site_type].filter(Boolean).join(' · '),
      ),
      site.summary
        ? el('p', { className: 'site-detail-summary', title: site.summary }, `简介：${site.summary}`)
        : null,
    ),
    el(
      'div',
      { className: 'toolbar-actions' },
      el('button', { type: 'button', className: 'btn btn-secondary btn-sm', onClick: () => onEditProfile(site) }, '编辑基础档案'),
      el('button', {
        type: 'button',
        className: 'btn btn-secondary btn-sm',
        onClick: () => openSiteHistoryModal({ site, schema }),
      }, '发布历史'),
      toggleActiveBtn,
    ),
  );

  // Left Dynamic Tactical Outline
  const outlineEl = el(
    'aside',
    { className: 'section-outline', 'aria-label': '实战分项大纲导航' },
    ...outlineGroups.map((group) => el(
      'div',
      { className: 'outline-group' },
      el('div', { className: 'outline-group-label' }, group.label),
      el(
        'div',
        { className: 'outline-list' },
        ...group.items.map((item) => el(
          'button',
          {
            type: 'button',
            className: `outline-btn${item.id === activeOutline.id ? ' active' : ''}`,
            onClick: () => onSelectSection(item.id),
          },
          el('span', null, item.label),
          el('span', { className: 'outline-count' }, countOutlineSection(item, content, schema)),
        )),
      ),
    )),
  );

  // Local draft recovery banner (if sessionStorage has unsaved edits matching this revision)
  const localDraft = !isDirty ? loadLocalDraft(site.id, activeModule, draft.revision) : null;
  const recoveryBanner = localDraft
    ? el(
      'div',
      { className: 'inline-alert inline-alert-caution' },
      el('span', null, `检测到本会话 ${formatDate(localDraft.savedAt)} 有未提交的「${MODULE_META[activeModule]?.label}」草稿缓存，是否恢复？`),
      el(
        'div',
        { className: 'toolbar-actions' },
        el('button', {
          type: 'button',
          className: 'btn btn-primary btn-xs',
          onClick: () => {
            allModuleRecords = buildRecordModels(localDraft.records);
            ensureSingletonTemplate();
            recoveryBanner.remove();
            renderRecordsArea();
            setLocalDirty(true);
            updateStickyStatus();
            if (activeModule === 'maps') {
              attachmentsPanel?.refresh();
            }
            toast.info('已恢复本地草稿缓存，请核对后点击「保存草稿」');
          },
        }, '恢复草稿'),
        el('button', {
          type: 'button',
          className: 'btn btn-subtle btn-xs',
          onClick: () => {
            clearLocalDraft(site.id, activeModule);
            recoveryBanner.remove();
          },
        }, '忽略'),
      ),
    )
    : null;

  // Records Form Area
  const recordsContainer = el('div', { style: { display: 'flex', flexDirection: 'column', gap: '12px' } });

  function getVisibleRecords() {
    return allModuleRecords.filter((rec) => {
      if (rec.removed) return false;
      if (isLegacyOnly) return !rec.kind;
      if (activeKind) return rec.kind === activeKind;
      return true;
    });
  }

  function renderMapSourceSelector(rec) {
    const attachments = current.attachments || [];
    const readyPanos = attachments.filter((f) => f.module === 'maps' && f.status === 'ready' && f.metadata?.panorama);
    const readyFlatMaps = attachments.filter((f) => f.module === 'maps' && f.status === 'ready' && !f.metadata?.panorama);

    const flatSelect = el(
      'select',
      { className: 'select-control' },
      el('option', { value: '' }, '不关联平面地图'),
      ...readyFlatMaps.map((f) => el('option', { value: f.id }, `${f.filename}${f.metadata?.pages ? `（共 ${f.metadata.pages} 页）` : ''}`)),
    );
    flatSelect.value = rec.flatMapAttachmentId || '';

    const getSelectedFlatMaxPages = () => {
      const att = readyFlatMaps.find((f) => f.id === flatSelect.value);
      return Number(att?.metadata?.pages) || Number(limits?.pages) || 200;
    };

    const pageInput = el('input', {
      type: 'number',
      min: 1,
      max: getSelectedFlatMaxPages(),
      className: 'field-control',
      value: String(rec.flatMapPage || 1),
      disabled: !flatSelect.value,
      onInput: () => {
        rec.flatMapPage = Math.max(1, Number.parseInt(pageInput.value, 10) || 1);
        markDirtyAndPersist();
      },
    });

    const panoCheckboxes = [];

    flatSelect.addEventListener('change', () => {
      rec.flatMapAttachmentId = flatSelect.value;
      pageInput.disabled = !flatSelect.value;
      pageInput.max = String(getSelectedFlatMaxPages());
      if (flatSelect.value) {
        // Mutual exclusion: selecting flat map unchecks panos
        rec.selectedPanos = [];
        panoCheckboxes.forEach(({ cb, labelInput }) => {
          cb.checked = false;
          labelInput.disabled = true;
        });
      }
      markDirtyAndPersist();
    });

    const panoListNode = readyPanos.length
      ? el(
        'div',
        { className: 'pano-check-list' },
        ...readyPanos.map((file) => {
          const existing = rec.selectedPanos.find((p) => p.attachmentId === file.id);
          const cb = el('input', { type: 'checkbox', checked: Boolean(existing) });
          const labelInput = el('input', {
            type: 'text',
            className: 'field-control',
            placeholder: '机位显示名称（可选，如 东门消防通道）',
            value: existing?.paragraph || '',
            disabled: !existing,
          });

          const syncPanos = () => {
            if (cb.checked) {
              if (rec.selectedPanos.length >= 30 && !rec.selectedPanos.some((p) => p.attachmentId === file.id)) {
                cb.checked = false;
                toast.warn('单个分项最多关联 30 个全景机位');
                return;
              }
              flatSelect.value = '';
              rec.flatMapAttachmentId = '';
              pageInput.disabled = true;
              const entry = rec.selectedPanos.find((p) => p.attachmentId === file.id);
              if (entry) entry.paragraph = labelInput.value;
              else rec.selectedPanos.push({ attachmentId: file.id, paragraph: labelInput.value });
            } else {
              rec.selectedPanos = rec.selectedPanos.filter((p) => p.attachmentId !== file.id);
            }
            labelInput.disabled = !cb.checked;
            markDirtyAndPersist();
          };

          cb.addEventListener('change', syncPanos);
          labelInput.addEventListener('input', () => {
            const entry = rec.selectedPanos.find((p) => p.attachmentId === file.id);
            if (entry) {
              entry.paragraph = labelInput.value;
              markDirtyAndPersist();
            }
          });
          panoCheckboxes.push({ cb, labelInput });

          return el(
            'div',
            { className: 'pano-check-row' },
            el('label', null, cb, el('span', null, file.filename)),
            labelInput,
          );
        }),
      )
      : el('span', { className: 'form-hint' }, '暂无已就绪的 360° 全景图，请先在上方上传素材。');

    return el(
      'div',
      { className: 'form-grid-2' },
      el('div', { className: 'form-field' }, el('label', { className: 'form-label' }, '关联平面地图'), flatSelect),
      el('div', { className: 'form-field' }, el('label', { className: 'form-label' }, '平面图页码'), pageInput),
      el('div', { className: 'form-field form-span-full' }, el('label', { className: 'form-label' }, '关联 360° 全景机位（勾选全景将自动取消平面图关联，最多 30 个）'), panoListNode),
    );
  }

  const LONG_TEXT_FIELDS = new Set([
    'notes',
    'processFlow',
    'specialWarnings',
    'useAndZones',
    'response',
    'fatalHazards',
    'vulnerableGroups',
    'fixedFireFacilities',
    'extinguishingAgents',
    'fixedSystems',
  ]);

  function renderTriStateField(rec, fk, label) {
    const parsed = parseTriStateValue(rec.fields[fk]);
    let currentState = parsed.state;
    let currentNote = parsed.note;

    const noteInput = el('input', {
      type: 'text',
      className: 'field-control tri-state-note',
      maxLength: 4997,
      value: currentNote,
      placeholder: getTriStateNotePlaceholder(fk, schema),
      hidden: currentState !== 'yes',
      onInput: () => {
        currentNote = noteInput.value;
        rec.fields[fk] = formatTriStateValue(currentState, currentNote);
        rec.isBlankTemplate = false;
        markDirtyAndPersist();
      },
    });

    const options = [
      { key: 'unset', text: '未核实', tone: 'is-unset' },
      { key: 'yes', text: '有', tone: 'is-yes' },
      { key: 'no', text: '无', tone: 'is-no' },
    ];

    const buttons = [];
    const syncUi = () => {
      for (const item of buttons) {
        const active = item.key === currentState;
        item.btn.classList.toggle('is-active', active);
        item.btn.setAttribute('aria-checked', active ? 'true' : 'false');
      }
      noteInput.hidden = currentState !== 'yes';
    };

    const group = el(
      'div',
      { className: 'tri-state-group', role: 'radiogroup', 'aria-label': label },
      ...options.map((opt) => {
        const btn = el('button', {
          type: 'button',
          role: 'radio',
          className: `tri-state-btn ${opt.tone}`,
          'aria-checked': opt.key === currentState ? 'true' : 'false',
          onClick: () => {
            if (currentState === opt.key) return;
            currentState = opt.key;
            rec.fields[fk] = formatTriStateValue(currentState, currentNote);
            rec.isBlankTemplate = false;
            syncUi();
            markDirtyAndPersist();
          },
        }, opt.text);
        buttons.push({ key: opt.key, btn });
        return btn;
      }),
    );

    syncUi();

    return el(
      'div',
      { className: 'form-field tri-state-field' },
      el('label', { className: 'form-label' }, label),
      group,
      noteInput,
    );
  }

  function renderStandardField(rec, fk, onContactTitleSync = null, fieldCtrls = null) {
    const label = getFieldLabel(schema, fk);
    if (isTriStateField(fk, schema)) {
      return renderTriStateField(rec, fk, label);
    }
    const isLong = LONG_TEXT_FIELDS.has(fk);
    const handleInput = (val) => {
      rec.fields[fk] = val;
      rec.isBlankTemplate = false;
      if (rec.kind === 'contact' && (fk === 'position' || fk === 'contact' || fk === 'phone')) {
        onContactTitleSync?.();
      }
      markDirtyAndPersist();
    };
    const ctrl = isLong
      ? el('textarea', {
        className: 'textarea-control',
        maxLength: 5000,
        value: rec.fields[fk] || '',
        placeholder: `填写${label}（未知请留空）`,
        onInput: () => handleInput(ctrl.value),
      })
      : el('input', {
        type: 'text',
        className: 'field-control',
        maxLength: 5000,
        value: rec.fields[fk] || '',
        placeholder: `填写${label}`,
        onInput: () => handleInput(ctrl.value),
      });
    fieldCtrls?.set(fk, ctrl);
    return el(
      'div',
      { className: `form-field${isLong ? ' form-span-full' : ''}` },
      el('label', { className: 'form-label' }, label),
      ctrl,
    );
  }

  function renderRecordCard(rec, index) {
    const fieldKeys = getFieldsForRecord(schema, activeModule, rec.kind);
    const deprecatedKeys = getDeprecatedFieldsForRecord(schema, activeModule, rec.kind)
      .filter((fk) => String(rec.fields?.[fk] || '').trim().length > 0);
    const isLegacyKind = Boolean(rec.kind && schema?.kinds?.[rec.kind]?.legacy);
    const isSingleton = Boolean(rec.kind && !isKindRepeatable(rec.kind, schema) && !isLegacyKind);
    const isRepeatable = !rec.kind || isKindRepeatable(rec.kind, schema) || isLegacyKind;
    const titleMeta = getTitleMeta(activeModule, rec.kind, schema);

    const resolveHeadingText = () => {
      if (rec.kind === 'contact') {
        return composeContactTitle(rec.fields, `${activeOutline.label} #${index + 1}`);
      }
      return rec.title.trim() || `${activeOutline.label} #${index + 1}`;
    };

    const summaryTitleEl = el('strong', null, resolveHeadingText());
    const syncContactTitle = () => {
      summaryTitleEl.textContent = resolveHeadingText();
    };

    let titleInput = null;
    let titleFieldNode = null;
    if (!titleMeta.hidden) {
      titleInput = el('input', {
        type: 'text',
        className: 'field-control',
        maxLength: 200,
        value: rec.title,
        placeholder: titleMeta.placeholder || '填写条目标题',
        onInput: () => {
          rec.title = titleInput.value;
          rec.isBlankTemplate = false;
          summaryTitleEl.textContent = resolveHeadingText();
          markDirtyAndPersist();
        },
      });
      titleFieldNode = el(
        'div',
        { className: 'form-field' },
        el('label', { className: 'form-label' }, titleMeta.label || '条目标题'),
        titleInput,
      );
    }

    const fieldCtrls = new Map();
    const fieldNodes = fieldKeys.map((fk) => renderStandardField(rec, fk, syncContactTitle, fieldCtrls));

    const showHazmatPicker = isHazmatLinkableSection(activeModule, rec.kind)
      || (Array.isArray(rec.linkedHazmats) && rec.linkedHazmats.length > 0);
    const hazmatPickerNode = showHazmatPicker
      ? createHazmatPicker({
        record: rec,
        onSelect: (hazmat) => {
          const prevList = normalizeLinkedHazmatList(rec.linkedHazmats);
          const nextList = addLinkedHazmat(prevList, hazmat);
          if (nextList.length === prevList.length) {
            if (prevList.length >= 30) {
              toast.warn('单个条目最多关联 30 种危化品');
            }
            return;
          }
          rec.linkedHazmats = nextList;
          const autofilled = applyHazmatAutofill(rec, hazmat, fieldKeys);
          if (autofilled.title) {
            if (titleInput) titleInput.value = rec.title;
            summaryTitleEl.textContent = resolveHeadingText();
          }
          for (const fk of autofilled.fields) {
            const ctrl = fieldCtrls.get(fk);
            if (ctrl) ctrl.value = rec.fields[fk] || '';
          }
          rec.isBlankTemplate = false;
          markDirtyAndPersist();
        },
        onRemove: (hazmatId) => {
          rec.linkedHazmats = removeLinkedHazmat(rec.linkedHazmats, hazmatId);
          rec.isBlankTemplate = false;
          markDirtyAndPersist();
        },
      })
      : null;

    const deprecatedBox = deprecatedKeys.length
      ? el(
        'details',
        { className: 'legacy-fields-box' },
        el('summary', null, `历史兼容字段（${deprecatedKeys.length} 项，已精简，可保留或清空）`),
        el('div', { className: 'form-grid-2 legacy-fields-grid' }, ...deprecatedKeys.map((fk) => renderStandardField(rec, fk))),
      )
      : null;

    const showHazmatPicker = isHazmatLinkableSection(activeModule, rec.kind)
      || (Array.isArray(rec.linkedHazmats) && rec.linkedHazmats.length > 0);
    const hazmatPickerNode = showHazmatPicker
      ? createHazmatPicker({
        record: rec,
        onSelect: (hazmat) => {
          const prevList = normalizeLinkedHazmatList(rec.linkedHazmats);
          const nextList = addLinkedHazmat(prevList, hazmat);
          if (nextList.length === prevList.length) {
            if (prevList.length >= 30) {
              toast.warn('单个条目最多关联 30 种危化品');
            }
            return;
          }
          rec.linkedHazmats = nextList;
          const autofilled = applyHazmatAutofill(rec, hazmat, fieldKeys);
          if (autofilled.title) {
            titleInput.value = rec.title;
            summaryTitleEl.textContent = rec.title.trim() || `${activeOutline.label} #${index + 1}`;
          }
          for (const fk of autofilled.fields) {
            const ctrl = fieldCtrls.get(fk);
            if (ctrl) ctrl.value = rec.fields[fk] || '';
          }
          rec.isBlankTemplate = false;
          markDirtyAndPersist();
        },
        onRemove: (hazmatId) => {
          rec.linkedHazmats = removeLinkedHazmat(rec.linkedHazmats, hazmatId);
          rec.isBlankTemplate = false;
          markDirtyAndPersist();
        },
      })
      : null;

    // CRITICAL P0-2 FIX: Always show body textarea for plans, and whenever body is non-empty on other modules
    const showBody = activeModule === 'plans' || Boolean(rec.body);
    let bodyField = null;
    if (showBody) {
      const bodyArea = el('textarea', {
        className: 'textarea-control',
        style: { minHeight: activeModule === 'plans' ? '140px' : '90px' },
        maxLength: 20000,
        value: rec.body || '',
        placeholder: activeModule === 'plans'
          ? '填写应急预案核心处置流程、力量编成、供水路线与现场注意事项（最多 20000 字）'
          : '补充正文内容（最多 20000 字）',
        onInput: () => {
          rec.body = bodyArea.value;
          rec.isBlankTemplate = false;
          markDirtyAndPersist();
        },
      });
      bodyField = el(
        'div',
        { className: 'form-field form-span-full' },
        el('label', { className: 'form-label' }, activeModule === 'plans' ? '应急预案正文内容' : '补充内容'),
        bodyArea,
      );
    }

    const removeBtn = isRepeatable
      ? el('button', {
        type: 'button',
        className: 'btn btn-danger-outline btn-xs',
        onClick: async (e) => {
          e.preventDefault();
          e.stopPropagation();
          const hasData = Boolean(
            rec.title.trim()
            || rec.body.trim()
            || Object.values(rec.fields).some((v) => String(v || '').trim())
            || (rec.linkedHazmats && rec.linkedHazmats.length > 0),
          );
          if (hasData) {
            const ok = await confirmDialog({
              title: '移除此条目',
              message: `确认移除「${resolveHeadingText()}」吗？保存草稿后生效。`,
              confirmText: '确认移除',
              danger: true,
            });
            if (!ok) return;
          }
          rec.removed = true;
          markDirtyAndPersist();
          renderRecordsArea();
        },
      }, '移除')
      : null;

    const cardBody = el(
      'div',
      { className: 'record-card-body' },
      titleFieldNode,
      hazmatPickerNode,
      fieldNodes.length ? el('div', { className: 'form-grid-2' }, ...fieldNodes) : null,
      bodyField,
      activeModule === 'maps' ? renderMapSourceSelector(rec) : null,
      deprecatedBox,
    );

    if (isSingleton) {
      return el('div', { className: 'record-card record-card-flat' }, cardBody);
    }

    return el(
      'details',
      { className: 'record-card', open: true },
      el(
        'summary',
        { className: 'record-card-summary' },
        el(
          'div',
          { className: 'record-card-heading' },
          el('span', { className: 'pill pill-neutral' }, `#${index + 1}`),
          summaryTitleEl,
        ),
        removeBtn,
      ),
      cardBody,
    );
  }

  let addBtn = null;

  function renderRecordsArea() {
    const visible = getVisibleRecords();
    if (!visible.length) {
      recordsContainer.replaceChildren(
        el(
          'div',
          { className: 'empty-state' },
          el('strong', null, `暂无「${activeOutline.label}」条目`),
          el('span', null, '点击右上角按钮新增条目，录入完成后点击底部「保存草稿」'),
        ),
      );
    } else {
      recordsContainer.replaceChildren(...visible.map((rec, i) => renderRecordCard(rec, i)));
    }
    if (addBtn && activeKind && !isKindRepeatable(activeKind, schema)) {
      addBtn.disabled = visible.length > 0;
    }
  }

  const canAdd = (!activeKind && !isLegacyOnly) || isKindRepeatable(activeKind, schema);
  if (canAdd) {
    addBtn = el('button', {
      type: 'button',
      className: 'btn btn-secondary btn-sm',
      onClick: () => {
        allModuleRecords.push({
          kind: activeKind,
          title: '',
          defaultTitle: activeOutline.label,
          body: '',
          fields: {},
          linkedHazmats: [],
          originalSources: [],
          selectedPanos: [],
          flatMapAttachmentId: '',
          flatMapPage: 1,
          preservedSources: [],
          removed: false,
          isBlankTemplate: false,
        });
        markDirtyAndPersist();
        renderRecordsArea();
      },
    }, `+ 添加${activeOutline.label}`);
  }

  const sectionHelp = activeKind
    ? (schema?.kinds?.[activeKind]?.help || '')
    : (activeModule === 'maps'
      ? '为每个平面图或 360° 全景分组创建一条记录并关联已就绪素材。'
      : '可直接填写应急预案文本，或在上方上传 PDF/Word 预案原件。');

  const legacyMergeBanner = activeKind === 'siteOverview' && getVisibleRecords().length > 0
    ? el(
      'div',
      { className: 'inline-alert inline-alert-info legacy-merge-banner' },
      el('span', null, '「单位基本情况」为历史分项，现已与顶部「基础档案 · 单位简介」合并。可一键将概况内容并入单位简介并清理此旧分项。'),
      createAsyncButton('一键合并到单位简介并清理旧分项', 'btn btn-primary btn-xs', async () => {
        const overviewRecords = getVisibleRecords();
        const mergedSummary = buildSiteOverviewMergeSummary(site.summary, overviewRecords);
        const ok = await confirmDialog({
          title: '合并到单位简介并清理旧分项',
          message: mergedSummary
            ? `合并后的「单位简介」预览：\n\n${mergedSummary}\n\n确认保存到单位基础档案，并清理历史「单位基本情况」分项吗？`
            : '当前旧分项无有效概况文字，确认直接清理历史「单位基本情况」分项吗？',
          confirmText: '确认合并并清理',
        });
        if (!ok) return;
        let profileUpdated = false;
        try {
          if (mergedSummary !== String(site.summary || '').trim()) {
            const { data: profileRes } = await apiRequest(`/key-sites/${encodePath(site.id)}`, {
              method: 'PUT',
              body: sanitizeSiteProfilePayload(site, { summary: mergedSummary }),
            });
            const updatedSite = profileRes?.site || profileRes;
            site.summary = updatedSite?.summary ?? mergedSummary;
            if (updatedSite?.revision !== undefined) {
              site.revision = updatedSite.revision;
            } else if (typeof site.revision === 'number') {
              site.revision += 1;
            }
            profileUpdated = true;
          }
          const overviewSet = new Set(overviewRecords);
          const nextRecords = allModuleRecords.map((rec) => (
            overviewSet.has(rec) ? { ...rec, removed: true } : rec
          ));
          const payload = buildDraftSavePayload({
            currentContent: content,
            activeModule,
            records: nextRecords,
            revision: draft.revision,
            schema,
          });
          await apiRequest(`/key-sites/${encodePath(site.id)}/draft`, {
            method: 'PUT',
            body: payload,
          });
          for (const rec of overviewRecords) rec.removed = true;
          clearLocalDraft(site.id, activeModule);
          setLocalDirty(false);
          toast.success('已合并至「单位简介」并清理旧分项，请按需点击「发布到 App」');
          await onReloadSite(site.id, 'kind:tacticalBrief');
        } catch (err) {
          toast.error(err?.message || '合并清理失败');
          if (profileUpdated) {
            await onReloadSite(site.id, activeOutline.id);
          }
        }
      }),
    )
    : null;

  const sectionCard = el(
    'section',
    { className: 'editor-section-card' },
    el(
      'div',
      { className: 'editor-section-head' },
      el('div', null, el('h3', null, activeOutline.label), sectionHelp ? el('p', { className: 'editor-section-help' }, sectionHelp) : null),
      addBtn,
    ),
    legacyMergeBanner,
    recordsContainer,
  );

  // Sticky Bottom Action Bar
  const stickyStatusEl = el('div', { className: 'sticky-action-status' });
  function updateStickyStatus() {
    stickyStatusEl.replaceChildren(
      isDirty
        ? el('span', { className: 'pill pill-caution' }, '有未保存更改（已自动暂存本会话）')
        : el('span', { className: 'pill pill-safe' }, '当前草稿已同步'),
      el('span', { className: 'muted', style: { fontSize: '12px' } }, '快捷键 Ctrl/Cmd + S 保存'),
    );
  }

  async function saveDraftAction({ reload = true } = {}) {
    const payload = buildDraftSavePayload({
      currentContent: content,
      activeModule,
      records: allModuleRecords,
      revision: draft.revision,
      schema,
    });
    const { data } = await apiRequest(`/key-sites/${encodePath(site.id)}/draft`, {
      method: 'PUT',
      body: payload,
    });
    const nextRevision = data?.revision ?? data?.draft?.revision ?? draft.revision + 1;
    draft.revision = nextRevision;
    draft.content = data?.content || payload.content;
    clearLocalDraft(site.id, activeModule);
    setLocalDirty(false);
    updateStickyStatus();
    if (reload) {
      toast.success(`「${MODULE_META[activeModule]?.label}」草稿已保存（修订 #${nextRevision}）`);
      await onReloadSite(site.id, activeOutline.id);
    }
    return nextRevision;
  }

  const saveBtn = createAsyncButton('保存草稿', 'btn btn-primary btn-sm', async () => {
    try {
      await saveDraftAction();
    } catch (err) {
      toast.error(err?.message || '保存草稿失败');
    }
  });

  const discardBtn = createAsyncButton('放弃草稿', 'btn btn-subtle btn-sm', async () => {
    const ok = await confirmDialog({
      title: '放弃全部未发布草稿',
      message: '此操作将把草稿回退到最新已发布版本，所有尚未发布的改动都将丢失。确认放弃吗？',
      confirmText: '确认放弃',
      danger: true,
    });
    if (!ok) return;
    try {
      await apiRequest(`/key-sites/${encodePath(site.id)}/draft/discard`, {
        method: 'POST',
        body: { revision: draft.revision },
      });
      clearLocalDraft(site.id, activeModule);
      setLocalDirty(false);
      toast.success('已放弃未发布草稿');
      await onReloadSite(site.id, activeOutline.id);
    } catch (err) {
      toast.error(err?.message || '放弃草稿失败');
    }
  });

  function promptUnlinkedPanoramas(unlinkedPanos) {
    return new Promise((resolve) => {
      let settled = false;
      const finish = (choice) => {
        if (settled) return;
        settled = true;
        modal.close();
        resolve(choice);
      };

      const maxShown = 5;
      const shownNames = unlinkedPanos.slice(0, maxShown).map((f) => f.filename || '未命名全景图');
      const extraCount = unlinkedPanos.length - shownNames.length;
      const listNode = el(
        'ul',
        { className: 'pano-guard-list' },
        ...shownNames.map((name) => el('li', null, name)),
        extraCount > 0 ? el('li', { className: 'muted' }, `以及其余 ${extraCount} 张全景图…`) : null,
      );

      const modal = openModal({
        title: '存在未关联的 360° 全景图',
        size: 'sm',
        body: el(
          'div',
          { className: 'pano-guard-body' },
          el(
            'p',
            null,
            `当前有 ${unlinkedPanos.length} 张已就绪的 360° 全景图尚未关联到「地图与 360° 全景」条目，直接发布将不会在 App 端显示。`,
          ),
          listNode,
        ),
        footer: [
          el('button', {
            type: 'button',
            className: 'btn btn-danger-outline',
            onClick: () => finish('publish'),
          }, '仍要发布'),
          el('button', {
            type: 'button',
            className: 'btn btn-primary',
            onClick: () => finish('goto-maps'),
          }, '取消并去关联'),
        ],
        onClose: () => {
          if (!settled) {
            settled = true;
            resolve('cancel');
          }
        },
      });
    });
  }

  const publishBtn = createAsyncButton('发布到 App', 'btn btn-secondary btn-sm', async () => {
    const unlinkedPanos = findUnlinkedReadyPanoramas(current.attachments || [], getEffectiveMapsEntries());
    if (unlinkedPanos.length > 0) {
      const choice = await promptUnlinkedPanoramas(unlinkedPanos);
      if (choice === 'goto-maps') {
        if (activeModule === 'maps') {
          const target = attachmentsPanel?.element || sectionCard;
          if (target && typeof target.scrollIntoView === 'function') {
            target.scrollIntoView({ behavior: 'smooth', block: 'start' });
          }
        } else {
          onSelectSection('module:maps');
        }
        return;
      }
      if (choice !== 'publish') return;
    }

    const prevRevision = draft.revision;
    let targetRevision = draft.revision;
    if (isDirty) {
      const saveFirst = await confirmDialog({
        title: '发布前先保存当前修改',
        message: '您当前有未保存的编辑。确认先保存草稿并将资料正式发布（向全平台已认证有效成员共享）吗？',
        confirmText: '保存并发布',
      });
      if (!saveFirst) return;
      try {
        targetRevision = await saveDraftAction({ reload: false });
      } catch (err) {
        toast.error(err?.message || '保存草稿失败，发布已取消');
        return;
      }
    } else {
      const ok = await confirmDialog({
        title: '发布重点单位资料到 App',
        message: `确认将「${site.name}」的当前草稿正式发布到移动端吗？发布后将向全平台已认证有效成员共享并记录审计日志。`,
        confirmText: '确认发布',
      });
      if (!ok) return;
    }

    try {
      const { data } = await apiRequest(`/key-sites/${encodePath(site.id)}/publish`, {
        method: 'POST',
        body: buildPublishPayload({
          revision: targetRevision,
          profileRevision: site.revision,
          confirmPlatformSharing: true,
        }),
      });
      toast.success(`已正式发布 v${data.version ?? ''} 到 App`);
      await onReloadSite(site.id, activeOutline.id);
    } catch (err) {
      toast.error(err?.message || '发布失败，请检查各分项关联附件与内容');
      if (targetRevision !== prevRevision) {
        await onReloadSite(site.id, activeOutline.id);
      }
    }
  });

  const stickyBar = el(
    'div',
    { className: 'sticky-action-bar' },
    stickyStatusEl,
    el('div', { className: 'sticky-action-buttons' }, discardBtn, publishBtn, saveBtn),
  );

  // Mount attachments panel for maps and plans modules
  const workspaceChildren = [];
  if (recoveryBanner) workspaceChildren.push(recoveryBanner);
  if (activeModule === 'maps' || activeModule === 'plans') {
    attachmentsPanel = createAttachmentsPanel({
      siteId: site.id,
      module: activeModule,
      limits,
      getAttachments: () => current.attachments || [],
      getTasks: () => current.tasks || [],
      getLinkedAttachmentIds: activeModule === 'maps'
        ? () => extractLinkedMapAttachmentIds(getEffectiveMapsEntries())
        : null,
      onQuickAddPanorama: activeModule === 'maps'
        ? (file) => {
          const linkedIds = extractLinkedMapAttachmentIds(getEffectiveMapsEntries());
          if (linkedIds.has(String(file.id || ''))) {
            attachmentsPanel?.refresh();
            return;
          }
          const nextRec = createPanoramaRecordFromAttachment(file);
          allModuleRecords.push(nextRec);
          markDirtyAndPersist();
          renderRecordsArea();
          const lastCard = recordsContainer.lastElementChild;
          if (lastCard && typeof lastCard.scrollIntoView === 'function') {
            lastCard.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
          }
          toast.success(`已添加「${nextRec.title}」全景条目，请点击底部「保存草稿」并「发布到 App」`, 4500);
        }
        : null,
      onAssetsUpdated: (nextAttachments, nextTasks) => {
        const prevReadyCount = (current.attachments || []).filter((a) => a.status === 'ready').length;
        current.attachments = nextAttachments;
        current.tasks = nextTasks;
        const nextReadyCount = nextAttachments.filter((a) => a.status === 'ready').length;
        // Only refresh source selectors if a new attachment became ready and user isn't mid-edit
        if (activeModule === 'maps' && nextReadyCount !== prevReadyCount && !isDirty) {
          renderRecordsArea();
        }
      },
    });
    workspaceChildren.push(attachmentsPanel.element);
  }
  workspaceChildren.push(sectionCard, stickyBar);

  renderRecordsArea();
  updateStickyStatus();

  const layout = el(
    'div',
    { className: 'editor-shell' },
    outlineEl,
    el('div', { className: 'editor-workspace' }, ...workspaceChildren),
  );

  root.replaceChildren(headerEl, layout);

  const activeOutlineBtn = outlineEl.querySelector('.outline-btn.active');
  if (activeOutlineBtn && typeof activeOutlineBtn.scrollIntoView === 'function' && window.innerWidth <= 1024) {
    activeOutlineBtn.scrollIntoView({ inline: 'center', block: 'nearest' });
  }

  keydownHandler = (e) => {
    if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 's') {
      e.preventDefault();
      saveBtn.click();
    }
  };
  window.addEventListener('keydown', keydownHandler);

  return {
    destroy() {
      attachmentsPanel?.destroy();
      if (keydownHandler) {
        window.removeEventListener('keydown', keydownHandler);
        keydownHandler = null;
      }
    },
  };
}
