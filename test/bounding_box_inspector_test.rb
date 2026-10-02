# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/inspectors/bounding_box_inspector'

class BoundingBoxInspectorTest < Minitest::Test
  Point = Struct.new(:x, :y, :z) do
    def transform(transformation)
      transformation * self
    end
  end

  class Transformation
    def initialize(tx: 0.0, ty: 0.0, tz: 0.0, angle: 0.0)
      @tx = tx
      @ty = ty
      @tz = tz
      @cos = Math.cos(angle)
      @sin = Math.sin(angle)
    end

    def *(other)
      if other.is_a?(Transformation)
        origin = self * Point.new(other.tx, other.ty, other.tz)
        angle = Math.atan2(
          (@sin * other.cos) + (@cos * other.sin),
          (@cos * other.cos) - (@sin * other.sin)
        )
        return Transformation.new(tx: origin.x, ty: origin.y, tz: origin.z, angle: angle)
      end

      Point.new(
        (other.x * @cos) - (other.y * @sin) + @tx,
        (other.x * @sin) + (other.y * @cos) + @ty,
        other.z + @tz
      )
    end

    protected

    attr_reader :tx, :ty, :tz, :cos, :sin
  end

  Bounds = Struct.new(:points) do
    def corner(index)
      points.fetch(index)
    end
  end

  Vertex = Struct.new(:position)

  class Face
    attr_accessor :material, :back_material
    attr_reader :vertices

    def initialize(points, material: nil, back_material: nil)
      @vertices = points.map { |point| Vertex.new(point) }
      @material = material
      @back_material = back_material
    end

    def typename
      'Face'
    end
  end

  class Edge
    attr_accessor :material

    def initialize(material = nil)
      @material = material
    end

    def typename
      'Edge'
    end
  end

  Definition = Struct.new(:bounds, :entities)
  Tag = Struct.new(:name)

  class Group
    attr_reader :definition, :transformation, :persistent_id
    attr_accessor :name, :layer

    def initialize(name:, definition:, transformation: Transformation.new, manifold: true, persistent_id: 1,
                   layer: Tag.new('boundingbox'))
      @name = name
      @definition = definition
      @transformation = transformation
      @manifold = manifold
      @persistent_id = persistent_id
      @layer = layer
    end

    def typename
      'Group'
    end

    def entities
      definition.entities
    end

    def manifold?
      @manifold
    end
  end

  def setup
    @inspector = SeoulSpaceVerify::BoundingBoxInspector.new
  end

  def test_rule_titles_and_descriptions_match_inspection_card_copy
    definitions = SeoulSpaceVerify::BoundingBoxInspector::RULE_DEFINITIONS

    assert_equal %i[
      bounding_box_solid_aabb
      bounding_box_material
      bounding_box_center
      bounding_box_tag
      bounding_box_model_bounds
    ], definitions.keys
    assert_equal ['SolidGroup AABB', ''],
                 definitions.fetch(:bounding_box_solid_aabb).values_at(:title, :description)
    assert_equal ['중심 좌표 확인', 'X, Y좌표가 (0,0)인지 확인'],
                 definitions.fetch(:bounding_box_center).values_at(:title, :description)
    assert_equal ['불필요 재질 검사', ''],
                 definitions.fetch(:bounding_box_material).values_at(:title, :description)
    assert_equal ['Bounds 일치', '모델링과의 크기 비교'],
                 definitions.fetch(:bounding_box_model_bounds).values_at(:title, :description)
    assert_equal ['태그 확인', ''],
                 definitions.fetch(:bounding_box_tag).values_at(:title, :description)
  end

  def test_valid_aabb_centered_at_origin_and_matching_model_passes
    bounding_box = box_group('BoundingBox')
    modeling = box_group('Modeling', persistent_id: 2)

    result = @inspector.inspect(bounding_box, modeling)

    assert result[:passed]
    assert_equal 0, result[:issue_count]
    assert_equal 5, result[:rules].length
  end

  def test_incremental_events_include_rule_progress_metadata
    bounding_box = box_group('BoundingBox')
    modeling = box_group('Modeling', persistent_id: 2)
    session = @inspector.begin_inspection(
      bounding_box,
      modeling,
      [],
      %w[bounding_box_center bounding_box_tag]
    )

    first = session.advance
    second = session.advance

    assert_equal 'bounding_box_center', first[:rule_id]
    assert_equal 1, first[:rule_current]
    assert_equal 1, first[:rule_total]
    assert_equal 'bounding_box_tag', second[:rule_id]
    assert_equal 1, second[:rule_current]
    assert_equal 1, second[:rule_total]
  end

  def test_bounding_box_tag_rule_requires_exact_tag_on_group
    bounding_box = box_group('BoundingBox')
    modeling = box_group('Modeling', persistent_id: 2)

    bounding_box.layer = nil
    missing = @inspector.inspect(bounding_box, modeling, [], ['bounding_box_tag'])
    refute missing[:passed]
    assert_equal 'bounding_box_tag_missing', missing[:rules][0][:items][0][:code]

    bounding_box.layer = Tag.new('BoundingBox')
    wrong_case = @inspector.inspect(bounding_box, modeling, [], ['bounding_box_tag'])
    refute wrong_case[:passed]

    bounding_box.layer = Tag.new('boundingbox')
    assigned = @inspector.inspect(bounding_box, modeling, [], ['bounding_box_tag'])
    assert assigned[:passed]
  end

  def test_non_solid_and_rotated_box_fail_solid_aabb_rule
    non_solid = box_group('BoundingBox', manifold: false)
    rotated = box_group(
      'BoundingBox',
      transformation: Transformation.new(angle: Math::PI / 4.0)
    )
    modeling = box_group('Modeling', persistent_id: 2)

    non_solid_result = @inspector.inspect(non_solid, modeling, [], ['bounding_box_solid_aabb'])
    rotated_result = @inspector.inspect(rotated, modeling, [], ['bounding_box_solid_aabb'])

    assert_equal 'bounding_box_not_solid', non_solid_result[:rules][0][:items][0][:code]
    assert_equal 'bounding_box_not_aabb', rotated_result[:rules][0][:items][0][:code]
  end

  def test_center_offset_and_model_bounds_mismatch_are_reported
    bounding_box = box_group(
      'BoundingBox',
      transformation: Transformation.new(tx: 1.0)
    )
    modeling = box_group('Modeling', persistent_id: 2)

    result = @inspector.inspect(
      bounding_box,
      modeling,
      [],
      %w[bounding_box_center bounding_box_model_bounds]
    )

    assert_equal 2, result[:issue_count]
    assert_equal false, result[:model_bounds_match]
    assert_equal false, @inspector.model_bounds_match?(bounding_box, modeling)
    assert_equal %w[bounding_box_center_offset bounding_box_model_mismatch],
                 result[:rules].map { |rule| rule[:items][0][:code] }
    assert_equal [1.0, 0.0], @inspector.world_center_xy(bounding_box)
  end

  def test_cancel_returns_completed_and_unstarted_rule_statuses
    bounding_box = box_group('BoundingBox')
    session = @inspector.begin_inspection(
      bounding_box,
      nil,
      [],
      %w[bounding_box_solid_aabb bounding_box_material bounding_box_tag]
    )

    session.advance
    cancelled = session.cancel

    assert cancelled[:cancelled]
    assert_equal 1, cancelled[:current]
    assert_equal 3, cancelled[:total]
    assert_equal %w[completed cancelled cancelled],
                 cancelled[:inspection][:rules].map { |rule| rule[:status] }
    assert cancelled[:inspection][:cancelled]
    refute cancelled[:inspection][:passed]
  end

  def test_model_bounds_use_transformed_geometry_instead_of_rotated_definition_bounds
    bounding_box = box_group('BoundingBox')
    rotation = Transformation.new(angle: Math::PI / 4.0)
    inverse_rotation = Transformation.new(angle: -Math::PI / 4.0)
    world_points = box_points
    local_points = world_points.map { |point| inverse_rotation * point }
    modeling = group_from_points(
      'Modeling',
      local_points,
      transformation: rotation,
      persistent_id: 2
    )

    result = @inspector.inspect(
      bounding_box,
      modeling,
      [],
      ['bounding_box_model_bounds']
    )

    assert result[:passed]
    assert_equal 0, result[:issue_count]
  end

  def test_model_bounds_accumulate_nested_group_transformations
    bounding_box = box_group('BoundingBox')
    rotation = Transformation.new(angle: Math::PI / 4.0)
    inverse_rotation = Transformation.new(angle: -Math::PI / 4.0)
    inner = group_from_points(
      'Rotated Coordinates',
      box_points.map { |point| inverse_rotation * point },
      transformation: rotation,
      persistent_id: 3
    )
    modeling = Group.new(
      name: 'Modeling',
      definition: Definition.new(Bounds.new(box_points), [inner]),
      persistent_id: 2
    )

    result = @inspector.inspect(
      bounding_box,
      modeling,
      [],
      ['bounding_box_model_bounds']
    )

    assert result[:passed]
  end

  def test_bounding_box_and_modeling_can_have_different_ancestor_paths
    bounding_box = box_group(
      'BoundingBox',
      transformation: Transformation.new(tx: 2.0)
    )
    modeling = box_group('Modeling', persistent_id: 2)
    bbox_ancestor = box_group(
      'BB Parent',
      transformation: Transformation.new(tx: -2.0),
      persistent_id: 3
    )

    result = @inspector.inspect(
      bounding_box,
      modeling,
      { bounding_box: [bbox_ancestor], modeling: [] },
      %w[bounding_box_center bounding_box_model_bounds]
    )

    assert result[:passed]
    assert_equal 0, result[:issue_count]
  end

  def test_material_rule_counts_front_back_and_edge_materials_and_removes_them
    bounding_box = box_group('BoundingBox')
    face = bounding_box.entities.first
    edge = Edge.new(:edge_material)
    face.material = :front_material
    face.back_material = :back_material
    bounding_box.entities << edge
    modeling = box_group('Modeling', persistent_id: 2)

    result = @inspector.inspect(bounding_box, modeling, [], ['bounding_box_material'])
    removed_count = @inspector.remove_materials(bounding_box)

    assert_equal 3, result[:issue_count]
    assert_equal 3, result[:rules][0][:checks][0][:count]
    assert_equal 3, removed_count
    assert_nil face.material
    assert_nil face.back_material
    assert_nil edge.material
  end

  private

  def box_group(
    name,
    transformation: Transformation.new,
    manifold: true,
    persistent_id: 1
  )
    group_from_points(
      name,
      box_points,
      transformation: transformation,
      manifold: manifold,
      persistent_id: persistent_id
    )
  end

  def box_points
    [
      Point.new(-2.0, -1.0, -3.0),
      Point.new(2.0, -1.0, -3.0),
      Point.new(-2.0, 1.0, -3.0),
      Point.new(2.0, 1.0, -3.0),
      Point.new(-2.0, -1.0, 3.0),
      Point.new(2.0, -1.0, 3.0),
      Point.new(-2.0, 1.0, 3.0),
      Point.new(2.0, 1.0, 3.0)
    ]
  end

  def group_from_points(
    name,
    points,
    transformation: Transformation.new,
    manifold: true,
    persistent_id: 1
  )
    faces = [
      Face.new([points[0], points[2], points[6], points[4]]),
      Face.new([points[1], points[5], points[7], points[3]]),
      Face.new([points[0], points[4], points[5], points[1]]),
      Face.new([points[2], points[3], points[7], points[6]]),
      Face.new([points[0], points[1], points[3], points[2]]),
      Face.new([points[4], points[6], points[7], points[5]])
    ]
    xs = points.map(&:x)
    ys = points.map(&:y)
    zs = points.map(&:z)
    bounds_points = [
      Point.new(xs.min, ys.min, zs.min),
      Point.new(xs.max, ys.min, zs.min),
      Point.new(xs.min, ys.max, zs.min),
      Point.new(xs.max, ys.max, zs.min),
      Point.new(xs.min, ys.min, zs.max),
      Point.new(xs.max, ys.min, zs.max),
      Point.new(xs.min, ys.max, zs.max),
      Point.new(xs.max, ys.max, zs.max)
    ]
    definition = Definition.new(Bounds.new(bounds_points), faces)
    Group.new(
      name: name,
      definition: definition,
      transformation: transformation,
      manifold: manifold,
      persistent_id: persistent_id
    )
  end
end
