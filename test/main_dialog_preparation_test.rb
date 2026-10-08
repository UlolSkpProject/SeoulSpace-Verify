# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/ui/main_dialog'

class MainDialogPreparationTest < Minitest::Test
  class FakeApplication
    attr_accessor :preflight_results, :start_results
    attr_reader :preflight_calls, :start_calls

    def initialize
      @preflight_results = []
      @start_results = []
      @preflight_calls = []
      @start_calls = []
    end

    def preflight_selected_group_inspection(*args)
      @preflight_calls << args
      @preflight_results.shift || raise('unexpected preflight request')
    end

    def start_selected_group_inspection(*args, **keywords)
      @start_calls << [args, keywords]
      @start_results.shift || raise('unexpected inspection start')
    end
  end

  def setup
    @application = FakeApplication.new
    @dialog = SeoulSpaceVerify::UI::MainDialog.new(@application)
    @outputs = []
    @scheduled = []
    outputs = @outputs
    scheduled = @scheduled
    @dialog.define_singleton_method(:execute) { |name, payload| outputs << [name, payload] }
    @dialog.define_singleton_method(:schedule_inspection_step) { |generation| scheduled << generation }
  end

  def test_unchanged_model_starts_without_a_confirmation_dialog
    state = snapshot(false)
    @application.preflight_results << state
    @application.start_results << successful_start

    @dialog.send(:push_inspection, ['material'], 'modeling', 'all', nil, true)

    assert_equal ['renderInspectionStart'], @outputs.map(&:first)
    assert_equal [1], @scheduled
    assert_equal state, @application.start_calls.first.last[:expected_preflight]
    assert_equal [['material'], 'modeling', 'all', nil, true], @application.start_calls.first.first
  end

  def test_required_changes_prompt_without_starting_a_session_or_timer
    @application.preflight_results << snapshot(true)

    @dialog.send(:push_inspection, ['material'], 'modeling', 'all', nil, true)

    assert_equal ['renderInspectionPreparationPreflight'], @outputs.map(&:first)
    assert_equal 1, @outputs.last.last[:request_id]
    assert_empty @application.start_calls
    assert_empty @scheduled
  end

  def test_cancelled_confirmation_does_not_start_a_session
    @application.preflight_results << snapshot(true)
    @dialog.send(:push_inspection, ['material'], 'rm', 'all', nil, false)
    request_id = @outputs.last.last[:request_id]

    @dialog.send(:cancel_inspection_preparation, request_id)
    @dialog.send(:confirm_inspection_preparation, request_id)

    assert_empty @application.start_calls
    assert_empty @scheduled
    assert_equal ['renderInspectionPreparationPreflight'], @outputs.map(&:first)
  end

  def test_approval_uses_the_exact_server_side_preflight_snapshot
    state = snapshot(true)
    @application.preflight_results << state
    @application.start_results << successful_start
    @dialog.send(:push_inspection, ['material'], 'rm', 'visible', nil, false)
    request_id = @outputs.last.last[:request_id]

    @dialog.send(:confirm_inspection_preparation, request_id)

    assert_equal ['renderInspectionPreparationPreflight', 'renderInspectionStart'], @outputs.map(&:first)
    assert_equal state, @application.start_calls.first.last[:expected_preflight]
    assert_equal [['material'], 'rm', 'visible', nil, false], @application.start_calls.first.first
    assert_equal [1], @scheduled
    @dialog.send(:confirm_inspection_preparation, request_id)
    assert_equal 1, @application.start_calls.length
  end

  def test_wrong_confirmation_id_does_not_start_inspection
    @application.preflight_results << snapshot(true)
    @dialog.send(:push_inspection, ['material'], 'modeling')
    @dialog.send(:confirm_inspection_preparation, 999)

    assert_empty @application.start_calls
    assert_empty @scheduled
  end

  def test_stale_preflight_reprompts_for_changed_targets
    first = snapshot(true)
    refreshed = snapshot(true, 'changed')
    @application.preflight_results << first
    @application.start_results << refreshed.merge(ok: false, preflight_changed: true)
    @application.start_results << successful_start
    @dialog.send(:push_inspection, ['material'], 'rm')
    first_id = @outputs.last.last[:request_id]

    @dialog.send(:confirm_inspection_preparation, first_id)

    assert_equal ['renderInspectionPreparationPreflight', 'renderInspectionPreparationPreflight'],
                 @outputs.map(&:first)
    assert_equal 2, @outputs.last.last[:request_id]
    assert_equal 'changed', @outputs.last.last[:preflight][:candidate_groups][0][:path]
    assert_empty @scheduled

    @dialog.send(:confirm_inspection_preparation, 2)

    assert_equal refreshed, @application.start_calls.last.last[:expected_preflight]
    assert_equal ['renderInspectionStart'], @outputs.last(1).map(&:first)
    assert_equal [1], @scheduled
  end

  def test_stale_preflight_with_no_changes_starts_without_a_second_prompt
    @application.preflight_results << snapshot(true)
    refreshed = snapshot(false)
    @application.start_results << refreshed.merge(ok: false, preflight_changed: true)
    @application.start_results << successful_start
    @dialog.send(:push_inspection, ['material'], 'modeling')
    @dialog.send(:confirm_inspection_preparation, 1)

    assert_equal ['renderInspectionPreparationPreflight', 'renderInspectionStart'], @outputs.map(&:first)
    assert_equal 2, @application.start_calls.length
    assert_equal refreshed, @application.start_calls.last.last[:expected_preflight]
    assert_equal [1], @scheduled
  end

  def test_preflight_error_never_starts_inspection
    @application.preflight_results << { ok: false, preflight_error: true, message: 'read-only lookup failed' }
    @dialog.send(:push_inspection, ['material'], 'rm')

    assert_equal ['renderInspectionPreparationError'], @outputs.map(&:first)
    assert_equal 'read-only lookup failed', @outputs.last.last[:message]
    assert_empty @application.start_calls
    assert_empty @scheduled
  end

  def test_preparation_failure_reports_error_without_scheduling_timer
    @application.preflight_results << snapshot(true)
    @application.start_results << { ok: false, message: 'operation aborted' }
    @dialog.send(:push_inspection, ['material'], 'modeling')
    @dialog.send(:confirm_inspection_preparation, 1)

    assert_equal ['renderInspectionPreparationPreflight', 'renderInspection'], @outputs.map(&:first)
    assert_equal 'operation aborted', @outputs.last.last[:message]
    assert_empty @scheduled
  end

  def test_continuous_target_changes_fail_closed
    @application.preflight_results << snapshot(false)
    refreshed = snapshot(false, 'new')
    @application.start_results << refreshed.merge(ok: false, preflight_changed: true)
    @application.start_results << refreshed.merge(ok: false, preflight_changed: true)

    @dialog.send(:push_inspection, ['material'], 'modeling')

    assert_equal ['renderInspectionPreparationError'], @outputs.map(&:first)
    assert_empty @scheduled
    assert_equal 2, @application.start_calls.length
  end

  private

  def snapshot(required, path = 'Original')
    { ok: true,
      inspection_type: 'modeling',
      preflight: {
        required: required, requires_unique: required, requires_normalization: false,
        candidate_group_count: required ? 1 : 0,
        candidate_groups: required ? [{ path: path, requires_unique: true }] : [],
        counts_exact: !required
      } }
  end

  def successful_start
    { ok: true, root: { name: 'Modeling' }, total: 1, inspection_type: 'modeling' }
  end
end
