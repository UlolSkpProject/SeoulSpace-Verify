require 'minitest/autorun'

class UIMainMarkupTest < Minitest::Test
  def test_target_name_ids_match_role_keys
    html = File.read(File.expand_path('../seoul_space_verify/ui/main/index.html', __dir__), encoding: 'UTF-8')

    %w[modeling rm bounding_box].each do |role|
      assert_includes html, %(id="target-name-#{role}")
      assert_includes html, %(data-capture-role="#{role}")
    end
    assert_equal 3, html.scan(/class="secondary-button target-capture-button"[^>]*>현재 선택 지정<\/button>/).length
  end

  def test_target_status_rechecks_deleted_groups_and_model_changes
    script = File.read(File.expand_path('../seoul_space_verify/ui/main/app.js', __dir__), encoding: 'UTF-8')
    dialog = File.read(File.expand_path('../seoul_space_verify/ui/main_dialog.rb', __dir__), encoding: 'UTF-8')

    assert_includes script, 'global.sketchup.checkTargets(activeInspectionType);'
    assert_includes script, 'renderTargetStatus: renderTargetStatus'
    assert_includes dialog, "dlg.add_action_callback('checkTargets')"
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
