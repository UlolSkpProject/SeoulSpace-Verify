# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/modeling_inspector'

class ModelingInspectorTest < Minitest::Test
  FakeEntity = Struct.new(
    :typename,
    :name,
    :persistent_id,
    :material,
    :back_material,
    :entities,
    :manifold,
    keyword_init: true
  ) do
    def manifold?
      manifold == true
    end
  end

  FakeMaterial = Struct.new(:alpha, :texture, :use_alpha, keyword_init: true) do
    def use_alpha?
      use_alpha == true
    end
  end

  FakeTexture = Struct.new(:image, :image_rep_calls, keyword_init: true) do
    def image_rep
      self.image_rep_calls ||= 0
      self.image_rep_calls += 1
      image
    end
  end

  FakeImageRep = Struct.new(
    :bits_per_pixel,
    :width,
    :height,
    :row_padding,
    :data,
    keyword_init: true
  )

  def setup
    @next_id = 0
    @inspector = SeoulSpaceVerify::ModelingInspector.new
  end

  def test_valid_group_hierarchy_passes
    face = entity('Face', material: :front)
    edge = entity('Edge')
    leaf = group('Wall', entities: [face, edge], solid: true)
    root = group('Modeling', entities: [leaf])

    result = @inspector.inspect(root)

    assert result[:passed]
    assert_equal 0, result[:issue_count]
    assert result[:rules].all? { |rule| rule[:count].zero? }
  end

  def test_all_requested_error_types_are_reported
    face = entity('Face', back_material: :back)
    edge = entity('Edge', material: :edge)
    text = entity('Text')
    component = entity('ComponentInstance', name: 'Window')
    leaf = group('Broken leaf', entities: [face, edge, text, component], solid: false)
    material_face = entity('Face', material: :front)
    material_group = group(
      'Painted Group',
      entities: [material_face],
      solid: true,
      material: :group
    )
    raw_face = entity('Face', material: :front)
    root = group('Modeling', entities: [leaf, material_group, raw_face])

    result = @inspector.inspect(root)
    rules = result[:rules].to_h { |rule| [rule[:id], rule] }

    refute result[:passed]
    assert_equal 4, rules.fetch('solid_leaf')[:count]
    assert_equal 4, rules.fetch('material')[:count]
    refute rules.key?('structure')

    codes = all_issue_codes(result)
    %w[
      non_solid_leaf
      unpainted_front_face
      group_material
      back_face_material
      component
      annotation
      raw_geometry
    ].each { |code| assert_includes codes, code }

    edge_check = rules.fetch('material')[:checks].find { |check| check[:id] == 'edge_material' }
    assert_equal 1, edge_check[:count]
    assert_empty edge_check[:items]

    raw_issue = rules.fetch('solid_leaf')[:items].find { |item| item[:code] == 'raw_geometry' }
    assert_equal root.persistent_id.to_s, raw_issue[:focus_pid_path]

    non_solid_issue = rules.fetch('solid_leaf')[:items].find do |item|
      item[:code] == 'non_solid_leaf'
    end
    assert_equal [root, leaf].map(&:persistent_id).join('.'), non_solid_issue[:focus_pid_path]

    structure_items = rules.fetch('solid_leaf')[:items].select do |item|
      %w[component annotation raw_geometry].include?(item[:code])
    end
    assert structure_items.all? { |item| !item[:focus_pid_path].to_s.empty? }

    material_items = rules.fetch('material')[:checks].flat_map { |check| check[:items] }
    front_issue = material_items.find { |item| item[:code] == 'unpainted_front_face' }
    back_issue = material_items.find { |item| item[:code] == 'back_face_material' }
    assert_equal [root, leaf].map(&:persistent_id).join('.'), front_issue[:focus_pid_path]
    assert_equal [root, leaf].map(&:persistent_id).join('.'), back_issue[:focus_pid_path]
  end

  def test_transparent_front_material_allows_back_material_and_is_cached
    image = FakeImageRep.new(
      bits_per_pixel: 32,
      width: 2,
      height: 1,
      row_padding: 0,
      data: [10, 20, 30, 255, 40, 50, 60, 128].pack('C*')
    )
    texture = FakeTexture.new(image: image, image_rep_calls: 0)
    material = FakeMaterial.new(alpha: 1.0, texture: texture, use_alpha: false)
    faces = 2.times.map { entity('Face', material: material, back_material: :back) }
    root = group('Transparent leaf', entities: faces, solid: true)

    result = @inspector.inspect(root)
    material_rule = result[:rules].find { |rule| rule[:id] == 'material' }

    assert_equal 0, material_rule[:count]
    assert_equal 1, texture.image_rep_calls
  end

  def test_opaque_front_material_reports_back_material
    image = FakeImageRep.new(
      bits_per_pixel: 32,
      width: 1,
      height: 1,
      row_padding: 0,
      data: [10, 20, 30, 255].pack('C*')
    )
    texture = FakeTexture.new(image: image, image_rep_calls: 0)
    material = FakeMaterial.new(alpha: 1.0, texture: texture, use_alpha: false)
    face = entity('Face', material: material, back_material: :back)
    root = group('Opaque leaf', entities: [face], solid: true)

    result = @inspector.inspect(root)
    codes = all_issue_codes(result)

    assert_includes codes, 'back_face_material'
  end

  def test_rm_reports_missing_back_material_instead_of_unnecessary_back_material
    missing_back = entity('Face', material: :front)
    painted_back = entity('Face', material: :front, back_material: :back)
    root = group('RM', entities: [missing_back, painted_back], solid: true)

    result = @inspector.inspect(root, [], ['material'], 'rm')
    material = result[:rules].first
    check_ids = material[:checks].map { |check| check[:id] }
    missing_check = material[:checks].find do |check|
      check[:id] == 'missing_back_face_material'
    end

    assert_includes check_ids, 'missing_back_face_material'
    refute_includes check_ids, 'back_face_material'
    assert_equal 1, material[:count]
    assert_equal 1, missing_check[:count]
    assert_equal missing_back.persistent_id, missing_check[:items].first[:entity_id]
    assert_equal root.persistent_id.to_s, missing_check[:items].first[:focus_pid_path]
  end

  def test_raw_geometry_focus_path_includes_existing_edit_path_and_nested_groups
    raw_face = entity('Face', material: :front)
    sibling = group('Sibling', entities: [entity('Face', material: :front)], solid: true)
    owner = group('Owner', entities: [sibling, raw_face])
    root = group('Modeling', entities: [owner])
    ancestor = group('Existing edit context', entities: [root])

    result = @inspector.inspect(root, [ancestor])
    solid_group = result[:rules].find { |rule| rule[:id] == 'solid_leaf' }
    raw_issue = solid_group[:items].find { |item| item[:code] == 'raw_geometry' }

    assert_equal [ancestor, root, owner].map(&:persistent_id).join('.'), raw_issue[:focus_pid_path]
  end

  def test_disallowed_entities_have_their_owner_group_focus_path
    leaf_invalid = entity('ConstructionPoint')
    leaf = group('Leaf', entities: [leaf_invalid], solid: true)
    hierarchy_invalid = entity('SectionPlane')
    root = group('Modeling', entities: [leaf, hierarchy_invalid])

    result = @inspector.inspect(root, [], ['solid_leaf'])
    items = result[:rules].first[:items]
    leaf_issue = items.find { |item| item[:code] == 'invalid_leaf_entity' }
    hierarchy_issue = items.find { |item| item[:code] == 'invalid_hierarchy_entity' }

    assert_equal [root, leaf].map(&:persistent_id).join('.'), leaf_issue[:focus_pid_path]
    assert_equal root.persistent_id.to_s, hierarchy_issue[:focus_pid_path]
  end

  def test_unpainted_front_face_is_ignored_when_group_material_can_be_inherited
    inherited_face = entity('Face')
    inherited_group = group(
      'Painted parent',
      entities: [inherited_face],
      solid: true,
      material: :inherited
    )
    missing_face = entity('Face')
    missing_group = group('No material parent', entities: [missing_face], solid: true)
    root = group('Modeling', entities: [inherited_group, missing_group])

    result = @inspector.inspect(root)
    material = result[:rules].find { |rule| rule[:id] == 'material' }
    front_check = material[:checks].find { |check| check[:id] == 'unpainted_front_face' }

    assert_equal 1, front_check[:count]
    assert_equal missing_face.persistent_id, front_check[:items].first[:entity_id]
  end

  def test_reversed_face_is_reported_with_leaf_group_focus_path
    reversed_face = entity('Face', material: :front)
    orientation_inspector = Object.new
    orientation_inspector.define_singleton_method(:reversed_faces) { |_group| [reversed_face] }
    inspector = SeoulSpaceVerify::ModelingInspector.new(orientation_inspector)
    leaf = group('Leaf', entities: [reversed_face], solid: true)
    root = group('Modeling', entities: [leaf])

    result = inspector.inspect(root)
    rule = result[:rules].find { |candidate| candidate[:id] == 'reversed_face' }

    assert_equal 1, rule[:count]
    assert_equal 'reversed_face', rule[:items].first[:code]
    assert_equal reversed_face.persistent_id, rule[:items].first[:entity_id]
    assert_equal [root, leaf].map(&:persistent_id).join('.'), rule[:items].first[:focus_pid_path]
  end

  def test_incremental_inspection_advances_once_per_solid_for_reversed_faces
    inspected_groups = []
    orientation_inspector = Object.new
    orientation_inspector.define_singleton_method(:reversed_faces) do |group|
      inspected_groups << group
      []
    end
    inspector = SeoulSpaceVerify::ModelingInspector.new(orientation_inspector)
    solid_a = group('Solid A', entities: [entity('Face', material: :front)], solid: true)
    solid_b = group('Solid B', entities: [entity('Face', material: :front)], solid: true)
    non_solid = group('Open', entities: [entity('Face', material: :front)], solid: false)
    root = group('Modeling', entities: [solid_a, solid_b, non_solid])

    session = inspector.begin_inspection(root)
    events = []
    events << session.advance until session.complete?

    assert_equal 2, session.solid_count
    assert_equal 5, session.total_steps
    assert_equal [1, 2, 3, 4, 5], events.map { |event| event[:current] }
    assert_equal [
      'solid_leaf',
      'material',
      nil,
      'reversed_face',
      'solid_overlap'
    ], events.map { |event| event[:rule]&.fetch(:id) }
    assert_equal [solid_a, solid_b], inspected_groups
    assert events.last[:completed]
    assert_equal 1, events.last[:inspection][:issue_count]
  end

  def test_solid_overlap_pair_is_reported
    orientation_inspector = Object.new
    orientation_inspector.define_singleton_method(:reversed_faces) { |_group| [] }
    overlap_inspector = Object.new
    overlap_inspector.define_singleton_method(:candidate_pairs) do |contexts|
      solids = contexts.select { |context| context[:leaf] && context[:solid] }
      [[solids[0], solids[1]]]
    end
    overlap_inspector.define_singleton_method(:inspect_pair) do |_first, _second, _entities, _parent_transform|
      {
        ok: true,
        overlap: true,
        volume_mm3: 125.5,
        overlay_geometry: { triangles: [:triangle], lines: [:line] }
      }
    end
    inspector = SeoulSpaceVerify::ModelingInspector.new(
      orientation_inspector,
      overlap_inspector
    )
    first = group('First', entities: [entity('Face', material: :front)], solid: true)
    second = group('Second', entities: [entity('Face', material: :front)], solid: true)
    root = group('Modeling', entities: [first, second])

    result = inspector.inspect(root)
    rule = result[:rules].find { |candidate| candidate[:id] == 'solid_overlap' }

    assert_equal 1, rule[:count]
    assert_equal 'solid_overlap', rule[:items].first[:code]
    assert_equal "#{first.persistent_id}, #{second.persistent_id}", rule[:items].first[:entity_id]
    assert_includes rule[:items].first[:message], '125.500 mm³'
    assert_equal [
      [root, first].map(&:persistent_id).join('.'),
      [root, second].map(&:persistent_id).join('.')
    ], rule[:items].first[:focus_pid_paths]
    assert_equal(
      { triangles: [:triangle], lines: [:line] },
      inspector.overlap_geometry([second.persistent_id, first.persistent_id])
    )
  end

  def test_only_selected_rules_are_run_and_returned
    orientation_inspector = Object.new
    orientation_inspector.define_singleton_method(:reversed_faces) do |_group|
      raise 'Reversed Face should not run'
    end
    overlap_inspector = Object.new
    overlap_inspector.define_singleton_method(:candidate_pairs) do |_contexts|
      raise 'Overlap candidate scan should not run'
    end
    inspector = SeoulSpaceVerify::ModelingInspector.new(
      orientation_inspector,
      overlap_inspector
    )
    leaf = group('Leaf', entities: [entity('Face', material: :front)], solid: true)
    root = group('Modeling', entities: [leaf])

    session = inspector.begin_inspection(root, [], ['solid_leaf'])
    event = session.advance

    assert session.complete?
    assert_equal 1, session.total_steps
    assert_equal 'solid_leaf', event[:rule][:id]
    assert_equal ['solid_leaf'], event[:inspection][:rules].map { |rule| rule[:id] }
  end

  private

  def all_issue_codes(result)
    result[:rules].flat_map do |rule|
      ([rule] + Array(rule[:checks])).flat_map do |container|
        container[:items].map { |item| item[:code] }
      end
    end
  end

  def group(name, entities:, solid: false, material: nil)
    entity(
      'Group',
      name: name,
      entities: entities,
      manifold: solid,
      material: material
    )
  end

  def entity(type, name: '', material: nil, back_material: nil, entities: nil, manifold: false)
    @next_id += 1
    FakeEntity.new(
      typename: type,
      name: name,
      persistent_id: @next_id,
      material: material,
      back_material: back_material,
      entities: entities,
      manifold: manifold
    )
  end
end
