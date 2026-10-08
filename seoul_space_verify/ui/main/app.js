(function (global) {
  'use strict';

  var elements = {};
  var focusActive = false;
  var pendingInheritance = null;
  var activeActionProgressHost = null;
  var inspectionRunning = false;
  var progressRules = [];
  var targetSelections = {};
  var inspectionQueue = [];
  var inspectionRunStarting = false;
  var inspectionPreflightPending = false;
  var inspectionPreparationRequestId = null;
  var inspectionBatchStarted = false;
  var inspectionRuleQueue = {};
  var inspectionResults = {};
  var activeInspectionType = 'modeling';
  var resultsModalReturnFocus = null;
  var resultExpansionState = {};
  var activeTagTreeRow = null;
  var inheritanceReturnFocus = null;
  var groupPickerRole = null;
  var groupPickerReturnFocus = null;
  var inspectionTypes = {
    modeling: {
      eyebrow: '01 · MODELING',
      label: 'Modeling',
      title: 'Modeling 점검',
      description: '선택한 Modeling 그룹의 Solid 여부, 재질, Edge, 태그, Face 방향, Solid 겹침을 점검합니다.',
      placeholderTitle: '점검할 Modeling Group을 선택하세요'
    },
    rm: {
      eyebrow: '02 · RM',
      label: 'RM',
      title: 'RM 점검',
      description: '선택한 RM 그룹의 Solid 여부, 재질, Edge, 태그와 Modeling 간 체적 겹침을 점검합니다.',
      placeholderTitle: '점검할 RM Group을 선택하세요'
    },
    bounding_box: {
      eyebrow: '03 · BOUNDING BOX',
      label: 'Bounding Box',
      title: 'Bounding Box 점검',
      description: 'Bounding Box 형상, 불필요 재질, 중심 좌표, 태그, Modeling 크기를 점검합니다.',
      placeholderTitle: '점검할 Bounding Box와 Modeling Group을 선택하세요'
    },
    unused: {
      eyebrow: '04 · UNUSED ITEMS',
      label: '미사용 항목',
      title: '미사용 항목 확인',
      description: '모델 전체의 Orphan Definition과 미사용 재질, 태그, Environment, Style을 확인합니다.',
      placeholderTitle: '미사용 항목 확인을 실행하세요'
    }
  };

  function cacheElements() {
    elements.overallStatus = document.getElementById('overall-status');
    elements.modelFilename = document.getElementById('model-filename');
    elements.inspectionNavItems = Array.prototype.slice.call(
      document.querySelectorAll('[data-inspection-type]')
    );
    elements.workspaceEyebrow = document.getElementById('workspace-eyebrow');
    elements.workspaceTitle = document.getElementById('workspace-title');
    elements.workspaceDescription = document.getElementById('workspace-description');
    elements.placeholderTitle = document.getElementById('placeholder-title');
    elements.targetChecks = Array.prototype.slice.call(document.querySelectorAll('[data-target-check]'));
    elements.targetCaptureButtons = Array.prototype.slice.call(document.querySelectorAll('[data-capture-role]'));
    elements.selectionMessage = document.getElementById('selection-message');
    elements.resultsModal = document.getElementById('results-modal');
    elements.resultsModalHeading = document.getElementById('results-modal-heading');
    elements.resultsModalContent = document.getElementById('results-modal-content');
    elements.resultsModalClose = document.getElementById('results-modal-close');
    elements.tagTreeModal = document.getElementById('tag-tree-modal');
    elements.tagTreeModalContent = document.getElementById('tag-tree-modal-content');
    elements.tagTreeModalClose = document.getElementById('tag-tree-modal-close');
    elements.tagTreeSelectionMessage = document.getElementById('tag-tree-selection-message');
    elements.resultsActionMessage = document.getElementById('results-action-message');
    elements.inspect = document.getElementById('inspect-button');
    elements.cancelInspection = document.getElementById('cancel-inspection-button');
    elements.inspectionOptionCounts = Array.prototype.slice.call(
      document.querySelectorAll('[data-option-count]')
    );
    elements.inspectionRuleInputs = Array.prototype.slice.call(
      document.querySelectorAll('[data-inspection-rule]')
    );
    elements.solidOverlapScopes = Array.prototype.slice.call(
      document.querySelectorAll('.inspection-scope-select')
    );
    elements.buildingType = document.getElementById('building-type');
    elements.placeholder = document.getElementById('inspection-placeholder');
    elements.results = document.getElementById('inspection-results');
    elements.summaryStatus = document.getElementById('summary-status');
    elements.summaryCount = document.getElementById('summary-count');
    elements.summaryRoot = document.getElementById('summary-root');
    elements.ruleList = document.getElementById('rule-list');
    elements.progress = document.getElementById('inspection-progress');
    elements.progressLabel = document.getElementById('progress-label');
    elements.progressValue = document.getElementById('progress-value');
    elements.progressBar = document.getElementById('progress-bar');
    elements.progressFill = document.getElementById('progress-fill');
    elements.progressDetail = document.getElementById('progress-detail');
    elements.close = document.getElementById('close-button');
    elements.groupPickerModal = document.getElementById('group-picker-modal');
    elements.groupPickerTitle = document.getElementById('group-picker-title');
    elements.groupPickerOptions = document.getElementById('group-picker-options');
    elements.groupPickerError = document.getElementById('group-picker-error');
    elements.groupPickerClose = document.getElementById('group-picker-close');
    elements.groupPickerClear = document.getElementById('group-picker-clear');
    elements.inheritanceModal = document.getElementById('inheritance-modal');
    elements.inheritanceCancel = document.getElementById('inheritance-cancel-button');
    elements.inheritanceConfirm = document.getElementById('inheritance-confirm-button');
    elements.preparationModal = document.getElementById('inspection-preparation-modal');
    elements.preparationTypes = document.getElementById('inspection-preparation-types');
    elements.preparationGroups = document.getElementById('inspection-preparation-groups');
    elements.preparationCounts = document.getElementById('inspection-preparation-counts');
    elements.preparationCancel = document.getElementById('inspection-preparation-cancel');
    elements.preparationConfirm = document.getElementById('inspection-preparation-confirm');
  }

  function mountResultsModal() {
    elements.resultsModalHeading.appendChild(document.querySelector('.workspace-header'));
    elements.resultsModalContent.appendChild(elements.placeholder);
    elements.resultsModalContent.appendChild(elements.results);
  }

  function updateModalState() {
    document.body.classList.toggle('modal-open',
      !elements.resultsModal.hidden || !elements.groupPickerModal.hidden ||
      !elements.inheritanceModal.hidden || !elements.tagTreeModal.hidden ||
      !elements.preparationModal.hidden);
  }

  function openResultsModal(returnFocus) {
    if (elements.resultsModal.hidden) {
      resultsModalReturnFocus = returnFocus || document.activeElement;
      resultExpansionState = {};
      resetRenderedExpansionState();
    }
    elements.resultsModal.hidden = false;
    updateModalState();
    elements.resultsModalClose.focus();
  }

  function closeResultsModal() {
    if (elements.resultsModal.hidden) return;

    closeTagTreeModal();
    restoreFocusIfActive();
    elements.resultsModal.hidden = true;
    updateModalState();
    if (resultsModalReturnFocus && resultsModalReturnFocus.isConnected &&
        elements.groupPickerModal.hidden && elements.inheritanceModal.hidden) {
      resultsModalReturnFocus.focus();
    }
    resultsModalReturnFocus = null;
    resultExpansionState = {};
  }

  function openTagTreeModal(row) {
    var persistentIdPath = row.getAttribute('data-focus-path') || '';
    if (!persistentIdPath) return;

    restoreFocusIfActive();
    clearFocusVisual();
    row.classList.add('focused');
    activeTagTreeRow = row;
    elements.tagTreeModalContent.innerHTML = '<p class="tag-tree-status">구조를 불러오는 중입니다.</p>';
    elements.tagTreeSelectionMessage.textContent = '';
    elements.tagTreeModal.hidden = false;
    updateModalState();
    elements.tagTreeModalClose.focus();
    global.sketchup.tagTree(
      persistentIdPath,
      row.getAttribute('data-tag-tree-mode') || 'path'
    );
  }

  function closeTagTreeModal() {
    if (activeTagTreeRow) activeTagTreeRow.classList.remove('focused');
    activeTagTreeRow = null;
    elements.tagTreeModal.hidden = true;
    elements.tagTreeModalContent.innerHTML = '';
    elements.tagTreeSelectionMessage.textContent = '';
    updateModalState();
  }

  function renderTagTree(payload) {
    if (elements.tagTreeModal.hidden) return;
    if (!payload || !payload.ok || !payload.tree) {
      elements.tagTreeModalContent.innerHTML = '<p class="tag-tree-status error">' +
        escapeHtml(payload && payload.message ? payload.message : 'Tag Tree를 확인할 수 없습니다.') + '</p>';
      return;
    }

    if (activeTagTreeRow && payload.persistent_id_path &&
        activeTagTreeRow.getAttribute('data-focus-path') !== payload.persistent_id_path) return;

    elements.tagTreeModalContent.innerHTML = '<ul class="tag-tree-root">' +
      tagTreeNodeMarkup(payload.tree) + '</ul>';
  }

  function tagTreeNodeMarkup(node) {
    var children = Array.isArray(node.children) ? node.children : [];
    var summaryMembers = Array.isArray(node.summary_members) ? node.summary_members : [];
    var isGroup = node.type === 'group';
    var isSolid = node.solid === true;
    var icons = ['📦', '📁', '🧱', '🧊'];
    var icon = icons[(isSolid ? 2 : 0) | (isGroup ? 1 : 0)];
    var childCount = !isSolid && Number(node.direct_child_count) > 0
      ? '<span class="tag-tree-child-count" title="' + escapeHtml(String(node.direct_child_count)) +
        ' direct child entities">' + escapeHtml(String(node.direct_child_count)) + '</span>'
      : '';
    var definition = node.definition_name
      ? '<span class="tag-tree-definition">of ' + escapeHtml(node.definition_name) + '</span>'
      : '';
    var tag = node.tag
      ? '<span class="tag-tree-actions">' + tagBadgeMarkup(node.tag, 'tag-tree-tag-badge') + '</span>'
      : '';
    var selectionPaths = Array.isArray(node.persistent_id_paths)
      ? node.persistent_id_paths.filter(Boolean)
      : [];
    var selectionAttribute = selectionPaths.length
      ? ' data-selection-paths="' + escapeHtml(selectionPaths.join('|')) + '"'
      : '';
    var firstSummaryMember = summaryMembers.length > 1 ? summaryMembers[0] : null;
    var firstSummaryPaths = firstSummaryMember && Array.isArray(firstSummaryMember.persistent_id_paths)
      ? firstSummaryMember.persistent_id_paths.filter(Boolean)
      : [];
    var summaryAttributes = firstSummaryMember
      ? ' data-summary-collapsed-name="' + escapeHtml(node.display_name || node.name || '') + '"' +
        ' data-summary-collapsed-paths="' + escapeHtml(selectionPaths.join('|')) + '"' +
        ' data-summary-first-name="' + escapeHtml(firstSummaryMember.display_name || firstSummaryMember.name || '') + '"' +
        ' data-summary-first-paths="' + escapeHtml(firstSummaryPaths.join('|')) + '"'
      : '';
    var disclosure = summaryMembers.length > 1
      ? '<button class="tag-tree-summary-toggle" type="button" aria-expanded="false" ' +
        'aria-label="묶인 요소 펼치기">▶</button>'
      : '<span class="tag-tree-indent" aria-hidden="true"></span>';
    var descendants = children.length
      ? '<ul>' + children.map(tagTreeNodeMarkup).join('') + '</ul>'
      : '';
    var summaryDescendants = summaryMembers.length > 1
      ? '<ul class="tag-tree-summary-members" hidden>' +
        summaryMembers.slice(1).map(tagTreeNodeMarkup).join('') + '</ul>'
      : '';

    return [
      '<li>',
      '<div class="tag-tree-row', node.locked ? ' locked-row' : '',
      node.problem ? ' problem-row' : '', '"', selectionAttribute, summaryAttributes, '>',
      disclosure,
      '<span class="tag-tree-icon" aria-hidden="true">', icon, '</span>',
      '<span class="tag-tree-name" title="', escapeHtml(node.display_name || node.name || ''), '">',
      escapeHtml(node.display_name || node.name || ''), '</span>',
      childCount,
      definition,
      tag,
      '</div>',
      descendants,
      summaryDescendants,
      '</li>'
    ].join('');
  }

  function renderTagTreeSelection(payload) {
    if (elements.tagTreeModal.hidden) return;
    if (payload && payload.ok) {
      elements.tagTreeSelectionMessage.textContent = '';
      return;
    }

    elements.tagTreeSelectionMessage.textContent = payload && payload.message
      ? payload.message
      : 'Entity를 선택할 수 없습니다.';
  }

  function requestGroupPicker(role, returnFocus) {
    groupPickerRole = role;
    groupPickerReturnFocus = returnFocus || document.activeElement;
    elements.groupPickerError.textContent = '';
    global.sketchup.groupTargetOptions(role, activeInspectionType);
  }

  function receiveGroupTargetOptions(payload) {
    var role = payload && payload.role ? payload.role : groupPickerRole;
    if (role) groupPickerRole = role;

    var config = inspectionTypes[role];
    elements.groupPickerTitle.textContent = (config ? config.label : 'Group') + ' 그룹 선택';

    var options = payload && Array.isArray(payload.options) ? payload.options : [];
    elements.groupPickerOptions.innerHTML = options.length ? options.map(function (option) {
      return [
        '<button class="group-picker-option ', option.selected ? 'selected' : '',
        '" type="button" data-group-id="', escapeHtml(option.id), '">',
        '<span>', escapeHtml(option.name), '</span>',
        '<span class="group-picker-option-status">', option.selected ? '선택됨' : '', '</span>',
        '</button>'
      ].join('');
    }).join('') : '<div class="group-picker-empty">최상위 Group이 없습니다.</div>';

    elements.groupPickerError.textContent =
      payload && payload.ok === false ? (payload.message || 'Group 목록을 확인할 수 없습니다.') : '';
    elements.groupPickerClear.disabled = !options.some(function (option) {
      return option.selected;
    });
    elements.groupPickerModal.hidden = false;
    updateModalState();

    var first = elements.groupPickerOptions.querySelector('.group-picker-option.selected') ||
      elements.groupPickerOptions.querySelector('.group-picker-option');
    (first || elements.groupPickerClose).focus();
  }

  function receiveGroupTargetSelection(payload) {
    if (!payload || !payload.ok) {
      elements.groupPickerError.textContent =
        payload && payload.message ? payload.message : 'Group을 지정할 수 없습니다.';
      return;
    }

    closeGroupPicker();
    renderSelection(payload);
  }

  function closeGroupPicker() {
    if (elements.groupPickerModal.hidden) return;

    elements.groupPickerModal.hidden = true;
    updateModalState();
    var returnFocus = groupPickerReturnFocus;
    groupPickerRole = null;
    groupPickerReturnFocus = null;
    if (returnFocus && returnFocus.isConnected &&
        elements.resultsModal.hidden && elements.inheritanceModal.hidden) {
      returnFocus.focus();
    }
  }

  function setOverallStatus(text, state) {
    elements.overallStatus.className = 'status' + (state ? ' ' + state : '');
    elements.overallStatus.innerHTML = '<i aria-hidden="true"></i>' + escapeHtml(text);
  }

  function applyInspectionType(type) {
    var config = inspectionTypes[type] || inspectionTypes.modeling;
    activeInspectionType = inspectionTypes[type] ? type : 'modeling';
    elements.workspaceEyebrow.textContent = config.eyebrow;
    elements.workspaceTitle.textContent = config.title + ' 결과';
    elements.workspaceDescription.textContent = config.description;
    elements.placeholderTitle.textContent = config.placeholderTitle;
    elements.progressBar.setAttribute('aria-label', config.label + ' 점검 진행률');
    updateResultButtons();
    updateRuleVisibility();
    updateInspectionOptions();
  }

  function switchInspectionType(type) {
    if (inspectionRunning || !inspectionTypes[type] || type === activeInspectionType) return;

    restoreFocusIfActive();
    activeInspectionType = type;
    progressRules = [];
    applyInspectionType(type);
    if (inspectionResults[type]) {
      renderInspection(inspectionResults[type]);
    } else {
      resetResults();
      setOverallStatus(roleReady(type) ? '점검 가능' : '대상 필요', roleReady(type) ? 'ready' : '');
    }
    updateInspectionOptions();
  }

  function resetResults() {
    elements.results.hidden = true;
    elements.placeholder.hidden = false;
    elements.ruleList.innerHTML = '';
  }

  function renderSelection(payload) {
    elements.resultsActionMessage.textContent = '';
    if (payload.model_filename != null) {
      elements.modelFilename.textContent = payload.model_filename;
      elements.modelFilename.title = payload.model_filename;
    }
    if (elements.buildingType && !elements.buildingType.value && payload.building_type) {
      elements.buildingType.value = payload.building_type;
    }
    if (payload.inspection_type && inspectionTypes[payload.inspection_type]) {
      applyInspectionType(payload.inspection_type);
    }
    focusActive = false;
    inspectionRunning = false;
    progressRules = [];
    inspectionQueue = [];
    inspectionRunStarting = false;
    inspectionPreflightPending = false;
    inspectionPreparationRequestId = null;
    inspectionBatchStarted = false;
    inspectionRuleQueue = {};
    inspectionResults = {};
    resetRuleProgress();
    var previousTargets = targetSelections;
    targetSelections = payload.targets || {};
    elements.targetChecks.forEach(function (input) {
      if (input.value === 'unused') {
        input.disabled = false;
        return;
      }
      var target = targetSelections[input.value];
      var name = document.getElementById('target-name-' + input.value);
      var newlyAssigned = !!target && !previousTargets[input.value];
      input.disabled = !target;
      if (!target) input.checked = false;
      else if (newlyAssigned) input.checked = true;
      name.textContent = target ? target.name : '미지정';
      name.title = target ? target.name : '';
      name.classList.toggle('invalid', !target);
    });
    setTargetControlsDisabled(false);
    setOptionControlsDisabled(false);
    resetResults();
    elements.selectionMessage.classList.toggle('success', !!payload.captured_role);
    updateInspectionOptions();
    elements.selectionMessage.textContent = payload.message || '';
    setOverallStatus(roleReady(activeInspectionType) ? '점검 가능' : '대상 필요',
      roleReady(activeInspectionType) ? 'ready' : '');
  }

  function renderInspection(payload) {
    focusActive = false;
    inspectionRunning = false;
    inspectionPreflightPending = false;
    inspectionPreparationRequestId = null;
    progressRules = [];
    elements.progress.hidden = true;
    setTargetControlsDisabled(false);
    setOptionControlsDisabled(false);
    elements.selectionMessage.classList.remove('success');
    elements.inspect.disabled = false;
    elements.inspect.textContent = '다시 점검';
    elements.cancelInspection.hidden = true;
    elements.cancelInspection.disabled = false;
    elements.cancelInspection.textContent = '검사 취소';

    if (!payload.ok) {
      inspectionQueue = [];
      inspectionRunStarting = false;
      if (payload.targets) renderSelection(payload);
      else resetResults();
      elements.selectionMessage.textContent = payload.message || '점검을 완료하지 못했습니다.';
      elements.resultsActionMessage.textContent = elements.selectionMessage.textContent;
      elements.resultsActionMessage.classList.remove('success');
      setOverallStatus('점검 오류', 'fail');
      updateInspectionOptions();
      return;
    }

    elements.selectionMessage.textContent = '';
    elements.resultsActionMessage.textContent = '';
    inspectionResults[activeInspectionType] = payload;
    updateResultButtons();
    elements.placeholder.hidden = true;
    elements.results.hidden = false;
    var warningOnly = !payload.cancelled && Number(payload.error_count || 0) === 0 &&
      Number(payload.warning_count || 0) > 0;
    elements.summaryStatus.textContent = payload.cancelled ? '취소됨' :
      (warningOnly ? '경고' : (payload.passed ? '통과' : '확인 필요'));
    elements.summaryStatus.className = payload.cancelled ? 'cancelled' :
      (warningOnly ? 'warning' : (payload.passed ? 'pass' : 'fail'));
    elements.summaryCount.textContent = String(payload.issue_count);
    elements.summaryRoot.textContent = payload.root.name;
    elements.summaryRoot.title = payload.root.name;
    elements.ruleList.innerHTML = rulesMarkup(payload.rules);
    setOverallStatus(
      payload.cancelled ? '검사 취소됨' :
        (warningOnly ? '경고 확인' : (payload.passed ? '통과' : '확인 필요')),
      payload.cancelled ? 'cancelled' :
        (warningOnly ? 'warning' : (payload.passed ? 'pass' : 'fail'))
    );

    bindRuleToggles();
    restoreResultExpansionState();
    bindMaterialActions();
    updateInspectionOptions();
  }

  function renderInspectionStart(payload) {
    inspectionPreflightPending = false;
    inspectionPreparationRequestId = null;
    if (!inspectionBatchStarted) {
      inspectionResults = {};
      inspectionBatchStarted = true;
      updateResultButtons();
      resetResults();
      resetRuleProgress();
    }
    if (payload.inspection_type && inspectionTypes[payload.inspection_type]) {
      applyInspectionType(payload.inspection_type);
    }
    focusActive = false;
    inspectionRunning = true;
    progressRules = [];
    elements.selectionMessage.textContent = '';
    elements.resultsActionMessage.textContent = '';
    elements.selectionMessage.classList.remove('success');
    elements.inspect.disabled = true;
    elements.inspect.textContent = '점검 중...';
    elements.cancelInspection.hidden = false;
    elements.cancelInspection.disabled = false;
    elements.cancelInspection.textContent = '검사 취소';
    setTargetControlsDisabled(true);
    setOptionControlsDisabled(true);
    elements.placeholder.hidden = true;
    elements.results.hidden = false;
    elements.summaryStatus.textContent = '점검 중';
    elements.summaryStatus.className = '';
    elements.summaryCount.textContent = '0';
    elements.summaryRoot.textContent = payload.root.name;
    elements.summaryRoot.title = payload.root.name;
    elements.ruleList.innerHTML = '';
    elements.progress.hidden = false;
    var selected = payload.selected_rule_ids || [];
    var progressLabel = '점검 준비 완료 · 선택 항목 ' + String(selected.length) + '개';
    if (selected.indexOf('reversed_face') !== -1) {
      progressLabel += ' · 말단 Solid ' + String(payload.solid_count) + '개';
    }
    if (selected.indexOf('solid_overlap') !== -1) {
      var overlapScopeLabel = payload.overlap_scope === 'visible' ? '표시된 Solid만' : '전체';
      progressLabel += ' · ' + overlapScopeLabel + ' · Overlap 후보 ' +
        String(payload.overlap_pair_count) + '쌍';
    }
    if (selected.indexOf('rm_modeling_overlap') !== -1) {
      var buildingLabel = payload.building_type === 'public' ? '공공기관' : '지하철';
      progressLabel += ' · ' + buildingLabel + ' · RM↔Modeling 후보 ' +
        String(payload.rm_modeling_overlap_pair_count || 0) + '쌍';
    }
    updateProgress(0, payload.total, progressLabel);
    prepareRuleProgress(payload.inspection_type || activeInspectionType, selected, payload);
    setOverallStatus('점검 중', 'running');
  }

  function renderInspectionProgress(payload) {
    if (!payload.ok) {
      inspectionRunning = false;
      inspectionQueue = [];
      inspectionRunStarting = false;
      elements.inspect.disabled = false;
      elements.inspect.textContent = '다시 점검';
      elements.cancelInspection.hidden = true;
      setTargetControlsDisabled(false);
      setOptionControlsDisabled(false);
      updateInspectionOptions();
      elements.progress.hidden = true;
      elements.selectionMessage.classList.remove('success');
      elements.selectionMessage.textContent = payload.message || '점검을 완료하지 못했습니다.';
      elements.resultsActionMessage.textContent = elements.selectionMessage.textContent;
      elements.resultsActionMessage.classList.remove('success');
      elements.summaryStatus.textContent = '오류';
      elements.summaryStatus.className = 'fail';
      setOverallStatus('점검 오류', 'fail');
      return;
    }

    updateProgress(
      payload.current,
      payload.total,
      payload.label,
      payload.stage_current,
      payload.stage_total
    );
    updateRuleProgress(activeInspectionType, payload);
    elements.summaryCount.textContent = String(payload.issue_count);

    if (payload.rule) {
      progressRules.push(payload.rule);
      elements.ruleList.innerHTML = rulesMarkup(progressRules);
      bindRuleToggles();
      restoreResultExpansionState();
    }

    if (payload.completed && payload.inspection) {
      renderInspection(payload.inspection);
      if (inspectionQueue.length) runNextInspection();
    }
  }

  function updateProgress(current, total, label, detailCurrent, detailTotal) {
    var safeTotal = Math.max(Number(total) || 0, 1);
    var percent = Math.max(0, Math.min(100, Math.round((Number(current) / safeTotal) * 100)));
    elements.progressLabel.textContent = label || '점검 중';
    elements.progressValue.textContent = String(percent) + '%';

    var hasStageDetail = detailCurrent !== undefined && detailCurrent !== null &&
      detailTotal !== undefined && detailTotal !== null;
    elements.progressDetail.textContent = hasStageDetail
      ? String(detailCurrent) + ' / ' + String(detailTotal)
      : String(current) + ' / ' + String(total);

    elements.progressFill.style.width = String(percent) + '%';
    elements.progressBar.setAttribute('aria-valuenow', String(percent));
  }

  function ruleProgressRow(type, ruleId) {
    var card = document.querySelector('[data-card-type="' + type + '"]');
    if (!card) return null;

    var input = Array.prototype.find.call(
      card.querySelectorAll('[data-inspection-rule]'),
      function (candidate) { return candidate.value === ruleId; }
    );
    return input ? input.closest('.inspection-option') : null;
  }

  function ruleProgressDetailTotal(payload, ruleId) {
    if (ruleId === 'reversed_face') {
      return Math.max(0, Number(payload.solid_count) || 0);
    }
    if (ruleId === 'solid_overlap') {
      return Math.max(0, Number(payload.overlap_pair_count) || 0);
    }
    if (ruleId === 'rm_modeling_overlap') {
      return Math.max(0, Number(payload.rm_modeling_overlap_pair_count) || 0);
    }
    return null;
  }

  function clearRuleProgressDetail(row) {
    row.classList.remove('has-rule-progress-detail');
    var detail = row.querySelector('.rule-progress-detail');
    if (detail) detail.remove();
  }

  function prepareRuleProgress(type, ruleIds, payload) {
    Array.prototype.forEach.call(
      document.querySelectorAll('[data-card-type="' + type + '"] .inspection-option'),
      function (row) {
        row.classList.remove('rule-progress', 'active', 'complete', 'progress-pass', 'progress-warning');
        row.style.removeProperty('--rule-progress');
        clearRuleProgressDetail(row);
      }
    );

    (ruleIds || []).forEach(function (ruleId) {
      var row = ruleProgressRow(type, ruleId);
      if (!row) return;
      row.classList.add('rule-progress');
      row.style.setProperty('--rule-progress', '0%');

      var detailTotal = ruleProgressDetailTotal(payload || {}, ruleId);
      if (detailTotal === null) return;

      var detail = document.createElement('span');
      detail.className = 'rule-progress-detail';
      detail.setAttribute('data-total', String(detailTotal));
      detail.textContent = '0 / ' + String(detailTotal);
      row.classList.add('has-rule-progress-detail');
      row.appendChild(detail);
    });

    var first = ruleIds && ruleIds.length ? ruleProgressRow(type, ruleIds[0]) : null;
    if (first) first.classList.add('active');
  }

  function updateRuleProgress(type, payload) {
    if (!payload.rule_id) return;

    var row = ruleProgressRow(type, payload.rule_id);
    if (!row) return;

    var total = Math.max(Number(payload.rule_total) || 0, 1);
    var current = Math.max(0, Math.min(total, Number(payload.rule_current) || 0));
    var suppliedProgress = Number(payload.rule_progress);
    var progressRatio = Number.isFinite(suppliedProgress)
      ? Math.max(0, Math.min(1, suppliedProgress))
      : current / total;
    var complete = progressRatio >= 1;
    var ruleCount = payload.rule ? Number(payload.rule.count) : NaN;
    var passed = complete && Number.isFinite(ruleCount) && ruleCount === 0;
    var warning = complete && Number.isFinite(ruleCount) && ruleCount > 0;

    row.classList.add('rule-progress');
    row.classList.toggle('active', !complete);
    row.classList.toggle('complete', complete);
    row.classList.toggle('progress-pass', passed);
    row.classList.toggle('progress-warning', warning);
    row.style.setProperty('--rule-progress', String(progressRatio * 100) + '%');

    var detail = row.querySelector('.rule-progress-detail');
    if (detail && !complete) {
      var hasStageDetail = payload.stage_current !== undefined && payload.stage_current !== null &&
        payload.stage_total !== undefined && payload.stage_total !== null;
      var detailTotal = hasStageDetail
        ? Math.max(0, Number(payload.stage_total) || 0)
        : Math.max(0, Number(detail.getAttribute('data-total')) || 0);
      var detailCurrent = hasStageDetail
        ? Math.max(0, Math.min(detailTotal, Number(payload.stage_current) || 0))
        : (detailTotal === 0
          ? 0
          : Math.max(0, Math.min(detailTotal, Number(payload.rule_current) || 0)));

      if (hasStageDetail) detail.setAttribute('data-total', String(detailTotal));
      detail.textContent = String(detailCurrent) + ' / ' + String(detailTotal);
    }

    if (complete) {
      clearRuleProgressDetail(row);
      activateNextRuleProgress(type, payload.rule_id);
    }
  }

  function activateNextRuleProgress(type, completedRuleId) {
    var rules = selectedRuleIds(type);
    var index = rules.indexOf(completedRuleId);
    if (index < 0 || index + 1 >= rules.length) return;

    var next = ruleProgressRow(type, rules[index + 1]);
    if (next && !next.classList.contains('complete')) next.classList.add('active');
  }

  function resetRuleProgress() {
    document.querySelectorAll('.inspection-option.rule-progress').forEach(function (row) {
      row.classList.remove('rule-progress', 'active', 'complete', 'progress-pass', 'progress-warning');
      row.style.removeProperty('--rule-progress');
      clearRuleProgressDetail(row);
    });
  }

  function selectedRuleIds(type) {
    var inspectionType = type || activeInspectionType;
    if (inspectionType === 'unused') {
      return inspectionTypeSelected('unused') ? ['unused_items'] : [];
    }
    return elements.inspectionRuleInputs.filter(function (input) {
      return ruleAppliesToType(input, inspectionType) && input.checked && !input.disabled;
    }).map(function (input) {
      return input.value;
    });
  }

  function ruleAppliesToType(input, type) {
    var card = input.closest('[data-card-type]');
    return !!card && card.getAttribute('data-card-type') === type;
  }

  function roleReady(type) {
    if (type === 'unused') return true;
    return !!targetSelections[type];
  }

  function inspectionTypeSelected(type) {
    return elements.targetChecks.some(function (input) {
      return input.value === type && input.checked;
    });
  }

  function selectedInspectionTypes() {
    return elements.targetChecks.filter(function (input) {
      return input.checked && !input.disabled;
    }).map(function (input) {
      return input.value;
    });
  }

  function updateResultButtons() {
    elements.inspectionNavItems.forEach(function (button) {
      var type = button.getAttribute('data-inspection-type');
      var result = roleReady(type) ? inspectionResults[type] : null;
      var hasResult = !!result;
      var hasWarnings = hasResult && Number(result.warning_count || 0) > 0;
      var passed = hasResult && result.passed === true && !hasWarnings;
      var needsAttention = hasResult && !passed;
      var available = !inspectionRunning && hasResult;
      var active = available && type === activeInspectionType;
      var card = button.closest('.inspection-type-card');

      if (card) {
        card.classList.toggle('has-result', hasResult);
        card.classList.toggle('result-pass', passed);
        card.classList.toggle('result-warning', needsAttention);
      }

      button.disabled = !available;
      button.classList.toggle('has-result', hasResult);
      button.classList.toggle('result-pass', passed);
      button.classList.toggle('result-warning', needsAttention);
      button.classList.toggle('active', active);
      button.setAttribute('aria-pressed', String(active));
      button.title = available ? '검사 결과 열기' :
        (roleReady(type) ? '점검을 실행하면 결과를 볼 수 있습니다.' : '먼저 Group을 지정하세요.');
    });
  }

  function setTargetControlsDisabled(disabled) {
    elements.targetCaptureButtons.forEach(function (button) {
      button.disabled = disabled;
    });
    updateResultButtons();
    elements.targetChecks.forEach(function (input) {
      input.disabled = disabled || (input.value !== 'unused' && !targetSelections[input.value]);
    });
  }

  function runNextInspection() {
    var type = inspectionQueue.shift();
    if (!type) return;
    var ruleIds = inspectionRuleQueue[type] || selectedRuleIds(type);
    var resetSession = inspectionRunStarting;
    inspectionRunStarting = false;

    inspectionPreflightPending = true;
    setTargetControlsDisabled(true);
    setOptionControlsDisabled(true);
    elements.inspect.disabled = true;
    elements.inspect.textContent = '준비 확인 중...';
    global.sketchup.runModelingInspection(
      ruleIds,
      type,
      overlapScopeForType(type),
      buildingTypeFor(type),
      resetSession
    );
  }

  function renderInspectionPreparationPreflight(payload) {
    if (!inspectionPreflightPending || !payload || !payload.ok ||
        !payload.preflight || !payload.preflight.required) return;

    inspectionPreparationRequestId = payload.request_id;
    var preparation = payload.preflight;
    var groups = Array.isArray(preparation.candidate_groups) ? preparation.candidate_groups : [];
    var reasons = [];
    if (preparation.requires_unique) reasons.push('공유 Definition 고유화');
    if (preparation.requires_normalization) reasons.push('Solid Group Scale/Shear/Reflection 정규화');
    elements.preparationTypes.textContent = '필요한 준비 작업: ' + reasons.join(', ');

    var count = Number(preparation.candidate_group_count) || groups.length;
    elements.preparationCounts.textContent = preparation.counts_exact
      ? '변경 후보 Group ' + count + '개'
      : '현재 변경 후보 Group ' + count + '개 · 고유화 과정에서 실제 대상 및 변경 건수는 달라질 수 있습니다.';
    elements.preparationGroups.textContent = '';
    groups.slice(0, 20).forEach(function (group) {
      var item = document.createElement('li');
      var types = [];
      if (group.requires_unique) types.push('Definition 고유화');
      if (group.requires_normalization) types.push('Scale 정규화');
      item.textContent = String(group.path || group.persistent_id_path || group.entity_id || 'Group') +
        ' — ' + types.join(' / ');
      elements.preparationGroups.appendChild(item);
    });
    if (groups.length > 20) {
      var remaining = document.createElement('li');
      remaining.textContent = '외 ' + String(groups.length - 20) + '개 후보';
      elements.preparationGroups.appendChild(remaining);
    }

    elements.preparationModal.hidden = false;
    updateModalState();
    elements.preparationCancel.focus();
  }

  function closeInspectionPreparationModal() {
    elements.preparationModal.hidden = true;
    updateModalState();
  }

  function cancelInspectionPreparation() {
    if (!inspectionPreflightPending) return;

    var requestId = inspectionPreparationRequestId;
    inspectionPreparationRequestId = null;
    inspectionPreflightPending = false;
    inspectionQueue = [];
    inspectionRuleQueue = {};
    inspectionRunStarting = false;
    closeInspectionPreparationModal();
    setTargetControlsDisabled(false);
    setOptionControlsDisabled(false);
    updateInspectionOptions();
    elements.inspect.textContent = Object.keys(inspectionResults).length ? '다시 점검' : '점검 실행';
    if (requestId != null) global.sketchup.cancelInspectionPreparation(requestId);
  }

  function confirmInspectionPreparation() {
    if (!inspectionPreflightPending || inspectionPreparationRequestId == null) return;

    var requestId = inspectionPreparationRequestId;
    inspectionPreparationRequestId = null;
    closeInspectionPreparationModal();
    global.sketchup.confirmInspectionPreparation(requestId);
  }

  function renderInspectionPreparationError(payload) {
    cancelInspectionPreparation();
    var message = payload && payload.message ? payload.message : '검사 준비 사전 확인에 실패했습니다.';
    elements.selectionMessage.classList.remove('success');
    elements.selectionMessage.textContent = message;
    elements.resultsActionMessage.textContent = message;
    elements.resultsActionMessage.classList.remove('success');
    setOverallStatus('검사 준비 오류', 'fail');
  }

  function cancelledInspection(type, ruleIds) {
    var target = targetSelections[type] || { name: '-', entity_id: null };
    var rules = (ruleIds || []).map(function (ruleId) {
      var row = ruleProgressRow(type, ruleId);
      var title = row ? row.querySelector('strong') : null;
      var description = row ? row.querySelector('small') : null;
      var rule = {
        id: ruleId,
        title: title ? title.textContent : ruleId,
        description: description ? description.textContent : '',
        status: 'cancelled',
        count: 0,
        truncated: false,
        show_details: false,
        items: []
      };
      if (ruleId === 'rm_modeling_overlap') {
        rule.severity_groups = [
          { id: 'rm_modeling_overlap_error', title: 'Modeling과 겹침 검사 · Error', description: '', severity: 'error', count: 0, items: [] },
          { id: 'rm_modeling_overlap_warning', title: 'Modeling과 겹침 검사 · Warning', description: '', severity: 'warning', count: 0, items: [] }
        ];
      }
      return rule;
    });
    return {
      ok: true,
      cancelled: true,
      passed: false,
      root: target,
      issue_count: 0,
      rules: rules
    };
  }

  function renderInspectionCancelled(payload) {
    if (!payload || !payload.ok || !payload.inspection) {
      renderInspection(payload || { ok: false, message: '검사를 취소하지 못했습니다.' });
      return;
    }

    var cancelledType = payload.inspection_type || activeInspectionType;
    var pendingTypes = inspectionQueue.slice();
    inspectionQueue = [];
    inspectionRunStarting = false;
    pendingTypes.forEach(function (type) {
      inspectionResults[type] = cancelledInspection(type, inspectionRuleQueue[type]);
    });
    activeInspectionType = cancelledType;
    renderInspection(payload.inspection);
    elements.selectionMessage.textContent = '검사를 취소했습니다. 완료된 단계까지의 결과만 표시합니다.';
    elements.selectionMessage.classList.remove('success');
    elements.resultsActionMessage.textContent = elements.selectionMessage.textContent;
    elements.resultsActionMessage.classList.remove('success');
    updateResultButtons();
  }

  function buildingTypeFor(type) {
    return (type === 'modeling' || type === 'rm') && elements.buildingType
      ? elements.buildingType.value
      : '';
  }

  function overlapScopeForType(type) {
    var card = document.querySelector('[data-card-type="' + type + '"]');
    var scope = card ? card.querySelector('.inspection-scope-select') : null;
    return scope ? scope.value : 'all';
  }

  function updateRuleVisibility() {
    setOptionControlsDisabled(inspectionRunning || inspectionPreflightPending);
  }

  function updateModelingDependentDescriptions() {
    [
      document.getElementById('rm-modeling-overlap-warning'),
      document.getElementById('bounding-box-model-bounds-warning')
    ].forEach(function (warning) {
      if (!warning) return;
      warning.hidden = !!targetSelections.modeling;
    });
  }

  function focusBuildingType() {
    if (!elements.buildingType || elements.buildingType.disabled) return;
    elements.buildingType.classList.add('selection-required');
    elements.buildingType.focus();
    if (typeof elements.buildingType.showPicker === 'function') {
      try {
        elements.buildingType.showPicker();
      } catch (_error) {
        // Focus remains as a fallback in hosts that reject programmatic pickers.
      }
    }
  }

  function inspectionNeedsBuildingType(type, selected) {
    var ruleIds = selected || selectedRuleIds(type);
    if (type !== 'modeling' && type !== 'rm') return false;
    return ruleIds.indexOf('tag') !== -1 ||
      (type === 'rm' && (
        ruleIds.indexOf('rm_modeling_overlap') !== -1 ||
        ruleIds.indexOf('door_contact') !== -1
      ));
  }

  function updateInspectionOptions() {
    setOptionControlsDisabled(inspectionRunning || inspectionPreflightPending);
    elements.inspectionOptionCounts.forEach(function (count) {
      var type = count.getAttribute('data-option-count');
      var available = elements.inspectionRuleInputs.filter(function (input) {
        return ruleAppliesToType(input, type);
      }).length;
      count.textContent = String(selectedRuleIds(type).length) + ' / ' + String(available) + '개 선택';
    });
    var chosenTypes = selectedInspectionTypes();
    var missingBuildingType = false;
    var runnableExceptBuildingType = chosenTypes.length > 0 && chosenTypes.every(function (type) {
      var selected = selectedRuleIds(type);
      if (!roleReady(type) || selected.length === 0) return false;
      if (type === 'rm' && selected.indexOf('rm_modeling_overlap') !== -1) {
        if (!targetSelections.modeling) return false;
      }
      if (inspectionNeedsBuildingType(type, selected) && !buildingTypeFor(type)) missingBuildingType = true;
      if (type === 'bounding_box' && selected.indexOf('bounding_box_model_bounds') !== -1) {
        return !!targetSelections.modeling;
      }
      return true;
    });
    var promptForBuildingType = !inspectionRunning && !inspectionPreflightPending &&
      runnableExceptBuildingType && missingBuildingType;
    var runnable = runnableExceptBuildingType && !missingBuildingType;
    elements.inspect.disabled = inspectionRunning || inspectionPreflightPending ||
      (!runnable && !promptForBuildingType);
    elements.inspect.classList.toggle('selection-required', promptForBuildingType);
    elements.inspect.setAttribute('aria-disabled', String(!runnable));
    updateOverlapScopeControl();
    updateBuildingTypeControl();
  }

  function setOptionControlsDisabled(disabled) {
    elements.inspectionRuleInputs.forEach(function (input) {
      var card = input.closest('[data-card-type]');
      var type = card.getAttribute('data-card-type');
      var requiresModeling = input.value === 'rm_modeling_overlap' ||
        input.value === 'bounding_box_model_bounds';
      input.disabled = disabled || !roleReady(type) || !inspectionTypeSelected(type) ||
        (requiresModeling && !targetSelections.modeling);
    });
    updateModelingDependentDescriptions();
    updateOverlapScopeControl();
    updateBuildingTypeControl();
  }

  function updateBuildingTypeControl() {
    if (!elements.buildingType) return;
    var required = selectedInspectionTypes().some(function (type) {
      return inspectionNeedsBuildingType(type);
    });
    elements.buildingType.disabled = inspectionRunning || inspectionPreflightPending || !required;
    if (elements.buildingType.value) {
      elements.buildingType.classList.remove('selection-required');
    }
  }

  function updateOverlapScopeControl() {
    elements.solidOverlapScopes.forEach(function (scope) {
      var card = scope.closest('[data-card-type]');
      var overlapRule = card.querySelector('input[value="solid_overlap"]');
      var type = card.getAttribute('data-card-type');
      scope.disabled = inspectionRunning || inspectionPreflightPending ||
        !roleReady(type) || !inspectionTypeSelected(type) ||
        !overlapRule.checked;
    });
  }

  function rulesMarkup(rules) {
    var cards = [];
    (rules || []).forEach(function (rule) {
      if (!Array.isArray(rule.severity_groups)) {
        cards.push(rule);
        return;
      }

      rule.severity_groups.forEach(function (group) {
        var card = {};
        Object.keys(group).forEach(function (key) { card[key] = group[key]; });
        card.status = rule.status;
        cards.push(card);
      });
    });
    return cards.map(ruleMarkup).join('');
  }

  function ruleMarkup(rule) {
    var cancelled = rule.status === 'cancelled';
    var passed = !cancelled && rule.count === 0;
    var warning = !cancelled && rule.count > 0 && (
      rule.severity === 'warning' ||
      (Number(rule.warning_count || 0) > 0 && Number(rule.error_count || 0) === 0)
    );
    var hasChecks = Array.isArray(rule.checks);
    var details = hasChecks
      ? '<div class="material-check-list">' + rule.checks.map(materialCheckMarkup).join('') + '</div>'
      : issueListMarkup(rule, passed);
    var collapsible = hasChecks || details !== '';
    var stateClass = cancelled ? 'cancelled' : (warning ? 'warning' : (passed ? 'pass' : 'fail'));
    var stateIcon = cancelled ? '&#8212;' : (warning ? '&#9888;' : (passed ? '&#10003;' : '!'));
    var stateLabel = cancelled ? '취소됨' : (passed ? '통과' : escapeHtml(String(rule.count)) + '건');

    return [
      '<article class="rule-card ', stateClass, '">',
      '<div class="rule-header-row">',
      '<button class="rule-header" type="button" aria-expanded="true" data-collapse-key="rule:',
      escapeHtml(rule.id), '"',
      collapsible ? '' : ' disabled', '>',
      '<span class="rule-icon" aria-hidden="true">', stateIcon, '</span>',
      '<span class="rule-title"><strong>', escapeHtml(rule.title), '</strong>',
      '<span>', escapeHtml(rule.description), '</span></span>',
      '<span class="rule-count">', stateLabel, '</span>',
      '</button>',
      ruleActions(rule, passed),
      '</div>',
      details,
      '</article>'
    ].join('');
  }

  function ruleActions(rule, passed) {
    if (passed || rule.status === 'cancelled' || rule.id !== 'reversed_face') return '';

    var disabled = inspectionRunning ? ' disabled' : '';
    return '<button id="reverse-all-reversed-faces-button" class="primary-button compact rule-action-button" data-card-action="true" type="button"' +
      disabled + '>면 일괄 뒤집기</button>';
  }

  function issueListMarkup(check, passed) {
    if (passed || check.show_details === false) return '';

    var items = check.items.map(issueMarkup).join('');
    var truncated = check.truncated
      ? '<p class="truncated-notice">상세 목록은 처음 200건만 표시됩니다. 총 항목 수에는 전체 항목이 포함됩니다.</p>'
      : '';

    return '<div class="issue-list">' + items + truncated + '</div>';
  }

  function materialCheckMarkup(check) {
    if (isUnusedItemsCheck(check)) return unusedItemsCheckMarkup(check);

    var passed = check.count === 0;
    if (passed && check.id.indexOf('door_contact_') === 0) return '';
    var warning = !passed && check.severity === 'warning';
    var details = check.id === 'edge_material' ? '' : issueListMarkup(check, passed);
    var collapsible = details !== '';

    return [
      '<section class="material-check ', passed ? 'pass' : (warning ? 'warning' : 'fail'), '">',
      '<div class="material-check-header">',
      '<button class="material-check-toggle" type="button" aria-expanded="true" data-collapse-key="check:',
      escapeHtml(check.id), '"',
      collapsible ? '' : ' disabled', '>',
      '<span class="material-check-icon" aria-hidden="true">', passed ? '&#10003;' : (warning ? '&#9888;' : '!'), '</span>',
      '<span class="material-check-title"><strong>', escapeHtml(check.title), '</strong>',
      '<span>', escapeHtml(check.description), '</span></span>',
      '</button>',
      materialCheckActions(check, passed),
      '</div>',
      details,
      '</section>'
    ].join('');
  }

  function isUnusedItemsCheck(check) {
    return [
      'orphan_definitions',
      'unused_materials',
      'unused_tags',
      'unused_environments',
      'unused_styles'
    ].indexOf(check.id) !== -1;
  }

  function unusedItemsCheckMarkup(check) {
    var passed = check.count === 0;
    var items = Array.isArray(check.items) ? check.items : [];
    var details = passed || check.bulk_only ? '' : '<div class="unused-item-list">' + items.map(function (item) {
      return unusedItemMarkup(check, item);
    }).join('') + '</div>';
    var action = '';
    if (!passed) {
      if (check.bulk_only) {
        action = '<button class="danger-button compact remove-unused-items-button" data-card-action="true" data-unused-kind="' +
          escapeHtml(check.id) + '" data-unused-bulk="true" type="button">전체 제거</button>';
      } else {
        action = '<label class="unused-select-all" data-card-action="true"><input type="checkbox" data-unused-select-all="' +
          escapeHtml(check.id) + '"><span>전체 선택</span></label>' +
          '<button class="danger-button compact remove-unused-items-button" data-card-action="true" data-unused-kind="' +
          escapeHtml(check.id) + '" type="button" disabled>선택 제거</button>';
      }
    }

    return [
      '<section class="material-check ', passed ? 'pass' : 'warning', '">',
      '<div class="material-check-header">',
      '<button class="material-check-toggle" type="button" aria-expanded="true" data-collapse-key="check:',
      escapeHtml(check.id), '"', details ? '' : ' disabled', '>',
      '<span class="material-check-icon" aria-hidden="true">', passed ? '&#10003;' : '&#9888;', '</span>',
      '<span class="material-check-title"><strong>', escapeHtml(check.title), '</strong>',
      '<span>', escapeHtml(check.description), '</span></span>',
      '</button>',
      '<span class="material-check-actions">', action,
      '<span class="material-check-count">', passed ? '통과' : escapeHtml(String(check.count)) + '건', '</span>',
      '</span>',
      '</div>',
      details,
      '</section>'
    ].join('');
  }

  function unusedItemMarkup(check, item) {
    var selectable = !check.bulk_only;
    var rowTag = selectable ? 'label' : 'div';
    return [
      '<', rowTag, ' class="unused-item-row">',
      selectable
        ? '<input type="checkbox" data-unused-item-kind="' + escapeHtml(check.id) + '" value="' + escapeHtml(item.id) + '">'
        : '<span aria-hidden="true">&#8226;</span>',
      '<span class="unused-item-name">', escapeHtml(item.name), '</span>',
      '<span class="unused-item-detail">', escapeHtml(item.detail || ''), '</span>',
      '</', rowTag, '>'
    ].join('');
  }

  function materialCheckActions(check, passed) {
    var button = '';
    var disabled = inspectionRunning ? ' disabled' : '';

    if (!passed && check.id === 'edge_material') {
      button = '<button id="remove-edge-materials-button" class="danger-button compact" data-card-action="true" type="button"' + disabled + '>재질 제거</button>';
    } else if (!passed && check.id === 'soft_edge') {
      button = '<button id="disable-soft-edges-button" class="primary-button compact" data-card-action="true" type="button"' + disabled + '>일괄 해제</button>';
    } else if (!passed && check.id === 'unnecessary_edge') {
      button = '<button id="remove-unnecessary-edges-button" class="danger-button compact" data-card-action="true" type="button"' + disabled + '>일괄 제거</button>';
    } else if (!passed && check.id.indexOf('door_contact_') === 0 &&
        Array.isArray(check.repairable_entity_ids) && check.repairable_entity_ids.length) {
      button = '<button class="primary-button compact attempt-door-adjacency-repair-button" data-card-action="true" data-entity-ids="' +
        escapeHtml(JSON.stringify(check.repairable_entity_ids.map(String))) + '" type="button"' + disabled + '>일괄 자동수정 시도</button>';
    } else if (!passed && check.id === 'disconnected_solid') {
      button = '<button id="split-all-disconnected-solids-button" class="primary-button compact" data-card-action="true" type="button"' + disabled + '>일괄 분리</button>';
    } else if (!passed && check.id === 'bounding_box_material') {
      button = '<button id="remove-bounding-box-materials-button" class="danger-button compact" data-card-action="true" type="button"' + disabled + '>재질 제거</button>';
    } else if (!passed && check.id === 'back_face_material') {
      button = '<button id="remove-all-back-materials-button" class="danger-button compact" data-card-action="true" type="button"' + disabled + '>재질 일괄 제거</button>';
    } else if (!passed && check.id === 'missing_back_face_material') {
      button = '<button id="copy-missing-back-materials-button" class="primary-button compact" data-card-action="true" type="button"' + disabled + '>앞면 재질과 동일하게</button>';
    } else if (!passed && check.id === 'group_material') {
      button = '<button id="inherit-all-group-materials-button" class="primary-button compact" data-card-action="true" type="button"' + disabled + '>재질 일괄 상속</button>';
    } else if (!passed && check.id === 'tag_merge_available') {
      button = '<button id="cleanup-all-tag-merges-button" class="primary-button compact" data-card-action="true" type="button"' + disabled + '>일괄 정리</button>';
    }

    return [
      '<span class="material-check-actions">',
      button,
      '<span class="material-check-count">', passed ? '통과' : escapeHtml(String(check.count)) + '건', '</span>',
      '</span>'
    ].join('');
  }

  function issueMarkup(issue) {
    var pairPaths = Array.isArray(issue.focus_pid_paths)
      ? issue.focus_pid_paths.filter(Boolean)
      : [];
    var focusable = isFocusableIssue(issue) && (issue.focus_pid_path || pairPaths.length > 1);
    var rowClass = 'issue-row' + (focusable ? ' focus-card' : '');
    var focusAttribute = '';
    var focusTitle = '';
    var tagTreeIssue = isTagIssue(issue);

    if (focusable && tagTreeIssue) {
      focusAttribute = ' data-focus-path="' + escapeHtml(issue.focus_pid_path) + '"';
      focusAttribute += ' data-tag-tree="true"';
      focusAttribute += ' data-tag-tree-mode="' + tagTreeMode(issue) + '"';
      focusTitle = '클릭하여 대상의 Tag Tree 구조 확인';
    } else if (focusable) {
      focusAttribute = focusOptionsAttribute(focusOptionsForIssue(issue));
      focusTitle = focusTitleForIssue(issue);
    }

    var pathMarkup = Array.isArray(issue.placements) && issue.placements.length > 1
      ? componentPlacementsMarkup(issue)
      : '<span class="issue-path">' + escapeHtml(issue.path) + '</span>';

    return [
      '<div class="', rowClass, '"', focusAttribute, focusTitle ? ' title="' + escapeHtml(focusTitle) + '"' : '', '>',
      '<span class="issue-type" title="', escapeHtml(issue.type), '">', escapeHtml(issueLabel(issue.code)), '</span>',
      '<span class="issue-message" title="텍스트를 선택하여 복사">',
      issueMessageMarkup(issue), '</span>',
      '<span class="issue-actions">', issueActionMarkup(issue), entityIdMarkup(issue), '</span>',
      pathMarkup,
      '</div>'
    ].join('');
  }

  function issueMessageMarkup(issue) {
    var remaining = String(issue.message || '');
    var badges = Array.isArray(issue.tag_badges)
      ? issue.tag_badges.filter(function (badge) { return badge && badge.name; })
      : [];
    if (!badges.length) return escapeHtml(remaining);

    badges.sort(function (first, second) {
      return String(second.name).length - String(first.name).length;
    });

    var markup = '';
    while (remaining) {
      var match = null;
      badges.forEach(function (badge) {
        var name = String(badge.name);
        var quotedNeedle = "'" + name + "'";
        var quotedIndex = remaining.indexOf(quotedNeedle);
        var rawIndex = remaining.indexOf(name);
        var index = quotedIndex !== -1 && (rawIndex === -1 || quotedIndex <= rawIndex)
          ? quotedIndex
          : rawIndex;
        var length = quotedIndex === index ? quotedNeedle.length : name.length;
        if (index === -1) return;
        if (!match || index < match.index || (index === match.index && length > match.length)) {
          match = { badge: badge, index: index, length: length };
        }
      });

      if (!match) {
        markup += escapeHtml(remaining);
        break;
      }

      markup += escapeHtml(remaining.slice(0, match.index));
      markup += tagBadgeMarkup(match.badge);
      remaining = remaining.slice(match.index + match.length);
    }
    return markup;
  }

  function tagBadgeMarkup(badge, className) {
    var color = safeTagColor(badge.color);
    var name = String(badge.name || '');
    return [
      '<span class="', escapeHtml(className || 'issue-tag-badge'), '" title="Tag: ', escapeHtml(name), '" style="background-color:',
      color, ';color:', tagBadgeTextColor(color), '">', escapeHtml(name), '</span>'
    ].join('');
  }

  function safeTagColor(value) {
    var channels = String(value || '').match(/\d+/g);
    if (!channels || channels.length < 3) return 'rgb(96,96,96)';
    channels = channels.slice(0, 3).map(function (channel) {
      return Math.max(0, Math.min(255, Number(channel) || 0));
    });
    return 'rgb(' + channels.join(',') + ')';
  }

  function tagBadgeTextColor(rgbColor) {
    var channels = rgbColor.match(/\d+/g);
    if (!channels) return '#fff';
    var luminance = 0.299 * Number(channels[0]) +
      0.587 * Number(channels[1]) +
      0.114 * Number(channels[2]);
    return luminance > 140 ? '#111' : '#fff';
  }

  function componentPlacementsMarkup(issue) {
    var visiblePlacements = issue.placements.slice(0, 25);
    var interactive = isFocusableIssue(issue) && !isTagIssue(issue);
    var placements = visiblePlacements.map(function (placement, index) {
      var content = [
        '<span class="component-placement-index">', escapeHtml(String(index + 1)), '</span>',
        '<span class="component-placement-path">', escapeHtml(placement.path), '</span>',
        '<span class="component-placement-id">ID ', escapeHtml(String(placement.entity_id)), '</span>'
      ].join('');
      if (!interactive) return '<div class="component-placement">' + content + '</div>';

      var options = focusOptionsForIssue(issue, placement.focus_pid_path || '');
      return [
        '<button class="component-placement" type="button"', focusOptionsAttribute(options), '>',
        content, '</button>'
      ].join('');
    }).join('');
    var total = Number(issue.instance_count || issue.placements.length);
    var truncated = total > 25
      ? '<span class="component-placement-overflow">...</span>'
      : '';

    return [
      '<details class="issue-path component-placement-dropdown" data-collapse-key="component:',
      escapeHtml(String(issue.entity_id)), '">',
      '<summary>배치 위치 총 ', escapeHtml(String(total)), '개</summary>',
      '<div class="component-placement-list">',
      placements,
      truncated,
      '</div>',
      '</details>'
    ].join('');
  }

  function focusOptionsAttribute(options) {
    return options
      ? ' data-focus-options="' + escapeHtml(JSON.stringify(options)) + '"'
      : '';
  }

  function persistentIdPathAtDepth(path, depth) {
    return String(path || '').split('.').filter(Boolean).slice(0, depth).join('.');
  }

  function focusOptionsForIssue(issue, placementPath) {
    var path = placementPath || issue.focus_pid_path || '';
    var pairPaths = Array.isArray(issue.focus_pid_paths)
      ? issue.focus_pid_paths.filter(Boolean)
      : [];
    if (issue.code === 'door_contact_excess' && pairPaths.length > 1) {
      return {
        visible_paths: pairPaths,
        hide_others: true,
        active_path: 'keep',
        view: 'iso',
        zoom: 'extents',
        projection: 'parallel'
      };
    }
    if (pairPaths.length > 1) {
      return {
        visible_paths: pairPaths,
        hide_others: true,
        active_path: 'keep',
        view: 'iso',
        zoom: 'extents',
        projection: 'parallel',
        xray: true,
        overlap: true
      };
    }
    if (!path || isTagIssue(issue)) return null;

    if (issue.code.indexOf('door_contact_') === 0) {
      return {
        visible_paths: [persistentIdPathAtDepth(path, 2)],
        selection_paths: [path],
        hide_others: true,
        active_path: 'selection_parent',
        view: 'top',
        zoom: 'selection',
        margin: 1.4,
        projection: 'parallel',
        reveal_visible_subtrees: true
      };
    }

    if (issue.code === 'reversed_face' || isGroupedEntityFocusIssue(issue)) {
      var entityIds = Array.isArray(issue.entity_ids) && issue.entity_ids.length
        ? issue.entity_ids.map(String)
        : [String(issue.entity_id)];
      return {
        visible_paths: [path],
        selection_entity_ids: entityIds,
        frame_paths: [path],
        hide_others: true,
        active_path: path,
        view: 'iso',
        zoom: 'extents',
        projection: 'parallel'
      };
    }

    return {
      visible_paths: [path],
      frame_paths: [path],
      hide_others: true,
      active_path: path,
      view: 'iso',
      zoom: 'extents',
      projection: 'parallel'
    };
  }

  function focusTitleForIssue(issue) {
    if (issue.code === 'door_contact_excess') return '클릭하여 해당 Door와 접하는 RM만 표시';
    if (issue.code.indexOf('door_contact_') === 0) return '클릭하여 해당 Door가 속한 층만 표시';
    if (issue.code === 'reversed_face') return '클릭하여 해당 Solid를 표시하고 뒤집힌 Face 선택';
    if (issue.code === 'solid_overlap' || issue.code.indexOf('rm_modeling_overlap_') === 0) {
      return '클릭하여 두 Solid와 겹침 영역을 X-Ray로 표시';
    }
    if (isGroupedEntityFocusIssue(issue)) return '클릭하여 소유 Group을 표시하고 오류 Entity 선택';
    return '클릭하여 해당 Entity만 표시';
  }

  function isGroupedEntityFocusIssue(issue) {
    return [
      'raw_geometry',
      'unpainted_front_face',
      'missing_back_face_material',
      'back_face_material'
    ].indexOf(issue.code) !== -1;
  }

  function isSolidGroupIssue(issue) {
    return [
      'non_solid_leaf',
      'disconnected_solid',
      'component',
      'tag_catalog_error',
      'tag_invalid',
      'tag_location',
      'tag_conflict',
      'tag_missing',
      'tag_merge_available'
    ].indexOf(issue.code) !== -1;
  }

  function isTagIssue(issue) {
    return [
      'tag_catalog_error',
      'tag_invalid',
      'tag_location',
      'tag_conflict',
      'tag_missing',
      'tag_merge_available'
    ].indexOf(issue.code) !== -1;
  }

  function tagTreeMode(issue) {
    if (issue.code === 'tag_conflict' &&
        String(issue.message || '').indexOf('권장 위치 태그') !== -1) {
      return 'children';
    }
    if (issue.code === 'tag_conflict' &&
        String(issue.message || '').indexOf('하위 Group의 태그가 서로 다릅니다') !== -1) {
      return 'children';
    }
    if (issue.code === 'tag_conflict') return 'siblings';
    if (issue.code === 'tag_merge_available') return 'children';
    if (issue.code === 'tag_missing' &&
        String(issue.message || '').indexOf('일부 하위 Group에만 태그가 적용되어') !== -1) {
      return 'children';
    }
    if (issue.code === 'tag_missing' &&
        String(issue.message || '') === '태그가 없습니다.') {
      return 'missing_children';
    }
    return 'path';
  }

  function isFocusableIssue(issue) {
    return [
      'non_solid_leaf',
      'disconnected_solid',
      'raw_geometry',
      'component',
      'unpainted_front_face',
      'missing_back_face_material',
      'back_face_material',
      'reversed_face',
      'tag_catalog_error',
      'tag_invalid',
      'tag_location',
      'tag_conflict',
      'tag_missing',
      'tag_merge_available',
      'door_contact_none',
      'door_contact_one_rm_one_face_set',
      'door_contact_one_rm_multiple_face_sets',
      'door_contact_excess',
      'solid_overlap',
      'rm_modeling_overlap_error',
      'rm_modeling_overlap_warning'
    ].indexOf(issue.code) !== -1;
  }

  function boundingBoxModelBoundsValid() {
    var result = inspectionResults.bounding_box;
    return !result || result.model_bounds_match !== false;
  }

  function issueActionMarkup(issue) {
    var disabled = inspectionRunning ? ' disabled' : '';

    if (issue.code === 'bounding_box_tag_missing') {
      return '<button id="assign-bounding-box-tag-button" class="primary-button compact" data-card-action="true" type="button"' + disabled + '>태그 생성·부여</button>';
    }

    if (issue.code === 'bounding_box_center_offset') {
      var allTargetsReady =
        !!targetSelections.modeling && !!targetSelections.rm && !!targetSelections.bounding_box;
      var boundsValid = boundingBoxModelBoundsValid();
      var moveDisabled = inspectionRunning || !allTargetsReady || !boundsValid ? ' disabled' : '';
      var moveTitle = '';
      if (!boundsValid) {
        moveTitle = ' title="' +
          escapeHtml('Bounding Box가 올바르지 않기 때문에 이동할 수 없습니다.') + '"';
      } else {
        var missingMessages = [];
        if (!targetSelections.rm) missingMessages.push('RM 그룹이 선택되지 않았습니다.');
        if (!targetSelections.modeling) missingMessages.push('모델링 그룹이 선택되지 않았습니다.');
        if (moveDisabled && missingMessages.length) {
          moveTitle = ' title="' + escapeHtml(missingMessages.join(' ')) + '"';
        }
      }
      return '<button id="move-bounding-box-to-origin-button" class="primary-button compact" data-card-action="true" type="button"' + moveTitle + moveDisabled + '>0,0으로 이동</button>';
    }

    if (issue.code === 'back_face_material') {
      return '<button class="danger-button compact remove-back-material-button" data-card-action="true" data-entity-id="' + escapeHtml(String(issue.entity_id)) + '" type="button"' + disabled + '>재질 제거</button>';
    }

    if (issue.code === 'disconnected_solid') {
      return '<button class="primary-button compact split-disconnected-solid-button" data-card-action="true" data-entity-id="' + escapeHtml(String(issue.entity_id)) + '" type="button"' + disabled + '>분리</button>';
    }

    if (issue.code === 'group_material') {
      return '<button class="primary-button compact inherit-group-material-button" data-card-action="true" data-entity-id="' + escapeHtml(String(issue.entity_id)) + '" type="button"' + disabled + '>재질 상속</button>';
    }

    if (issue.code === 'tag_merge_available') {
      return '<button class="primary-button compact cleanup-tag-merge-button" data-card-action="true" data-entity-id="' + escapeHtml(String(issue.entity_id)) + '" type="button"' + disabled + '>정리</button>';
    }

    if (issue.code.indexOf('door_contact_') === 0) {
      if (issue.repairable !== true) {
        return '<span class="issue-action-note">수동 수정</span>';
      }
      return '<button class="primary-button compact attempt-door-adjacency-repair-button" data-card-action="true" data-entity-id="' + escapeHtml(String(issue.entity_id)) + '" type="button"' + disabled + '>자동 수정 시도</button>';
    }

    return '';
  }

  function entityIdMarkup(issue) {
    var label = issue.code === 'component' ? 'Definition ID ' : 'ID ';
    var title = issue.code === 'component' ? 'Definition ID 선택 후 복사' : 'Entity ID 선택 후 복사';
    return '<span class="entity-id" title="' + title + '">' + label + escapeHtml(String(issue.entity_id)) + '</span>';
  }

  function issueLabel(code) {
    var labels = {
      non_solid_leaf: 'NON-SOLID',
      disconnected_solid: '분리된 형상',
      reversed_face: 'REVERSED FACE',
      door_contact_none: 'DOOR · RM 없음',
      door_contact_one_rm_one_face_set: 'DOOR · RM 1개',
      door_contact_one_rm_multiple_face_sets: 'DOOR · 동일 RM 양면 접촉',
      door_contact_excess: 'DOOR · RM 과다',
      solid_overlap: 'SOLID OVERLAP',
      rm_modeling_overlap_error: 'RM–MODELING ERROR',
      rm_modeling_overlap_warning: 'RM–MODELING WARNING',
      unpainted_front_face: 'FRONT 미지정',
      missing_back_face_material: 'BACK 미지정',
      group_material: 'GROUP 재질',
      edge_material: 'EDGE 재질',
      back_face_material: 'BACK 재질',
      component: 'COMPONENT',
      raw_geometry: 'RAW GEOMETRY',
      tag_catalog_error: 'TAG CATALOG',
      tag_invalid: 'TAG INVALID',
      tag_location: 'TAG DEPTH',
      tag_conflict: 'TAG CONFLICT',
      tag_missing: 'TAG MISSING',
      tag_merge_available: 'TAG MERGE',
      bounding_box_not_solid: 'NON-SOLID',
      bounding_box_not_aabb: 'NOT AABB',
      bounding_box_center_offset: 'CENTER OFFSET',
      bounding_box_tag_missing: 'TAG 미지정',
      bounding_box_model_mismatch: 'BOUNDS 불일치',
      bounding_box_bounds_unavailable: 'BOUNDS ERROR'
    };

    return labels[code] || code;
  }

  function bindRuleToggles() {
    elements.ruleList.querySelectorAll('.rule-header:not(:disabled)').forEach(function (button) {
      button.addEventListener('click', function () {
        var card = button.closest('.rule-card');
        var details = card
          ? card.querySelector(':scope > .issue-list, :scope > .material-check-list')
          : null;
        if (!details) return;

        var expanded = button.getAttribute('aria-expanded') === 'true';
        button.setAttribute('aria-expanded', String(!expanded));
        details.hidden = expanded;
        rememberResultExpansion(button.getAttribute('data-collapse-key'), !expanded);
      });
    });

    elements.ruleList.querySelectorAll('.material-check-toggle:not(:disabled)').forEach(function (button) {
      button.addEventListener('click', function () {
        var card = button.closest('.material-check');
        var details = card ? card.querySelector('.issue-list, .unused-item-list') : null;
        if (!details) return;

        var expanded = button.getAttribute('aria-expanded') === 'true';
        button.setAttribute('aria-expanded', String(!expanded));
        details.hidden = expanded;
        rememberResultExpansion(button.getAttribute('data-collapse-key'), !expanded);
      });
    });

    elements.ruleList.querySelectorAll('details[data-collapse-key]').forEach(function (details) {
      details.addEventListener('toggle', function () {
        rememberResultExpansion(details.getAttribute('data-collapse-key'), details.open);
      });
    });
  }

  function activeResultExpansionState() {
    resultExpansionState[activeInspectionType] = resultExpansionState[activeInspectionType] || {};
    return resultExpansionState[activeInspectionType];
  }

  function rememberResultExpansion(key, expanded) {
    if (!key || elements.resultsModal.hidden) return;
    activeResultExpansionState()[key] = !!expanded;
  }

  function restoreResultExpansionState() {
    var state = activeResultExpansionState();
    elements.ruleList.querySelectorAll('button[data-collapse-key]').forEach(function (button) {
      var key = button.getAttribute('data-collapse-key');
      if (!Object.prototype.hasOwnProperty.call(state, key)) return;

      var expanded = state[key];
      var card = button.closest('.rule-card, .material-check');
      var details = button.classList.contains('rule-header')
        ? card && card.querySelector(':scope > .issue-list, :scope > .material-check-list')
        : card && card.querySelector('.issue-list, .unused-item-list');
      button.setAttribute('aria-expanded', String(expanded));
      if (details) details.hidden = !expanded;
    });
    elements.ruleList.querySelectorAll('details[data-collapse-key]').forEach(function (details) {
      var key = details.getAttribute('data-collapse-key');
      if (Object.prototype.hasOwnProperty.call(state, key)) details.open = state[key];
    });
  }

  function resetRenderedExpansionState() {
    elements.ruleList.querySelectorAll('button[data-collapse-key]').forEach(function (button) {
      var card = button.closest('.rule-card, .material-check');
      var details = button.classList.contains('rule-header')
        ? card && card.querySelector(':scope > .issue-list, :scope > .material-check-list')
        : card && card.querySelector('.issue-list, .unused-item-list');
      button.setAttribute('aria-expanded', 'true');
      if (details) details.hidden = false;
    });
    elements.ruleList.querySelectorAll('details[data-collapse-key]').forEach(function (details) {
      details.open = false;
    });
  }

  function backFaceMaterialEntityIds() {
    var result = inspectionResults[activeInspectionType];
    if (!result || !Array.isArray(result.rules)) return [];

    var materialRule = result.rules.find(function (candidate) {
      return candidate && candidate.id === 'material';
    });
    if (!materialRule || !Array.isArray(materialRule.checks)) return [];

    var check = materialRule.checks.find(function (candidate) {
      return candidate && candidate.id === 'back_face_material';
    });
    if (!check) return [];

    if (Array.isArray(check.entity_ids) && check.entity_ids.length) {
      return check.entity_ids.map(String);
    }
    if (!Array.isArray(check.items)) return [];

    return check.items.map(function (item) {
      return item && item.entity_id != null ? String(item.entity_id) : '';
    }).filter(Boolean);
  }

  function missingBackFaceMaterialEntityIds() {
    var result = inspectionResults[activeInspectionType];
    if (!result || !Array.isArray(result.rules)) return [];

    var materialRule = result.rules.find(function (candidate) {
      return candidate && candidate.id === 'material';
    });
    if (!materialRule || !Array.isArray(materialRule.checks)) return [];

    var check = materialRule.checks.find(function (candidate) {
      return candidate && candidate.id === 'missing_back_face_material';
    });
    if (!check) return [];
    if (Array.isArray(check.entity_ids) && check.entity_ids.length) {
      return check.entity_ids.map(String);
    }
    if (!Array.isArray(check.items)) return [];

    return check.items.reduce(function (ids, item) {
      if (!item || !Array.isArray(item.entity_ids)) return ids;
      return ids.concat(item.entity_ids.map(String));
    }, []).filter(Boolean);
  }

  function reversedFaceEntityIds() {
    var result = inspectionResults[activeInspectionType];
    if (!result || !Array.isArray(result.rules)) return [];

    var rule = result.rules.find(function (candidate) {
      return candidate && candidate.id === 'reversed_face';
    });
    if (!rule || !Array.isArray(rule.items)) return [];

    return rule.items.reduce(function (ids, item) {
      if (!item) return ids;
      if (Array.isArray(item.entity_ids)) {
        return ids.concat(item.entity_ids.map(String));
      }
      if (item.entity_id != null) ids.push(String(item.entity_id));
      return ids;
    }, []).filter(Boolean);
  }

  function tagMergeEntityIds() {
    var result = inspectionResults[activeInspectionType];
    if (!result || !Array.isArray(result.rules)) return [];

    var tagRule = result.rules.find(function (candidate) {
      return candidate && candidate.id === 'tag';
    });
    if (!tagRule || !Array.isArray(tagRule.checks)) return [];

    var check = tagRule.checks.find(function (candidate) {
      return candidate && candidate.id === 'tag_merge_available';
    });
    if (!check) return [];
    if (Array.isArray(check.entity_ids) && check.entity_ids.length) {
      return check.entity_ids.map(String);
    }
    if (!Array.isArray(check.items)) return [];

    return check.items.map(function (item) {
      return item && item.entity_id != null ? String(item.entity_id) : '';
    }).filter(Boolean);
  }

  function bindMaterialActions() {
    if (inspectionRunning) return;

    bindAction('remove-edge-materials-button', function () {
      global.sketchup.removeEdgeMaterials(activeInspectionType);
    });
    bindAction('disable-soft-edges-button', function () {
      global.sketchup.disableSoftEdges(activeInspectionType);
    });
    bindAction('remove-unnecessary-edges-button', function () {
      global.sketchup.removeUnnecessaryEdges(activeInspectionType);
    });
    elements.ruleList.querySelectorAll('.attempt-door-adjacency-repair-button').forEach(function (button) {
      button.addEventListener('click', function () {
        var entityIds = [];
        if (button.hasAttribute('data-entity-id')) {
          entityIds = [button.getAttribute('data-entity-id')];
        } else if (button.hasAttribute('data-entity-ids')) {
          try {
            entityIds = JSON.parse(button.getAttribute('data-entity-ids')).map(String);
          } catch (_error) {
            entityIds = [];
          }
        }
        if (!entityIds.length) return;

        button.disabled = true;
        startActionProgress(button);
        global.sketchup.attemptDoorAdjacencyRepair(activeInspectionType, entityIds);
      });
    });
    bindAction('split-all-disconnected-solids-button', function () {
      global.sketchup.splitAllDisconnectedSolids(activeInspectionType);
    });
    bindAction('remove-bounding-box-materials-button', function () {
      global.sketchup.removeBoundingBoxMaterials(activeInspectionType);
    });
    bindAction('assign-bounding-box-tag-button', function () {
      global.sketchup.assignBoundingBoxTag();
    });
    bindAction('move-bounding-box-to-origin-button', function () {
      global.sketchup.moveBoundingBoxToOrigin();
    });
    bindAction('reverse-all-reversed-faces-button', function () {
      global.sketchup.reverseAllReversedFaces(
        activeInspectionType,
        reversedFaceEntityIds()
      );
    });
    bindAction('remove-all-back-materials-button', function () {
      global.sketchup.removeAllBackFaceMaterials(
        activeInspectionType,
        backFaceMaterialEntityIds()
      );
    });
    bindAction('copy-missing-back-materials-button', function () {
      global.sketchup.copyMissingBackFaceMaterialsFromFront(
        activeInspectionType,
        missingBackFaceMaterialEntityIds()
      );
    });
    bindAction('inherit-all-group-materials-button', function (button) {
      openInheritanceModal({ mode: 'all', actionButton: button });
    }, { deferProgress: true, deferDisable: true });
    bindAction('cleanup-all-tag-merges-button', function () {
      global.sketchup.cleanupTagMerges(
        activeInspectionType,
        tagMergeEntityIds()
      );
    });
    bindUnusedItemActions();

    elements.ruleList.querySelectorAll('.remove-back-material-button').forEach(function (button) {
      button.addEventListener('click', function () {
        button.disabled = true;
        startActionProgress(button);
        global.sketchup.removeBackFaceMaterial(button.getAttribute('data-entity-id'), activeInspectionType);
      });
    });
    elements.ruleList.querySelectorAll('.split-disconnected-solid-button').forEach(function (button) {
      button.addEventListener('click', function () {
        button.disabled = true;
        startActionProgress(button);
        global.sketchup.splitDisconnectedSolid(button.getAttribute('data-entity-id'), activeInspectionType);
      });
    });
    elements.ruleList.querySelectorAll('.inherit-group-material-button').forEach(function (button) {
      button.addEventListener('click', function () {
        openInheritanceModal({
          mode: 'single',
          entityId: button.getAttribute('data-entity-id'),
          actionButton: button
        });
      });
    });
    elements.ruleList.querySelectorAll('.cleanup-tag-merge-button').forEach(function (button) {
      button.addEventListener('click', function () {
        button.disabled = true;
        startActionProgress(button);
        global.sketchup.cleanupTagMerges(
          activeInspectionType,
          [button.getAttribute('data-entity-id')]
        );
      });
    });
  }

  function bindUnusedItemActions() {
    elements.ruleList.querySelectorAll('[data-unused-select-all]').forEach(function (selectAll) {
      selectAll.addEventListener('change', function () {
        var kind = selectAll.getAttribute('data-unused-select-all');
        var check = selectAll.closest('.material-check');
        check.querySelectorAll('[data-unused-item-kind="' + kind + '"]').forEach(function (input) {
          input.checked = selectAll.checked;
        });
        updateUnusedItemSelection(check, kind);
      });
    });

    elements.ruleList.querySelectorAll('[data-unused-item-kind]').forEach(function (input) {
      input.addEventListener('change', function () {
        updateUnusedItemSelection(
          input.closest('.material-check'),
          input.getAttribute('data-unused-item-kind')
        );
      });
    });

    elements.ruleList.querySelectorAll('.remove-unused-items-button').forEach(function (button) {
      button.addEventListener('click', function () {
        var kind = button.getAttribute('data-unused-kind');
        var check = button.closest('.material-check');
        var ids = button.getAttribute('data-unused-bulk') === 'true' ? [] :
          Array.prototype.slice.call(check.querySelectorAll('[data-unused-item-kind="' + kind + '"]:checked'))
            .map(function (input) { return input.value; });
        if (button.getAttribute('data-unused-bulk') !== 'true' && ids.length === 0) return;

        button.disabled = true;
        startActionProgress(button);
        global.sketchup.removeUnusedItems(kind, ids, activeInspectionType);
      });
    });
  }

  function updateUnusedItemSelection(check, kind) {
    if (!check) return;

    var inputs = Array.prototype.slice.call(
      check.querySelectorAll('[data-unused-item-kind="' + kind + '"]')
    );
    var selectedCount = inputs.filter(function (input) { return input.checked; }).length;
    var selectAll = check.querySelector('[data-unused-select-all="' + kind + '"]');
    var removeButton = check.querySelector('.remove-unused-items-button[data-unused-kind="' + kind + '"]');
    if (selectAll) {
      selectAll.checked = inputs.length > 0 && selectedCount === inputs.length;
      selectAll.indeterminate = selectedCount > 0 && selectedCount < inputs.length;
    }
    if (removeButton) removeButton.disabled = selectedCount === 0;
  }

  function actionProgressHost(button) {
    return button ? button.closest('.material-check, .rule-card') : null;
  }

  function startActionProgress(button) {
    stopActionProgress();

    var host = actionProgressHost(button);
    if (!host) return;

    var progress = document.createElement('div');
    progress.className = 'action-progress';
    progress.setAttribute('role', 'progressbar');
    progress.setAttribute('aria-label', '수정 작업 진행 중');
    progress.innerHTML = '<span></span>';
    host.classList.add('action-running');
    host.appendChild(progress);
    activeActionProgressHost = host;
  }

  function stopActionProgress() {
    if (!activeActionProgressHost) return;

    var progress = activeActionProgressHost.querySelector(':scope > .action-progress');
    if (progress) progress.remove();
    activeActionProgressHost.classList.remove('action-running');
    activeActionProgressHost = null;
  }

  function bindAction(id, callback, options) {
    var button = document.getElementById(id);
    if (!button) return;

    var settings = options || {};
    button.addEventListener('click', function () {
      if (!settings.deferDisable) button.disabled = true;
      if (!settings.deferProgress) startActionProgress(button);
      callback(button);
    });
  }

  function mergePartialInspection(partial) {
    var base = inspectionResults[activeInspectionType];
    if (!base || !Array.isArray(base.rules) || !partial || !Array.isArray(partial.rules)) {
      return partial;
    }

    var replacements = {};
    partial.rules.forEach(function (rule) {
      if (rule && rule.id) replacements[rule.id] = rule;
    });

    var seen = {};
    var rules = base.rules.map(function (rule) {
      if (!rule || !rule.id) return rule;
      seen[rule.id] = true;
      return replacements[rule.id] || rule;
    });
    partial.rules.forEach(function (rule) {
      if (rule && rule.id && !seen[rule.id]) rules.push(rule);
    });

    var issueCount = rules.reduce(function (sum, rule) {
      return sum + (rule ? Number(rule.count) || 0 : 0);
    }, 0);
    var warningCount = rules.reduce(function (sum, rule) {
      return sum + (rule ? Number(rule.warning_count) || 0 : 0);
    }, 0);
    var errorCount = issueCount - warningCount;

    return Object.assign({}, base, partial, {
      rules: rules,
      issue_count: issueCount,
      error_count: errorCount,
      warning_count: warningCount,
      passed: errorCount === 0
    });
  }

  function renderMaterialAction(payload) {
    stopActionProgress();
    if (!payload.ok) {
      if (payload.targets) renderSelection(payload);
      elements.selectionMessage.classList.remove('success');
      elements.selectionMessage.textContent = payload.message || '모델을 수정하지 못했습니다.';
      elements.resultsActionMessage.textContent = elements.selectionMessage.textContent;
      elements.resultsActionMessage.classList.remove('success');
      setOverallStatus('수정 오류', 'fail');
      bindMaterialActions();
      return;
    }

    var inspection = payload.partial_inspection
      ? mergePartialInspection(payload.inspection)
      : payload.inspection;
    renderInspection(inspection);
    elements.selectionMessage.textContent = payload.message;
    elements.selectionMessage.classList.add('success');
    elements.resultsActionMessage.textContent = payload.message;
    elements.resultsActionMessage.classList.add('success');
  }

  function renderGroupMoveAction(payload) {
    stopActionProgress();
    if (!payload.ok) {
      elements.selectionMessage.classList.remove('success');
      elements.selectionMessage.textContent = payload.message || 'Group을 이동하지 못했습니다.';
      elements.resultsActionMessage.textContent = elements.selectionMessage.textContent;
      elements.resultsActionMessage.classList.remove('success');
      setOverallStatus('이동 오류', 'fail');
      bindMaterialActions();
      return;
    }

    inspectionResults = {};
    applyInspectionType('bounding_box');
    renderInspection(payload.inspection);
    elements.selectionMessage.textContent = payload.message;
    elements.selectionMessage.classList.add('success');
    elements.resultsActionMessage.textContent = payload.message;
    elements.resultsActionMessage.classList.add('success');
  }

  function openInheritanceModal(action) {
    pendingInheritance = action;
    inheritanceReturnFocus = document.activeElement;
    elements.inheritanceModal.hidden = false;
    updateModalState();
    elements.inheritanceConfirm.focus();
  }

  function closeInheritanceModal() {
    pendingInheritance = null;
    elements.inheritanceModal.hidden = true;
    updateModalState();
    if (inheritanceReturnFocus && inheritanceReturnFocus.isConnected) {
      inheritanceReturnFocus.focus();
    }
    inheritanceReturnFocus = null;
  }

  function confirmInheritance() {
    if (!pendingInheritance) return;

    var action = pendingInheritance;
    var actionButton = action.actionButton;
    closeInheritanceModal();
    if (actionButton) {
      actionButton.disabled = true;
      startActionProgress(actionButton);
    }
    if (action.mode === 'all') {
      global.sketchup.inheritAllGroupMaterials(activeInspectionType);
    } else {
      global.sketchup.inheritGroupMaterial(action.entityId, activeInspectionType);
    }
  }

  function handleFocusClick(event) {
    if (inspectionRunning) return;

    var target = event.target instanceof Element ? event.target : null;
    var selection = global.getSelection ? global.getSelection() : null;
    if (target && target.closest('.issue-message') && selection && !selection.isCollapsed) return;
    var cardAction = target ? target.closest('[data-card-action="true"]') : null;
    var tagTreeCard = target
      ? target.closest('.focus-card[data-tag-tree="true"][data-focus-path]')
      : null;
    if (tagTreeCard && !cardAction) {
      openTagTreeModal(tagTreeCard);
      return;
    }
    var componentPlacement = target ? target.closest('.component-placement[data-focus-options]') : null;
    if (componentPlacement) {
      if (componentPlacement.classList.contains('focused')) {
        restoreFocusIfActive();
        return;
      }

      clearFocusVisual();
      componentPlacement.classList.add('focused');
      focusActive = true;
      global.sketchup.focusEntities(
        componentPlacement.getAttribute('data-focus-options'),
        activeInspectionType
      );
      return;
    }
    var focusCard = target
      ? target.closest('.focus-card[data-focus-options]')
      : null;

    if (focusCard && !cardAction) {
      if (focusCard.classList.contains('focused')) {
        restoreFocusIfActive();
        return;
      }

      clearFocusVisual();
      focusCard.classList.add('focused');
      focusActive = true;
      global.sketchup.focusEntities(
        focusCard.getAttribute('data-focus-options'),
        activeInspectionType
      );
      return;
    }

    restoreFocusIfActive();
  }

  function handleOutsidePointerDown(event) {
    if (inspectionRunning) return;
    if (!focusActive) return;

    var target = event.target instanceof Element ? event.target : null;
    if (target && target.closest(
      '.focus-card[data-focus-options], .focus-card[data-tag-tree="true"], .component-placement[data-focus-options]'
    )) return;

    restoreFocusIfActive();
  }

  function preventResultsModalKeyboardNavigation(event) {
    if (elements.resultsModal.hidden) return;
    if (event.key !== 'Tab' && event.key !== ' ' && event.code !== 'Space') return;

    event.preventDefault();
    event.stopPropagation();
  }

  function restoreFocusIfActive() {
    if (!focusActive) return;

    focusActive = false;
    clearFocusVisual();
    global.sketchup.restoreModelFocus();
  }

  function clearFocusVisual() {
    elements.ruleList.querySelectorAll('.focus-card.focused').forEach(function (row) {
      row.classList.remove('focused');
    });
    elements.ruleList.querySelectorAll('.component-placement.focused').forEach(function (row) {
      row.classList.remove('focused');
    });
  }

  function renderFocusResult(payload) {
    if (payload.ok) return;

    focusActive = false;
    clearFocusVisual();
    elements.selectionMessage.classList.remove('success');
    elements.selectionMessage.textContent = payload.message || 'Group Focus를 변경하지 못했습니다.';
    elements.resultsActionMessage.textContent = elements.selectionMessage.textContent;
    elements.resultsActionMessage.classList.remove('success');
  }

  function escapeHtml(value) {
    return String(value == null ? '' : value).replace(/[&<>"']/g, function (character) {
      return {
        '&': '&amp;',
        '<': '&lt;',
        '>': '&gt;',
        '"': '&quot;',
        "'": '&#39;'
      }[character];
    });
  }

  document.addEventListener('DOMContentLoaded', function () {
    cacheElements();
    mountResultsModal();
    global.SeoulSpaceDialogGuard.install();
    applyInspectionType(activeInspectionType);

    elements.targetCaptureButtons.forEach(function (button) {
      button.addEventListener('click', function () {
        requestGroupPicker(button.getAttribute('data-capture-role'), button);
      });
    });
    elements.targetChecks.forEach(function (input) {
      input.addEventListener('change', updateInspectionOptions);
    });
    document.querySelectorAll('.inspection-option:not(label)').forEach(function (row) {
      row.addEventListener('click', function (event) {
        if (inspectionRunning) return;

        var target = event.target instanceof Element ? event.target : null;
        if (target && target.closest('input, label, select, button, a, .duration-tooltip')) return;

        var checkbox = row.querySelector('input[data-inspection-rule]');
        if (!checkbox || checkbox.disabled) return;

        checkbox.click();
      });
    });
    elements.inspect.addEventListener('click', function () {
      if (elements.inspect.classList.contains('selection-required')) {
        focusBuildingType();
        return;
      }
      if (elements.inspect.disabled || inspectionRunning || inspectionPreflightPending) return;
      inspectionQueue = selectedInspectionTypes();
      inspectionRunStarting = true;
      inspectionBatchStarted = false;
      inspectionRuleQueue = {};
      inspectionQueue.forEach(function (type) {
        inspectionRuleQueue[type] = selectedRuleIds(type);
      });
      runNextInspection();
    });
    elements.preparationCancel.addEventListener('click', cancelInspectionPreparation);
    elements.preparationConfirm.addEventListener('click', confirmInspectionPreparation);
    elements.preparationModal.addEventListener('click', function (event) {
      if (event.target === event.currentTarget) cancelInspectionPreparation();
    });
    elements.cancelInspection.addEventListener('click', function () {
      if (!inspectionRunning) return;

      elements.cancelInspection.disabled = true;
      elements.cancelInspection.textContent = '취소 중...';
      global.sketchup.cancelModelingInspection();
    });
    elements.inspectionNavItems.forEach(function (button) {
      button.addEventListener('click', function () {
        if (button.disabled) return;
        switchInspectionType(button.getAttribute('data-inspection-type'));
        openResultsModal(button);
      });
    });
    elements.resultsModalClose.addEventListener('click', closeResultsModal);
    elements.resultsModal.addEventListener('click', function (event) {
      if (event.target === event.currentTarget) closeResultsModal();
    });
    elements.tagTreeModalClose.addEventListener('click', closeTagTreeModal);
    elements.tagTreeModal.addEventListener('click', function (event) {
      if (event.target === event.currentTarget) closeTagTreeModal();
    });
    elements.tagTreeModalContent.addEventListener('click', function (event) {
      var summaryToggle = event.target.closest('.tag-tree-summary-toggle');
      if (summaryToggle) {
        event.preventDefault();
        event.stopPropagation();
        var summaryRow = summaryToggle.closest('.tag-tree-row');
        var summaryMembers = summaryRow.nextElementSibling;
        if (!summaryMembers || !summaryMembers.classList.contains('tag-tree-summary-members')) return;

        var expanded = summaryToggle.getAttribute('aria-expanded') !== 'true';
        var summaryName = summaryRow.querySelector('.tag-tree-name');
        var displayName = summaryRow.getAttribute(expanded
          ? 'data-summary-first-name'
          : 'data-summary-collapsed-name');
        var selectionPaths = summaryRow.getAttribute(expanded
          ? 'data-summary-first-paths'
          : 'data-summary-collapsed-paths');
        summaryToggle.setAttribute('aria-expanded', expanded ? 'true' : 'false');
        summaryToggle.setAttribute('aria-label', expanded ? '묶인 요소 접기' : '묶인 요소 펼치기');
        if (summaryName) {
          summaryName.textContent = displayName || '';
          summaryName.title = displayName || '';
        }
        if (selectionPaths) summaryRow.setAttribute('data-selection-paths', selectionPaths);
        summaryMembers.hidden = !expanded;
        return;
      }

      var row = event.target.closest('.tag-tree-row[data-selection-paths]');
      if (!row) return;

      elements.tagTreeModalContent.querySelectorAll('.tag-tree-row.selected').forEach(function (selected) {
        selected.classList.remove('selected');
      });
      row.classList.add('selected');
      elements.tagTreeSelectionMessage.textContent = '';
      global.sketchup.selectTagTreeEntities(
        row.getAttribute('data-selection-paths').split('|').filter(Boolean)
      );
    });
    elements.inspectionRuleInputs.forEach(function (input) {
      input.addEventListener('change', updateInspectionOptions);
    });
    if (elements.buildingType) {
      elements.buildingType.addEventListener('change', function () {
        elements.buildingType.classList.remove('selection-required');
        updateInspectionOptions();
      });
    }
    elements.close.addEventListener('click', function () {
      global.sketchup.closeDialog();
    });
    elements.groupPickerClose.addEventListener('click', closeGroupPicker);
    elements.groupPickerModal.addEventListener('click', function (event) {
      if (event.target === event.currentTarget) closeGroupPicker();
    });
    elements.groupPickerOptions.addEventListener('click', function (event) {
      var option = event.target.closest('.group-picker-option');
      if (!option || !groupPickerRole) return;
      global.sketchup.chooseGroupTarget(
        groupPickerRole,
        option.getAttribute('data-group-id'),
        activeInspectionType
      );
    });
    elements.groupPickerClear.addEventListener('click', function () {
      if (elements.groupPickerClear.disabled || !groupPickerRole) return;
      global.sketchup.clearGroupTarget(groupPickerRole, activeInspectionType);
    });
    elements.inheritanceCancel.addEventListener('click', closeInheritanceModal);
    elements.inheritanceConfirm.addEventListener('click', confirmInheritance);
    elements.inheritanceModal.addEventListener('click', function (event) {
      if (event.target === event.currentTarget) closeInheritanceModal();
    });
    document.addEventListener('keydown', function (event) {
      if (event.key !== 'Escape') return;
      if (!elements.preparationModal.hidden) {
        cancelInspectionPreparation();
      } else if (!elements.tagTreeModal.hidden) {
        closeTagTreeModal();
      } else if (!elements.groupPickerModal.hidden) {
        closeGroupPicker();
      } else if (!elements.inheritanceModal.hidden) {
        closeInheritanceModal();
      } else if (!elements.resultsModal.hidden) {
        closeResultsModal();
      }
    });
    document.addEventListener('keydown', preventResultsModalKeyboardNavigation, true);
    document.addEventListener('click', handleFocusClick, true);
    document.addEventListener('pointerdown', handleOutsidePointerDown, true);

    global.sketchup.domReady();
  });

  global.SeoulSpaceVerify = {
    renderSelection: renderSelection,
    receiveGroupTargetOptions: receiveGroupTargetOptions,
    receiveGroupTargetSelection: receiveGroupTargetSelection,
    renderInspection: renderInspection,
    renderInspectionPreparationPreflight: renderInspectionPreparationPreflight,
    renderInspectionPreparationError: renderInspectionPreparationError,
    renderInspectionStart: renderInspectionStart,
    renderInspectionProgress: renderInspectionProgress,
    renderInspectionCancelled: renderInspectionCancelled,
    renderMaterialAction: renderMaterialAction,
    renderGroupMoveAction: renderGroupMoveAction,
    renderFocusResult: renderFocusResult,
    renderTagTree: renderTagTree,
    renderTagTreeSelection: renderTagTreeSelection
  };
}(window));
