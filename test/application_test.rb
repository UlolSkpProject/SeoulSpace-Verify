# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/modeling_inspector'
require_relative '../seoul_space_verify/application'

module Sketchup
  class << self
    attr_accessor :active_model
  end
end

class ApplicationTest < Minitest::Test
  class FakeModel
    attr_accessor :selection, :active_path
    attr_reader :operations

    def initialize(selection)
      @selection = selection
      @active_path = nil
      @operations = []
    end

    def start_operation(name, transparent)
      @operations << [:start, name, transparent]
    end

    def commit_operation
      @operations << [:commit]
    end

    def abort_operation
      @operations << [:abort]
    end
  end

  FakeEntity = Struct.new(:typename, :name, :persistent_id, keyword_init: true)
  FakeInspector = Struct.new(:result) do
    def inspect(_root, _ancestor_path = [])
      result
    end
  end
  FakeInspectionSession = Struct.new(:events, :solid_count, :overlap_pair_count, :total_steps) do
    def advance
      events.shift
    end
  end
  FakeIncrementalInspector = Struct.new(:session) do
    def begin_inspection(_root, _ancestor_path = [], _rule_ids = nil)
      session
    end
  end
  FakeMaterialService = Struct.new(:removed_count) do
    def remove_edge_materials(_root)
      removed_count
    end
  end

  class FakeFocusService
    attr_reader :focused_paths

    def focus_pair(_model, paths)
      @focused_paths = paths
      { ok: true }
    end
  end

  def setup
    @application = SeoulSpaceVerify::Application.new
  end

  def teardown
    Sketchup.active_model = nil
  end

  def test_requires_exactly_one_group
    Sketchup.active_model = FakeModel.new([])
    refute @application.selection_payload[:ok]

    Sketchup.active_model.selection = [entity('Group'), entity('Group')]
    refute @application.selection_payload[:ok]

    Sketchup.active_model.selection = [entity('ComponentInstance')]
    refute @application.selection_payload[:ok]
  end

  def test_accepts_one_group
    Sketchup.active_model = FakeModel.new([entity('Group', 'Modeling')])

    payload = @application.selection_payload

    assert payload[:ok]
    assert_equal 'Modeling', payload[:selection][:name]
  end

  def test_rm_selection_uses_the_same_group_validation
    Sketchup.active_model = FakeModel.new([entity('Group', 'Room Data')])

    payload = @application.selection_payload('rm')

    assert payload[:ok]
    assert_equal 'rm', payload[:inspection_type]
    assert_equal 'Room Data', payload[:selection][:name]

    Sketchup.active_model.selection = []
    error = @application.selection_payload('rm')
    refute error[:ok]
    assert_includes error[:message], 'RM Group'
  end

  def test_edge_material_removal_is_undoable_and_returns_fresh_inspection
    inspection = { ok: true, passed: true, issue_count: 0, rules: [] }
    application = SeoulSpaceVerify::Application.new(
      FakeInspector.new(inspection),
      FakeMaterialService.new(3)
    )
    model = FakeModel.new([entity('Group', 'Modeling')])
    Sketchup.active_model = model
    application.inspect_selected_group

    result = application.remove_edge_materials

    assert result[:ok]
    assert_equal 3, result[:removed_count]
    assert_equal inspection, result[:inspection]
    assert_equal [
      [:start, 'Remove Modeling Edge Materials', true],
      [:commit]
    ], model.operations
  end

  def test_material_service_is_created_for_pre_reload_application_instance
    application = SeoulSpaceVerify::Application.allocate

    service = application.send(:material_service)

    assert_instance_of SeoulSpaceVerify::ModelingMaterialService, service
  end

  def test_incremental_inspection_start_and_advance
    final_inspection = { ok: true, passed: true, issue_count: 0, rules: [] }
    session = FakeInspectionSession.new(
      [
        { ok: true, completed: false, current: 1, total: 2 },
        { ok: true, completed: true, current: 2, total: 2, inspection: final_inspection }
      ],
      4,
      3,
      2
    )
    application = SeoulSpaceVerify::Application.new(FakeIncrementalInspector.new(session))
    Sketchup.active_model = FakeModel.new([entity('Group', 'Modeling')])

    start = application.start_selected_group_inspection
    first = application.advance_modeling_inspection
    last = application.advance_modeling_inspection

    assert start[:ok]
    assert_equal 4, start[:solid_count]
    assert_equal 3, start[:overlap_pair_count]
    assert_equal 2, start[:total]
    refute first[:completed]
    assert last[:completed]
    assert_equal final_inspection, last[:inspection]
    refute application.advance_modeling_inspection[:ok]
  end

  def test_rm_inspection_reuses_the_incremental_modeling_rules
    session = FakeInspectionSession.new(
      [{ ok: true, completed: true, current: 1, total: 1, inspection: {} }],
      2,
      1,
      1
    )
    application = SeoulSpaceVerify::Application.new(FakeIncrementalInspector.new(session))
    Sketchup.active_model = FakeModel.new([entity('Group', 'RM')])

    payload = application.start_selected_group_inspection(['material'], 'rm')

    assert payload[:ok]
    assert_equal 'rm', payload[:inspection_type]
    assert_equal ['material'], payload[:selected_rule_ids]
  end

  def test_incremental_inspection_requires_at_least_one_selected_rule
    application = SeoulSpaceVerify::Application.new
    Sketchup.active_model = FakeModel.new([entity('Group', 'Modeling')])

    result = application.start_selected_group_inspection([])

    refute result[:ok]
    assert_includes result[:message], '하나 이상 선택'
  end

  def test_focus_model_groups_delegates_both_instance_paths
    focus_service = FakeFocusService.new
    application = SeoulSpaceVerify::Application.new(
      SeoulSpaceVerify::ModelingInspector.new,
      SeoulSpaceVerify::ModelingMaterialService.new,
      focus_service
    )
    Sketchup.active_model = FakeModel.new([])

    result = application.focus_model_groups(['10.20', '10.30'])

    assert result[:ok]
    assert_equal ['10.20', '10.30'], focus_service.focused_paths
  end

  private

  def entity(type, name = '')
    FakeEntity.new(typename: type, name: name, persistent_id: 42)
  end
end
