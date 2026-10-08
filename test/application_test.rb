# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/inspectors/modeling_inspector'
require_relative '../seoul_space_verify/app/application'

module Sketchup
  class << self
    attr_accessor :active_model
  end
end

module Geom
  class Transformation
    attr_reader :offset, :angle

    def initialize(offset = [0.0, 0.0, 0.0], angle = 0.0)
      @offset = offset
      @angle = angle
    end

    def self.translation(offset)
      new(offset)
    end

    def *(other)
      cos = Math.cos(angle)
      sin = Math.sin(angle)
      x = offset[0] + (cos * other.offset[0]) - (sin * other.offset[1])
      y = offset[1] + (sin * other.offset[0]) + (cos * other.offset[1])
      self.class.new([x, y, offset[2] + other.offset[2]], angle + other.angle)
    end

    def inverse
      cos = Math.cos(angle)
      sin = Math.sin(angle)
      x = (-cos * offset[0]) - (sin * offset[1])
      y = (sin * offset[0]) - (cos * offset[1])
      self.class.new([x, y, -offset[2]], -angle)
    end
  end
end

class ApplicationTest < Minitest::Test
  class FakeModel
    attr_accessor :selection, :active_path, :path
    attr_reader :operations, :layers, :entities

    def initialize(selection)
      @selection = selection
      @active_path = nil
      @operations = []
      @layers = FakeTags.new
      @entities = []
      @entities_by_pid = {}
      @options = { 'UnitsOptions' => { 'LengthUnit' => 0 } }
      Array(selection).each { |entity| register_entity(entity) }
    end

    attr_reader :options

    def register_entity(entity)
      @entities << entity unless @entities.include?(entity)
      if entity.respond_to?(:persistent_id) && entity.persistent_id
        @entities_by_pid[entity.persistent_id.to_i] = entity
      end
      entity
    end

    def find_entity_by_persistent_id(persistent_id)
      @entities_by_pid[persistent_id.to_i]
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

  FakeEntity = Struct.new(:typename, :name, :persistent_id, :parent, :deleted, keyword_init: true) do
    def valid?
      !deleted
    end
  end
  FakeTag = Struct.new(:name)
  class FakeTags
    attr_reader :items

    def initialize
      @items = {}
      @default = FakeTag.new('Untagged')
    end

    def [](name)
      return @default if name == 0

      @items[name]
    end

    def add(name)
      @items[name] ||= FakeTag.new(name)
    end
  end

  class FakeMoveGroup
    attr_accessor :transformation, :layer, :parent
    attr_reader :name, :persistent_id

    def initialize(name, persistent_id)
      @name = name
      @persistent_id = persistent_id
      @transformation = Geom::Transformation.new
    end

    def typename
      'Group'
    end

    def locked?
      false
    end
  end
  FakeInspector = Struct.new(:result) do
    def inspect(
      _root,
      _ancestor_path = [],
      _rule_ids = nil,
      _inspection_type = 'modeling',
      _overlap_scope = 'all',
      *_rest
    )
      result
    end

    def begin_inspection(
      root,
      ancestor_path = [],
      rule_ids = nil,
      inspection_type = 'modeling',
      overlap_scope = 'all',
      *_rest,
      **_options
    )
      inspection = inspect(root, ancestor_path, rule_ids, inspection_type, overlap_scope)
      FakeInspectionSession.new(
        [{ ok: true, completed: true, inspection: inspection }],
        0,
        0,
        1
      )
    end
  end
  FakeInspectionSession = Struct.new(:events, :solid_count, :overlap_pair_count, :total_steps) do
    def advance
      events.shift
    end

    def cancel
      @cancelled = true
    end

    def cancelled?
      @cancelled == true
    end

    def rm_modeling_overlap_pair_count
      0
    end
  end
  FakeIncrementalInspector = Struct.new(
    :session,
    :inspection_type,
    :overlap_scope,
    :reference_root,
    :reference_ancestor_path,
    :building_type,
    :adjacency_length_tolerance,
    :overlap_thin_threshold_inches,
    :direct_overlap_threshold_inches
  ) do
    def begin_inspection(
      _root,
      _ancestor_path = [],
      _rule_ids = nil,
      type = 'modeling',
      scope = 'all',
      modeling_root = nil,
      modeling_path = [],
      selected_building_type = nil,
      **options
    )
      self.inspection_type = type
      self.overlap_scope = scope
      self.reference_root = modeling_root
      self.reference_ancestor_path = modeling_path
      self.building_type = selected_building_type
      self.adjacency_length_tolerance = options[:adjacency_length_tolerance]
      self.overlap_thin_threshold_inches = options[:overlap_thin_threshold_inches]
      self.direct_overlap_threshold_inches = options[:direct_overlap_threshold_inches]
      session
    end
  end
  class FakePreflightInspector < FakeIncrementalInspector
    attr_accessor :preflight_result, :preflight_exception
    attr_reader :preflight_roots, :preflight_call_count, :begin_call_count

    def preflight_inspection_preparation(roots)
      @preflight_call_count = @preflight_call_count.to_i + 1
      @preflight_roots = roots
      raise preflight_exception if preflight_exception

      preflight_result || {
        required: false, requires_unique: false, requires_normalization: false,
        candidate_group_count: 0, candidate_groups: [], counts_exact: true
      }
    end

    def begin_inspection(*arguments, **options)
      @begin_call_count = @begin_call_count.to_i + 1
      super
    end
  end

  FakeMaterialService = Struct.new(:removed_count) do
    attr_reader :last_root, :last_entity, :last_entity_id

    def remove_edge_materials(root)
      @last_root = root
      removed_count
    end

    def remove_back_material_entity(entity)
      @last_entity = entity
      removed_count
    end

    def copy_front_material_to_back_entity(entity)
      @last_entity = entity
      removed_count
    end

    def inherit_group_material(root, entity_id)
      @last_root = root
      @last_entity_id = entity_id
      inheritance_result
    end

    def inherit_all_group_materials(root)
      @last_root = root
      inheritance_result
    end

    private

    def inheritance_result
      { painted_faces: removed_count, painted_back_faces: 0, cleared_groups: 1 }
    end
  end

  class FakeBoundingBoxInspector
    attr_reader :bounding_box, :modeling, :ancestor_path, :rule_ids

    def initialize(session: nil, result: nil, removed_count: 0, model_bounds_match: true)
      @session = session
      @result = result || { ok: true, passed: true, issue_count: 0, rules: [] }
      @removed_count = removed_count
      @model_bounds_match = model_bounds_match
    end

    def begin_inspection(bounding_box, modeling, ancestor_path, rule_ids)
      record(bounding_box, modeling, ancestor_path, rule_ids)
      @session || FakeInspectionSession.new(
        [{ ok: true, completed: true, inspection: @result }],
        0,
        0,
        1
      )
    end

    def inspect(bounding_box, modeling, ancestor_path = [], rule_ids = nil)
      record(bounding_box, modeling, ancestor_path, rule_ids)
      @result
    end

    def remove_materials(bounding_box)
      @bounding_box = bounding_box
      @removed_count
    end

    def world_center_xy(_bounding_box, _ancestor_path)
      [1.0, 2.0]
    end

    def model_bounds_match?(_bounding_box, _modeling, _ancestor_path)
      @model_bounds_match
    end

    private

    def record(bounding_box, modeling, ancestor_path, rule_ids)
      @bounding_box = bounding_box
      @modeling = modeling
      @ancestor_path = ancestor_path
      @rule_ids = rule_ids
    end
  end

  class FakeUnusedItemsInspector
    attr_reader :model, :rule_ids, :removed_kind, :removed_ids

    def initialize(inspection, removed_count: 0)
      @inspection = inspection
      @removed_count = removed_count
    end

    def begin_inspection(model, rule_ids)
      @model = model
      @rule_ids = rule_ids
      FakeInspectionSession.new(
        [{ ok: true, completed: true, inspection: @inspection }],
        0,
        0,
        1
      )
    end

    def inspect(model)
      @model = model
      @inspection
    end

    def remove(model, kind, entity_ids)
      @model = model
      @removed_kind = kind
      @removed_ids = entity_ids
      @removed_count
    end
  end

  class FakeFocusService
    attr_reader :focused_options, :framed_overlap

    def initialize(events = nil)
      @events = events
    end

    def focus_entities(_model, options)
      @focused_options = options
      @events << :focus if @events
      { ok: true }
    end

    def frame_overlap(model, geometry, view:, projection:)
      @framed_overlap = [model, geometry, view, projection]
      @events << :frame_overlap if @events
      { ok: true }
    end

    def restore
      { ok: true, restored: true }
    end
  end

  class FakePairInspector
    attr_reader :requested_paths

    def overlap_record(paths, inspection_type = nil)
      @requested_paths = paths
      {
        volume: 0.002314,
        geometry: { triangles: [:triangle], lines: [:line] },
        native_type: inspection_type.to_s == 'rm' ? 'modeling_rm' : 'modeling'
      }
    end
  end

  class FakeOverlayService
    attr_reader :shown, :clear_count

    def initialize(events = nil)
      @clear_count = 0
      @events = events
    end

    def show(model, geometry)
      @shown = [model, geometry]
      @events << :overlay if @events
      { ok: true, overlay: true }
    end

    def clear
      @clear_count += 1
      @events << :clear if @events
      { ok: true, cleared: true }
    end
  end

  def setup
    @application = SeoulSpaceVerify::Application.new
  end

  def teardown
    Sketchup.active_model = nil
  end

  def test_unused_item_inspection_does_not_require_a_group_target_and_cleanup_is_undoable
    inspection = {
      ok: true,
      inspection_type: 'unused',
      passed: false,
      issue_count: 2,
      warning_count: 2,
      error_count: 0,
      root: { name: '모델 전체' },
      rules: []
    }
    unused_inspector = FakeUnusedItemsInspector.new(inspection, removed_count: 2)
    model = FakeModel.new([])
    Sketchup.active_model = model
    application = SeoulSpaceVerify::Application.new(
      FakeInspector.new(inspection),
      FakeMaterialService.new(0),
      FakeFocusService.new,
      FakeOverlayService.new,
      FakeBoundingBoxInspector.new,
      unused_inspector
    )

    started = application.start_selected_group_inspection(
      ['unused_items'],
      'unused'
    )
    assert started[:ok], started[:message]
    assert_equal ['unused_items'], unused_inspector.rule_ids
    assert_same model, unused_inspector.model
    application.advance_modeling_inspection

    result = application.remove_unused_items('unused_materials', %w[10 11])

    assert result[:ok], result[:message]
    assert_equal 'unused_materials', unused_inspector.removed_kind
    assert_equal %w[10 11], unused_inspector.removed_ids
    assert_equal inspection, result[:inspection]
    assert_equal [
      [:start, 'Remove Unused Model Items', true],
      [:commit]
    ], model.operations
  end

  def test_unused_item_inspector_is_lazily_created_for_an_application_from_before_reload
    model = FakeModel.new([])
    Sketchup.active_model = model
    application = SeoulSpaceVerify::Application.new
    application.remove_instance_variable(:@unused_items_inspector)

    result = application.start_selected_group_inspection(['unused_items'], 'unused')

    assert result[:ok], result[:message]
    assert_instance_of SeoulSpaceVerify::UnusedItemsInspector,
                       application.instance_variable_get(:@unused_items_inspector)
  end

  def test_group_target_options_list_only_top_level_groups_and_mark_current_role
    modeling = FakeMoveGroup.new('Modeling', 101)
    room_data = FakeMoveGroup.new('Room Data', 102)
    component = entity('ComponentInstance', 'Component')
    model = FakeModel.new([])
    model.define_singleton_method(:entities) { [modeling, component, room_data] }
    [modeling, component, room_data].each { |entity| model.register_entity(entity) }
    Sketchup.active_model = model

    assigned = @application.choose_group_target('modeling', '101')
    assert assigned[:ok], assigned[:message]

    payload = @application.group_target_options('modeling')
    assert payload[:ok], payload[:message]
    assert_equal ['Modeling', 'Room Data'], payload[:options].map { |option| option[:name] }
    assert_equal [true, false], payload[:options].map { |option| option[:selected] }
  end

  def test_choose_group_target_does_not_depend_on_current_sketchup_selection
    modeling = FakeMoveGroup.new('Modeling', 201)
    rm = FakeMoveGroup.new('RM', 202)
    model = FakeModel.new([])
    model.define_singleton_method(:entities) { [modeling, rm] }
    [modeling, rm].each { |entity| model.register_entity(entity) }
    Sketchup.active_model = model

    result = @application.choose_group_target('rm', '202')

    assert result[:ok], result[:message]
    assert_equal 'RM', result.dig(:targets, :rm, :name)
    assert_empty model.selection
  end

  class FakeTaggedGroup
    attr_accessor :layer, :parent, :transformation
    attr_reader :name, :persistent_id, :entities

    def initialize(name, persistent_id, entities: [], layer: nil)
      @name = name
      @persistent_id = persistent_id
      @entities = entities
      @layer = layer
      @transformation = Geom::Transformation.new
    end

    def typename
      'Group'
    end

    def locked?
      false
    end

    def valid?
      true
    end
  end

  FakeTaggedDefinition = Struct.new(:entities, :name)

  class FakeTaggedComponent < FakeTaggedGroup
    attr_reader :definition

    def initialize(name, persistent_id, entities: [], layer: nil)
      super(name, persistent_id, entities: [], layer: layer)
      @definition = FakeTaggedDefinition.new(entities, "#{name} Definition")
    end

    def typename
      'ComponentInstance'
    end
  end

  def test_clear_group_target_removes_only_the_requested_role
    modeling = entity('Group', 'Modeling')
    rm = entity('Group', 'RM')
    model = FakeModel.new([modeling])
    Sketchup.active_model = model
    assert capture_target(@application, 'modeling', Sketchup.active_model.selection.first)[:ok]
    model.selection = [rm]
    assert capture_target(@application, 'rm', Sketchup.active_model.selection.first)[:ok]

    result = @application.clear_group_target('rm', 'rm')

    assert result[:ok], result[:message]
    assert_equal 'rm', result[:cleared_role]
    assert_nil result.dig(:targets, :rm)
    assert_equal 'Modeling', result.dig(:targets, :modeling, :name)
    assert_includes result[:message], '선택을 해제'
  end

  def test_choose_group_target_rejects_entity_outside_top_level_group_list
    top_level = FakeMoveGroup.new('Top', 301)
    nested = FakeMoveGroup.new('Nested', 302)
    parent = FakeMoveGroup.new('Parent', 303)
    nested.parent = parent
    model = FakeModel.new([])
    model.register_entity(nested)
    model.define_singleton_method(:entities) { [top_level] }
    Sketchup.active_model = model

    result = @application.choose_group_target('modeling', '302')

    refute result[:ok]
    assert_nil result.dig(:targets, :modeling)
  end

  def test_deleted_target_is_invalidated_and_does_not_reappear
    target = entity('Group', 'RM')
    model = FakeModel.new([target])
    Sketchup.active_model = model
    assert capture_target(@application, 'rm', Sketchup.active_model.selection.first)[:ok]

    target.deleted = true
    refute @application.selection_payload('rm')[:ok]
    assert_nil @application.selection_payload('rm').dig(:targets, :rm)

    target.deleted = false
    refute @application.selection_payload('rm')[:ok]
  end

  def test_model_switch_invalidates_all_role_targets_permanently
    first_model = FakeModel.new([])
    Sketchup.active_model = first_model
    %w[modeling rm bounding_box].each do |role|
      capture_target(@application, role, entity('Group', role))
    end
    assert_equal 3, @application.selection_payload('modeling')[:targets].length

    Sketchup.active_model = FakeModel.new([])
    assert_empty @application.selection_payload('modeling')[:targets]

    Sketchup.active_model = first_model
    assert_empty @application.selection_payload('modeling')[:targets]
  end

  def test_model_switch_prevents_action_on_previously_inspected_group
    material_service = FakeMaterialService.new(1)
    application = SeoulSpaceVerify::Application.new(
      FakeInspector.new({ ok: true, passed: true, issue_count: 0, rules: [] }),
      material_service
    )
    Sketchup.active_model = FakeModel.new([entity('Group', 'Modeling')])
    assert capture_target(application, 'modeling', Sketchup.active_model.selection.first)[:ok]
    assert complete_inspection(application, 'modeling')[:ok]

    next_model = FakeModel.new([])
    Sketchup.active_model = next_model
    result = application.remove_edge_materials

    refute result[:ok]
    assert_empty next_model.operations
    assert_nil material_service.last_root
  end

  def test_group_picker_does_not_change_group_geometry_or_start_an_operation
    target = FakeMoveGroup.new('Modeling', 1)
    model = FakeModel.new([target])
    Sketchup.active_model = model

    assert capture_target(@application, 'modeling', Sketchup.active_model.selection.first)[:ok]
    assert_equal [target], model.selection
    assert_equal [0.0, 0.0, 0.0], target.transformation.offset
    assert_empty model.operations
  end

  def test_group_picker_keeps_modeling_group_after_sketchup_selection_changes
    Sketchup.active_model = FakeModel.new([entity('Group', 'Modeling')])
    capture_target(@application, 'modeling', Sketchup.active_model.selection.first)
    Sketchup.active_model.selection = []

    payload = @application.selection_payload

    assert payload[:ok]
    assert_equal 'Modeling', payload[:selection][:name]
  end

  def test_selection_payload_reports_current_model_filename
    model = FakeModel.new([])
    model.path = 'C:\\Projects\\Seoul Tower.skp'
    Sketchup.active_model = model

    assert_equal 'Seoul Tower.skp', @application.selection_payload[:model_filename]
    assert_equal 'Seoul Tower.skp', @application.selection_payload('bounding_box')[:model_filename]

    model.path = ''
    assert_equal '저장되지 않은 모델', @application.selection_payload[:model_filename]
  end

  def test_selection_payload_hides_missing_modeling_target_warning
    Sketchup.active_model = FakeModel.new([])

    payload = @application.selection_payload('modeling')

    refute payload[:ok]
    assert_nil payload[:message]
  end

  def test_selection_payload_defaults_building_type_from_model_filename
    model = FakeModel.new([])
    Sketchup.active_model = model

    model.path = 'C:\\Projects\\U_SB_260930_station.skp'
    assert_equal 'subway', @application.selection_payload[:building_type]

    model.path = 'C:\\Projects\\U_SB_26093_station.skp'
    assert_nil @application.selection_payload[:building_type]

    model.path = 'C:\\Projects\\P_AB_260930_library.skp'
    assert_equal 'public', @application.selection_payload[:building_type]

    model.path = ''
    assert_nil @application.selection_payload[:building_type]
  end

  def test_selection_payload_does_not_expose_door_tolerance_controls
    model = FakeModel.new([])
    Sketchup.active_model = model

    [0, 2, 4].each do |length_unit|
      model.options['UnitsOptions']['LengthUnit'] = length_unit
      payload = @application.selection_payload('rm')
      refute payload.key?(:door_overlap_tolerance)
      refute payload.key?(:door_overlap_tolerance_unit)
    end
  end

  def test_group_picker_target_can_be_reassigned
    first_group = entity('Group', 'First')
    model = FakeModel.new([first_group])
    Sketchup.active_model = model

    first = capture_target(@application, 'modeling', Sketchup.active_model.selection.first)
    assert first[:ok]
    assert_equal [first_group], model.selection

    second_group = entity('Group', 'Second')
    model.selection = [second_group]
    second = capture_target(@application, 'modeling', Sketchup.active_model.selection.first)

    assert second[:ok]
    assert_equal 'Second', second.dig(:targets, :modeling, :name)
    assert_equal [second_group], model.selection
  end

  def test_failed_group_picker_choice_does_not_clear_existing_targets
    modeling = entity('Group', 'Modeling')
    Sketchup.active_model = FakeModel.new([modeling])
    assert capture_target(@application, 'modeling', modeling)[:ok]

    failure = @application.choose_group_target('rm', '999999')

    refute failure[:ok]
    assert_equal 'Modeling', failure[:targets][:modeling][:name]
    assert @application.selection_payload('modeling')[:ok]
  end

  def test_rm_target_is_captured_independently
    Sketchup.active_model = FakeModel.new([entity('Group', 'Room Data')])
    capture_target(@application, 'rm', Sketchup.active_model.selection.first)
    Sketchup.active_model.selection = []

    payload = @application.selection_payload('rm')

    assert payload[:ok]
    assert_equal 'rm', payload[:inspection_type]
    assert_equal 'Room Data', payload[:selection][:name]
  end

  def test_bounding_box_targets_are_assigned_explicitly_without_name_or_selection_order
    bounding_box = entity('Group', 'Group A')
    modeling = entity('Group', 'Group B')
    Sketchup.active_model = FakeModel.new([])
    capture_target(@application, 'modeling', modeling)
    capture_target(@application, 'bounding_box', bounding_box)

    payload = @application.selection_payload('bounding_box')

    assert payload[:ok]
    assert_equal 'Group A', payload[:selections][:bounding_box][:name]
    assert_equal 'Group B', payload[:selections][:modeling][:name]
  end

  def test_bounding_box_target_is_ready_without_modeling_target
    Sketchup.active_model = FakeModel.new([])
    capture_target(@application, 'bounding_box', entity('Group', 'BoundingBox'))
    payload = @application.selection_payload('bounding_box')

    assert payload[:ok]
    assert_equal 'BoundingBox', payload[:targets][:bounding_box][:name]
    assert_nil payload[:targets][:modeling]
  end

  def test_bounding_box_model_bounds_rule_requires_modeling_target
    session = FakeInspectionSession.new([], 0, 0, 1)
    bbox_inspector = FakeBoundingBoxInspector.new(session: session)
    application = SeoulSpaceVerify::Application.new(
      SeoulSpaceVerify::ModelingInspector.new,
      SeoulSpaceVerify::ModelingMaterialService.new,
      FakeFocusService.new,
      FakeOverlayService.new,
      bbox_inspector
    )
    Sketchup.active_model = FakeModel.new([])
    capture_target(application, 'bounding_box', entity('Group', 'BoundingBox'))

    allowed = application.start_selected_group_inspection(
      ['bounding_box_material'],
      'bounding_box'
    )
    application.cancel_modeling_inspection
    blocked = application.start_selected_group_inspection(
      ['bounding_box_model_bounds'],
      'bounding_box'
    )

    assert allowed[:ok]
    assert_nil bbox_inspector.modeling
    refute blocked[:ok]
    assert_includes blocked[:message], 'Modeling Group'
  end

  def test_bounding_box_inspection_routes_both_roles_to_the_dedicated_inspector
    session = FakeInspectionSession.new([], 0, 0, 2)
    bbox_inspector = FakeBoundingBoxInspector.new(session: session)
    application = SeoulSpaceVerify::Application.new(
      SeoulSpaceVerify::ModelingInspector.new,
      SeoulSpaceVerify::ModelingMaterialService.new,
      FakeFocusService.new,
      FakeOverlayService.new,
      bbox_inspector
    )
    modeling = entity('Group', 'Modeling')
    bounding_box = entity('Group', 'BoundingBox')
    Sketchup.active_model = FakeModel.new([])
    capture_target(application, 'modeling', modeling)
    capture_target(application, 'bounding_box', bounding_box)

    payload = application.start_selected_group_inspection(
      %w[bounding_box_solid_aabb bounding_box_center],
      'bounding_box'
    )

    assert payload[:ok]
    assert_same bounding_box, bbox_inspector.bounding_box
    assert_same modeling, bbox_inspector.modeling
    assert_equal %w[bounding_box_solid_aabb bounding_box_center], bbox_inspector.rule_ids
    assert_equal 'BoundingBox', payload[:selections][:bounding_box][:name]
  end

  def test_bounding_box_material_removal_is_undoable_and_reruns_the_same_pair
    inspection = { ok: true, passed: true, issue_count: 0, rules: [] }
    bbox_inspector = FakeBoundingBoxInspector.new(result: inspection, removed_count: 4)
    application = SeoulSpaceVerify::Application.new(
      SeoulSpaceVerify::ModelingInspector.new,
      SeoulSpaceVerify::ModelingMaterialService.new,
      FakeFocusService.new,
      FakeOverlayService.new,
      bbox_inspector
    )
    bounding_box = entity('Group', 'BoundingBox')
    modeling = entity('Group', 'Modeling')
    model = FakeModel.new([])
    Sketchup.active_model = model
    capture_target(application, 'bounding_box', bounding_box)
    capture_target(application, 'modeling', modeling)
    complete_inspection(application, 'bounding_box')

    result = application.remove_bounding_box_materials

    assert result[:ok]
    assert_equal 4, result[:removed_count]
    assert_equal inspection, result[:inspection]
    assert_same bounding_box, bbox_inspector.bounding_box
    assert_same modeling, bbox_inspector.modeling
    assert_equal [[:start, 'Remove BoundingBox Materials', true], [:commit]], model.operations
  end

  def test_bounding_box_tag_action_creates_then_reuses_tag_and_reruns_inspection
    inspection = { ok: true, passed: true, issue_count: 0, rules: [] }
    bbox_inspector = FakeBoundingBoxInspector.new(result: inspection)
    application = SeoulSpaceVerify::Application.new(
      SeoulSpaceVerify::ModelingInspector.new,
      SeoulSpaceVerify::ModelingMaterialService.new,
      FakeFocusService.new,
      FakeOverlayService.new,
      bbox_inspector
    )
    model = FakeModel.new([])
    Sketchup.active_model = model
    bounding_box = FakeMoveGroup.new('BoundingBox', 1)
    modeling = FakeMoveGroup.new('Modeling', 2)
    capture_target(application, 'bounding_box', bounding_box)
    capture_target(application, 'modeling', modeling)
    complete_inspection(application, 'bounding_box')

    created = application.assign_bounding_box_tag

    assert created[:ok], created[:message]
    assert_equal 'boundingbox', bounding_box.layer.name
    assert_equal 1, model.layers.items.length
    assert_equal inspection, created[:inspection]
    assert_equal [[:start, 'Assign Bounding Box Tag', true], [:commit]], model.operations

    bounding_box.layer = FakeTag.new('other')
    reused = application.assign_bounding_box_tag

    assert reused[:ok], reused[:message]
    assert_same model.layers['boundingbox'], bounding_box.layer
    assert_equal 1, model.layers.items.length
    assert_same bounding_box, bbox_inspector.bounding_box
    assert_same modeling, bbox_inspector.modeling
  end

  def test_bounding_box_center_correction_moves_all_three_groups_together
    bbox_inspector = FakeBoundingBoxInspector.new
    application = SeoulSpaceVerify::Application.new(
      SeoulSpaceVerify::ModelingInspector.new,
      SeoulSpaceVerify::ModelingMaterialService.new,
      FakeFocusService.new,
      FakeOverlayService.new,
      bbox_inspector
    )
    model = FakeModel.new([])
    Sketchup.active_model = model
    modeling = FakeMoveGroup.new('Modeling', 1)
    rm = FakeMoveGroup.new('RM', 2)
    bounding_box = FakeMoveGroup.new('BoundingBox', 3)
    capture_target(application, 'modeling', modeling)
    capture_target(application, 'rm', rm)
    capture_target(application, 'bounding_box', bounding_box)

    result = application.move_bounding_box_to_origin

    assert result[:ok], result[:message]
    [modeling, rm, bounding_box].each do |group|
      assert_equal [-1.0, -2.0, 0.0], group.transformation.offset
    end
    assert_equal [[:start, 'Move Verification Groups to Origin', true], [:commit]], model.operations
    assert_same bounding_box, bbox_inspector.bounding_box
    assert_same modeling, bbox_inspector.modeling
  end

  def test_bounding_box_center_correction_is_blocked_when_model_bounds_mismatch
    bbox_inspector = FakeBoundingBoxInspector.new(model_bounds_match: false)
    application = SeoulSpaceVerify::Application.new(
      SeoulSpaceVerify::ModelingInspector.new,
      SeoulSpaceVerify::ModelingMaterialService.new,
      FakeFocusService.new,
      FakeOverlayService.new,
      bbox_inspector
    )
    model = FakeModel.new([])
    Sketchup.active_model = model
    modeling = FakeMoveGroup.new('Modeling', 1)
    rm = FakeMoveGroup.new('RM', 2)
    bounding_box = FakeMoveGroup.new('BoundingBox', 3)
    capture_target(application, 'modeling', modeling)
    capture_target(application, 'rm', rm)
    capture_target(application, 'bounding_box', bounding_box)

    result = application.move_bounding_box_to_origin

    refute result[:ok]
    assert_equal 'Bounding Box가 올바르지 않기 때문에 이동할 수 없습니다.', result[:message]
    assert_empty model.operations
    [modeling, rm, bounding_box].each do |group|
      assert_equal [0.0, 0.0, 0.0], group.transformation.offset
    end
  end

  def test_bounding_box_center_correction_requires_all_three_targets
    Sketchup.active_model = FakeModel.new([])
    capture_target(@application, 'modeling', entity('Group', 'Modeling'))
    capture_target(@application, 'bounding_box', entity('Group', 'BoundingBox'))

    result = @application.move_bounding_box_to_origin

    refute result[:ok]
    assert_includes result[:message], '모두 지정'
  end

  def test_nested_group_cannot_replace_an_existing_bounding_box_target
    bbox_inspector = FakeBoundingBoxInspector.new
    application = SeoulSpaceVerify::Application.new(
      SeoulSpaceVerify::ModelingInspector.new,
      SeoulSpaceVerify::ModelingMaterialService.new,
      FakeFocusService.new,
      FakeOverlayService.new,
      bbox_inspector
    )
    model = FakeModel.new([])
    Sketchup.active_model = model
    modeling = FakeMoveGroup.new('Modeling', 1)
    rm = FakeMoveGroup.new('RM', 2)
    bounding_box = FakeMoveGroup.new('BoundingBox', 3)
    capture_target(application, 'modeling', modeling)
    capture_target(application, 'rm', rm)
    capture_target(application, 'bounding_box', bounding_box)
    nested = FakeMoveGroup.new('Nested', 4)
    nested.parent = modeling
    model.active_path = [modeling]
    model.selection = [nested]

    result = capture_target(application, 'bounding_box', Sketchup.active_model.selection.first)

    refute result[:ok]
    assert_includes result[:message], '최상위'
    assert_equal 'BoundingBox', result.dig(:targets, :bounding_box, :name)
    assert_equal [0.0, 0.0, 0.0], bounding_box.transformation.offset
    assert_empty model.operations
  end

  def test_group_under_rotated_parent_is_not_captured_or_transformed
    bbox_inspector = FakeBoundingBoxInspector.new
    application = SeoulSpaceVerify::Application.new(
      SeoulSpaceVerify::ModelingInspector.new,
      SeoulSpaceVerify::ModelingMaterialService.new,
      FakeFocusService.new,
      FakeOverlayService.new,
      bbox_inspector
    )
    model = FakeModel.new([])
    Sketchup.active_model = model
    parent = FakeMoveGroup.new('Rotated Parent', 4)
    parent.transformation = Geom::Transformation.new([0.0, 0.0, 0.0], Math::PI / 2.0)
    modeling = FakeMoveGroup.new('Modeling', 1)
    rm = FakeMoveGroup.new('RM', 2)
    bounding_box = FakeMoveGroup.new('BoundingBox', 3)
    modeling.parent = parent
    model.active_path = [parent]
    model.selection = [modeling]

    result = capture_target(application, 'modeling', Sketchup.active_model.selection.first)

    refute result[:ok]
    assert_includes result[:message], '최상위'
    assert_nil result.dig(:targets, :modeling)
    [modeling, rm, bounding_box].each do |group|
      assert_equal [0.0, 0.0, 0.0], group.transformation.offset
    end
    assert_empty model.operations
  end

  def test_edge_material_removal_is_undoable_and_returns_fresh_inspection
    inspection = { ok: true, passed: true, issue_count: 0, rules: [] }
    application = SeoulSpaceVerify::Application.new(
      FakeInspector.new(inspection),
      FakeMaterialService.new(3)
    )
    model = FakeModel.new([entity('Group', 'Modeling')])
    Sketchup.active_model = model
    capture_target(application, 'modeling', model.selection.first)
    complete_inspection(application)

    result = application.remove_edge_materials

    assert result[:ok]
    assert_equal 3, result[:removed_count]
    assert_equal inspection, result[:inspection]
    assert_equal [
      [:start, 'Remove Modeling Edge Materials', true],
      [:commit]
    ], model.operations
  end

  def test_soft_edge_bulk_fix_is_undoable_and_reruns_only_edge_inspection
    inspection = { ok: true, passed: true, issue_count: 0, rules: [] }
    inspector = FakeInspector.new(inspection)
    fixed_root = nil
    rerun_rule_ids = nil
    inspector.define_singleton_method(:disable_all_soft_edges) do |root|
      fixed_root = root
      5
    end
    inspector.define_singleton_method(:inspect) do |_root, _path, rule_ids, _type, _scope|
      rerun_rule_ids = rule_ids
      inspection
    end
    application = SeoulSpaceVerify::Application.new(inspector)
    modeling = entity('Group', 'Modeling')
    model = FakeModel.new([modeling])
    Sketchup.active_model = model
    capture_target(application, 'modeling', modeling)
    complete_inspection(application, 'modeling')

    result = application.disable_soft_edges('modeling')

    assert result[:ok]
    assert_equal 5, result[:changed_count]
    assert_same modeling, fixed_root
    assert_equal ['edge'], rerun_rule_ids
    assert result[:partial_inspection]
    assert_equal inspection, result[:inspection]
    assert_equal [
      [:start, 'Disable Soft Edges', true],
      [:commit]
    ], model.operations
  end

  def test_soft_edge_bulk_fix_uses_the_same_operation_for_rm
    inspection = { ok: true, passed: true, issue_count: 0, rules: [] }
    inspector = FakeInspector.new(inspection)
    fixed_root = nil
    inspector.define_singleton_method(:disable_all_soft_edges) do |root|
      fixed_root = root
      3
    end
    application = SeoulSpaceVerify::Application.new(inspector)
    rm = entity('Group', 'RM')
    model = FakeModel.new([rm])
    Sketchup.active_model = model
    capture_target(application, 'rm', rm)
    complete_inspection(application, 'rm')

    result = application.disable_soft_edges('rm')

    assert result[:ok]
    assert_equal 3, result[:changed_count]
    assert_same rm, fixed_root
    assert result[:partial_inspection]
    assert_equal inspection, result[:inspection]
    assert_equal [
      [:start, 'Disable Soft Edges', true],
      [:commit]
    ], model.operations
  end

  def test_unnecessary_edge_bulk_fix_is_undoable_and_reruns_only_edge_inspection
    inspection = { ok: true, passed: true, issue_count: 0, rules: [] }
    inspector = FakeInspector.new(inspection)
    fixed_root = nil
    rerun_rule_ids = nil
    inspector.define_singleton_method(:remove_all_unnecessary_edges) do |root|
      fixed_root = root
      4
    end
    inspector.define_singleton_method(:inspect) do |_root, _path, rule_ids, _type, _scope|
      rerun_rule_ids = rule_ids
      inspection
    end
    application = SeoulSpaceVerify::Application.new(inspector)
    modeling = entity('Group', 'Modeling')
    model = FakeModel.new([modeling])
    Sketchup.active_model = model
    capture_target(application, 'modeling', modeling)
    complete_inspection(application, 'modeling')

    result = application.remove_unnecessary_edges('modeling')

    assert result[:ok]
    assert_equal 4, result[:removed_count]
    assert_same modeling, fixed_root
    assert_equal ['edge'], rerun_rule_ids
    assert result[:partial_inspection]
    assert_equal inspection, result[:inspection]
    assert_equal [
      [:start, 'Remove Unnecessary Edges', true],
      [:commit]
    ], model.operations
  end

  def test_reversed_face_bulk_fix_uses_direct_entity_lookup_and_only_reruns_reversed_rule
    rerun_rule_ids = nil
    inspection = {
      ok: true,
      passed: true,
      issue_count: 0,
      rules: [{ id: 'reversed_face', count: 0, items: [] }]
    }
    inspector = FakeInspector.new(inspection)
    inspector.define_singleton_method(:inspect) do |_root, _path, rule_ids, _type, _scope|
      rerun_rule_ids = rule_ids
      inspection
    end

    application = SeoulSpaceVerify::Application.new(inspector)
    modeling = entity('Group', 'Modeling')
    face_class = Struct.new(:typename, :persistent_id, :reverse_count) do
      def valid?
        true
      end

      def reverse!
        self.reverse_count += 1
      end
    end
    first = face_class.new('Face', 101, 0)
    second = face_class.new('Face', 202, 0)
    model = FakeModel.new([modeling])
    model.register_entity(first)
    model.register_entity(second)
    Sketchup.active_model = model
    capture_target(application, 'modeling', modeling)
    complete_inspection(application)

    result = application.reverse_all_reversed_faces('modeling', %w[101 202])

    assert result[:ok]
    assert result[:partial_inspection]
    assert_equal 2, result[:reversed_count]
    assert_equal 1, first.reverse_count
    assert_equal 1, second.reverse_count
    assert_equal ['reversed_face'], rerun_rule_ids
    assert_equal inspection, result[:inspection]
    assert_equal [
      [:start, 'Reverse All Reversed Faces', true],
      [:commit]
    ], model.operations
  end

  def test_back_face_material_fix_uses_direct_entity_lookup_and_only_reruns_material_rule
    rerun_rule_ids = nil
    inspection = {
      ok: true,
      passed: true,
      issue_count: 0,
      rules: [{ id: 'material', count: 0, items: [] }]
    }
    inspector = FakeInspector.new(inspection)
    inspector.define_singleton_method(:inspect) do |_root, _path, rule_ids, _type, _scope|
      rerun_rule_ids = rule_ids
      inspection
    end
    material_service = FakeMaterialService.new(1)
    application = SeoulSpaceVerify::Application.new(inspector, material_service)

    modeling = entity('Group', 'Modeling')
    face = entity('Face', 'BackFace')
    face.persistent_id = 777
    model = FakeModel.new([modeling])
    model.register_entity(face)
    Sketchup.active_model = model
    capture_target(application, 'modeling', modeling)
    complete_inspection(application)

    result = application.remove_back_face_material('777', 'modeling')

    assert result[:ok]
    assert result[:partial_inspection]
    assert_equal 1, result[:removed_count]
    assert_same face, material_service.last_entity
    assert_equal ['material'], rerun_rule_ids
    assert_equal inspection, result[:inspection]
  end

  def test_bulk_back_face_material_fix_uses_cached_ids_and_only_reruns_material_rule
    rerun_rule_ids = nil
    inspection = {
      ok: true,
      passed: true,
      issue_count: 0,
      rules: [{ id: 'material', count: 0, items: [] }]
    }
    inspector = FakeInspector.new(inspection)
    inspector.define_singleton_method(:inspect) do |_root, _path, rule_ids, _type, _scope|
      rerun_rule_ids = rule_ids
      inspection
    end
    material_service = FakeMaterialService.new(1)
    application = SeoulSpaceVerify::Application.new(inspector, material_service)

    modeling = entity('Group', 'Modeling')
    first = entity('Face', 'Back A')
    second = entity('Face', 'Back B')
    first.persistent_id = 701
    second.persistent_id = 702
    model = FakeModel.new([modeling])
    model.register_entity(first)
    model.register_entity(second)
    Sketchup.active_model = model
    capture_target(application, 'modeling', modeling)
    complete_inspection(application)

    result = application.remove_all_back_face_materials('modeling', %w[701 702])

    assert result[:ok]
    assert result[:partial_inspection]
    assert_equal 2, result[:removed_count]
    assert_equal second, material_service.last_entity
    assert_equal ['material'], rerun_rule_ids
    assert_equal inspection, result[:inspection]
  end

  def test_rm_missing_back_face_material_fix_uses_cached_face_ids_and_only_reruns_material_rule
    rerun_rule_ids = nil
    inspection = {
      ok: true,
      passed: true,
      issue_count: 0,
      rules: [{ id: 'material', count: 0, items: [] }]
    }
    inspector = FakeInspector.new(inspection)
    inspector.define_singleton_method(:inspect) do |_root, _path, rule_ids, _type, _scope|
      rerun_rule_ids = rule_ids
      inspection
    end
    material_service = FakeMaterialService.new(1)
    application = SeoulSpaceVerify::Application.new(inspector, material_service)

    rm = entity('Group', 'RM')
    first = entity('Face', 'Missing Back A')
    second = entity('Face', 'Missing Back B')
    first.persistent_id = 801
    second.persistent_id = 802
    model = FakeModel.new([rm])
    model.register_entity(first)
    model.register_entity(second)
    Sketchup.active_model = model
    capture_target(application, 'rm', rm)
    complete_inspection(application, 'rm', ['material'])

    result = application.copy_missing_back_face_materials_from_front('rm', %w[801 802])

    assert result[:ok]
    assert result[:partial_inspection]
    assert_equal 2, result[:copied_count]
    assert_equal second, material_service.last_entity
    assert_equal ['material'], rerun_rule_ids
    assert_equal inspection, result[:inspection]
    assert_equal [
      [:start, 'Copy Front Materials to Missing BackFaces', true],
      [:commit]
    ], model.operations
  end

  def test_group_material_inheritance_only_reruns_material_rule
    rerun_rule_ids = []
    inspection = {
      ok: true,
      passed: true,
      issue_count: 0,
      rules: [{ id: 'material', count: 0, items: [] }]
    }
    inspector = FakeInspector.new(inspection)
    inspector.define_singleton_method(:inspect) do |_root, _path, rule_ids, _type, _scope|
      rerun_rule_ids << rule_ids
      inspection
    end
    material_service = FakeMaterialService.new(2)
    application = SeoulSpaceVerify::Application.new(inspector, material_service)
    modeling = entity('Group', 'Modeling')
    model = FakeModel.new([modeling])
    Sketchup.active_model = model
    capture_target(application, 'modeling', modeling)
    complete_inspection(application)
    rerun_rule_ids.clear

    single = application.inherit_group_material('123', 'modeling')
    all = application.inherit_all_group_materials('modeling')

    assert single[:ok]
    assert single[:partial_inspection]
    assert all[:ok]
    assert all[:partial_inspection]
    assert_equal [%w[material], %w[material]], rerun_rule_ids
    assert_equal '123', material_service.last_entity_id
    assert_same modeling, material_service.last_root
  end

  def test_reversed_face_bulk_fix_requires_current_result_ids
    application = SeoulSpaceVerify::Application.new
    result = application.reverse_all_reversed_faces('modeling', [])

    refute result[:ok]
    assert_includes result[:message], '검사 결과'
  end

  def test_cached_modeling_action_uses_modeling_target_after_rm_was_inspected
    inspection = { ok: true, passed: true, issue_count: 0, rules: [] }
    material_service = FakeMaterialService.new(2)
    application = SeoulSpaceVerify::Application.new(
      FakeInspector.new(inspection),
      material_service
    )
    modeling = entity('Group', 'Modeling')
    rm = entity('Group', 'RM')
    model = FakeModel.new([])
    Sketchup.active_model = model
    capture_target(application, 'modeling', modeling)
    capture_target(application, 'rm', rm)
    complete_inspection(application, 'modeling')
    complete_inspection(application, 'rm')

    result = application.remove_edge_materials('modeling')

    assert result[:ok]
    assert_same modeling, material_service.last_root
    assert_equal [:start, 'Remove Modeling Edge Materials', true], model.operations.first
  end

  def test_material_service_is_created_for_pre_reload_application_instance
    application = SeoulSpaceVerify::Application.allocate

    service = application.send(:material_service)

    assert_instance_of SeoulSpaceVerify::ModelingMaterialService, service
  end

  def test_application_preflight_uses_selected_modeling_group_without_starting_inspection
    session = FakeInspectionSession.new([], 0, 0, 1)
    inspector = FakePreflightInspector.new(session)
    application = SeoulSpaceVerify::Application.new(inspector)
    modeling = FakeEntity.new(typename: 'Group', name: 'Modeling', persistent_id: 110)
    model = FakeModel.new([modeling])
    Sketchup.active_model = model
    capture_target(application, 'modeling', modeling)
    model.selection = []

    result = application.preflight_selected_group_inspection(['material'], 'modeling', 'visible')

    assert result[:ok], result[:message]
    refute result[:preflight][:required]
    assert_equal 'modeling', result[:inspection_type]
    assert_equal 'visible', result[:overlap_scope]
    assert_equal ['material'], result[:selected_rule_ids]
    assert_equal [[modeling, []]], inspector.preflight_roots
    assert_equal 1, inspector.preflight_call_count
    assert_nil inspector.begin_call_count
    assert_empty model.operations
    refute application.advance_modeling_inspection[:ok]
  end

  def test_application_preflight_includes_both_rm_and_modeling_for_overlap
    inspector = FakePreflightInspector.new(FakeInspectionSession.new([], 0, 0, 1))
    application = SeoulSpaceVerify::Application.new(inspector)
    rm = FakeEntity.new(typename: 'Group', name: 'RM', persistent_id: 120)
    modeling = FakeEntity.new(typename: 'Group', name: 'Modeling', persistent_id: 121)
    Sketchup.active_model = FakeModel.new([rm, modeling])
    capture_target(application, 'rm', rm)
    capture_target(application, 'modeling', modeling)

    result = application.preflight_selected_group_inspection(
      ['rm_modeling_overlap'], 'rm', 'visible', '공공시설건물'
    )

    assert result[:ok], result[:message]
    assert_equal [[rm, []], [modeling, []]], inspector.preflight_roots
    assert_equal 'public', result[:building_type]
    assert_equal 'visible', result[:overlap_scope]
    assert_nil inspector.begin_call_count
    assert_empty Sketchup.active_model.operations
  end

  def test_application_preflight_rm_without_overlap_uses_rm_only
    inspector = FakePreflightInspector.new(FakeInspectionSession.new([], 0, 0, 1))
    application = SeoulSpaceVerify::Application.new(inspector)
    rm = FakeEntity.new(typename: 'Group', name: 'RM', persistent_id: 130)
    Sketchup.active_model = FakeModel.new([rm])
    capture_target(application, 'rm', rm)

    result = application.preflight_selected_group_inspection(['material'], 'rm')

    assert result[:ok]
    assert_equal [[rm, []]], inspector.preflight_roots
    assert_nil inspector.begin_call_count
  end

  def test_application_preflight_does_not_prepare_bounding_box_or_unused_items
    inspector = FakePreflightInspector.new(FakeInspectionSession.new([], 0, 0, 1))
    application = SeoulSpaceVerify::Application.new(inspector)
    bounding_box = FakeEntity.new(typename: 'Group', name: 'BoundingBox', persistent_id: 140)
    modeling = FakeEntity.new(typename: 'Group', name: 'Modeling', persistent_id: 141)
    model = FakeModel.new([bounding_box, modeling])
    Sketchup.active_model = model
    capture_target(application, 'bounding_box', bounding_box)
    capture_target(application, 'modeling', modeling)

    bounding_result = application.preflight_selected_group_inspection(
      ['bounding_box_model_bounds'], 'bounding_box'
    )
    unused_result = application.preflight_selected_group_inspection(['unused_items'], 'unused')

    assert bounding_result[:ok], bounding_result[:message]
    assert unused_result[:ok], unused_result[:message]
    refute bounding_result[:preflight][:required]
    refute unused_result[:preflight][:required]
    assert_equal [], bounding_result[:preflight][:candidate_groups]
    assert_equal [], unused_result[:preflight][:candidate_groups]
    assert_nil inspector.preflight_call_count
    assert_nil inspector.begin_call_count
    assert_empty model.operations
  end

  def test_application_preflight_error_is_distinct_and_preserves_current_session
    session = FakeInspectionSession.new(
      [{ ok: true, completed: true, inspection: {} }], 0, 0, 1
    )
    inspector = FakePreflightInspector.new(session)
    application = SeoulSpaceVerify::Application.new(inspector)
    group = FakeEntity.new(typename: 'Group', name: 'Modeling', persistent_id: 150)
    Sketchup.active_model = FakeModel.new([group])
    capture_target(application, 'modeling', group)
    assert application.start_selected_group_inspection(['material'], 'modeling')[:ok]
    inspector.preflight_exception = RuntimeError.new('cannot check shared definition')

    result = application.preflight_selected_group_inspection(['material'], 'modeling')

    refute result[:ok]
    assert result[:preflight_error]
    assert_includes result[:message], 'cannot check shared definition'
    assert_equal 1, inspector.begin_call_count
    refute session.cancelled?
    assert application.advance_modeling_inspection[:completed]
  end

  def test_application_preflight_rejects_missing_overlap_reference_without_start
    inspector = FakePreflightInspector.new(FakeInspectionSession.new([], 0, 0, 1))
    application = SeoulSpaceVerify::Application.new(inspector)
    rm = FakeEntity.new(typename: 'Group', name: 'RM', persistent_id: 160)
    Sketchup.active_model = FakeModel.new([rm])
    capture_target(application, 'rm', rm)

    result = application.preflight_selected_group_inspection(['rm_modeling_overlap'], 'rm')

    refute result[:ok]
    assert result[:preflight_error]
    assert_includes result[:message], 'Modeling Group'
    assert_nil inspector.preflight_call_count
    assert_nil inspector.begin_call_count
  end

  def test_application_start_rechecks_matching_preflight_and_preserves_original_api
    session = FakeInspectionSession.new([], 2, 0, 1)
    inspector = FakePreflightInspector.new(session)
    application = SeoulSpaceVerify::Application.new(inspector)
    group = FakeEntity.new(typename: 'Group', name: 'Modeling', persistent_id: 170)
    model = FakeModel.new([group])
    Sketchup.active_model = model
    capture_target(application, 'modeling', group)

    preflight = application.preflight_selected_group_inspection(['material'], 'modeling')
    started = application.start_selected_group_inspection(
      ['material'], 'modeling', 'all', nil, true, expected_preflight: preflight
    )

    assert started[:ok], started[:message]
    assert_equal 2, inspector.preflight_call_count
    assert_equal 1, inspector.begin_call_count
    assert_same group, inspector.preflight_roots.first.first
    assert_empty model.operations
  end

  def test_application_start_blocks_stale_preflight_without_resetting_session
    session = FakeInspectionSession.new(
      [{ ok: true, completed: true, inspection: {} }], 0, 0, 1
    )
    inspector = FakePreflightInspector.new(session)
    application = SeoulSpaceVerify::Application.new(inspector)
    group = FakeEntity.new(typename: 'Group', name: 'Modeling', persistent_id: 180)
    Sketchup.active_model = FakeModel.new([group])
    capture_target(application, 'modeling', group)
    assert application.start_selected_group_inspection(['material'], 'modeling')[:ok]
    preflight = application.preflight_selected_group_inspection(['material'], 'modeling')
    inspector.preflight_result = {
      required: true, requires_unique: true, requires_normalization: false,
      candidate_group_count: 1,
      candidate_groups: [{ entity_id: 180, path: 'Modeling', requires_unique: true }],
      counts_exact: false
    }

    blocked = application.start_selected_group_inspection(
      ['material'], 'modeling', 'all', nil, true, expected_preflight: preflight
    )

    refute blocked[:ok]
    assert blocked[:preflight_changed]
    assert blocked[:preflight][:required]
    assert_equal 1, inspector.begin_call_count
    refute session.cancelled?
    assert application.advance_modeling_inspection[:completed]
  end

  def test_application_start_rejects_changed_target_after_preflight
    session = FakeInspectionSession.new([], 0, 0, 1)
    inspector = FakePreflightInspector.new(session)
    application = SeoulSpaceVerify::Application.new(inspector)
    first = FakeEntity.new(typename: 'Group', name: 'First', persistent_id: 190)
    second = FakeEntity.new(typename: 'Group', name: 'Second', persistent_id: 191)
    Sketchup.active_model = FakeModel.new([first, second])
    capture_target(application, 'modeling', first)
    preflight = application.preflight_selected_group_inspection(['material'], 'modeling')
    capture_target(application, 'modeling', second)

    blocked = application.start_selected_group_inspection(
      ['material'], 'modeling', 'all', nil, true, expected_preflight: preflight
    )

    refute blocked[:ok]
    assert blocked[:preflight_changed]
    assert_equal second.persistent_id, blocked[:target_signature][:roots][0][:entity_id]
    assert_nil inspector.begin_call_count
    assert_empty Sketchup.active_model.operations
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
    inspector = FakeIncrementalInspector.new(session)
    application = SeoulSpaceVerify::Application.new(inspector)
    Sketchup.active_model = FakeModel.new([entity('Group', 'Modeling')])

    capture_target(application, 'modeling', Sketchup.active_model.selection.first)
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

  def test_cancelling_incremental_inspection_cleans_up_the_session
    session = FakeInspectionSession.new([], 2, 1, 1)
    application = SeoulSpaceVerify::Application.new(FakeIncrementalInspector.new(session))
    Sketchup.active_model = FakeModel.new([entity('Group', 'Modeling')])

    capture_target(application, 'modeling', Sketchup.active_model.selection.first)
    application.start_selected_group_inspection
    application.cancel_modeling_inspection

    assert session.cancelled?
    refute application.advance_modeling_inspection[:ok]
  end

  def test_full_inspection_session_is_reset_only_before_first_card
    first_session = FakeInspectionSession.new(
      [{ ok: true, completed: true, current: 1, total: 1, inspection: {} }],
      1,
      0,
      1
    )
    inspector = FakeIncrementalInspector.new(first_session)
    inspector.define_singleton_method(:clear_overlap_session) do
      @clear_session_count = @clear_session_count.to_i + 1
    end
    inspector.define_singleton_method(:clear_session_count) { @clear_session_count.to_i }
    application = SeoulSpaceVerify::Application.new(inspector)
    model = FakeModel.new([])
    modeling = entity('Group', 'Modeling')
    rm = entity('Group', 'RM')
    Sketchup.active_model = model
    capture_target(application, 'modeling', modeling)
    capture_target(application, 'rm', rm)

    first = application.start_selected_group_inspection(['material'], 'modeling', 'all', nil, true)
    application.advance_modeling_inspection
    inspector.session = FakeInspectionSession.new([], 1, 0, 1)
    second = application.start_selected_group_inspection(['material'], 'rm', 'all', nil, false)

    assert first[:ok]
    assert second[:ok]
    assert_equal 1, inspector.clear_session_count

    application.clear_inspection_session
    assert_equal 2, inspector.clear_session_count
  end

  def test_rm_inspection_type_is_passed_to_the_shared_inspector
    session = FakeInspectionSession.new(
      [{ ok: true, completed: true, current: 1, total: 1, inspection: {} }],
      2,
      1,
      1
    )
    inspector = FakeIncrementalInspector.new(session)
    application = SeoulSpaceVerify::Application.new(inspector)
    Sketchup.active_model = FakeModel.new([entity('Group', 'RM')])

    capture_target(application, 'rm', Sketchup.active_model.selection.first)
    payload = application.start_selected_group_inspection(['material'], 'rm')

    assert payload[:ok]
    assert_equal 'rm', payload[:inspection_type]
    assert_equal ['material'], payload[:selected_rule_ids]
    assert_equal 'rm', inspector.inspection_type
  end

  def test_door_tolerance_is_fixed_for_inch_metric_and_unavailable_units_options
    [0, 2, 4, :missing, :error].each do |units|
      session = FakeInspectionSession.new([], 0, 0, 1)
      inspector = FakeIncrementalInspector.new(session)
      application = SeoulSpaceVerify::Application.new(inspector)
      model = FakeModel.new([])
      if units == :missing
        model.options.delete('UnitsOptions')
      elsif units == :error
        model.define_singleton_method(:options) { raise 'UnitsOptions unavailable' }
      else
        model.options['UnitsOptions']['LengthUnit'] = units
      end
      Sketchup.active_model = model
      rm = entity('Group', 'RM')
      capture_target(application, 'rm', rm)

      result = application.start_selected_group_inspection(
        ['door_contact'], 'rm', 'all', 'subway'
      )

      assert result[:ok], result[:message]
      assert_in_delta 0.001, inspector.adjacency_length_tolerance, 1.0e-12
      refute result.key?(:door_overlap_tolerance)
      refute result.key?(:door_overlap_tolerance_unit)
    end
  end

  def test_door_adjacency_repair_forwards_target_ids_and_reruns_only_door_rule
    inspection = { ok: true, passed: true, issue_count: 0, rules: [] }
    inspector = FakeInspector.new(inspection)
    repair_arguments = nil
    rerun_rule_ids = nil
    rerun_options = nil
    inspector.define_singleton_method(:repair_door_adjacency) do |root, path, building_type, tolerance, entity_ids|
      repair_arguments = [root, path, building_type, tolerance, entity_ids]
      { repaired_doors: 1, moved_faces: 1, skipped_locked: 0, failed_doors: 0 }
    end
    inspector.define_singleton_method(:inspect) do |*_arguments, **options|
      rerun_rule_ids = _arguments[2]
      rerun_options = options
      inspection
    end
    application = SeoulSpaceVerify::Application.new(inspector)
    rm = entity('Group', 'RM')
    model = FakeModel.new([rm])
    model.options['UnitsOptions']['LengthUnit'] = 2
    Sketchup.active_model = model
    capture_target(application, 'rm', rm)
    started = application.start_selected_group_inspection(['door_contact'], 'rm', 'all', 'subway')
    assert started[:ok], started[:message]
    application.advance_modeling_inspection

    result = application.attempt_door_adjacency_repair('rm', ['42'])

    assert result[:ok], result[:message]
    assert_equal rm, repair_arguments[0]
    assert_equal 'subway', repair_arguments[2]
    assert_in_delta 0.001, repair_arguments[3], 1.0e-12
    assert_equal ['42'], repair_arguments[4]
    assert_equal ['door_contact'], rerun_rule_ids
    assert_in_delta 0.001, rerun_options[:adjacency_length_tolerance], 1.0e-12

    legacy = application.attempt_door_adjacency_repair('rm', '999', 'inch', ['42'])
    assert legacy[:ok], legacy[:message]
    assert_equal ['42'], repair_arguments[4]
    assert_in_delta 0.001, repair_arguments[3], 1.0e-12
    assert_in_delta 0.001, rerun_options[:adjacency_length_tolerance], 1.0e-12
    assert_empty model.operations
  end

  def test_overlap_scope_is_normalized_and_passed_to_the_inspector
    session = FakeInspectionSession.new(
      [{ ok: true, completed: true, current: 1, total: 1, inspection: {} }],
      2,
      1,
      1
    )
    inspector = FakeIncrementalInspector.new(session)
    application = SeoulSpaceVerify::Application.new(inspector)
    Sketchup.active_model = FakeModel.new([entity('Group', 'Modeling')])

    capture_target(application, 'modeling', Sketchup.active_model.selection.first)
    payload = application.start_selected_group_inspection(
      ['solid_overlap'],
      'modeling',
      'visible'
    )

    assert payload[:ok]
    assert_equal 'visible', payload[:overlap_scope]
    assert_equal 'visible', inspector.overlap_scope
    assert_in_delta 0.05, inspector.overlap_thin_threshold_inches, 1.0e-12
    assert_in_delta 0.1, inspector.direct_overlap_threshold_inches, 1.0e-12
  end

  def test_solid_overlap_thresholds_are_fixed_in_inches_regardless_of_model_units
    [0, 1, 2, 3, 4, :missing, :error].each do |unit|
      session = FakeInspectionSession.new([], 0, 0, 1)
      inspector = FakeIncrementalInspector.new(session)
      application = SeoulSpaceVerify::Application.new(inspector)
      model = FakeModel.new([entity('Group', 'Modeling')])
      if unit == :missing
        model.options.delete('UnitsOptions')
      elsif unit == :error
        model.define_singleton_method(:options) { raise 'UnitsOptions unavailable' }
      else
        model.options['UnitsOptions']['LengthUnit'] = unit
      end
      Sketchup.active_model = model

      capture_target(application, 'modeling', model.selection.first)
      result = application.start_selected_group_inspection(['solid_overlap'], 'modeling')

      assert result[:ok], "#{unit}: #{result[:message]}"
      assert_in_delta 0.05, inspector.overlap_thin_threshold_inches, 1.0e-12
      assert_in_delta 0.1, inspector.direct_overlap_threshold_inches, 1.0e-12
    end
  end

  def test_rm_modeling_overlap_uses_same_fixed_inch_thresholds
    [0, 2, :missing].each do |unit|
      session = FakeInspectionSession.new([], 0, 0, 1)
      inspector = FakeIncrementalInspector.new(session)
      application = SeoulSpaceVerify::Application.new(inspector)
      model = FakeModel.new([])
      if unit == :missing
        model.options.delete('UnitsOptions')
      else
        model.options['UnitsOptions']['LengthUnit'] = unit
      end
      Sketchup.active_model = model
      capture_target(application, 'modeling', entity('Group', 'Modeling'))
      capture_target(application, 'rm', entity('Group', 'RM'))

      result = application.start_selected_group_inspection(['rm_modeling_overlap'], 'rm', 'all', 'subway')

      assert result[:ok], "#{unit}: #{result[:message]}"
      assert_in_delta 0.05, inspector.overlap_thin_threshold_inches, 1.0e-12
      assert_in_delta 0.1, inspector.direct_overlap_threshold_inches, 1.0e-12
    end
  end

  def test_rm_modeling_overlap_requires_modeling_target
    session = FakeInspectionSession.new([], 0, 0, 1)
    application = SeoulSpaceVerify::Application.new(FakeIncrementalInspector.new(session))
    Sketchup.active_model = FakeModel.new([entity('Group', 'RM')])
    capture_target(application, 'rm', Sketchup.active_model.selection.first)

    result = application.start_selected_group_inspection(
      ['rm_modeling_overlap'],
      'rm',
      'all',
      'subway'
    )

    refute result[:ok]
    assert_includes result[:message], 'Modeling Group'
  end

  def test_rm_modeling_overlap_passes_modeling_target_and_public_alias
    session = FakeInspectionSession.new([], 0, 0, 1)
    inspector = FakeIncrementalInspector.new(session)
    application = SeoulSpaceVerify::Application.new(inspector)
    model = FakeModel.new([])
    Sketchup.active_model = model
    modeling = entity('Group', 'Modeling')
    rm = entity('Group', 'RM')
    capture_target(application, 'modeling', modeling)
    capture_target(application, 'rm', rm)

    result = application.start_selected_group_inspection(
      ['rm_modeling_overlap'],
      'rm',
      'all',
      '공공시설건물'
    )

    assert result[:ok], result[:message]
    assert_same modeling, inspector.reference_root
    assert_equal [], inspector.reference_ancestor_path
    assert_equal 'public', inspector.building_type
    assert_equal 'public', result[:building_type]
  end

  def test_cleanup_tag_merges_moves_common_child_tags_to_parents_in_one_operation
    inspection = { ok: true, passed: true, issue_count: 0, rules: [{ id: 'tag', count: 0, checks: [] }] }
    rerun_rule_ids = nil
    inspector = FakeInspector.new(inspection)
    inspector.define_singleton_method(:inspect) do |*_arguments|
      rerun_rule_ids = _arguments[2]
      inspection
    end
    application = SeoulSpaceVerify::Application.new(inspector)
    model = FakeModel.new([])
    common_tag = model.layers.add('F01F01_IS_WL')
    first_children = [
      FakeTaggedGroup.new('그룹1', 4, layer: common_tag),
      FakeTaggedGroup.new('그룹2', 5, layer: common_tag)
    ]
    second_children = [
      FakeTaggedGroup.new('그룹1', 7, layer: common_tag),
      FakeTaggedGroup.new('그룹2', 8, layer: common_tag)
    ]
    first = FakeTaggedGroup.new('벽 A', 3, entities: first_children)
    second = FakeTaggedGroup.new('벽 B', 6, entities: second_children)
    floor = FakeTaggedGroup.new('지상1층', 2, entities: [first, second])
    root = FakeTaggedGroup.new('Modeling', 1, entities: [floor])
    Sketchup.active_model = model
    model.selection = [root]
    assert capture_target(application, 'modeling', Sketchup.active_model.selection.first)[:ok]
    assert complete_inspection(application, 'modeling')[:ok]

    result = application.cleanup_tag_merges('modeling', %w[3 6])

    assert result[:ok], result[:message]
    assert result[:partial_inspection]
    assert_equal 2, result[:merged_groups]
    assert_equal 4, result[:cleared_groups]
    assert_same common_tag, first.layer
    assert_same common_tag, second.layer
    (first_children + second_children).each do |child|
      assert_equal 'Untagged', child.layer.name
    end
    assert_equal ['tag'], rerun_rule_ids
    assert_equal [[:start, 'Cleanup Mergeable Tags', true], [:commit]], model.operations
  end

  def test_cleanup_tag_merge_recursively_clears_same_tag_chain
    inspection = { ok: true, passed: true, issue_count: 0, rules: [{ id: 'tag', count: 0, checks: [] }] }
    inspector = FakeInspector.new(inspection)
    application = SeoulSpaceVerify::Application.new(inspector)
    model = FakeModel.new([])
    common_tag = model.layers.add('F01F01_IS_WL')
    depth_five = FakeTaggedGroup.new('상세 5', 6, layer: common_tag)
    depth_four = FakeTaggedGroup.new('상세 4', 5, entities: [depth_five], layer: common_tag)
    depth_three = FakeTaggedGroup.new('상세 3', 4, entities: [depth_four], layer: common_tag)
    category = FakeTaggedGroup.new('벽', 3, entities: [depth_three], layer: common_tag)
    floor = FakeTaggedGroup.new('지상1층', 2, entities: [category])
    root = FakeTaggedGroup.new('Modeling', 1, entities: [floor])
    Sketchup.active_model = model
    model.selection = [root]
    assert capture_target(application, 'modeling', Sketchup.active_model.selection.first)[:ok]
    assert complete_inspection(application, 'modeling')[:ok]

    result = application.cleanup_tag_merges('modeling', ['3'])

    assert result[:ok], result[:message]
    assert_equal 3, result[:cleared_groups]
    assert_same common_tag, category.layer
    [depth_three, depth_four, depth_five].each do |group|
      assert_equal 'Untagged', group.layer.name
    end
  end

  def test_cleanup_tag_merge_applies_to_component_hierarchy
    inspection = { ok: true, passed: true, issue_count: 0, rules: [{ id: 'tag', count: 0, checks: [] }] }
    inspector = FakeInspector.new(inspection)
    application = SeoulSpaceVerify::Application.new(inspector)
    model = FakeModel.new([])
    common_tag = model.layers.add('F01F01_IS_WL')
    children = [
      FakeTaggedComponent.new('벽 A', 4, layer: common_tag),
      FakeTaggedComponent.new('벽 B', 5, layer: common_tag)
    ]
    category = FakeTaggedComponent.new('벽', 3, entities: children)
    floor = FakeTaggedGroup.new('지상1층', 2, entities: [category])
    root = FakeTaggedGroup.new('Modeling', 1, entities: [floor])
    Sketchup.active_model = model
    model.selection = [root]
    assert capture_target(application, 'modeling', Sketchup.active_model.selection.first)[:ok]
    assert complete_inspection(application, 'modeling')[:ok]

    result = application.cleanup_tag_merges('modeling', ['3'])

    assert result[:ok], result[:message]
    assert_equal 2, result[:cleared_groups]
    assert_same common_tag, category.layer
    children.each { |child| assert_equal 'Untagged', child.layer.name }
  end

  def test_modeling_tag_check_requires_and_passes_global_building_type
    session = FakeInspectionSession.new([], 0, 0, 1)
    inspector = FakeIncrementalInspector.new(session)
    application = SeoulSpaceVerify::Application.new(inspector)
    model = FakeModel.new([])
    Sketchup.active_model = model
    modeling = entity('Group', 'Modeling')
    capture_target(application, 'modeling', modeling)

    missing = application.start_selected_group_inspection(['tag'], 'modeling', 'all', nil)
    refute missing[:ok]
    assert_includes missing[:message], '공간 구분'

    result = application.start_selected_group_inspection(['tag'], 'modeling', 'all', '공공기관')

    assert result[:ok], result[:message]
    assert_nil inspector.reference_root
    assert_equal 'public', inspector.building_type
    assert_equal 'public', result[:building_type]
  end

  def test_incremental_inspection_requires_at_least_one_selected_rule
    application = SeoulSpaceVerify::Application.new
    Sketchup.active_model = FakeModel.new([entity('Group', 'Modeling')])

    capture_target(application, 'modeling', Sketchup.active_model.selection.first)
    result = application.start_selected_group_inspection([])

    refute result[:ok]
    assert_includes result[:message], '하나 이상 선택'
  end

  def test_focus_entities_delegates_all_options
    focus_service = FakeFocusService.new
    overlay_service = FakeOverlayService.new
    application = SeoulSpaceVerify::Application.new(
      SeoulSpaceVerify::ModelingInspector.new,
      SeoulSpaceVerify::ModelingMaterialService.new,
      focus_service,
      overlay_service
    )
    Sketchup.active_model = FakeModel.new([])

    options = {
      'visible_paths' => ['10.20'],
      'hide_others' => true,
      'view' => 'iso',
      'zoom' => 'extents'
    }
    result = application.focus_entities(options)

    assert result[:ok]
    assert_equal options, focus_service.focused_options
    assert_equal 1, overlay_service.clear_count
  end

  def test_tag_tree_returns_only_the_ancestor_path_to_the_problem_entity
    color = Struct.new(:red, :green, :blue).new(24, 96, 180)
    tag = Struct.new(:name, :color).new('F02F02_IS_DR', color)
    hidden_descendant = FakeTaggedGroup.new('Must not render', 14, entities: [])
    component = FakeTaggedComponent.new('Door instance', 13, entities: [hidden_descendant], layer: tag)
    nested = FakeTaggedGroup.new('Nested', 12, entities: [component])
    root = FakeTaggedGroup.new('Door', 11, entities: [nested], layer: tag)
    root.define_singleton_method(:manifold?) { true }
    model = FakeModel.new([])
    instance_path = Struct.new(:entities) do
      def to_a
        entities
      end
    end.new([root, nested, component])
    model.define_singleton_method(:instance_path_from_pid_path) do |path|
      path == '11.12.13' ? instance_path : nil
    end
    Sketchup.active_model = model

    result = @application.tag_tree('11.12.13')

    assert result[:ok], result[:message]
    assert_equal '11.12.13', result[:persistent_id_path]
    assert_equal 'group', result.dig(:tree, :type)
    assert result.dig(:tree, :solid)
    assert_equal({ name: 'F02F02_IS_DR', color: 'rgb(24,96,180)' }, result.dig(:tree, :tag))
    assert_equal 'Nested', result.dig(:tree, :children, 0, :display_name)
    assert_equal 'component', result.dig(:tree, :children, 0, :children, 0, :type)
    assert_equal 'Door instance Definition',
                 result.dig(:tree, :children, 0, :children, 0, :definition_name)
    assert_equal 'F02F02_IS_DR', result.dig(:tree, :children, 0, :children, 0, :tag, :name)
    assert_empty result.dig(:tree, :children, 0, :children, 0, :children)
  end

  def test_tag_tree_summarizes_problem_level_siblings_by_tag_without_descendants
    color = Struct.new(:red, :green, :blue).new(20, 80, 140)
    tag_a = Struct.new(:name, :color).new('F02F02_IS_DR', color)
    tag_b = Struct.new(:name, :color).new('F02F02_IS_WD', color)
    first = FakeTaggedGroup.new('Group3', 23, entities: [], layer: tag_a)
    second = FakeTaggedGroup.new('Group4', 24, entities: [], layer: tag_a)
    third = FakeTaggedGroup.new('Group5', 25, entities: [], layer: tag_b)
    untagged = FakeTaggedGroup.new(
      'Group6',
      26,
      entities: [FakeTaggedGroup.new('Must not render', 27, entities: [])]
    )
    parent = FakeTaggedGroup.new('Group2', 22, entities: [first, second, third, untagged])
    root = FakeTaggedGroup.new('Group1', 21, entities: [parent])
    path_class = Struct.new(:entities) do
      def to_a
        entities
      end
    end
    model = FakeModel.new([])
    model.define_singleton_method(:instance_path_from_pid_path) do |path|
      case path
      when '21.22' then path_class.new([root, parent])
      when '21.22.23' then path_class.new([root, parent, first])
      end
    end
    Sketchup.active_model = model

    missing = @application.tag_tree('21.22', 'children')
    summaries = missing.dig(:tree, :children, 0, :children)

    assert missing[:ok], missing[:message]
    assert_equal 3, summaries.length
    same_tag = summaries.find { |node| node.dig(:tag, :name) == 'F02F02_IS_DR' }
    assert_equal 'Group3 외 1개', same_tag[:display_name]
    assert_equal %w[21.22.23 21.22.24], same_tag[:persistent_id_paths]
    assert_equal %w[Group3 Group4], same_tag[:summary_members].map { |node| node[:display_name] }
    assert_equal [%w[21.22.23], %w[21.22.24]],
                 same_tag[:summary_members].map { |node| node[:persistent_id_paths] }
    no_tag = summaries.find { |node| node.dig(:tag, :missing) }
    assert_equal '태그 없음', no_tag.dig(:tag, :name)
    assert_empty summaries.flat_map { |node| node[:children] }

    conflict = @application.tag_tree('21.22.23', 'siblings')
    conflict_summaries = conflict.dig(:tree, :children, 0, :children)
    assert_equal 3, conflict_summaries.length
    assert conflict_summaries.find { |node| node[:problem] }
    assert_empty conflict_summaries.flat_map { |node| node[:children] }

    recommended_missing = @application.tag_tree('21.22', 'missing_children')
    missing_group = recommended_missing.dig(:tree, :children, 0)
    assert_equal '태그 없음', missing_group.dig(:tag, :name)
    assert missing_group.dig(:tag, :missing)
    assert_equal 3, missing_group[:children].length
    grouped_children = missing_group[:children].find do |node|
      node.dig(:tag, :name) == 'F02F02_IS_DR'
    end
    assert_equal 'Group3 외 1개', grouped_children[:display_name]
    assert_equal %w[21.22.23 21.22.24], grouped_children[:persistent_id_paths]
  end

  def test_tag_tree_summary_row_selects_all_represented_entities
    first = FakeTaggedGroup.new('First', 33, entities: [])
    second = FakeTaggedGroup.new('Second', 34, entities: [])
    parent = FakeTaggedGroup.new('Parent', 32, entities: [first, second])
    root = FakeTaggedGroup.new('Root', 31, entities: [parent])
    path_class = Struct.new(:entities) do
      def to_a
        entities
      end
    end
    paths = {
      '31.32.33' => path_class.new([root, parent, first]),
      '31.32.34' => path_class.new([root, parent, second])
    }
    model = FakeModel.new([])
    model.define_singleton_method(:instance_path_from_pid_path) { |path| paths[path] }
    Sketchup.active_model = model

    result = @application.select_tag_tree_entities(%w[31.32.33 31.32.34])

    assert result[:ok], result[:message]
    assert_equal 2, result[:selected_count]
    assert_equal [root, parent], model.active_path
    assert_equal [first, second], model.selection
  end

  def test_focus_entities_delegates_selection_entity_ids
    focus_service = FakeFocusService.new
    overlay_service = FakeOverlayService.new
    application = SeoulSpaceVerify::Application.new(
      SeoulSpaceVerify::ModelingInspector.new,
      SeoulSpaceVerify::ModelingMaterialService.new,
      focus_service,
      overlay_service
    )
    Sketchup.active_model = FakeModel.new([])

    options = { visible_paths: ['10.20'], selection_entity_ids: %w[11 12] }
    result = application.focus_entities(options)

    assert result[:ok]
    assert_equal options, focus_service.focused_options
    assert_equal 1, overlay_service.clear_count
  end

  def test_focus_entities_delegates_selection_paths
    focus_service = FakeFocusService.new
    overlay_service = FakeOverlayService.new
    application = SeoulSpaceVerify::Application.new(
      SeoulSpaceVerify::ModelingInspector.new,
      SeoulSpaceVerify::ModelingMaterialService.new,
      focus_service,
      overlay_service
    )
    Sketchup.active_model = FakeModel.new([])

    options = { visible_paths: ['10.20'], selection_paths: ['10.20.42'] }
    result = application.focus_entities(options)

    assert result[:ok]
    assert_equal options, focus_service.focused_options
    assert_equal 1, overlay_service.clear_count
  end

  def test_focus_entities_delegates_multiple_visible_paths
    focus_service = FakeFocusService.new
    application = SeoulSpaceVerify::Application.new(
      SeoulSpaceVerify::ModelingInspector.new,
      SeoulSpaceVerify::ModelingMaterialService.new,
      focus_service
    )
    Sketchup.active_model = FakeModel.new([])

    options = { visible_paths: ['10.20', '10.30'] }
    result = application.focus_entities(options)

    assert result[:ok]
    assert_equal options, focus_service.focused_options
  end

  def test_focus_entities_displays_cached_overlap_geometry
    inspector = FakePairInspector.new
    events = []
    focus_service = FakeFocusService.new(events)
    overlay_service = FakeOverlayService.new(events)
    application = SeoulSpaceVerify::Application.new(
      inspector,
      SeoulSpaceVerify::ModelingMaterialService.new,
      focus_service,
      overlay_service
    )
    model = FakeModel.new([])
    Sketchup.active_model = model

    stdout, = capture_io do
      @overlap_focus_result = application.focus_entities(
        { 'visible_paths' => ['10.20', '10.30'], 'overlap' => true, 'zoom' => 'extents' }
      )
    end
    result = @overlap_focus_result

    assert result[:ok]
    assert result[:overlay]
    assert_equal ['10.20', '10.30'], inspector.requested_paths
    assert_equal [model, { triangles: [:triangle], lines: [:line] }], overlay_service.shown
    assert_nil focus_service.framed_overlap
    assert_equal [:clear, :focus, :overlay], events
    assert_equal 1, overlay_service.clear_count
    assert_includes stdout, '[SeoulSpace Verify] Solid Overlap'
    assert_includes stdout, 'Pair: 10.20 ↔ 10.30'
    assert_includes stdout, 'Volume: 0.002314 m³'

    application.restore_model_focus
    assert_equal 2, overlay_service.clear_count
  end

  def test_rm_modeling_overlap_uses_same_pipeline_and_labels_clicked_volume
    inspector = FakePairInspector.new
    events = []
    focus_service = FakeFocusService.new(events)
    overlay_service = FakeOverlayService.new(events)
    application = SeoulSpaceVerify::Application.new(
      inspector,
      SeoulSpaceVerify::ModelingMaterialService.new,
      focus_service,
      overlay_service
    )
    Sketchup.active_model = FakeModel.new([])

    stdout, = capture_io do
      @rm_overlap_result = application.focus_entities(
        { 'visible_paths' => ['20.1', '10.2'], 'overlap' => true, 'zoom' => 'extents' },
        'rm'
      )
    end

    assert @rm_overlap_result[:ok]
    assert @rm_overlap_result[:overlay]
    assert_equal [:clear, :focus, :overlay], events
    assert_includes stdout, '[SeoulSpace Verify] RM-Modeling Overlap'
    assert_includes stdout, 'Volume: 0.002314 m³'
  end

  def test_overlap_focus_logs_missing_geometry_without_failing_visibility_focus
    inspector = FakePairInspector.new
    inspector.define_singleton_method(:overlap_record) do |_paths, _inspection_type|
      nil
    end
    focus_service = FakeFocusService.new
    application = SeoulSpaceVerify::Application.new(
      inspector,
      SeoulSpaceVerify::ModelingMaterialService.new,
      focus_service,
      FakeOverlayService.new
    )
    Sketchup.active_model = FakeModel.new([])

    stdout, = capture_io do
      @missing_overlap_result = application.focus_entities(
        { 'visible_paths' => ['10.20', '10.30'], 'overlap' => true },
        'modeling'
      )
    end

    assert @missing_overlap_result[:ok]
    refute @missing_overlap_result[:overlay]
    assert_nil focus_service.framed_overlap
    assert_includes stdout, '[SeoulSpace Verify] Overlap Focus Warning'
    assert_includes stdout, 'Inspection Type: modeling'
    assert_includes stdout, 'Pair: 10.20 ↔ 10.30'
  end

  def test_overlap_camera_failure_is_logged_without_failing_focus
    inspector = FakePairInspector.new
    focus_service = FakeFocusService.new
    focus_service.define_singleton_method(:frame_overlap) do |model, geometry, view:, projection:|
      @framed_overlap = [model, geometry, view, projection]
      { ok: false, message: 'camera failed' }
    end
    application = SeoulSpaceVerify::Application.new(
      inspector,
      SeoulSpaceVerify::ModelingMaterialService.new,
      focus_service,
      FakeOverlayService.new
    )
    Sketchup.active_model = FakeModel.new([])

    stdout, = capture_io do
      @camera_failure_result = application.focus_entities(
        {
          'visible_paths' => ['10.20', '10.30'],
          'overlap' => true,
          'view' => 'iso',
          'zoom' => 'overlap'
        },
        'modeling'
      )
    end

    assert @camera_failure_result[:ok]
    refute @camera_failure_result[:camera]
    refute @camera_failure_result.key?(:camera_warning)
    assert_includes stdout, '[SeoulSpace Verify] Overlap Camera Warning'
    assert_includes stdout, 'View: iso'
    assert_includes stdout, 'Zoom: bounds'
    assert_includes stdout, 'Message: camera failed'
  end

  private

  def capture_target(application, role, target)
    model = Sketchup.active_model
    return { ok: false, message: 'target missing' } unless model && target

    model.register_entity(target) if model.respond_to?(:register_entity)
    application.choose_group_target(role, target.persistent_id)
  end

  def complete_inspection(application, inspection_type = 'modeling', rule_ids = nil)
    started = application.start_selected_group_inspection(rule_ids, inspection_type)
    return started unless started[:ok]

    loop do
      event = application.advance_modeling_inspection
      return event[:inspection] || event if event[:completed]
    end
  end

  def entity(type, name = '')
    FakeEntity.new(typename: type, name: name, persistent_id: 42)
  end
end
