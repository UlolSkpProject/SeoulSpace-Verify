# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/inspectors/modeling_inspector'

class InspectionUniquePreparationTest < Minitest::Test
  Face = Struct.new(:persistent_id, :material, :back_material, keyword_init: true) do
    def typename
      'Face'
    end

    def valid?
      true
    end
  end

  class Definition
    attr_accessor :instances
    attr_reader :entities, :persistent_id

    def initialize(id, entities, solid:)
      @persistent_id = id
      @entities = entities
      @solid = solid
      @instances = []
    end

    def manifold?
      @solid
    end
  end

  class Group
    attr_reader :persistent_id, :definition, :make_unique_count
    attr_accessor :name, :material, :layer

    def initialize(id, name, definition, model: nil, locked: false, fail_unique: false)
      @persistent_id = id
      @name = name
      @definition = definition
      @model = model
      @locked = locked
      @fail_unique = fail_unique
      @make_unique_count = 0
      definition.instances << self
    end

    def typename
      'Group'
    end

    def entities
      definition.entities
    end

    def manifold?
      definition.manifold?
    end

    def make_unique
      @make_unique_count += 1
      raise 'make_unique failed' if @fail_unique

      old_definition = @definition
      old_definition.instances.delete(self)
      copied_entities = old_definition.entities.map do |entity|
        if entity.is_a?(Face)
          Face.new(persistent_id: entity.persistent_id + 10_000)
        elsif entity.is_a?(Group)
          Group.new(entity.persistent_id + 100_000, entity.name, entity.definition, model: @model)
        else
          entity
        end
      end
      @definition = Definition.new(old_definition.persistent_id + @persistent_id, copied_entities, solid: true)
      @definition.instances << self
      self
    end

    def model
      @model
    end

    def locked?
      @locked
    end

    def hidden?
      false
    end

    def transformation
      nil
    end
  end

  class Component
    attr_reader :persistent_id, :definition, :make_unique_count
    attr_accessor :name, :material, :layer

    def initialize(id, name, definition, solid: false)
      @persistent_id = id
      @name = name
      @definition = definition
      @solid = solid
      @make_unique_count = 0
      definition.instances << self
    end

    def typename
      'ComponentInstance'
    end

    def manifold?
      @solid
    end

    def make_unique
      @make_unique_count += 1
    end

    def hidden?
      false
    end

    def transformation
      nil
    end
  end

  class Model
    attr_reader :events

    def initialize
      @events = []
    end

    def start_operation(name, transparent)
      @events << [:start, name, transparent]
    end

    def commit_operation
      @events << [:commit]
    end

    def abort_operation
      @events << [:abort]
    end
  end

  class CapturingOrientationBridge
    attr_reader :entities, :load_count

    def available?
      true
    end

    def load_batch(contexts)
      @load_count = @load_count.to_i + 1
      @contexts = contexts
      @entities = contexts.map { |context| context.fetch(:group).definition.entities.to_a }
      contexts.length
    end

    def start_check; end

    def get_progress
      { current: @contexts.length, total: @contexts.length, completed: true }
    end

    def get_results
      @contexts.to_h { |context| [context[:persistent_id_path], []] }
    end

    def clear_session; end
  end

  class CapturingEdgeBridge
    attr_reader :contexts, :entities

    def available?
      true
    end

    def geometry_key(context)
      Array(context.fetch(:geometry_key)).join("\0")
    end

    def load_batch(contexts)
      @contexts = contexts
      @entities = contexts.map { |context| context.fetch(:group).definition.entities.to_a }
      contexts.group_by { |context| geometry_key(context) }.length
    end

    def start_check; end

    def get_progress
      total = contexts.group_by { |context| geometry_key(context) }.length
      { current: total, total: total, completed: true }
    end

    def get_results
      contexts.group_by { |context| geometry_key(context) }.to_h do |key, _occurrences|
        [key, { unnecessary_edge_count: 0, soft_edge: [] }]
      end
    end

    def get_edge_ids(_type)
      []
    end

    def clear_session; end
  end

  class CapturingDoorInspector
    attr_reader :contexts, :entities

    def prepare(contexts, **_options)
      @contexts = contexts
      @entities = contexts.map { |context| context.fetch(:group).definition.entities.to_a }
      []
    end

    def native_plan?(_value)
      false
    end

    def clear_session; end
  end

  class Catalog
    def normalize_building_type(value)
      value
    end

    def rm_kind(_tag, building_type:)
      building_type && :other
    end

    def modeling_kind(_tag, building_type:)
      building_type && :structure
    end
  end

  class CapturingOverlapInspector
    attr_reader :modeling_entities, :rm_entities

    def load_session(modeling_contexts:, rm_contexts:)
      modeling_contexts = modeling_contexts.select { |context| context[:leaf] && context[:solid] }
      rm_contexts = rm_contexts.select { |context| context[:leaf] && context[:solid] }
      @modeling_entities = modeling_contexts.map { |context| context.fetch(:group).definition.entities.to_a }
      @rm_entities = rm_contexts.map { |context| context.fetch(:group).definition.entities.to_a }
      { modeling: modeling_contexts.length, rm: rm_contexts.length }
    end

    def start_check(type, *_thresholds)
      @type = type
    end

    def progress
      total = if @type == 'modeling_rm'
                modeling_entities.length * rm_entities.length
              else
                count = @type == 'rm' ? rm_entities.length : modeling_entities.length
                count * (count - 1) / 2
              end
      { current: total, total: total, completed: true, overlap_keys: [] }
    end

    def release_solid_pools; end

    def clear_session; end
  end

  def test_shared_solid_groups_are_made_unique_before_inspection
    model = Model.new
    old_face = Face.new(persistent_id: 10)
    shared = Definition.new(100, [old_face], solid: true)
    first = Group.new(1, 'First', shared)
    second = Group.new(2, 'Second', shared)
    root = root_group(model, [first, second])
    first_id = first.persistent_id
    second_id = second.persistent_id

    result = inspector(model).inspect(root, [], ['solid_leaf'])

    refute_same first.definition, second.definition
    assert_equal [first_id, second_id], [first.persistent_id, second.persistent_id]
    assert_equal [1, 0], [first.make_unique_count, second.make_unique_count]
    assert_equal 1, result[:prepared_unique_group_count]
    assert_equal [[:start, 'Prepare Unique Inspection Solid Groups', true], [:commit]], model.events
  end

  def test_unique_non_solid_out_of_scope_and_component_targets_are_not_changed
    model = Model.new
    unique = Group.new(1, 'Unique', Definition.new(101, [Face.new(persistent_id: 11)], solid: true))
    non_solid_definition = Definition.new(102, [], solid: false)
    non_solid = Group.new(2, 'Non Solid', non_solid_definition)
    outside = Group.new(3, 'Outside', non_solid_definition)
    component_definition = Definition.new(103, [Face.new(persistent_id: 12)], solid: true)
    component = Component.new(4, 'Component', component_definition, solid: true)
    Component.new(5, 'Other Component', component_definition, solid: true)
    root = root_group(model, [unique, non_solid, component])

    result = inspector(model).inspect(root, [], ['solid_leaf'])

    assert_equal 0, result[:prepared_unique_group_count]
    assert_equal 0, unique.make_unique_count
    assert_equal 0, non_solid.make_unique_count
    assert_equal 0, outside.make_unique_count
    assert_equal 0, component.make_unique_count
    assert_empty model.events
  end

  def test_native_orientation_reads_the_post_unique_definition_without_context_entity_cache
    model = Model.new
    old_face = Face.new(persistent_id: 20)
    shared = Definition.new(200, [old_face], solid: true)
    first = Group.new(1, 'First', shared)
    second = Group.new(2, 'Second', shared)
    root = root_group(model, [first, second])
    bridge = CapturingOrientationBridge.new
    target = inspector(model, orientation_native_bridge: bridge)

    session = target.begin_inspection(root, [], ['reversed_face'])
    assert_nil bridge.load_count
    result = session.advance.fetch(:inspection)

    assert result[:passed]
    assert_equal 1, bridge.load_count
    assert_equal [first.definition.entities, second.definition.entities], bridge.entities
  end

  def test_edge_material_and_door_stages_use_fresh_post_unique_entities
    model = Model.new
    old_face = Face.new(persistent_id: 25)
    shared = Definition.new(250, [old_face], solid: true)
    first = Group.new(1, 'First', shared)
    second = Group.new(2, 'Second', shared)
    root = root_group(model, [first, second])
    edge_bridge = CapturingEdgeBridge.new
    target = SeoulSpaceVerify::ModelingInspector.new(
      orientation_native_bridge: CapturingOrientationBridge.new,
      edge_native_bridge: edge_bridge,
      model_provider: -> { model }
    )

    session = target.begin_inspection(root, [], %w[material edge])
    assert_nil edge_bridge.contexts
    session.advance
    assert_nil edge_bridge.contexts
    result = session.advance.fetch(:inspection)

    refute edge_bridge.contexts.any? { |context| context.key?(:entities) }
    assert_equal [first.definition.entities, second.definition.entities], edge_bridge.entities
    material_rule = result[:rules].find { |rule| rule[:id] == 'material' }
    material_ids = ([material_rule] + Array(material_rule[:checks])).flat_map do |container|
      Array(container[:items]).flat_map { |item| Array(item[:entity_ids]) }
    end
    current_material_ids = [first, second].flat_map do |group|
      group.definition.entities.select { |entity| entity.is_a?(Face) }.map(&:persistent_id)
    end
    assert_equal current_material_ids.sort, material_ids.map(&:to_i).uniq.sort

    door_model = Model.new
    door_old_face = Face.new(persistent_id: 26)
    door_shared = Definition.new(260, [door_old_face], solid: true)
    door_first = Group.new(11, 'First Door', door_shared)
    door_second = Group.new(12, 'Second Door', door_shared)
    door_root = root_group(door_model, [door_first, door_second], name: 'RM')
    door_inspector = CapturingDoorInspector.new
    door_target = SeoulSpaceVerify::ModelingInspector.new(
      SeoulSpaceVerify::SolidOverlapInspector.new,
      -> { Catalog.new },
      door_inspector,
      orientation_native_bridge: CapturingOrientationBridge.new,
      edge_native_bridge: CapturingEdgeBridge.new,
      model_provider: -> { door_model }
    )

    door_session = door_target.begin_inspection(door_root, [], ['door_contact'], 'rm')
    assert_nil door_inspector.contexts
    door_session.advance

    refute door_inspector.contexts.any? { |context| context.key?(:entities) }
    assert_equal [door_first.definition.entities, door_second.definition.entities], door_inspector.entities
  end

  def test_overlap_native_batch_uses_post_unique_definition_entities
    model = Model.new
    old_face = Face.new(persistent_id: 27)
    shared = Definition.new(270, [old_face], solid: true)
    first = Group.new(1, 'First', shared)
    second = Group.new(2, 'Second', shared)
    root = root_group(model, [first, second])
    overlap = CapturingOverlapInspector.new
    target = SeoulSpaceVerify::ModelingInspector.new(
      overlap,
      nil,
      CapturingDoorInspector.new,
      orientation_native_bridge: CapturingOrientationBridge.new,
      edge_native_bridge: CapturingEdgeBridge.new,
      model_provider: -> { model }
    )

    session = target.begin_inspection(root, [], ['solid_overlap'])
    assert_nil overlap.modeling_entities
    result = session.advance.fetch(:inspection)

    assert result[:passed]
    loaded_faces = overlap.modeling_entities.flatten.select { |entity| entity.is_a?(Face) }
    current_faces = [first, second].flat_map do |group|
      group.definition.entities.select { |entity| entity.is_a?(Face) }
    end
    assert_equal current_faces, loaded_faces
  end

  def test_rm_modeling_overlap_prepares_solid_groups_in_the_selected_reference_root
    model = Model.new
    rm_solid = Group.new(10, 'RM Solid', Definition.new(280, [Face.new(persistent_id: 28)], solid: true))
    rm_root = root_group(model, [rm_solid], name: 'RM')
    old_face = Face.new(persistent_id: 29)
    shared = Definition.new(290, [old_face], solid: true)
    first = Group.new(11, 'First Modeling', shared)
    second = Group.new(12, 'Second Modeling', shared)
    modeling_root = Group.new(
      901,
      'Modeling',
      Definition.new(901, [first, second], solid: false),
      model: model
    )
    overlap = CapturingOverlapInspector.new
    target = SeoulSpaceVerify::ModelingInspector.new(
      overlap,
      -> { Catalog.new },
      CapturingDoorInspector.new,
      orientation_native_bridge: CapturingOrientationBridge.new,
      edge_native_bridge: CapturingEdgeBridge.new,
      model_provider: -> { model }
    )

    session = target.begin_inspection(
      rm_root,
      [],
      ['rm_modeling_overlap'],
      'rm',
      'all',
      modeling_root,
      [],
      'subway'
    )
    assert_nil overlap.modeling_entities
    result = session.advance.fetch(:inspection)

    assert result[:passed]
    assert_equal 1, result[:prepared_unique_group_count]
    refute_same first.definition, second.definition
    assert_equal [first.definition.entities, second.definition.entities], overlap.modeling_entities
  end

  def test_solid_group_inside_shared_component_is_skipped_without_stopping_inspection
    model = Model.new
    nested = Group.new(30, 'Nested Solid', Definition.new(300, [Face.new(persistent_id: 30)], solid: true))
    component_definition = Definition.new(301, [nested], solid: false)
    first_component = Component.new(40, 'First Placement', component_definition)
    second_component = Component.new(41, 'Second Placement', component_definition)
    root = root_group(model, [first_component, second_component])

    result = inspector(model).inspect(root, [], ['solid_leaf'])

    assert result[:ok]
    assert_equal 0, result[:prepared_unique_group_count]
    assert_equal 0, nested.make_unique_count
    assert_empty model.events
  end

  def test_shared_group_ancestors_are_made_unique_before_children_are_reloaded
    model = Model.new
    nested = Group.new(30, 'Nested Solid', Definition.new(300, [Face.new(persistent_id: 30)], solid: true))
    shared_parent_definition = Definition.new(301, [nested], solid: false)
    first_parent = Group.new(40, 'First Group Placement', shared_parent_definition)
    second_parent = Group.new(41, 'Second Group Placement', shared_parent_definition)
    root = root_group(model, [first_parent, second_parent])

    result = inspector(model).inspect(root, [], ['solid_leaf'])
    first_nested = first_parent.entities.first
    second_nested = second_parent.entities.first

    assert result[:ok]
    assert_equal 1, result[:prepared_unique_ancestor_group_count]
    assert_equal 1, result[:prepared_unique_group_count]
    refute_same first_parent.definition, second_parent.definition
    refute_same first_nested, second_nested
    refute_same first_nested.definition, second_nested.definition
    assert_equal [[:start, 'Prepare Unique Inspection Solid Groups', true], [:commit]], model.events
  end

  def test_make_unique_failure_aborts_and_prevents_native_loading
    model = Model.new
    shared = Definition.new(400, [Face.new(persistent_id: 40)], solid: true)
    Group.new(1, 'Failing', shared, fail_unique: true)
    Group.new(2, 'Second', shared)
    root = root_group(model, shared.instances.dup)
    bridge = CapturingOrientationBridge.new

    error = assert_raises(RuntimeError) do
      inspector(model, orientation_native_bridge: bridge).begin_inspection(root, [], ['reversed_face'])
    end

    assert_equal 'make_unique failed', error.message
    assert_equal [[:start, 'Prepare Unique Inspection Solid Groups', true], [:abort]], model.events
    assert_nil bridge.load_count
  end

  def test_rm_inspection_uses_the_same_unique_preparation_policy
    model = Model.new
    shared = Definition.new(500, [Face.new(persistent_id: 50)], solid: true)
    first = Group.new(1, 'First RM', shared)
    second = Group.new(2, 'Second RM', shared)
    root = root_group(model, [first, second], name: 'RM')

    result = inspector(model).inspect(root, [], ['solid_leaf'], 'rm')

    assert_equal 1, result[:prepared_unique_group_count]
    refute_same first.definition, second.definition
  end

  def test_locked_ancestor_is_reported_as_a_preparation_error
    model = Model.new
    shared = Definition.new(600, [Face.new(persistent_id: 60)], solid: true)
    first = Group.new(1, 'First', shared)
    Group.new(2, 'Second', shared)
    locked_parent = Group.new(3, 'Locked Parent', Definition.new(601, [first], solid: false), locked: true)
    root = root_group(model, [locked_parent])

    error = assert_raises(RuntimeError) { inspector(model).begin_inspection(root, [], ['solid_leaf']) }

    assert_includes error.message, '잠긴 Group 또는 조상'
    assert_equal [[:start, 'Prepare Unique Inspection Solid Groups', true], [:abort]], model.events
  end

  private

  def root_group(model, children, name: 'Modeling')
    Group.new(900, name, Definition.new(900, children, solid: false), model: model)
  end

  def inspector(model, orientation_native_bridge: CapturingOrientationBridge.new)
    SeoulSpaceVerify::ModelingInspector.new(
      orientation_native_bridge: orientation_native_bridge,
      model_provider: -> { model }
    )
  end
end
