(function (global) {
  'use strict';

  var elements = {};
  var focusActive = false;
  var pendingInheritance = null;
  var inspectionRunning = false;
  var progressRules = [];

  function cacheElements() {
    elements.overallStatus = document.getElementById('overall-status');
    elements.selectionName = document.getElementById('selection-name');
    elements.selectionMessage = document.getElementById('selection-message');
    elements.refreshSelection = document.getElementById('refresh-selection-button');
    elements.inspect = document.getElementById('inspect-button');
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
    elements.inheritanceModal = document.getElementById('inheritance-modal');
    elements.inheritanceCancel = document.getElementById('inheritance-cancel-button');
    elements.inheritanceConfirm = document.getElementById('inheritance-confirm-button');
  }

  function setOverallStatus(text, state) {
    elements.overallStatus.className = 'status' + (state ? ' ' + state : '');
    elements.overallStatus.innerHTML = '<i aria-hidden="true"></i>' + escapeHtml(text);
  }

  function resetResults() {
    elements.results.hidden = true;
    elements.placeholder.hidden = false;
    elements.ruleList.innerHTML = '';
  }

  function renderSelection(payload) {
    focusActive = false;
    inspectionRunning = false;
    progressRules = [];
    elements.refreshSelection.disabled = false;
    resetResults();
    elements.selectionMessage.classList.remove('success');
    elements.inspect.disabled = !payload.ok;

    if (payload.ok) {
      elements.selectionName.textContent = payload.selection.name;
      elements.selectionName.title = payload.selection.name;
      elements.selectionName.classList.remove('invalid');
      elements.selectionMessage.textContent = '';
      setOverallStatus('점검 가능', 'ready');
      return;
    }

    elements.selectionName.textContent = '선택된 Group 없음';
    elements.selectionName.removeAttribute('title');
    elements.selectionName.classList.add('invalid');
    elements.selectionMessage.textContent = payload.message || 'Modeling Group을 선택하세요.';
    setOverallStatus('선택 필요', '');
  }

  function renderInspection(payload) {
    focusActive = false;
    inspectionRunning = false;
    progressRules = [];
    elements.progress.hidden = true;
    elements.refreshSelection.disabled = false;
    elements.selectionMessage.classList.remove('success');
    elements.inspect.disabled = false;
    elements.inspect.textContent = '다시 점검';

    if (!payload.ok) {
      resetResults();
      elements.selectionMessage.textContent = payload.message || '점검을 완료하지 못했습니다.';
      setOverallStatus('점검 오류', 'fail');
      return;
    }

    elements.selectionMessage.textContent = '';
    elements.placeholder.hidden = true;
    elements.results.hidden = false;
    elements.summaryStatus.textContent = payload.passed ? '통과' : '확인 필요';
    elements.summaryStatus.className = payload.passed ? 'pass' : 'fail';
    elements.summaryCount.textContent = String(payload.issue_count);
    elements.summaryRoot.textContent = payload.root.name;
    elements.summaryRoot.title = payload.root.name;
    elements.ruleList.innerHTML = payload.rules.map(ruleMarkup).join('');
    setOverallStatus(payload.passed ? '통과' : '확인 필요', payload.passed ? 'pass' : 'fail');

    bindRuleToggles();
    bindMaterialActions();
  }

  function renderInspectionStart(payload) {
    focusActive = false;
    inspectionRunning = true;
    progressRules = [];
    elements.selectionMessage.textContent = '';
    elements.selectionMessage.classList.remove('success');
    elements.inspect.disabled = true;
    elements.inspect.textContent = '점검 중...';
    elements.refreshSelection.disabled = true;
    elements.placeholder.hidden = true;
    elements.results.hidden = false;
    elements.summaryStatus.textContent = '점검 중';
    elements.summaryStatus.className = '';
    elements.summaryCount.textContent = '0';
    elements.summaryRoot.textContent = payload.root.name;
    elements.summaryRoot.title = payload.root.name;
    elements.ruleList.innerHTML = '';
    elements.progress.hidden = false;
    updateProgress(
      0,
      payload.total,
      '점검 준비 완료 · 말단 Solid ' + String(payload.solid_count) + '개'
    );
    setOverallStatus('점검 중', 'ready');
  }

  function renderInspectionProgress(payload) {
    if (!payload.ok) {
      inspectionRunning = false;
      elements.inspect.disabled = false;
      elements.inspect.textContent = '다시 점검';
      elements.refreshSelection.disabled = false;
      elements.progress.hidden = true;
      elements.selectionMessage.classList.remove('success');
      elements.selectionMessage.textContent = payload.message || '점검을 완료하지 못했습니다.';
      elements.summaryStatus.textContent = '오류';
      elements.summaryStatus.className = 'fail';
      setOverallStatus('점검 오류', 'fail');
      return;
    }

    updateProgress(payload.current, payload.total, payload.label);
    elements.summaryCount.textContent = String(payload.issue_count);

    if (payload.rule) {
      progressRules.push(payload.rule);
      elements.ruleList.innerHTML = progressRules.map(ruleMarkup).join('');
      bindRuleToggles();
    }

    if (payload.completed && payload.inspection) {
      renderInspection(payload.inspection);
    }
  }

  function updateProgress(current, total, label) {
    var safeTotal = Math.max(Number(total) || 0, 1);
    var percent = Math.max(0, Math.min(100, Math.round((Number(current) / safeTotal) * 100)));
    elements.progressLabel.textContent = label || '점검 중';
    elements.progressValue.textContent = String(percent) + '%';
    elements.progressDetail.textContent = String(current) + ' / ' + String(total);
    elements.progressFill.style.width = String(percent) + '%';
    elements.progressBar.setAttribute('aria-valuenow', String(percent));
  }

  function ruleMarkup(rule) {
    var passed = rule.count === 0;
    var hasChecks = Array.isArray(rule.checks);
    var details = hasChecks
      ? '<div class="material-check-list">' + rule.checks.map(materialCheckMarkup).join('') + '</div>'
      : issueListMarkup(rule, passed);

    return [
      '<article class="rule-card ', passed ? 'pass' : 'fail', '">',
      '<button class="rule-header" type="button" aria-expanded="true"',
      passed || hasChecks ? ' disabled' : '', '>',
      '<span class="rule-icon" aria-hidden="true">', passed ? '&#10003;' : '!', '</span>',
      '<span class="rule-title"><strong>', escapeHtml(rule.title), '</strong>',
      '<span>', escapeHtml(rule.description), '</span></span>',
      '<span class="rule-count">', passed ? '통과' : escapeHtml(String(rule.count)) + '건', '</span>',
      '</button>',
      details,
      '</article>'
    ].join('');
  }

  function issueListMarkup(check, passed) {
    if (passed || check.show_details === false) return '';

    var items = check.items.map(issueMarkup).join('');
    var truncated = check.truncated
      ? '<p class="truncated-notice">상세 목록은 처음 200건만 표시됩니다. 총 오류 수에는 전체 항목이 포함됩니다.</p>'
      : '';

    return '<div class="issue-list">' + items + truncated + '</div>';
  }

  function materialCheckMarkup(check) {
    var passed = check.count === 0;

    return [
      '<section class="material-check ', passed ? 'pass' : 'fail', '">',
      '<div class="material-check-header">',
      '<span class="material-check-icon" aria-hidden="true">', passed ? '&#10003;' : '!', '</span>',
      '<span class="material-check-title"><strong>', escapeHtml(check.title), '</strong>',
      '<span>', escapeHtml(check.description), '</span></span>',
      materialCheckActions(check, passed),
      '</div>',
      check.id === 'edge_material' ? '' : issueListMarkup(check, passed),
      '</section>'
    ].join('');
  }

  function materialCheckActions(check, passed) {
    var button = '';
    var disabled = inspectionRunning ? ' disabled' : '';

    if (!passed && check.id === 'edge_material') {
      button = '<button id="remove-edge-materials-button" class="danger-button compact" data-card-action="true" type="button"' + disabled + '>재질 제거</button>';
    } else if (!passed && check.id === 'back_face_material') {
      button = '<button id="remove-all-back-materials-button" class="danger-button compact" data-card-action="true" type="button"' + disabled + '>재질 일괄 제거</button>';
    } else if (!passed && check.id === 'group_material') {
      button = '<button id="inherit-all-group-materials-button" class="primary-button compact" data-card-action="true" type="button"' + disabled + '>재질 일괄 상속</button>';
    }

    return [
      '<span class="material-check-actions">',
      button,
      '<span class="material-check-count">', passed ? '통과' : escapeHtml(String(check.count)) + '건', '</span>',
      '</span>'
    ].join('');
  }

  function issueMarkup(issue) {
    var logText = issueLogText(issue);
    var focusable = isFocusableIssue(issue) && issue.focus_pid_path;
    var rowClass = 'issue-row draggable-log' + (focusable ? ' focus-card' : '');
    var focusAttribute = focusable
      ? ' data-focus-path="' + escapeHtml(issue.focus_pid_path) + '"'
      : '';

    return [
      '<div class="', rowClass, '" draggable="true" data-allow-drag="true" data-drag-text="', escapeHtml(logText), '"', focusAttribute, ' title="', focusable ? '클릭하여 해당 Group Focus · 드래그하여 오류 로그 복사' : '드래그하여 오류 로그 복사', '">',
      '<span class="issue-type" title="', escapeHtml(issue.type), '">', escapeHtml(issueLabel(issue.code)), '</span>',
      '<span class="issue-message">', escapeHtml(issue.message), '</span>',
      '<span class="issue-actions">', issueActionMarkup(issue), entityIdMarkup(issue), '</span>',
      '<span class="issue-path">', escapeHtml(issue.path), '</span>',
      '</div>'
    ].join('');
  }

  function isFocusableIssue(issue) {
    return [
      'raw_geometry',
      'unpainted_front_face',
      'back_face_material',
      'reversed_face'
    ].indexOf(issue.code) !== -1;
  }

  function issueActionMarkup(issue) {
    var disabled = inspectionRunning ? ' disabled' : '';

    if (issue.code === 'back_face_material') {
      return '<button class="danger-button compact remove-back-material-button" data-card-action="true" data-entity-id="' + escapeHtml(String(issue.entity_id)) + '" type="button"' + disabled + '>재질 제거</button>';
    }

    if (issue.code === 'group_material') {
      return '<button class="primary-button compact inherit-group-material-button" data-card-action="true" data-entity-id="' + escapeHtml(String(issue.entity_id)) + '" type="button"' + disabled + '>재질 상속</button>';
    }

    return '';
  }

  function entityIdMarkup(issue) {
    return '<span class="entity-id" draggable="true" data-allow-drag="true" data-drag-text="' + escapeHtml(String(issue.entity_id)) + '" title="드래그하여 Entity ID 복사">ID ' + escapeHtml(String(issue.entity_id)) + '</span>';
  }

  function issueLogText(issue) {
    return [
      '[' + issueLabel(issue.code) + ']',
      issue.message,
      issue.path,
      'Entity ID: ' + String(issue.entity_id)
    ].join(' | ');
  }

  function issueLabel(code) {
    var labels = {
      non_solid_leaf: 'NON-SOLID',
      reversed_face: 'REVERSED FACE',
      unpainted_front_face: 'FRONT 미지정',
      group_material: 'GROUP 재질',
      edge_material: 'EDGE 재질',
      back_face_material: 'BACK 재질',
      component: 'COMPONENT',
      annotation: '주석 객체',
      raw_geometry: 'RAW GEOMETRY',
      invalid_leaf_entity: '허용 안 됨',
      invalid_hierarchy_entity: '허용 안 됨'
    };

    return labels[code] || code;
  }

  function bindRuleToggles() {
    elements.ruleList.querySelectorAll('.rule-card.fail .rule-header:not(:disabled)').forEach(function (button) {
      button.addEventListener('click', function () {
        var list = button.nextElementSibling;
        if (!list) return;

        var expanded = button.getAttribute('aria-expanded') === 'true';
        button.setAttribute('aria-expanded', String(!expanded));
        list.hidden = expanded;
      });
    });
  }

  function bindMaterialActions() {
    if (inspectionRunning) return;

    bindAction('remove-edge-materials-button', function () {
      global.sketchup.removeEdgeMaterials();
    });
    bindAction('remove-all-back-materials-button', function () {
      global.sketchup.removeAllBackFaceMaterials();
    });
    bindAction('inherit-all-group-materials-button', function () {
      openInheritanceModal({ mode: 'all' });
    });

    elements.ruleList.querySelectorAll('.remove-back-material-button').forEach(function (button) {
      button.addEventListener('click', function () {
        button.disabled = true;
        global.sketchup.removeBackFaceMaterial(button.getAttribute('data-entity-id'));
      });
    });
    elements.ruleList.querySelectorAll('.inherit-group-material-button').forEach(function (button) {
      button.addEventListener('click', function () {
        openInheritanceModal({
          mode: 'single',
          entityId: button.getAttribute('data-entity-id')
        });
      });
    });
  }

  function bindAction(id, callback) {
    var button = document.getElementById(id);
    if (!button) return;

    button.addEventListener('click', function () {
      button.disabled = true;
      callback();
    });
  }

  function renderMaterialAction(payload) {
    if (!payload.ok) {
      elements.selectionMessage.classList.remove('success');
      elements.selectionMessage.textContent = payload.message || 'Material을 수정하지 못했습니다.';
      setOverallStatus('수정 오류', 'fail');
      bindMaterialActions();
      return;
    }

    renderInspection(payload.inspection);
    elements.selectionMessage.textContent = payload.message;
    elements.selectionMessage.classList.add('success');
  }

  function openInheritanceModal(action) {
    pendingInheritance = action;
    elements.inheritanceModal.hidden = false;
    document.body.classList.add('modal-open');
    elements.inheritanceConfirm.focus();
  }

  function closeInheritanceModal() {
    pendingInheritance = null;
    elements.inheritanceModal.hidden = true;
    document.body.classList.remove('modal-open');
  }

  function confirmInheritance() {
    if (!pendingInheritance) return;

    var action = pendingInheritance;
    closeInheritanceModal();
    if (action.mode === 'all') {
      global.sketchup.inheritAllGroupMaterials();
    } else {
      global.sketchup.inheritGroupMaterial(action.entityId);
    }
  }

  function handleFocusClick(event) {
    if (inspectionRunning) return;

    var target = event.target instanceof Element ? event.target : null;
    var cardAction = target ? target.closest('[data-card-action="true"]') : null;
    var focusCard = target ? target.closest('.focus-card[data-focus-path]') : null;

    if (focusCard && !cardAction) {
      clearFocusVisual();
      focusCard.classList.add('focused');
      focusActive = true;
      global.sketchup.focusModelGroup(focusCard.getAttribute('data-focus-path'));
      return;
    }

    restoreFocusIfActive();
  }

  function handleOutsidePointerDown(event) {
    if (inspectionRunning) return;
    if (!focusActive) return;

    var target = event.target instanceof Element ? event.target : null;
    if (target && target.closest('.focus-card[data-focus-path]')) return;

    restoreFocusIfActive();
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
  }

  function renderFocusResult(payload) {
    if (payload.ok) return;

    focusActive = false;
    clearFocusVisual();
    elements.selectionMessage.classList.remove('success');
    elements.selectionMessage.textContent = payload.message || 'Group Focus를 변경하지 못했습니다.';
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
    global.SeoulSpaceDialogGuard.install();

    elements.refreshSelection.addEventListener('click', function () {
      global.sketchup.refreshSelection();
    });
    elements.inspect.addEventListener('click', function () {
      elements.inspect.disabled = true;
      elements.inspect.textContent = '점검 중...';
      setOverallStatus('점검 중', 'ready');
      global.sketchup.runModelingInspection();
    });
    elements.close.addEventListener('click', function () {
      global.sketchup.closeDialog();
    });
    elements.inheritanceCancel.addEventListener('click', closeInheritanceModal);
    elements.inheritanceConfirm.addEventListener('click', confirmInheritance);
    elements.inheritanceModal.addEventListener('click', function (event) {
      if (event.target === event.currentTarget) closeInheritanceModal();
    });
    document.addEventListener('keydown', function (event) {
      if (event.key === 'Escape' && !elements.inheritanceModal.hidden) {
        closeInheritanceModal();
      }
    });
    document.addEventListener('click', handleFocusClick, true);
    document.addEventListener('pointerdown', handleOutsidePointerDown, true);

    global.sketchup.domReady();
  });

  global.SeoulSpaceVerify = {
    renderSelection: renderSelection,
    renderInspection: renderInspection,
    renderInspectionStart: renderInspectionStart,
    renderInspectionProgress: renderInspectionProgress,
    renderMaterialAction: renderMaterialAction,
    renderFocusResult: renderFocusResult
  };
}(window));
