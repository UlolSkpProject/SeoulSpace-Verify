# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/modeling_material_service'

class ModelingMaterialServiceTest < Minitest::Test
  FakeEntity = Struct.new(
    :typename,
    :material,
    :back_material,
    :entities,
    :persistent_id,
    :manifold,
    :definition,
    keyword_init: true
  ) do
    def manifold?
      manifold == true
    end
  end

  FakeDefinition = Struct.new(
    :entities,
    :persistent_id,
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

  def setup
    @next_id = 0
    @service = SeoulSpaceVerify::ModelingMaterialService.new
  end

  def test_removes_edge_materials_only_from_leaf_solids_and_unique_solid_component_definitions
    solid_edge = entity('Edge', material: :red)
    solid_leaf = entity('Group', entities: [solid_edge], manifold: true)

    non_solid_edge = entity('Edge', material: :orange)
    non_solid_leaf = entity('Group', entities: [non_solid_edge])

    parent_raw_edge = entity('Edge', material: :blue)

    component_edge = entity('Edge', material: :green)
    component_definition = FakeDefinition.new(
      entities: [component_edge],
      persistent_id: 900,
      manifold: true
    )
    first_component = entity('ComponentInstance', definition: component_definition)
    second_component = entity('ComponentInstance', definition: component_definition)

    ignored_component_edge = entity('Edge', material: :yellow)
    ignored_definition = FakeDefinition.new(
      entities: [ignored_component_edge],
      persistent_id: 901,
      manifold: false
    )
    non_solid_component = entity('ComponentInstance', definition: ignored_definition)

    root = entity(
      'Group',
      entities: [
        parent_raw_edge,
        solid_leaf,
        non_solid_leaf,
        first_component,
        second_component,
        non_solid_component
      ]
    )

    removed = @service.remove_edge_materials(root)

    assert_equal 2, removed
    assert_nil solid_edge.material
    assert_nil component_edge.material
    assert_equal :blue, parent_raw_edge.material
    assert_equal :orange, non_solid_edge.material
    assert_equal :yellow, ignored_component_edge.material
  end

  def test_removes_one_back_material_by_entity_id
    face = entity('Face', material: :front, back_material: :back)
    root = entity('Group', entities: [face])

    assert_equal 1, @service.remove_back_material(root, face.persistent_id)
    assert_nil face.back_material
    assert_equal 0, @service.remove_back_material(root, 99_999)
  end

  def test_removes_back_material_from_direct_face_reference
    face = entity('Face', material: :front, back_material: :back)

    assert_equal 1, @service.remove_back_material_entity(face)
    assert_nil face.back_material
    assert_equal 0, @service.remove_back_material_entity(face)
  end

  def test_bulk_back_material_removal_preserves_transparent_front_faces
    opaque = FakeMaterial.new(alpha: 1.0, texture: nil, use_alpha: false)
    transparent = FakeMaterial.new(alpha: 0.5, texture: nil, use_alpha: true)
    opaque_face = entity('Face', material: opaque, back_material: :back)
    transparent_face = entity('Face', material: transparent, back_material: :back)
    inherited_transparent_face = entity('Face', back_material: :back)
    transparent_group = entity(
      'Group',
      material: transparent,
      entities: [inherited_transparent_face]
    )
    unpainted_face = entity('Face', back_material: :back)
    root = entity(
      'Group',
      entities: [opaque_face, transparent_face, transparent_group, unpainted_face]
    )

    removed = @service.remove_unnecessary_back_materials(root)

    assert_equal 2, removed
    assert_nil opaque_face.back_material
    assert_equal :back, transparent_face.back_material
    assert_equal :back, inherited_transparent_face.back_material
    assert_nil unpainted_face.back_material
  end

  def test_group_material_inheritance_flows_through_unpainted_groups_and_respects_overrides
    material_1 = Object.new
    material_2 = Object.new
    existing_material = Object.new
    root_face = entity('Face')
    inherited_face = entity('Face')
    already_painted_face = entity('Face', material: existing_material)
    overridden_face = entity('Face')
    override_group = entity(
      'Group',
      material: material_2,
      entities: [overridden_face]
    )
    transparent_group = entity(
      'Group',
      entities: [inherited_face, already_painted_face, override_group]
    )
    root = entity(
      'Group',
      material: material_1,
      entities: [root_face, transparent_group]
    )

    result = @service.inherit_all_group_materials(root)

    assert_equal 3, result[:painted_faces]
    assert_equal 0, result[:painted_back_faces]
    assert_equal 2, result[:cleared_groups]
    assert_same material_1, root_face.material
    assert_same material_1, inherited_face.material
    assert_same existing_material, already_painted_face.material
    assert_same material_2, overridden_face.material
    assert_nil root.material
    assert_nil override_group.material
    assert_nil root_face.back_material
    assert_nil overridden_face.back_material
  end

  def test_transparent_group_material_is_inherited_to_front_and_back
    transparent = FakeMaterial.new(alpha: 0.4, texture: nil, use_alpha: true)
    face = entity('Face', back_material: :old_back)
    root = entity('Group', material: transparent, entities: [face])

    result = @service.inherit_all_group_materials(root)

    assert_equal 1, result[:painted_faces]
    assert_equal 1, result[:painted_back_faces]
    assert_same transparent, face.material
    assert_same transparent, face.back_material
    assert_nil root.material
  end

  def test_individual_group_inheritance_does_not_change_outside_groups
    outer_material = Object.new
    target_material = Object.new
    outside_face = entity('Face')
    target_face = entity('Face')
    target = entity('Group', material: target_material, entities: [target_face])
    outside = entity('Group', entities: [outside_face])
    root = entity('Group', material: outer_material, entities: [target, outside])

    result = @service.inherit_group_material(root, target.persistent_id)

    assert_equal 1, result[:painted_faces]
    assert_equal 0, result[:painted_back_faces]
    assert_equal 1, result[:cleared_groups]
    assert_same target_material, target_face.material
    assert_nil target.material
    assert_nil outside_face.material
    assert_same outer_material, root.material
  end

  private

  def entity(
    type,
    material: nil,
    back_material: nil,
    entities: [],
    manifold: false,
    definition: nil
  )
    @next_id += 1
    FakeEntity.new(
      typename: type,
      material: material,
      back_material: back_material,
      entities: entities,
      persistent_id: @next_id,
      manifold: manifold,
      definition: definition
    )
  end
end
