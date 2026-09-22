require 'minitest/autorun'

class UIMainMarkupTest < Minitest::Test
  def test_target_name_ids_match_role_keys
    html = File.read(File.expand_path('../seoul_space_verify/ui/main/index.html', __dir__), encoding: 'UTF-8')

    %w[modeling rm bounding_box].each do |role|
      assert_includes html, %(id="target-name-#{role}")
      assert_includes html, %(data-capture-role="#{role}")
    end
    assert_equal 3, html.scan(/class="secondary-button target-capture-button"[^>]*>그룹 선택<\/button>/).length
    assert_includes html, 'id="group-picker-modal"'
    assert_includes html, 'id="group-picker-options"'
  end

  def test_target_status_rechecks_deleted_groups_and_model_changes
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    dialog = File.read(File.expand_path('../seoul_space_verify/ui/main_dialog.rb', __dir__), encoding: 'UTF-8')

    assert_includes script, 'global.sketchup.checkTargets(activeInspectionType);'
    assert_includes script, 'renderTargetStatus: renderTargetStatus'
    assert_includes dialog, "dlg.add_action_callback('checkTargets')"
  end

  def test_group_picker_uses_top_level_group_bridge
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    dialog = File.read(File.expand_path('../seoul_space_verify/ui/main_dialog.rb', __dir__), encoding: 'UTF-8')

    assert_includes script, 'global.sketchup.groupTargetOptions'
    assert_includes script, 'global.sketchup.chooseGroupTarget'
    assert_includes script, 'receiveGroupTargetOptions: receiveGroupTargetOptions'
    assert_includes dialog, "dlg.add_action_callback('groupTargetOptions')"
    assert_includes dialog, "dlg.add_action_callback('chooseGroupTarget')"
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

    assert_includes script, "var collapsible = hasChecks || details !== '';"
    assert_includes script, 'class="material-check-toggle"'
    assert_includes script, "querySelectorAll('.material-check-toggle:not(:disabled)')"
  end

  def test_origin_move_hover_only_reports_missing_rm_or_modeling
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')

    assert_includes script, "missingMessages.push('RM 그룹이 선택되지 않았습니다.');"
    assert_includes script, "missingMessages.push('모델링 그룹이 선택되지 않았습니다.');"
    refute_includes script, "var moveTitle = allTargetsReady ? 'Modeling, RM, BB를 함께 이동'"
  end

  def test_each_inspection_card_has_thin_progress_line_without_numeric_label
    html = File.read(File.expand_path('../seoul_space_verify/ui/main/index.html', __dir__), encoding: 'UTF-8')
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    style = File.read(File.expand_path('../seoul_space_verify/ui/main/style.css', __dir__), encoding: 'UTF-8')

    %w[modeling rm bounding_box].each do |type|
      assert_includes html, %(data-card-progress="#{type}")
    end
    assert_equal 3, html.scan(/class="card-progress"/).length
    assert_includes script, 'setCardProgress(activeInspectionType, payload.current, payload.total);'
    assert_includes script, 'resetCardProgress();'
    assert_match(/\.card-progress\s*\{[\s\S]*?height:\s*3px;/, style)
    assert_match(/\.card-progress-fill\s*\{[\s\S]*?transition:\s*width 120ms linear;/, style)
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
