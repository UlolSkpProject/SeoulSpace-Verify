# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/bridges/adjacency_native_bridge'
require_relative '../seoul_space_verify/inspectors/rm_door_adjacency_inspector'

class AdjacencyNativeBridgeTest < Minitest::Test
  Point = Struct.new(:x, :y, :z)
  Vertex = Struct.new(:position)
  Loop = Struct.new(:vertices)

  Normal = Struct.new(:x, :y, :z) do
    def transform(transformation)
      return self unless transformation.respond_to?(:transform_vector)

      transformation.transform_vector(self)
    end

    def normalize!
      self
    end
  end

  class Mesh
    attr_reader :points, :polygons

    def initialize(points, polygons)
      @points = points
      @polygons = polygons
    end

    def count_points
      points.length
    end

    def count_polygons
      polygons.length
    end

    def point_at(index)
      points.fetch(index - 1)
    end

    def polygon_at(index)
      polygons.fetch(index - 1)
    end
  end

  Face = Struct.new(:persistent_id, :outer_loop, :normal, :mesh_value, :plane_coefficients) do
    def plane
      plane_coefficients
    end

    def typename
      'Face'
    end

    def mesh
      mesh_value
    end
  end

  Definition = Struct.new(:entities)
  Group = Struct.new(:definition) do
    def entities
      definition.entities
    end
  end

  class ScaleTransformation
    def initialize(x_scale, y_scale, z_scale)
      @scales = [x_scale, y_scale, z_scale]
    end

    def *(point)
      Point.new(point.x * @scales[0], point.y * @scales[1], point.z * @scales[2])
    end

    def to_a
      [@scales[0], 0, 0, 0,
       0, @scales[1], 0, 0,
       0, 0, @scales[2], 0,
       0, 0, 0, 1]
    end

    def transform_vector(vector)
      Normal.new(vector.x * @scales[0], vector.y * @scales[1], vector.z * @scales[2])
    end
  end

  def test_batch_contains_world_face_geometry_without_aabb
    points = [
      Point.new(1, 0, 0),
      Point.new(1, 2, 0),
      Point.new(1, 2, 3),
      Point.new(1, 0, 3)
    ]
    face = Face.new(
      77,
      Loop.new(points.map { |point| Vertex.new(point) }),
      Normal.new(1, 0, 0),
      Mesh.new(points, [[1, 2, 3], [1, 3, 4]]),
      [1, 0, 0, -1]
    )
    entry = {
      kind: :door,
      context: {
        persistent_id_path: '10.20',
        group: Group.new(Definition.new([face])),
        transformation: nil
      }
    }

    buffer = SeoulSpaceVerify::AdjacencyNativeBridge.batch([entry])
    solid_count, record_size, key_size, role, face_count = buffer.unpack('Q<5')
    key_padding = (key_size + 7) & ~7
    face_offset = 40 + key_padding
    face_size, face_id, outer_count, triangle_count = buffer.byteslice(face_offset, 32).unpack('Q<4')
    normal = buffer.byteslice(face_offset + 32, 24).unpack('E3')
    plane_point = buffer.byteslice(face_offset + 56, 24).unpack('E3')
    coordinates = buffer.byteslice(face_offset + 80, outer_count * 24).unpack('E*')

    assert_equal 1, solid_count
    assert_equal 0, role
    assert_equal 1, face_count
    assert_equal '10.20', buffer.byteslice(40, key_size)
    assert_equal 77, face_id
    assert_equal 4, outer_count
    assert_equal 2, triangle_count
    assert_equal [1.0, 0.0, 0.0], normal
    assert_equal [1.0, 0.0, 0.0], plane_point
    assert_equal points.flat_map { |point| [point.x.to_f, point.y.to_f, point.z.to_f] }, coordinates
    assert_equal face_size, 80 + outer_count * 24 + triangle_count * 72
    assert_equal record_size, 32 + key_padding + face_size
    assert_equal buffer.bytesize, 8 + record_size
  end

  def test_batch_rebuilds_world_normal_after_non_uniform_scale
    points = [
      Point.new(0, 0, 0),
      Point.new(1, 0, 1),
      Point.new(0, 1, 1)
    ]
    face = Face.new(
      88,
      Loop.new(points.map { |point| Vertex.new(point) }),
      Normal.new(-1, -1, 1),
      Mesh.new(points, [[1, 2, 3]]),
      [-1, -1, 1, 0]
    )
    entry = {
      kind: :door,
      context: {
        persistent_id_path: '30.40',
        group: Group.new(Definition.new([face])),
        transformation: ScaleTransformation.new(2.0, 1.0, 0.5)
      }
    }

    buffer = SeoulSpaceVerify::AdjacencyNativeBridge.batch([entry])
    _solid_count, _record_size, key_size = buffer.unpack('Q<3')
    face_offset = 40 + ((key_size + 7) & ~7)
    normal = buffer.byteslice(face_offset + 32, 24).unpack('E3')
    first_edge = [2.0, 0.0, 0.5]
    second_edge = [0.0, 1.0, 0.5]

    assert_in_delta 0.0, dot(normal, first_edge), 1.0e-12
    assert_in_delta 0.0, dot(normal, second_edge), 1.0e-12
  end

  def test_nonplanar_face_serializes_sketchup_plane_not_first_vertex
    points = [Point.new(0, 0, 0.0007), Point.new(1, 0, 0), Point.new(0, 1, 0)]
    face = Face.new(99, Loop.new(points.map { |point| Vertex.new(point) }),
                    Normal.new(0, 0, 1), Mesh.new(points, [[1, 2, 3]]), [0, 0, 1, 0])
    entry = { kind: :door, context: {
      persistent_id_path: '90.99', group: Group.new(Definition.new([face])), transformation: nil
    } }
    buffer = SeoulSpaceVerify::AdjacencyNativeBridge.batch([entry])
    _count, _size, key_size = buffer.unpack('Q<3')
    offset = 40 + ((key_size + 7) & ~7)
    assert_equal [0, 0, 1], buffer.byteslice(offset + 32, 24).unpack('E3')
    assert_equal [0, 0, 0], buffer.byteslice(offset + 56, 24).unpack('E3')
    assert_in_delta 0.0007, buffer.byteslice(offset + 80, 24).unpack('E3')[2], 1.0e-12
  end

  def test_start_check_keeps_native_two_argument_tolerance_protocol
    observed = nil
    native = Object.new
    native.define_singleton_method(:start_check) do |length_tolerance, normal_tolerance|
      observed = [length_tolerance, normal_tolerance]
      true
    end
    bridge = SeoulSpaceVerify::AdjacencyNativeBridge
    original_native = bridge.method(:native)
    bridge.define_singleton_method(:native) { native }
    begin
      SeoulSpaceVerify::AdjacencyNativeBridge.start_check(
        SeoulSpaceVerify::RmDoorAdjacencyInspector::ADJACENCY_TOLERANCE,
        SeoulSpaceVerify::RmDoorAdjacencyInspector::NORMAL_TOLERANCE
      )
    ensure
      bridge.define_singleton_method(:native, original_native)
    end

    assert_equal [0.001, 0.000001], observed
  end

  private

  def dot(first, second)
    (first[0] * second[0]) + (first[1] * second[1]) + (first[2] * second[2])
  end
end
