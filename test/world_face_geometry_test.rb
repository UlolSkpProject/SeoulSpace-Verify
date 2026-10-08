# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/services/world_face_geometry'

class WorldFaceGeometryTest < Minitest::Test
  Point = Struct.new(:x, :y, :z)
  Vertex = Struct.new(:position)
  Loop = Struct.new(:vertices)
  Face = Struct.new(:normal, :plane, :outer_loop)
  Transformation = Struct.new(:values) do
    def to_a
      values
    end
  end

  def face(normal = [1, 0, 0], plane: [1, 0, 0, 0], points: [[0, 0, 0], [0, 1, 0], [0, 0, 1]])
    Face.new(Point.new(*normal), plane, Loop.new(points.map { |point| Vertex.new(Point.new(*point)) }))
  end

  def transform(x_axis, y_axis, z_axis, origin = [0, 0, 0])
    Transformation.new([*x_axis, 0, *y_axis, 0, *z_axis, 0, *origin, 1])
  end

  def world(face_value, transformation = nil)
    SeoulSpaceVerify::WorldFaceGeometry.world_plane(face_value, transformation)
  end

  def assert_normal(expected, actual)
    expected.zip(actual).each { |a, b| assert_in_delta a, b, 1.0e-12 }
  end

  def test_identity
    assert_normal [1, 0, 0], world(face)[:normal]
    assert_normal [1, 0, 0], world(face, transform([1, 0, 0], [0, 1, 0], [0, 0, 1]))[:normal]
  end

  def test_rotation
    plane = world(face, transform([0, 1, 0], [-1, 0, 0], [0, 0, 1]))
    assert_normal [0, 1, 0], plane[:normal]
  end

  def test_uniform_scale
    assert_normal [1, 0, 0], world(face, transform([3, 0, 0], [0, 3, 0], [0, 0, 3]))[:normal]
    assert_normal [1, 0, 0], world(face, transform([1.0e-8, 0, 0], [0, 1.0e-8, 0], [0, 0, 1.0e-8]))[:normal]
  end

  def test_non_uniform_scale_differs_from_forward_vector_transform
    value = face([1, 1, 0], plane: [1, 1, 0, 0])
    normal = world(value, transform([2, 0, 0], [0, 1, 0], [0, 0, 1]))[:normal]
    length = Math.sqrt(1.25)
    assert_normal [0.5 / length, 1.0 / length, 0], normal
    refute_in_delta 2 / Math.sqrt(5), normal[0], 1.0e-2
  end

  def test_shear_remains_perpendicular_to_two_transformed_tangents
    x_axis = [1.0, 0.0, 0.0]
    y_axis = [0.6, 1.0, 0.0]
    z_axis = [0.2, 0.1, 1.0]
    normal = world(face([1, 1, 1], plane: [1, 1, 1, 0]), transform(x_axis, y_axis, z_axis))[:normal]
    first_tangent = x_axis.zip(y_axis).map { |a, b| a - b }
    second_tangent = y_axis.zip(z_axis).map { |a, b| a - b }
    [first_tangent, second_tangent].each do |tangent|
      assert_in_delta 0, dot(normal, tangent), 1.0e-12
    end
  end

  def test_reflection_preserves_inverse_transpose_sign_and_opposite_faces
    mirror = transform([-1, 0, 0], [0, 1, 0], [0, 0, 1])
    first = world(face([1, 0, 0]), mirror)[:normal]
    second = world(face([-1, 0, 0]), mirror)[:normal]
    assert_normal [-1, 0, 0], first
    assert_normal [1, 0, 0], second
    assert_in_delta(-1, dot(first, second), 1.0e-12)
  end

  def test_singular_and_near_singular_transformations_raise
    [0, 1.0e-15].each do |scale|
      matrix = transform([scale, 0, 0], [0, 1, 0], [0, 0, 1])
      assert_raises(ArgumentError) { world(face, matrix) }
    end
    assert_raises(ArgumentError) do
      world(face, transform([Float::NAN, 0, 0], [0, 1, 0], [0, 0, 1]))
    end
  end

  def test_nonplanar_vertex_does_not_change_world_normal_or_plane_point
    # 0.000789792 mm of deviation: within the 0.001 mm contact tolerance.
    deviation = 0.000789792 / 25.4
    value = face([0, 0, 1], plane: [0, 0, 1, 0],
                 points: [[0, 0, deviation], [1, 0, 0], [0, 1, 0]])
    result = world(value, transform([2, 0, 0], [0, 1, 0], [0, 0, 3], [4, 5, 6]))
    assert_normal [0, 0, 1], result[:normal]
    assert_normal [4, 5, 6], result[:point]
  end

  def test_local_plane_point_uses_plane_coefficients_not_first_vertex
    value = face([1, 0, 0], plane: [2, 0, 0, -4],
                 points: [[2.00002, 3, 4], [2, 4, 4], [2, 3, 5]])
    result = world(value, transform([1, 0, 0], [0, 1, 0], [0, 0, 1], [7, 0, 0]))
    assert_normal [9, 3, 4], result[:point]
  end

  private

  def dot(first, second)
    first.zip(second).sum { |a, b| a * b }
  end
end
