require 'minitest/autorun'

class UIMainMarkupTest < Minitest::Test
  def test_inspection_preparation_modal_discloses_model_mutation_and_reuses_existing_style
    html = File.read(File.expand_path('../seoul_space_verify/ui/main/index.html', __dir__), encoding: 'UTF-8')
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    style = File.read(File.expand_path('../seoul_space_verify/ui/main/style.css', __dir__), encoding: 'UTF-8')
    dialog = File.read(File.expand_path('../seoul_space_verify/ui/main_dialog.rb', __dir__), encoding: 'UTF-8')

    %w[inspection-preparation-modal inspection-preparation-types inspection-preparation-counts
       inspection-preparation-groups inspection-preparation-cancel inspection-preparation-confirm].each do |id|
      assert_includes html, %(id="#{id}")
    end
    assert_includes html, '검사를 시작하기 전에 모델의 내부 Group 구조가 변경될 수 있습니다.'
    assert_includes html, '공유 Definition'
    assert_includes html, 'Scale/Shear/Reflection'
    assert_includes html, 'Geometry의 위치와 방향을 유지'
    assert_includes html, 'Undo로 되돌릴 수 있습니다'
    assert_includes style, '.inspection-preparation-modal {'
    assert_includes script, "elements.preparationModal = document.getElementById('inspection-preparation-modal');"
    assert_includes script, 'renderInspectionPreparationPreflight: renderInspectionPreparationPreflight'
    assert_includes script, 'renderInspectionPreparationError: renderInspectionPreparationError'
    assert_includes dialog, "dlg.add_action_callback('confirmInspectionPreparation')"
    assert_includes dialog, "dlg.add_action_callback('cancelInspectionPreparation')"
    assert_includes dialog, "execute('renderInspectionPreparationPreflight',"
  end

  def test_preflight_cancellation_does_not_eagerly_clear_previous_inspection_results
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    click_handler = script[/elements\.inspect\.addEventListener\('click', function \(\) \{(.*?)\n    \}\);/m, 1]
    run_next = script[/function runNextInspection\(\) \{(.*?)\n  \}/m, 1]
    start = script[/function renderInspectionStart\(payload\) \{(.*?)\n  \}/m, 1]
    cancel = script[/function cancelInspectionPreparation\(\) \{(.*?)\n  \}/m, 1]

    refute_nil click_handler
    refute_nil run_next
    refute_nil start
    refute_nil cancel
    refute_includes click_handler, 'inspectionResults = {};'
    refute_includes click_handler, 'resetResults();'
    refute_includes run_next, 'inspectionRunning = true;'
    assert_includes start, 'if (!inspectionBatchStarted)'
    assert_includes start, 'inspectionResults = {};'
    refute_includes cancel, 'resetResults();'
    refute_includes cancel, 'global.sketchup.cancelModelingInspection()'
    assert_includes cancel, 'inspectionQueue = [];'
    assert_includes script, "global.sketchup.confirmInspectionPreparation(requestId);"
    assert_includes script, "global.sketchup.cancelInspectionPreparation(requestId);"
  end

  def test_verify_uses_single_toolbar_icon_everywhere
    icon_dir = File.expand_path('../seoul_space_verify/icons', __dir__)
    icon_files = Dir.children(icon_dir).sort
    core = File.read(File.expand_path('../seoul_space_verify/core.rb', __dir__), encoding: 'UTF-8')
    html = File.read(File.expand_path('../seoul_space_verify/ui/main/index.html', __dir__), encoding: 'UTF-8')

    assert_equal ['verify.svg'], icon_files
    assert_includes core, "icon_path = File.join(ROOT_PATH, 'icons', 'verify.svg')"
    assert_includes core, '@command.small_icon = icon_path'
    assert_includes core, '@command.large_icon = icon_path'
    assert_includes html, '<img class="brand-icon" src="../../icons/verify.svg" alt="" aria-hidden="true">'
    assert_includes html, '<span>Modeling, RM, Bounding Box와 미사용 모델 항목을 점검합니다.</span>'
    assert_includes html, '<img src="../../icons/verify.svg" alt="">'
    refute_match(/<svg\b/i, html)
  end

  def test_overlap_duration_tooltips_are_restored_without_reversed_face_tooltips
    html = File.read(File.expand_path('../seoul_space_verify/ui/main/index.html', __dir__), encoding: 'UTF-8')
    style = File.read(File.expand_path('../seoul_space_verify/ui/main/style.css', __dir__), encoding: 'UTF-8')

    refute_includes html, '형상이 복잡할수록 처리 시간이 길어질 수 있습니다.'
    assert_equal 6, html.scan('Solid가 많을 경우 처리 시간이 상당히 길어질 수 있습니다.').length
    assert_equal 3, html.scan('class="duration-tooltip severe"').length
    assert_equal 3, html.scan('>⌚</span>').length
    assert_includes style, '.duration-tooltip {'
    assert_includes style, '.duration-tooltip.severe {'
    assert_includes style, 'content: attr(data-tooltip)'
    assert_includes style, '.duration-tooltip:hover::after,'
    tooltip_rule = style[/\.duration-tooltip\s*\{[^}]*\}/m]
    refute_match(/z-index:/, tooltip_rule)
    assert_match(/\.duration-tooltip::after\s*\{[^}]*z-index:\s*2;[^}]*background:\s*#1c1c1b;/m, style)
    assert_match(/\.inspection-option\.rule-progress::before,\s*\.inspection-option\.rule-progress::after\s*\{[^}]*z-index:\s*0;/m, style)
    assert_match(/\.inspection-option > input,\s*\.inspection-option > span:not\(\.rule-progress-detail\)\s*\{[^}]*z-index:\s*1;/m, style)
    assert_match(/\.inspection-option > \.rule-progress-detail\s*\{[^}]*z-index:\s*0;/m, style)
    assert_match(/\.inspection-option:has\(\.duration-tooltip:hover\).*?\{[^}]*z-index:\s*11;[^}]*overflow:\s*visible;/m, style)
    assert_match(/\.inspection-type-card:has\(\.duration-tooltip:hover\).*?\{[^}]*position:\s*relative;[^}]*z-index:\s*10;/m, style)
    assert_includes style, '.inspection-option > span > .inspection-scope-select'
    assert_match(/\.inspection-option > span > \.inspection-scope-select\s*\{[^}]*justify-self:\s*end;/, style)
  end

  def test_complex_inspection_option_whitespace_toggles_its_checkbox
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')

    assert_includes script, "document.querySelectorAll('.inspection-option:not(label)')"
    assert_includes script, "target.closest('input, label, select, button, a, .duration-tooltip')"
    assert_includes script, "row.querySelector('input[data-inspection-rule]')"
    assert_includes script, 'checkbox.click();'
  end

  def test_inspection_option_copy_and_inline_select_layout_match_requested_labels
    html = File.read(File.expand_path('../seoul_space_verify/ui/main/index.html', __dir__), encoding: 'UTF-8')
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    style = File.read(File.expand_path('../seoul_space_verify/ui/main/style.css', __dir__), encoding: 'UTF-8')

    assert_equal 2, html.scan('<strong>Solid여부 확인</strong>').length
    assert_equal 2, html.scan('<small>Face와 Group에 적용된 재질 확인</small>').length
    assert_equal 2, html.scan('<small>Material, Soft Edge, 불필요 Edge 확인</small>').length
    assert_equal 2, html.scan('<span class="inspection-option-name"><strong>Face 방향 검사</strong></span>').length
    assert_match(/for="check-solid-overlap"[^>]*><span class="inspection-option-name"><strong>Solid 겹침 검사<\/strong><span class="duration-tooltip severe".*?<\/span><\/span><\/label><select id="solid-overlap-scope"/, html)
    assert_match(/for="check-rm-solid-overlap"[^>]*><span class="inspection-option-name"><strong>Solid 겹침 검사<\/strong><span class="duration-tooltip severe".*?<\/span><\/span><\/label><select id="rm-solid-overlap-scope"/, html)
    assert_match(/for="check-rm-modeling-overlap"[^>]*><span class="inspection-option-name"><strong>Modeling과 겹침 검사<\/strong><span class="duration-tooltip severe"/, html)
    assert_includes html, 'id="rm-modeling-overlap-description">RM과 모델링간의 검사</small>'
    assert_includes html, 'id="rm-modeling-overlap-warning" class="option-dependency-warning" hidden>'
    assert_match(/\.inspection-option > span > \.option-dependency-warning\s*\{[^}]*grid-column:\s*1 \/ -1;/, style)
    assert_includes html, '<div class="inspection-heading-copy"><h2 id="inspection-options-title">점검 항목 선택</h2><small>검사할 카드를 체크하고 세부 항목을 선택하세요.</small></div>'
    assert_includes html, '<div class="selection-heading-copy"><h2 id="selection-title">Group 선택</h2><p id="selection-guide" class="selection-guide">'
    assert_match(/<div class="inspection-heading-row">\s*<div><p class="section-label">INSPECTION<\/p><div class="inspection-heading-copy">/m, html)
    assert_match(/<section class="selection-card".*?<div class="section-heading">.*?<span class="building-type-controls"><label for="building-type">공간구분<\/label><select/m, html)
    assert_match(/<div class="inspection-heading-row">.*?<div class="inspection-run">.*?id="overall-status".*?id="inspect-button"/m, html)
    assert_match(/\.selection-heading-copy,\s*\.inspection-heading-copy\s*\{[^}]*display:\s*flex;[^}]*align-items:\s*baseline;[^}]*gap:\s*10px;/m, style)
    assert_match(/\.building-type-controls\s*\{[^}]*display:\s*flex;/, style)
    assert_match(/\.inspection-heading-row\s*\{[^}]*align-items:\s*flex-end;/, style)
    assert_match(/\.building-type-select\s*\{[^}]*width:\s*148px;[^}]*height:\s*30px;/, style)

    assert_includes html, '<strong>SolidGroup AABB</strong>'
    assert_includes html, '<strong>중심 좌표 확인</strong><small>X, Y좌표가 (0,0)인지 확인</small>'
    assert_includes html, '<strong>불필요 재질 검사</strong>'
    assert_includes html, '<strong>Bounds 일치</strong>'
    assert_includes html, 'id="bounding-box-model-bounds-description">모델링과의 크기 비교</small>'
    assert_equal 3, html.scan('<strong>태그 확인</strong>').length
    assert_includes script, "row.querySelector('small')"

    modeling = html[/<article class="inspection-type-card" data-card-type="modeling">.*?<\/article>/m]
    rm = html[/<article class="inspection-type-card" data-card-type="rm">.*?<\/article>/m]
    bounding_box = html[/<article class="inspection-type-card" data-card-type="bounding_box">.*?<\/article>/m]
    [modeling, rm].each do |card|
      assert_operator card.index('value="edge"'), :<, card.index('value="tag"')
      assert_operator card.index('value="tag"'), :<, card.index('value="reversed_face"')
    end
    rm_order = %w[
      solid_leaf material edge tag reversed_face solid_overlap door_contact rm_modeling_overlap
    ].map { |rule_id| rm.index(%(value="#{rule_id}")) }
    assert_equal rm_order.sort, rm_order
    bounding_order = %w[
      bounding_box_solid_aabb
      bounding_box_material
      bounding_box_center
      bounding_box_tag
      bounding_box_model_bounds
    ].map { |rule_id| bounding_box.index(%(value="#{rule_id}")) }
    assert_equal bounding_order.sort, bounding_order
  end

  def test_unused_items_card_spans_the_grid_and_supports_selected_cleanup
    html = File.read(File.expand_path('../seoul_space_verify/ui/main/index.html', __dir__), encoding: 'UTF-8')
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    style = File.read(File.expand_path('../seoul_space_verify/ui/main/style.css', __dir__), encoding: 'UTF-8')
    dialog = File.read(File.expand_path('../seoul_space_verify/ui/main_dialog.rb', __dir__), encoding: 'UTF-8')

    assert_includes html, 'class="inspection-type-card inspection-type-card-wide" data-card-type="unused"'
    assert_includes html, 'id="target-check-unused" data-target-check type="checkbox" value="unused"'
    assert_includes html, '<strong>미사용 항목 확인</strong>'
    assert_includes html, 'Orphan Definition, 미사용 재질, 태그, Environment, Style'
    assert_includes html, 'id="nav-unused"'
    assert_match(/\.inspection-type-card-wide\s*\{[^}]*grid-column:\s*1 \/ -1;/m, style)
    assert_match(/\.unused-inspection-option > span\s*\{[^}]*display:\s*flex;[^}]*align-items:\s*baseline;[^}]*gap:\s*10px;/m, style)
    assert_includes script, "return inspectionTypeSelected('unused') ? ['unused_items'] : [];"
    assert_includes script, "'orphan_definitions'"
    assert_includes script, "'unused_materials'"
    assert_includes script, "'unused_tags'"
    assert_includes script, "'unused_environments'"
    assert_includes script, "'unused_styles'"
    assert_includes script, "var details = passed || check.bulk_only ? ''"
    assert_includes script, 'data-unused-select-all'
    assert_includes script, 'data-unused-item-kind'
    assert_includes script, 'global.sketchup.removeUnusedItems(kind, ids, activeInspectionType);'
    assert_includes dialog, "dlg.add_action_callback('removeUnusedItems')"
  end

  def test_target_name_ids_match_role_keys
    html = File.read(File.expand_path('../seoul_space_verify/ui/main/index.html', __dir__), encoding: 'UTF-8')

    %w[modeling rm bounding_box].each do |role|
      assert_includes html, %(id="target-name-#{role}")
      assert_includes html, %(data-capture-role="#{role}")
    end
    assert_equal 3, html.scan(/class="secondary-button target-capture-button"[^>]*>그룹 선택<\/button>/).length
    assert_includes html, 'id="group-picker-modal"'
    assert_includes html, 'id="group-picker-options"'
    assert_includes html, 'id="group-picker-clear" class="danger-button" type="button">선택 해제</button>'
  end

  def test_manual_target_status_refresh_was_removed
    html = File.read(File.expand_path('../seoul_space_verify/ui/main/index.html', __dir__), encoding: 'UTF-8')
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    dialog = File.read(File.expand_path('../seoul_space_verify/ui/main_dialog.rb', __dir__), encoding: 'UTF-8')
    application = File.read(File.expand_path('../seoul_space_verify/app/application.rb', __dir__), encoding: 'UTF-8')

    refute_includes html, 'refresh-selection-button'
    refute_includes script, 'refreshSelection'
    refute_includes script, 'checkTargets'
    refute_includes script, 'renderTargetStatus'
    refute_includes dialog, "dlg.add_action_callback('refreshSelection')"
    refute_includes dialog, "dlg.add_action_callback('checkTargets')"
    refute_includes application, 'def refresh_selection'
  end

  def test_group_picker_uses_top_level_group_bridge
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    dialog = File.read(File.expand_path('../seoul_space_verify/ui/main_dialog.rb', __dir__), encoding: 'UTF-8')

    assert_includes script, 'global.sketchup.groupTargetOptions'
    assert_includes script, 'global.sketchup.chooseGroupTarget'
    assert_includes script, 'global.sketchup.clearGroupTarget'
    assert_includes script, 'receiveGroupTargetOptions: receiveGroupTargetOptions'
    assert_includes dialog, "dlg.add_action_callback('groupTargetOptions')"
    assert_includes dialog, "dlg.add_action_callback('chooseGroupTarget')"
    assert_includes dialog, "dlg.add_action_callback('clearGroupTarget')"
  end

  def test_error_messages_allow_text_selection_without_drag_and_drop
    html = File.read(File.expand_path('../seoul_space_verify/ui/main/index.html', __dir__), encoding: 'UTF-8')
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    style = File.read(File.expand_path('../seoul_space_verify/ui/main/style.css', __dir__), encoding: 'UTF-8')

    assert_match(/id="selection-message"[^>]*title="드래그하여 텍스트 선택 후 복사"/, html)
    assert_match(/<header class="app-header">.*?id="selection-message" class="message header-message".*?<div class="model-file"/m, html)
    assert_match(/\.app-header\s*\{[^}]*display:\s*grid;[^}]*grid-template-columns:/m, style)
    assert_match(/\.app-header\s*\{[^}]*padding:\s*7px 20px;/m, style)
    assert_match(/\.app-header \.header-message\s*\{[^}]*grid-column:\s*2;[^}]*text-align:\s*center;/m, style)
    assert_match(/\.workspace-footer\s*\{[^}]*padding:\s*6px 20px 6px 28px;/m, style)
    refute_match(/\.inspection-run\s*\{[^}]*border-top:/m, style)
    assert_match(/id="results-action-message"[^>]*title="드래그하여 텍스트 선택 후 복사"/, html)
    assert_match(/id="group-picker-error"[^>]*title="드래그하여 텍스트 선택 후 복사"/, html)
    refute_match(/id="(?:selection-message|results-action-message|group-picker-error)"[^>]*draggable=/, html)
    assert_includes script, '<span class="issue-message" title="텍스트를 선택하여 복사">'
    refute_includes script, 'draggable="true"'
    refute_includes script, 'data-allow-drag'
    refute_includes script, 'data-drag-text'
    refute_includes script, 'function beginMessageSelection(event)'
    refute_includes style, 'cursor: grab;'
    refute_includes style, 'cursor: grabbing;'
    assert_includes style, '.issue-message {'
    assert_includes style, 'cursor: text;'
    assert_includes style, 'user-select: text;'
  end

  def test_results_modal_blocks_space_and_tab_but_keeps_arrow_keys
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    handler = script[/function preventResultsModalKeyboardNavigation\(event\) \{[\s\S]*?\n  \}/]

    refute_nil handler
    assert_includes handler, 'elements.resultsModal.hidden'
    assert_includes handler, "event.key !== 'Tab'"
    assert_includes handler, "event.key !== ' '"
    assert_includes handler, "event.code !== 'Space'"
    assert_includes handler, 'event.preventDefault();'
    refute_includes handler, 'Arrow'
    assert_includes script, "document.addEventListener('keydown', preventResultsModalKeyboardNavigation, true);"
  end

  def test_inspection_run_does_not_open_results_modal_automatically
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    handler = script[/elements\.inspect\.addEventListener\('click',[\s\S]*?\n    \}\);/, 0]

    refute_nil handler
    refute_includes handler, 'openResultsModal'
    assert_includes handler, 'runNextInspection();'
  end

  def test_material_rule_and_detail_cards_are_collapsible
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    style = File.read(File.expand_path('../seoul_space_verify/ui/main/style.css', __dir__), encoding: 'UTF-8')

    assert_includes script, "var collapsible = hasChecks || details !== '';"
    assert_includes script, 'class="material-check-toggle"'
    assert_includes script, "querySelectorAll('.material-check-toggle:not(:disabled)')"
    assert_equal 3, script.scan("card.querySelector('.issue-list, .unused-item-list')").length
    assert_includes script, "var warning = !passed && check.severity === 'warning';"
    assert_includes style, '.material-check.warning .material-check-icon'
    assert_includes style, '.material-check.warning .material-check-count'
    assert_match(/\.rule-card\.warning\s*\{[^}]*border-color:\s*rgba\(240, 195, 106,/, style)
    assert_match(/\.material-check\.warning\s*\{[^}]*border-color:\s*rgba\(240, 195, 106,/, style)
    assert_match(/\.rule-card\.warning \.issue-type,[\s\S]*?\.material-check\.warning \.issue-type\s*\{[^}]*color:\s*var\(--warning\);[^}]*background:\s*var\(--warning-soft\);/, style)
  end

  def test_user_facing_tag_copy_uses_group_roles_instead_of_depth_numbers
    inspector = File.read(
      File.expand_path('../seoul_space_verify/inspectors/modeling_inspector.rb', __dir__),
      encoding: 'UTF-8'
    )
    readme = File.read(File.expand_path('../README.md', __dir__), encoding: 'UTF-8')

    refute_includes inspector, 'Depth'
    refute_includes readme, 'Depth'
    assert_includes inspector, '권장 분류 Group 또는 바로 아래 세부 Group'
    assert_includes inspector, '층 Group 아래에 태그를 적용할 분류 Group이 없습니다.'
    assert_includes inspector, '시설 분류 Group 또는 바로 아래 세부 Group에 적용하세요.'
    assert_includes inspector, '소방 POI Group에는 태그를 적용하지 마세요.'
  end

  def test_tag_merge_warning_has_bulk_and_individual_cleanup_actions
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    dialog = File.read(File.expand_path('../seoul_space_verify/ui/main_dialog.rb', __dir__), encoding: 'UTF-8')

    assert_includes script, "check.id === 'tag_merge_available'"
    assert_includes script, 'id="cleanup-all-tag-merges-button"'
    assert_includes script, '>일괄 정리</button>'
    assert_includes script, "issue.code === 'tag_merge_available'"
    assert_includes script, 'class="primary-button compact cleanup-tag-merge-button"'
    assert_includes script, '>정리</button>'
    assert_includes script, 'function tagMergeEntityIds()'
    assert_includes script, 'global.sketchup.cleanupTagMerges('
    assert_includes dialog, "dlg.add_action_callback('cleanupTagMerges')"
  end

  def test_tag_issue_messages_render_scene_tree_style_color_badges
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    style = File.read(File.expand_path('../seoul_space_verify/ui/main/style.css', __dir__), encoding: 'UTF-8')

    assert_includes script, 'issueMessageMarkup(issue)'
    assert_includes script, 'function issueMessageMarkup(issue)'
    assert_includes script, 'Array.isArray(issue.tag_badges)'
    assert_includes script, 'function tagBadgeMarkup(badge, className)'
    assert_includes script, 'function tagBadgeTextColor(rgbColor)'
    assert_includes script, 'return luminance > 140 ? \'#111\' : \'#fff\';'
    assert_includes script, "className || 'issue-tag-badge'"
    assert_match(/\.issue-tag-badge\s*\{[^}]*padding:\s*1px 5px;[^}]*border-radius:\s*3px;[^}]*font-size:\s*10px;/m, style)
    assert_match(/\.issue-tag-badge\s*\{[^}]*opacity:\s*0\.85;/m, style)
  end

  def test_tag_result_rows_open_an_ancestor_and_sibling_summary_tree_modal
    html = File.read(File.expand_path('../seoul_space_verify/ui/main/index.html', __dir__), encoding: 'UTF-8')
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    style = File.read(File.expand_path('../seoul_space_verify/ui/main/style.css', __dir__), encoding: 'UTF-8')
    dialog = File.read(File.expand_path('../seoul_space_verify/ui/main_dialog.rb', __dir__), encoding: 'UTF-8')

    assert_includes html, 'id="tag-tree-modal"'
    assert_includes html, 'id="tag-tree-modal-close"'
    refute_includes html, 'id="tag-tree-modal-x"'
    refute_includes script, 'tagTreeModalX'
    assert_includes html, 'id="tag-tree-modal-close" class="secondary-button" type="button">닫기</button>'
    assert_includes html, 'id="tag-tree-modal-content"'
    assert_includes html, '<h2 id="tag-tree-modal-title">Outliner</h2>'
    assert_includes script, 'data-tag-tree="true"'
    assert_includes script, 'data-tag-tree-mode="'
    assert_includes script, "String(issue.message || '').indexOf('권장 위치 태그')"
    assert_includes script, "String(issue.message || '').indexOf('하위 Group의 태그가 서로 다릅니다')"
    assert_includes script, "if (issue.code === 'tag_conflict') return 'siblings';"
    assert_includes script, "if (issue.code === 'tag_merge_available') return 'children';"
    assert_includes script, "return 'children';"
    assert_includes script, "String(issue.message || '') === '태그가 없습니다.'"
    refute_includes script, "String(issue.message || '').indexOf('권장 위치인')"
    assert_includes script, "return 'missing_children';"
    assert_includes script, 'function openTagTreeModal(row)'
    assert_includes script, 'function closeTagTreeModal()'
    assert_includes script, 'function renderTagTree(payload)'
    assert_includes script, "var icons = ['📦', '📁', '🧱', '🧊'];"
    assert_includes script, "children.map(tagTreeNodeMarkup).join('')"
    assert_includes script, "summaryMembers.slice(1).map(tagTreeNodeMarkup).join('')"
    assert_includes script, 'class="tag-tree-summary-toggle"'
    assert_includes script, "'data-summary-first-name'"
    assert_includes script, "'data-summary-first-paths'"
    assert_includes script, 'summaryName.textContent = displayName'
    assert_includes script, "summaryMembers.hidden = !expanded;"
    assert_includes script, "if (event.target === event.currentTarget) closeTagTreeModal();"
    assert_includes script, "if (activeTagTreeRow) activeTagTreeRow.classList.remove('focused');"
    assert_includes dialog, "dlg.add_action_callback('tagTree')"
    assert_includes dialog, "dlg.add_action_callback('selectTagTreeEntities')"
    assert_includes script, 'global.sketchup.selectTagTreeEntities('
    assert_match(/\.tag-tree-modal-backdrop\s*\{[^}]*z-index:\s*40;/m, style)
    assert_match(/\.tag-tree-modal\s*\{[^}]*width:\s*min\(465px, 100%\);/m, style)
    assert_match(/\.tag-tree-modal-header\s*\{[^}]*height:\s*35px;[^}]*padding:\s*8px 12px;/m, style)
    assert_match(/\.tag-tree-modal-header\s*\{[^}]*justify-content:\s*space-between;/m, style)
    assert_match(/\.tag-tree-modal-header h2\s*\{[^}]*font-size:\s*14px;/m, style)
    assert_match(/\.tag-tree-modal > \.modal-actions\s*\{[^}]*height:\s*35px;[^}]*padding:\s*5px 12px;/m, style)
    assert_match(/\.tag-tree-modal > \.modal-actions \.secondary-button\s*\{[^}]*align-items:\s*center;[^}]*justify-content:\s*center;[^}]*border-radius:\s*3px;/m, style)
    assert_match(/\.tag-tree-modal-content\s*\{[^}]*padding:\s*20px 12px 28px;/m, style)
    assert_match(/\.tag-tree-root\s*\{[^}]*padding-left:\s*0;/m, style)
    assert_match(/\.tag-tree-root ul\.tag-tree-summary-members\s*\{[^}]*padding-left:\s*0;/m, style)
    assert_match(/\.tag-tree-row\s*\{[^}]*cursor:\s*pointer;/m, style)
    assert_match(/\.tag-tree-tag-badge\s*\{[^}]*padding:\s*1px 5px;[^}]*border-radius:\s*3px;/m, style)
  end

  def test_unified_focus_options_are_wired_for_model_issue_rows
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    dialog = File.read(File.expand_path('../seoul_space_verify/ui/main_dialog.rb', __dir__), encoding: 'UTF-8')

    assert_includes script, "function isSolidGroupIssue(issue)"
    assert_includes script, "function isGroupedEntityFocusIssue(issue)"
    assert_includes script, "'non_solid_leaf'"
    assert_includes script, "'component'"
    assert_includes script, "'raw_geometry'"
    assert_includes script, "'unpainted_front_face'"
    assert_includes script, "'missing_back_face_material'"
    assert_includes script, "'back_face_material'"
    assert_includes script, "'reversed_face'"
    assert_includes script, '해당 Solid를 표시하고 뒤집힌 Face 선택'
    assert_includes script, '소유 Group을 표시하고 오류 Entity 선택'
    assert_includes script, 'data-focus-options="'
    assert_includes script, 'function focusOptionsForIssue(issue, placementPath)'
    assert_includes script, 'selection_entity_ids: entityIds'
    assert_includes script, "focusCard.getAttribute('data-focus-options')"
    assert_includes script, 'global.sketchup.focusEntities('
    assert_includes script, '겹침 영역을 X-Ray로 표시'
    overlap_options = script[/if \(pairPaths\.length > 1\).*?\n    \}/m]
    assert_includes overlap_options, "zoom: 'extents'"
    assert_includes overlap_options, "view: 'iso'"
    assert_includes overlap_options, "projection: 'parallel'"
    refute_includes overlap_options, 'frame_paths:'
    grouped_options = script[/if \(issue\.code === 'reversed_face'.*?\n    \}/m]
    assert_includes grouped_options, "zoom: 'extents'"
    assert_includes grouped_options, "view: 'iso'"
    assert_includes grouped_options, "projection: 'parallel'"
    assert_includes dialog, "dlg.add_action_callback('focusEntities') do |_context, options_json, inspection_type|"
    refute_includes dialog, "add_action_callback('focusModelGroup')"
    refute_includes dialog, "add_action_callback('focusModelFace')"
    refute_includes dialog, "add_action_callback('focusModelGroups')"
    refute_includes script, 'data-focus-mode='
  end

  def test_component_definition_rows_render_instance_count_and_placement_paths
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    style = File.read(File.expand_path('../seoul_space_verify/ui/main/style.css', __dir__), encoding: 'UTF-8')

    assert_includes script, 'Array.isArray(issue.placements) && issue.placements.length > 1'
    assert_includes script, 'function componentPlacementsMarkup(issue)'
    assert_includes script, '<summary>배치 위치 총 '
    assert_includes script, 'issue.placements.slice(0, 25)'
    assert_includes script, "total > 25"
    assert_includes script, 'if (!interactive) return \'<div class="component-placement">\' + content + \'</div>\';'
    assert_includes script, '<button class="component-placement" type="button"'
    assert_includes script, "componentPlacement.getAttribute('data-focus-options')"
    assert_includes script, 'var interactive = isFocusableIssue(issue) && !isTagIssue(issue);'
    focusable_source = script[/function isFocusableIssue\(issue\).*?\n  \}/m]
    refute_includes focusable_source, "'edge_material'"
    refute_includes focusable_source, "'soft_edge'"
    refute_includes focusable_source, "'group_material'"
    assert_includes script, "var label = issue.code === 'component' ? 'Definition ID ' : 'ID ';"
    assert_includes style, '.component-placement-dropdown'
    assert_includes style, '.component-placement-list'
    assert_includes style, '.component-placement-path'
    assert_match(/\.component-placement\s*\{[^}]*cursor:\s*default;/m, style)
    assert_match(/\.component-placement\[data-focus-options\]\s*\{[^}]*cursor:\s*pointer;/m, style)
  end

  def test_result_card_expansion_state_is_preserved_until_results_modal_reopens
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')

    assert_includes script, 'var resultExpansionState = {};'
    assert_includes script, 'data-collapse-key="rule:'
    assert_includes script, 'data-collapse-key="check:'
    assert_includes script, 'function rememberResultExpansion(key, expanded)'
    assert_includes script, 'function restoreResultExpansionState()'
    assert_includes script, 'function resetRenderedExpansionState()'
    assert_includes script, 'restoreResultExpansionState();'
    assert_includes script, 'resetRenderedExpansionState();'
  end

  def test_origin_move_is_disabled_when_bounding_box_model_bounds_are_invalid
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')

    assert_includes script, 'function boundingBoxModelBoundsValid()'
    assert_includes script, 'result.model_bounds_match !== false'
    assert_includes script, 'inspectionRunning || !allTargetsReady || !boundsValid'
    assert_includes script, 'Bounding Box가 올바르지 않기 때문에 이동할 수 없습니다.'
    assert_includes script, "missingMessages.push('RM 그룹이 선택되지 않았습니다.');"
    assert_includes script, "missingMessages.push('모델링 그룹이 선택되지 않았습니다.');"
    refute_includes script, "var moveTitle = allTargetsReady ? 'Modeling, RM, BB를 함께 이동'"
  end

  def test_each_inspection_row_progress_uses_blue_running_green_pass_and_warning_failure
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    style = File.read(File.expand_path('../seoul_space_verify/ui/main/style.css', __dir__), encoding: 'UTF-8')

    assert_includes script, 'prepareRuleProgress(payload.inspection_type || activeInspectionType, selected, payload);'
    assert_includes script, 'updateRuleProgress(activeInspectionType, payload);'
    assert_includes script, "var ruleCount = payload.rule ? Number(payload.rule.count) : NaN;"
    assert_includes script, "row.classList.toggle('progress-pass', passed);"
    assert_includes script, "row.classList.toggle('progress-warning', warning);"
    assert_includes script, "row.style.setProperty('--rule-progress'"
    assert_match(/\.inspection-option\.rule-progress::after[\s\S]*?background:\s*var\(--progress-blue\);/, style)
    assert_match(/\.inspection-option\.rule-progress\.complete\.progress-pass::after[\s\S]*?background:\s*var\(--success\);/, style)
    assert_match(/\.inspection-option\.rule-progress\.complete\.progress-warning::after[\s\S]*?background:\s*var\(--warning\);/, style)
    refute_includes script, 'setCardProgress'
    refute_includes style, '.card-progress'
  end

  def test_face_direction_and_overlap_rows_show_temporary_stage_progress_on_the_right
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    style = File.read(File.expand_path('../seoul_space_verify/ui/main/style.css', __dir__), encoding: 'UTF-8')

    assert_includes script, "if (ruleId === 'reversed_face')"
    assert_includes script, 'Number(payload.solid_count)'
    assert_includes script, "if (ruleId === 'solid_overlap')"
    assert_includes script, 'Number(payload.overlap_pair_count)'
    assert_includes script, "if (ruleId === 'rm_modeling_overlap')"
    assert_includes script, 'Number(payload.rm_modeling_overlap_pair_count)'
    assert_includes script, 'payload.stage_current'
    assert_includes script, 'payload.stage_total'
    assert_includes script, 'payload.rule_progress'
    assert_includes script, "detail.textContent = '0 / ' + String(detailTotal);"
    assert_includes script, "detail.textContent = String(detailCurrent) + ' / ' + String(detailTotal);"
    assert_match(/\.inspection-option\.rule-progress\.has-rule-progress-detail\s*\{[^}]*padding-bottom:\s*24px;/m, style)
    assert_match(/\.rule-progress-detail\s*\{[^}]*right:\s*10px;[^}]*bottom:\s*6px;/m, style)
    assert_match(/\.rule-progress-detail\s*\{[^}]*width:\s*max-content;/m, style)
    assert_match(/\.inspection-option\s*>\s*\.rule-progress-detail\s*\{[^}]*display:\s*inline-block;[^}]*flex:\s*none;[^}]*grid-template-columns:\s*none;/m,
                 style)
    assert_includes script, 'if (detail && !complete)'
    assert_match(/if \(complete\) \{\s*clearRuleProgressDetail\(row\);/m, script)
  end

  def test_running_status_dot_is_blue_and_blinks
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    style = File.read(File.expand_path('../seoul_space_verify/ui/main/style.css', __dir__), encoding: 'UTF-8')

    assert_includes script, "setOverallStatus('점검 중', 'running');"
    assert_match(/\.status\.running i[\s\S]*?background:\s*var\(--progress-blue\);/, style)
    assert_match(/\.status\.running i[\s\S]*?animation:\s*inspection-status-pulse/, style)
    assert_includes style, '@keyframes inspection-status-pulse'
  end

  def test_all_inspected_cards_and_result_buttons_keep_outcome_highlight
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    style = File.read(File.expand_path('../seoul_space_verify/ui/main/style.css', __dir__), encoding: 'UTF-8')

    assert_includes script, 'var hasWarnings = hasResult && Number(result.warning_count || 0) > 0;'
    assert_includes script, 'var passed = hasResult && result.passed === true && !hasWarnings;'
    assert_includes script, "card.classList.toggle('result-pass', passed);"
    assert_includes script, "card.classList.toggle('result-warning', needsAttention);"
    assert_includes script, "button.classList.toggle('has-result', hasResult);"
    assert_includes script, "button.classList.toggle('result-pass', passed);"
    assert_includes script, "button.classList.toggle('result-warning', needsAttention);"
    assert_match(/\.inspection-type-card\.result-pass\s*\{[\s\S]*?border-color:/, style)
    assert_match(/\.inspection-type-card\.result-warning\s*\{[\s\S]*?border-color:/, style)
    assert_match(/\.inspection-view-button\.has-result\.result-pass\s*\{[\s\S]*?color:\s*var\(--success\);/, style)
    assert_match(/\.inspection-view-button\.has-result\.result-warning\s*\{[\s\S]*?color:\s*var\(--warning\);/, style)
    refute_includes style, '.inspection-view-button.active'
    refute_includes style, ':has(.inspection-view-button.active)'
  end

  def test_modeling_and_rm_edge_rules_and_bulk_fixes_are_wired
    html = File.read(File.expand_path('../seoul_space_verify/ui/main/index.html', __dir__), encoding: 'UTF-8')
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    dialog = File.read(File.expand_path('../seoul_space_verify/ui/main_dialog.rb', __dir__), encoding: 'UTF-8')

    assert_includes html, 'id="check-edge"'
    assert_includes html, 'id="check-rm-edge"'
    assert_equal 2, html.scan('value="edge" checked').length
    assert_equal 2, html.scan('<strong>Edge 검사</strong>').length
    assert_equal 2, html.scan('<small>Material, Soft Edge, 불필요 Edge 확인</small>').length
    assert_includes html, 'data-option-count="modeling">4 / 6개 선택'
    assert_includes html, 'data-option-count="rm">5 / 8개 선택'
    assert_match(/data-card-type="modeling".*?<div class="inspection-type-heading">.*?data-option-count="modeling".*?<div class="inspection-type-rules">/m, html)
    assert_match(/data-card-type="rm".*?<div class="inspection-type-heading">.*?data-option-count="rm".*?<div class="inspection-type-rules">/m, html)
    assert_match(/data-card-type="bounding_box".*?<div class="inspection-type-heading">.*?data-option-count="bounding_box".*?<div class="inspection-type-rules">/m, html)
    assert_includes html, 'value="door_contact" checked'
    assert_includes html, '<strong>Door 검사</strong><small>Door가 접하는 RM 개수 확인</small>'
    refute_includes html, 'door-overlap-tolerance'
    refute_includes html, 'door-tolerance-control'
    refute_includes script, 'doorOverlapTolerance'
    refute_includes script, 'updateDoorToleranceControl'
    refute_includes style, '.door-tolerance-control'
    assert_includes script, 'global.sketchup.attemptDoorAdjacencyRepair(activeInspectionType, entityIds);'
    assert_includes script, "description: '선택한 RM 그룹의 Solid 여부, 재질, Edge, 태그와 Modeling 간 체적 겹침을 점검합니다.'"

    assert_includes script, "check.id === 'soft_edge'"
    assert_includes script, "check.id === 'unnecessary_edge'"
    assert_includes script, 'id="disable-soft-edges-button"'
    assert_includes script, 'id="remove-unnecessary-edges-button"'
    assert_includes script, '>일괄 해제</button>'
    assert_includes script, '>일괄 제거</button>'
    assert_includes script, 'global.sketchup.disableSoftEdges(activeInspectionType);'
    assert_includes script, 'global.sketchup.removeUnnecessaryEdges(activeInspectionType);'
    assert_includes script, "if (passed && check.id.indexOf('door_contact_') === 0) return '';"
    assert_includes script, "check.id.indexOf('door_contact_') === 0"
    assert_includes script, 'Array.isArray(check.repairable_entity_ids) && check.repairable_entity_ids.length'
    assert_includes script, 'class="primary-button compact attempt-door-adjacency-repair-button"'
    assert_includes script, 'data-entity-ids="'
    assert_includes script, "if (issue.code.indexOf('door_contact_') === 0) {"
    assert_includes script, 'issue.repairable !== true'
    assert_includes script, %q{data-entity-id="' + escapeHtml(String(issue.entity_id))}
    assert_includes script, '>일괄 자동수정 시도</button>'
    assert_includes script, '>자동 수정 시도</button>'
    assert_includes script, '>수동 수정</span>'
    assert_includes script, 'global.sketchup.attemptDoorAdjacencyRepair('
    assert_includes script, "button.hasAttribute('data-entity-ids')"
    assert_includes script, "JSON.parse(button.getAttribute('data-entity-ids')).map(String)"
    assert_includes script, 'entityIds'
    assert_includes script, "check.id === 'disconnected_solid'"
    assert_includes script, 'id="split-all-disconnected-solids-button"'
    assert_includes script, '>일괄 분리</button>'
    assert_includes script, 'class="primary-button compact split-disconnected-solid-button"'
    assert_includes script, '>분리</button>'
    assert_includes script, 'global.sketchup.splitDisconnectedSolid('
    assert_includes script, 'global.sketchup.splitAllDisconnectedSolids(activeInspectionType);'
    assert_includes dialog, "dlg.add_action_callback('splitDisconnectedSolid')"
    assert_includes dialog, "dlg.add_action_callback('splitAllDisconnectedSolids')"
    assert_includes dialog, "dlg.add_action_callback('disableSoftEdges')"
    assert_includes dialog, "dlg.add_action_callback('removeUnnecessaryEdges')"
    assert_includes dialog, "dlg.add_action_callback('attemptDoorAdjacencyRepair')"
    assert_includes dialog, "dlg.add_action_callback('attemptDoorAdjacencyRepair') do |_context, inspection_type, entity_ids|"
    assert_includes dialog, 'attempt_door_adjacency_repair(inspection_type, entity_ids)'
    refute_includes script, 'Soften Coplanar'
    assert_includes dialog, "dlg.add_action_callback('reverseAllReversedFaces') do |_context, inspection_type, entity_ids|"
    assert_includes dialog, "dlg.add_action_callback('removeAllBackFaceMaterials') do |_context, inspection_type, entity_ids|"
    assert_includes dialog, "dlg.add_action_callback('copyMissingBackFaceMaterialsFromFront') do |_context, inspection_type, entity_ids|"
    assert_includes script, "check.id === 'missing_back_face_material'"
    assert_includes script, 'id="copy-missing-back-materials-button"'
    assert_includes script, '>앞면 재질과 동일하게</button>'
    assert_includes script, 'function missingBackFaceMaterialEntityIds()'
    assert_includes script, "candidate.id === 'missing_back_face_material'"
    assert_includes script, 'check.entity_ids.map(String)'
    assert_includes script, 'item.entity_ids.map(String)'
    assert_includes script, 'global.sketchup.copyMissingBackFaceMaterialsFromFront('
  end


  def test_rm_modeling_overlap_uses_global_building_selector_and_bridge_argument
    html = File.read(File.expand_path('../seoul_space_verify/ui/main/index.html', __dir__), encoding: 'UTF-8')
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    dialog = File.read(File.expand_path('../seoul_space_verify/ui/main_dialog.rb', __dir__), encoding: 'UTF-8')

    assert_includes html, 'class="inspection-option rm-modeling-overlap-card"'
    assert_includes html, 'value="rm_modeling_overlap"'
    assert_includes html, 'id="building-type"'
    assert_includes html, '<label for="building-type">공간구분</label><select'
    refute_includes html, 'id="rm-building-type"'
    assert_includes html, '<option value="subway">지하철</option>'
    assert_includes html, '<option value="public">공공기관</option>'
    refute_includes html, '기타공간 → 문 → 창문 → 계단 순으로 검사합니다.'
    assert_includes script, 'buildingTypeFor(type)'
    assert_includes script, "input.value === 'rm_modeling_overlap'"
    assert_includes script, 'function rulesMarkup(rules)'
    assert_includes script, "rule.severity_groups.forEach"
    assert_includes script, "severity: 'error'"
    assert_includes script, "severity: 'warning'"
    assert_operator script.index("title: 'Modeling과 겹침 검사 · Error'"), :<,
                    script.index("title: 'Modeling과 겹침 검사 · Warning'")
    refute_includes dialog, 'door_tolerance_unit'
    assert_includes dialog, 'building_type, reset_session|'
  end

  def test_multi_card_run_resets_native_session_only_for_first_card
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    dialog = File.read(File.expand_path('../seoul_space_verify/ui/main_dialog.rb', __dir__), encoding: 'UTF-8')

    assert_includes script, 'var inspectionRunStarting = false;'
    assert_includes script, 'inspectionRunStarting = true;'
    assert_includes script, 'var resetSession = inspectionRunStarting;'
    assert_includes script, 'inspectionRunStarting = false;'
    assert_match(/buildingTypeFor\(type\),\s*resetSession\s*\);/, script)
    assert_includes dialog, 'reset_session = true'
    assert_includes dialog, '@application.clear_inspection_session'
  end

  def test_dependent_rules_and_parent_inspection_checkboxes_control_availability
    html = File.read(File.expand_path('../seoul_space_verify/ui/main/index.html', __dir__), encoding: 'UTF-8')
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    style = File.read(File.expand_path('../seoul_space_verify/ui/main/style.css', __dir__), encoding: 'UTF-8')

    assert_includes script, "input.value === 'rm_modeling_overlap' ||"
    assert_includes script, "input.value === 'bounding_box_model_bounds'"
    assert_includes script, '!inspectionTypeSelected(type)'
    assert_includes script, '(requiresModeling && !targetSelections.modeling)'
    assert_includes script, "selected.indexOf('bounding_box_model_bounds')"
    assert_includes html, 'id="rm-modeling-overlap-description">RM과 모델링간의 검사</small>'
    assert_includes html, 'id="rm-modeling-overlap-warning" class="option-dependency-warning" hidden>'
    assert_includes html, 'id="bounding-box-model-bounds-description">모델링과의 크기 비교</small>'
    assert_includes html, 'id="bounding-box-model-bounds-warning" class="option-dependency-warning" hidden>'
    assert_equal 2, html.scan('Modeling Group을 선택해야 검사할 수 있습니다.').length
    assert_includes script, "document.getElementById('rm-modeling-overlap-warning')"
    assert_includes script, "document.getElementById('bounding-box-model-bounds-warning')"
    assert_includes script, 'warning.hidden = !!targetSelections.modeling;'
    assert_includes style, '.inspection-option > span > small:not(.option-dependency-warning)'
    assert_includes style, 'text-align: right;'
  end

  def test_missing_building_type_redirects_inspect_click_to_global_selector
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    style = File.read(File.expand_path('../seoul_space_verify/ui/main/style.css', __dir__), encoding: 'UTF-8')

    assert_includes script, 'var promptForBuildingType = !inspectionRunning && runnableExceptBuildingType && missingBuildingType;'
    assert_includes script, "elements.inspect.classList.toggle('selection-required', promptForBuildingType);"
    assert_includes script, "elements.inspect.setAttribute('aria-disabled', String(!runnable));"
    assert_includes script, "elements.inspect.classList.contains('selection-required')"
    assert_includes script, 'function inspectionNeedsBuildingType(type, selected)'
    assert_includes script, "ruleIds.indexOf('tag') !== -1"
    assert_includes script, 'focusBuildingType();'
    assert_includes script, 'elements.buildingType.showPicker();'
    assert_includes style, '.primary-button.selection-required'
    assert_includes style, '.building-type-select.selection-required'
  end

  def test_building_type_defaults_from_selection_payload_without_overwriting_manual_choice
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')

    assert_includes script, 'if (elements.buildingType && !elements.buildingType.value && payload.building_type) {'
    assert_includes script, 'elements.buildingType.value = payload.building_type;'
  end

  def test_door_warning_row_focuses_its_rm_floor
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')

    assert_includes script, "if (issue.code === 'door_contact_excess' && pairPaths.length > 1) {"
    excess_options = script[/if \(issue\.code === 'door_contact_excess' && pairPaths\.length > 1\).*?\n    \}/m]
    assert_includes excess_options, 'visible_paths: pairPaths'
    assert_includes excess_options, "active_path: 'keep'"
    assert_includes excess_options, "view: 'iso'"
    assert_includes excess_options, "zoom: 'extents'"
    assert_includes excess_options, "projection: 'parallel'"
    refute_includes excess_options, 'xray:'
    refute_includes excess_options, 'overlap:'
    assert_includes script, "if (issue.code === 'door_contact_excess') return '클릭하여 해당 Door와 접하는 RM만 표시';"

    assert_includes script, "if (issue.code.indexOf('door_contact_') === 0) {"
    assert_includes script, "visible_paths: [persistentIdPathAtDepth(path, 2)]"
    assert_includes script, "active_path: 'selection_parent'"
    door_options = script[/if \(issue\.code\.indexOf\('door_contact_'\) === 0\).*?\n    \}/m]
    assert_includes door_options, "view: 'top'"
    assert_includes door_options, "zoom: 'selection'"
    assert_includes door_options, 'margin: 1.4'
    assert_includes door_options, "projection: 'parallel'"
    refute_includes door_options, 'frame_paths:'
    assert_includes script, "if (issue.code.indexOf('door_contact_') === 0) return '클릭하여 해당 Door가 속한 층만 표시';"
  end

  def test_group_material_description_explains_face_inheritance
    inspector = File.read(
      File.expand_path('../seoul_space_verify/inspectors/modeling_inspector.rb', __dir__),
      encoding: 'UTF-8'
    )

    assert_includes inspector, "description: 'Group단위에 적용된 재질을 Face단위로 상속합니다.'"
  end

  def test_running_inspection_can_be_cancelled_and_partial_results_are_rendered
    html = File.read(File.expand_path('../seoul_space_verify/ui/main/index.html', __dir__), encoding: 'UTF-8')
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    dialog = File.read(File.expand_path('../seoul_space_verify/ui/main_dialog.rb', __dir__), encoding: 'UTF-8')
    style = File.read(File.expand_path('../seoul_space_verify/ui/main/style.css', __dir__), encoding: 'UTF-8')

    assert_includes html, 'id="cancel-inspection-button"'
    assert_includes script, 'global.sketchup.cancelModelingInspection();'
    assert_includes script, 'function renderInspectionCancelled(payload)'
    assert_includes script, "status: 'cancelled'"
    assert_includes script, "rule.status === 'cancelled'"
    assert_includes dialog, "dlg.add_action_callback('cancelModelingInspection')"
    assert_includes style, '.rule-card.cancelled .rule-icon'
  end

  def test_all_result_actions_show_in_card_progress
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    style = File.read(File.expand_path('../seoul_space_verify/ui/main/style.css', __dir__), encoding: 'UTF-8')

    assert_includes script, "button.closest('.material-check, .rule-card')"
    assert_includes script, "progress.className = 'action-progress';"
    assert_includes script, "progress.setAttribute('role', 'progressbar');"
    assert_includes script, 'startActionProgress(button);'
    assert_includes script, 'stopActionProgress();'
    assert_includes script, "bindAction('remove-edge-materials-button'"
    assert_includes script, "bindAction('disable-soft-edges-button'"
    assert_includes script, "bindAction('remove-unnecessary-edges-button'"
    assert_includes script, "bindAction('remove-bounding-box-materials-button'"
    assert_includes script, "bindAction('assign-bounding-box-tag-button'"
    assert_includes script, "bindAction('move-bounding-box-to-origin-button'"
    assert_includes script, "bindAction('reverse-all-reversed-faces-button'"
    assert_includes script, 'function reversedFaceEntityIds()'
    assert_includes script, 'reversedFaceEntityIds()'
    assert_includes script, "bindAction('remove-all-back-materials-button'"
    assert_includes script, 'function backFaceMaterialEntityIds()'
    assert_includes script, 'backFaceMaterialEntityIds()'
    assert_includes script, 'check.entity_ids.map(String)'
    assert_includes script, "bindAction('inherit-all-group-materials-button'"
    assert_includes script, "querySelectorAll('.remove-back-material-button')"
    assert_includes script, "querySelectorAll('.inherit-group-material-button')"
    assert_match(/\.action-progress\s*\{[\s\S]*?height:\s*3px;/, style)
    assert_match(/\.action-progress\s*>\s*span[\s\S]*?animation:\s*action-progress-slide/, style)
    assert_includes style, '@keyframes action-progress-slide'
  end

  def test_targeted_fix_results_merge_into_existing_inspection
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')

    assert_includes script, 'function mergePartialInspection(partial)'
    assert_includes script, 'payload.partial_inspection'
    assert_includes script, 'mergePartialInspection(payload.inspection)'
    assert_includes script, 'replacements[rule.id] || rule'
  end

  def test_reversed_face_rule_has_bulk_reverse_action
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    dialog = File.read(File.expand_path('../seoul_space_verify/ui/main_dialog.rb', __dir__), encoding: 'UTF-8')
    style = File.read(File.expand_path('../seoul_space_verify/ui/main/style.css', __dir__), encoding: 'UTF-8')

    assert_includes script, "rule.id !== 'reversed_face'"
    assert_includes script, 'id="reverse-all-reversed-faces-button"'
    assert_includes script, '>면 일괄 뒤집기</button>'
    assert_includes script, 'global.sketchup.reverseAllReversedFaces('
    assert_includes script, 'reversedFaceEntityIds()'
    assert_includes script, 'ids.concat(item.entity_ids.map(String))'
    assert_includes dialog, "dlg.add_action_callback('reverseAllReversedFaces')"
    assert_includes script, "card.querySelector(':scope > .issue-list, :scope > .material-check-list')"
    assert_match(/\.rule-header-row\s*\{[\s\S]*?grid-template-columns:\s*minmax\(0, 1fr\) auto;/, style)
  end

  def test_result_buttons_follow_each_cards_options_and_results_have_modal
    html = File.read(File.expand_path('../seoul_space_verify/ui/main/index.html', __dir__), encoding: 'UTF-8')
    cards = html.scan(/<article class="inspection-type-card".*?<\/article>/m)

    assert_equal 3, cards.length
    cards.each do |card|
      assert_operator card.index('inspection-view-button'), :>, card.index('card-rule-count')
      assert_match(/class="inspection-view-button"[^>]*disabled/, card)
    end
    assert_match(/id="results-modal".*?aria-modal="true"/m, html)
    assert_match(/<section id="inspection-options".*?id="inspect-button".*?<\/section>/m, html)
  end
end
