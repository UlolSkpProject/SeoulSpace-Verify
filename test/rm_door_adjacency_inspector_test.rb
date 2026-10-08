# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/inspectors/rm_door_adjacency_inspector'

class RmDoorAdjacencyInspectorTest < Minitest::Test
  def setup
    @inspector = SeoulSpaceVerify::RmDoorAdjacencyInspector.new
  end

  def test_aabb_contact_is_only_a_candidate_filter
    first = snapshot(
      bounds_min: [0.0, 0.0, 0.0],
      bounds_max: [1.0, 1.0, 1.0],
      face: vertical_face(1.0, 0.0, 1.0, [1.0, 0.0, 0.0])
    )
    same_facing_normal = snapshot(
      bounds_min: [1.0, 0.0, 0.0],
      bounds_max: [2.0, 1.0, 1.0],
      face: vertical_face(1.0, 0.0, 1.0, [1.0, 0.0, 0.0])
    )

    refute @inspector.adjacent_snapshots?(first, same_facing_normal)
  end

  def test_opposite_coplanar_faces_with_area_overlap_are_adjacent
    first = snapshot(
      bounds_min: [0.0, 0.0, 0.0],
      bounds_max: [1.0, 1.0, 1.0],
      face: vertical_face(1.0, 0.0, 1.0, [1.0, 0.0, 0.0])
    )
    second = snapshot(
      bounds_min: [1.0, 0.25, 0.0],
      bounds_max: [2.0, 1.25, 1.0],
      face: vertical_face(1.0, 0.25, 1.25, [-1.0, 0.0, 0.0])
    )

    assert @inspector.adjacent_snapshots?(first, second)
  end

  def test_one_rm_touching_connected_door_faces_is_one_face_set
    shared_edge = Object.new
    first_entity = Struct.new(:edges).new([Object.new, shared_edge])
    second_entity = Struct.new(:edges).new([shared_edge, Object.new])
    first_face = vertical_face(1.0, 0.0, 1.0, [1.0, 0.0, 0.0]).merge(entity: first_entity)
    second_face = vertical_face(1.0, 1.0, 2.0, [1.0, 0.0, 0.0]).merge(entity: second_entity)
    room_face = vertical_face(1.0, 0.0, 2.0, [-1.0, 0.0, 0.0])
    door = {
      snapshot: {
        bounds: { min: [0.0, 0.0, 0.0], max: [1.0, 2.0, 1.0] },
        faces: [first_face, second_face]
      }
    }
    room = {
      snapshot: {
        bounds: { min: [1.0, 0.0, 0.0], max: [2.0, 2.0, 1.0] },
        faces: [room_face]
      }
    }

    summary = @inspector.contact_summary(door.merge(candidates: [room]))

    assert_equal 1, summary[:adjacent_count]
    assert_equal 1, summary[:door_face_set_count]
  end

  def test_one_rm_touching_opposite_door_faces_is_two_face_sets
    first_entity = Struct.new(:edges).new([Object.new])
    second_entity = Struct.new(:edges).new([Object.new])
    door_faces = [
      vertical_face(0.0, 0.0, 1.0, [-1.0, 0.0, 0.0]).merge(entity: first_entity),
      vertical_face(1.0, 0.0, 1.0, [1.0, 0.0, 0.0]).merge(entity: second_entity)
    ]
    room_faces = [
      vertical_face(0.0, 0.0, 1.0, [1.0, 0.0, 0.0]),
      vertical_face(1.0, 0.0, 1.0, [-1.0, 0.0, 0.0])
    ]
    door = {
      snapshot: {
        bounds: { min: [0.0, 0.0, 0.0], max: [1.0, 1.0, 1.0] },
        faces: door_faces
      }
    }
    room = {
      snapshot: {
        bounds: { min: [0.0, 0.0, 0.0], max: [1.0, 1.0, 1.0] },
        faces: room_faces
      }
    }

    summary = @inspector.contact_summary(door.merge(candidates: [room]))

    assert_equal 1, summary[:adjacent_count]
    assert_equal 2, summary[:door_face_set_count]
  end

  def test_point_or_line_contact_is_not_adjacency
    first = snapshot(
      bounds_min: [0.0, 0.0, 0.0],
      bounds_max: [1.0, 1.0, 1.0],
      face: vertical_face(1.0, 0.0, 1.0, [1.0, 0.0, 0.0])
    )
    edge_only = snapshot(
      bounds_min: [1.0, 1.0, 0.0],
      bounds_max: [2.0, 2.0, 1.0],
      face: vertical_face(1.0, 1.0, 2.0, [-1.0, 0.0, 0.0])
    )

    refute @inspector.adjacent_snapshots?(first, edge_only)
  end

  def test_plane_distance_uses_indoor_gml_point_zero_zero_one_inch_tolerance
    first = snapshot(
      bounds_min: [0.0, 0.0, 0.0],
      bounds_max: [1.0, 1.0, 1.0],
      face: vertical_face(1.0, 0.0, 1.0, [1.0, 0.0, 0.0])
    )
    within_tolerance = snapshot(
      bounds_min: [1.0005, 0.0, 0.0],
      bounds_max: [2.0005, 1.0, 1.0],
      face: vertical_face(1.0005, 0.0, 1.0, [-1.0, 0.0, 0.0])
    )

    assert @inspector.adjacent_snapshots?(first, within_tolerance)
  end

  def test_prepare_forces_fixed_length_tolerance_for_native_and_ruby_paths
    received = nil
    bridge = Object.new
    bridge.define_singleton_method(:available?) { false }
    bridge.define_singleton_method(:start_check) do |length_tolerance, normal_tolerance|
      received = [length_tolerance, normal_tolerance]
    end
    inspector = SeoulSpaceVerify::RmDoorAdjacencyInspector.new(bridge)
    catalog = Object.new
    catalog.define_singleton_method(:parse_tag) { |_tag_name| nil }
    inspector.prepare(
      [],
      catalog: catalog,
      building_type: 'subway',
      length_tolerance: 0.002,
      normal_tolerance: 0.000002
    )

    first = snapshot(
      bounds_min: [0.0, 0.0, 0.0],
      bounds_max: [1.0, 1.0, 1.0],
      face: vertical_face(1.0, 0.0, 1.0, [1.0, 0.0, 0.0])
    )
    within_dynamic_tolerance = snapshot(
      bounds_min: [1.0015, 0.0, 0.0],
      bounds_max: [2.0015, 1.0, 1.0],
      face: vertical_face(1.0015, 0.0, 1.0, [-1.0, 0.0, 0.0])
    )

    refute inspector.adjacent_snapshots?(first, within_dynamic_tolerance)
    inspector.start_native_check
    assert_equal [0.001, 0.000002], received
  end

  def test_prepare_ignores_external_length_tolerance_but_validates_normal_tolerance
    catalog = Object.new
    catalog.define_singleton_method(:parse_tag) { |_tag_name| nil }

    @inspector.prepare([], catalog: catalog, building_type: 'subway', length_tolerance: -0.001)
    assert_in_delta 0.001, @inspector.instance_variable_get(:@length_tolerance), 1.0e-12
    assert_raises(ArgumentError) do
      @inspector.prepare([], catalog: catalog, building_type: 'subway', normal_tolerance: Float::NAN)
    end
  end

  def test_repair_candidate_must_be_within_repair_limit
    face_entity = Object.new
    door_face = vertical_face(1.0, 0.0, 1.0, [1.0, 0.0, 0.0]).merge(entity: face_entity)
    near_room_face = vertical_face(1.0095, 0.0, 1.0, [-1.0, 0.0, 0.0])
    far_room_face = vertical_face(1.0105, 0.0, 1.0, [-1.0, 0.0, 0.0])
    door = { snapshot: { faces: [door_face] } }

    near_option = @inspector.send(
      :best_repair_option,
      door,
      { snapshot: { faces: [near_room_face] } },
      0.001,
      0.01
    )
    far_option = @inspector.send(
      :best_repair_option,
      door,
      { snapshot: { faces: [far_room_face] } },
      0.001,
      0.01
    )

    assert_same face_entity, near_option[:door_face]
    assert_in_delta 0.0095, near_option[:maximum_distance], 1.0e-12
    assert_nil far_option
  end

  def test_repair_distance_limit_is_half_inch_for_all_model_units
    [0, 1, 2, 3, 4].each do |length_unit|
      inspector = inspector_for_length_unit(length_unit)
      assert_in_delta 0.5, inspector.send(:repair_distance_limit), 1.0e-12
    end
    missing = Struct.new(:options).new({})
    broken = Object.new
    broken.define_singleton_method(:options) { raise 'UnitsOptions unavailable' }
    [missing, broken, nil].each do |model|
      inspector = SeoulSpaceVerify::RmDoorAdjacencyInspector.new(model_provider: -> { model })
      assert_in_delta 0.5, inspector.send(:repair_distance_limit), 1.0e-12
    end
  end

  def test_repair_option_accepts_exact_half_inch_and_rejects_more
    door_face = vertical_face(1.0, 0.0, 1.0, [1.0, 0.0, 0.0]).merge(entity: Object.new)
    door = { snapshot: { faces: [door_face] } }
    limit = @inspector.send(:repair_distance_limit)
    exact = vertical_face(1.5, 0.0, 1.0, [-1.0, 0.0, 0.0])
    excess = vertical_face(1.501, 0.0, 1.0, [-1.0, 0.0, 0.0])

    accepted = @inspector.send(:best_repair_option, door, { snapshot: { faces: [exact] } }, 0.001, limit)
    rejected = @inspector.send(:best_repair_option, door, { snapshot: { faces: [excess] } }, 0.001, limit)

    assert_in_delta 0.5, accepted[:maximum_distance], 1.0e-12
    assert_nil rejected
  end

  def test_repair_candidate_and_fresh_validation_ignore_external_tolerance
    model = door_repair_model
    inspector = SeoulSpaceVerify::RmDoorAdjacencyInspector.new(model_provider: -> { model })
    inspector.define_singleton_method(:classified_entries) { |_contexts, _catalog, _building_type| [] }
    received = nil
    inspector.define_singleton_method(:repair_doors_individually) do |_doors, _rooms, base, limit|
      received = [base, limit]
      { repaired_doors: 0, moved_faces: 0, skipped_locked: 0, failed_doors: 0, failures: [] }
    end
    inspector.repair_near_misses([], catalog: Object.new, building_type: 'subway', length_tolerance: 123.0)
    assert_equal [0.001, 0.5], received

    sampled = nil
    inspector.define_singleton_method(:snapshot) do |_context|
      sampled = @length_tolerance
      nil
    end
    inspector.send(:fresh_adjacent_count, { context: {} }, [], 123.0)
    assert_in_delta 0.001, sampled, 1.0e-12
  end

  def test_repair_candidate_can_move_less_than_the_adjacency_tolerance
    face_entity = Object.new
    door_face = vertical_face(1.0, 0.0, 1.0, [1.0, 0.0, 0.0]).merge(entity: face_entity)
    room_face = vertical_face(1.0005, 0.0, 1.0, [-1.0, 0.0, 0.0])
    door = { snapshot: { faces: [door_face] } }

    option = @inspector.send(
      :best_repair_option,
      door,
      { snapshot: { faces: [room_face] } },
      0.001,
      0.01
    )

    assert_same face_entity, option[:door_face]
    assert_in_delta 0.0005, option[:maximum_distance], 1.0e-12
  end

  def test_adjacency_uses_canonical_point_even_when_first_door_vertex_deviates
    first = vertical_face(0.0, 0.0, 1.0, [1.0, 0.0, 0.0])
    first[:points][0] = [0.0008, 0.0, 0.0]
    second = vertical_face(-0.0008, 0.0, 1.0, [-1.0, 0.0, 0.0])
    door = snapshot(bounds_min: [0, 0, 0], bounds_max: [1, 1, 1], face: first)
    room = snapshot(bounds_min: [-0.0008, 0, 0], bounds_max: [1, 1, 1], face: second)
    assert @inspector.adjacent_snapshots?(door, room)
  end

  def test_repair_option_uses_canonical_room_plane_point
    door_face = vertical_face(1.0, 0.0, 1.0, [1.0, 0.0, 0.0]).merge(entity: Object.new)
    room_face = vertical_face(1.009, 0.0, 1.0, [-1.0, 0.0, 0.0])
    room_face[:points][0] = [1.0095, 0.0, 0.0]
    option = @inspector.send(:best_repair_option, { snapshot: { faces: [door_face] } },
                             { snapshot: { faces: [room_face] } }, 0.001, 0.01)
    assert_equal [1.009, 0.0, 0.0], option[:target_point]
    assert_in_delta 0.009, option[:maximum_distance], 1.0e-12
  end

  def test_zero_distance_repair_is_rejected
    door_face = vertical_face(1.0, 0.0, 1.0, [1.0, 0.0, 0.0]).merge(entity: Object.new)
    room_face = vertical_face(1.0, 0.0, 1.0, [-1.0, 0.0, 0.0])
    option = @inspector.send(:best_repair_option, { snapshot: { faces: [door_face] } },
                             { snapshot: { faces: [room_face] } }, 0.001, 0.01)
    assert_nil option
  end

  def test_snapshot_face_keeps_raw_vertices_and_canonical_plane_point
    point_type = Struct.new(:x, :y, :z)
    vertex_type = Struct.new(:position)
    loop_type = Struct.new(:vertices)
    face_type = Struct.new(:outer_loop, :normal, :plane)
    points = [[1.0007, 0, 0], [1, 1, 0], [1, 0, 1]]
    vertices = points.map { |values| vertex_type.new(point_type.new(*values)) }
    face = face_type.new(loop_type.new(vertices), point_type.new(1, 0, 0), [1, 0, 0, -1])

    snapshot = @inspector.send(:snapshot_face, face, nil)
    assert_equal [1.0, 0.0, 0.0], snapshot[:normal]
    assert_equal [1.0, 0.0, 0.0], snapshot[:plane_point]
    assert_in_delta 1.0007, snapshot[:points].first[0], 1.0e-12
  end

  def test_repair_aborts_when_fresh_contact_count_does_not_increase
    model = door_repair_model
    door = door_repair_entry(301)
    inspector = SeoulSpaceVerify::RmDoorAdjacencyInspector.new(model_provider: -> { model })
    inspector.define_singleton_method(:classified_entries) { |_contexts, _catalog, _building_type| [door] }
    inspector.define_singleton_method(:repair_distance_limit) { 0.1 }
    inspector.define_singleton_method(:repair_plans) do |selected_doors, rooms, base_tolerance, _repair_limit|
      [[{
        door: selected_doors.fetch(0),
        initial_adjacent_count: 0,
        validation_rooms: rooms,
        base_tolerance: base_tolerance
      }], 0]
    end
    inspector.define_singleton_method(:apply_repair_plans) { |_plans, _repair_limit| 1 }
    inspector.define_singleton_method(:fresh_adjacent_count) { |_door, _rooms, _tolerance| 0 }

    result = inspector.repair_near_misses(
      [],
      catalog: Object.new,
      building_type: 'subway',
      length_tolerance: 0.001
    )

    assert_equal 0, result[:repaired_doors]
    assert_equal 1, result[:failed_doors]
    assert_equal '자동 수정 후 Door 접촉 개수가 증가하지 않았습니다.', result[:failures].first[:message]
    assert_equal [
      [:start, 'Attempt Door Adjacency Repair', true],
      [:abort]
    ], model.operations
  end

  def test_repair_rolls_back_only_failed_door_and_continues
    model = door_repair_model
    doors = [door_repair_entry(101), door_repair_entry(102)]
    inspector = door_repair_test_inspector(model, doors, failing_id: 101)

    result = inspector.repair_near_misses(
      [],
      catalog: Object.new,
      building_type: 'subway',
      length_tolerance: 0.001
    )

    assert_equal 1, result[:repaired_doors]
    assert_equal 1, result[:moved_faces]
    assert_equal 1, result[:failed_doors]
    assert_equal 101, result[:failures].first[:entity_id]
    assert_equal 'repair failed', result[:failures].first[:message]
    assert_equal [
      [:start, 'Attempt Door Adjacency Repair', true],
      [:abort],
      [:start, 'Attempt Door Adjacency Repair', true],
      [:commit]
    ], model.operations
  end

  def test_repair_can_target_one_door_by_entity_id
    model = door_repair_model
    doors = [door_repair_entry(201), door_repair_entry(202)]
    inspector = door_repair_test_inspector(model, doors)

    result = inspector.repair_near_misses(
      [],
      catalog: Object.new,
      building_type: 'subway',
      length_tolerance: 0.001,
      door_entity_ids: ['202']
    )

    assert_equal 1, result[:repaired_doors]
    assert_equal [202], inspector.instance_variable_get(:@tested_door_ids)
    assert_equal [
      [:start, 'Attempt Door Adjacency Repair', true],
      [:commit]
    ], model.operations
  end

  def test_sweep_and_prune_only_returns_aabb_candidates
    door = entry('door', [0.0, 0.0, 0.0], [1.0, 1.0, 1.0])
    touching = entry('touching', [1.0, 0.0, 0.0], [2.0, 1.0, 1.0])
    distant = entry('distant', [3.0, 0.0, 0.0], [4.0, 1.0, 1.0])
    outside_y = entry('outside y', [1.0, 2.0, 0.0], [2.0, 3.0, 1.0])

    assert_equal [[door, touching]], @inspector.candidate_pairs(
      [door],
      [touching, distant, outside_y]
    )
  end

  def test_prepare_excludes_door_and_window_from_contact_targets
    inspector = Class.new(SeoulSpaceVerify::RmDoorAdjacencyInspector) do
      private

      def bounds_snapshot(context)
        context[:snapshot].merge(faces: [])
      end

      def snapshot(context, _bounds = nil)
        context[:snapshot]
      end
    end.new
    catalog = Object.new
    catalog.define_singleton_method(:parse_tag) do |tag_name|
      {
        'F01F01_RM_DR' => { classification1: 'RM', classification2: 'DR', code: 'RM_DR' },
        'F01F01_RM_WD' => { classification1: 'RM', classification2: 'WD', code: 'RM_WD' },
        'F01F01_IP_RM_06' => { classification1: 'IP', classification2: 'RM_06', code: 'IP_RM_06' },
        'F01F01_IP_RM_05' => { classification1: 'IP', classification2: 'RM_05', code: 'IP_RM_05' }
      }[tag_name]
    end
    catalog.define_singleton_method(:rm_kind) do |tag_name, building_type:|
      raise 'wrong building type' unless building_type == 'public'

      {
        'F01F01_RM_DR' => :door,
        'F01F01_RM_WD' => :window,
        'F01F01_IP_RM_05' => :stair
      }[tag_name]
    end
    contexts = %w[F01F01_RM_DR F01F01_RM_WD F01F01_IP_RM_06 F01F01_IP_RM_05].map do |tag_name|
      {
        leaf: true,
        solid: true,
        effective_tag_name: tag_name,
        snapshot: snapshot(
          bounds_min: [0.0, 0.0, 0.0],
          bounds_max: [1.0, 1.0, 1.0],
          face: vertical_face(1.0, 0.0, 1.0, [1.0, 0.0, 0.0])
        )
      }
    end

    doors = inspector.prepare(contexts, catalog: catalog, building_type: 'public')

    assert_equal 1, doors.length
    assert_equal %i[other stair], doors.first[:candidates].map { |candidate| candidate[:kind] }
  end

  def test_prepare_builds_face_snapshots_only_for_doors_and_aabb_candidates
    inspector_class = Class.new(SeoulSpaceVerify::RmDoorAdjacencyInspector) do
      attr_reader :face_snapshot_tags

      def initialize
        super
        @face_snapshot_tags = []
      end

      private

      def bounds_snapshot(context)
        { bounds: context[:bounds], faces: [] }
      end

      def snapshot(context, bounds = nil)
        @face_snapshot_tags << context[:effective_tag_name]
        { bounds: bounds || context[:bounds], faces: [] }
      end
    end
    inspector = inspector_class.new
    catalog = Object.new
    catalog.define_singleton_method(:parse_tag) do |tag_name|
      case tag_name
      when 'DR'
        { classification1: 'RM', classification2: 'DR', code: 'RM_DR' }
      when 'WD'
        { classification1: 'RM', classification2: 'WD', code: 'RM_WD' }
      else
        { classification1: 'IP', classification2: 'RM_06', code: "IP_#{tag_name}" }
      end
    end
    catalog.define_singleton_method(:rm_kind) do |tag_name, building_type:|
      raise 'wrong building type' unless building_type == 'subway'

      return :door if tag_name == 'DR'
      return :window if tag_name == 'WD'

      :other
    end
    contexts = [
      context('DR', [0.0, 0.0, 0.0], [1.0, 1.0, 1.0]),
      context('RM_NEAR', [1.0, 0.0, 0.0], [2.0, 1.0, 1.0]),
      context('RM_FAR', [10.0, 0.0, 0.0], [11.0, 1.0, 1.0]),
      context('WD', [1.0, 0.0, 0.0], [2.0, 1.0, 1.0])
    ]

    doors = inspector.prepare(contexts, catalog: catalog, building_type: 'subway')

    assert_equal %w[DR RM_NEAR], inspector.face_snapshot_tags
    assert_equal ['RM_NEAR'], doors.first[:candidates].map { |entry| entry.dig(:context, :effective_tag_name) }
  end

  private

  def door_repair_model
    operations = []
    Object.new.tap do |model|
      model.define_singleton_method(:operations) { operations }
      model.define_singleton_method(:start_operation) do |name, disable_ui|
        operations << [:start, name, disable_ui]
      end
      model.define_singleton_method(:commit_operation) { operations << [:commit] }
      model.define_singleton_method(:abort_operation) { operations << [:abort] }
    end
  end

  def door_repair_entry(persistent_id)
    group = Struct.new(:persistent_id).new(persistent_id)
    { kind: :door, context: { group: group } }
  end

  def door_repair_test_inspector(model, doors, failing_id: nil)
    inspector = SeoulSpaceVerify::RmDoorAdjacencyInspector.new(model_provider: -> { model })
    inspector.instance_variable_set(:@tested_door_ids, [])
    inspector.define_singleton_method(:classified_entries) { |_contexts, _catalog, _building_type| doors }
    inspector.define_singleton_method(:repair_distance_limit) { 0.1 }
    inspector.define_singleton_method(:repair_plans) do |selected_doors, _rooms, _base_tolerance, _repair_limit|
      door = selected_doors.fetch(0)
      @tested_door_ids << door.dig(:context, :group, :persistent_id)
      [[{ door: door }], 0]
    end
    inspector.define_singleton_method(:apply_repair_plans) do |plans, _repair_limit|
      persistent_id = plans.fetch(0).dig(:door, :context, :group, :persistent_id)
      raise 'repair failed' if persistent_id == failing_id

      1
    end
    inspector.define_singleton_method(:validate_repaired_doors!) { |_plans| true }
    inspector
  end

  def inspector_for_length_unit(length_unit)
    units = { 'UnitsOptions' => { 'LengthUnit' => length_unit } }
    model = Struct.new(:options).new(units)
    SeoulSpaceVerify::RmDoorAdjacencyInspector.new(model_provider: -> { model })
  end

  def entry(name, minimum, maximum)
    {
      name: name,
      snapshot: {
        bounds: { min: minimum, max: maximum },
        faces: []
      }
    }
  end

  def context(tag_name, minimum, maximum)
    {
      leaf: true,
      solid: true,
      effective_tag_name: tag_name,
      bounds: { min: minimum, max: maximum }
    }
  end

  def snapshot(bounds_min:, bounds_max:, face:)
    {
      bounds: { min: bounds_min, max: bounds_max },
      faces: [face]
    }
  end

  def vertical_face(x, minimum_y, maximum_y, normal)
    points = [
      [x, minimum_y, 0.0],
      [x, maximum_y, 0.0],
      [x, maximum_y, 1.0],
      [x, minimum_y, 1.0]
    ]
    {
      points: points,
      normal: normal,
      plane_point: points.first.dup,
      triangles: [
        [points[0], points[1], points[2]],
        [points[0], points[2], points[3]]
      ]
    }
  end

  def vector_dot(first, second)
    (first[0] * second[0]) + (first[1] * second[1]) + (first[2] * second[2])
  end

  def normalize_vector(vector)
    length = Math.sqrt(vector_dot(vector, vector))
    vector.map { |value| value / length }
  end
end
