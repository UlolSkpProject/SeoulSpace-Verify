# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/bridges/adjacency_native_bridge'

class AdjacencyNativeBridgeTest < Minitest::Test
  Point = Struct.new(:x, :y, :z)
  Vertex = Struct.new(:position)
  Loop = Struct.new(:vertices)

  Normal = Struct.new(:x, :y, :z) do
    def transform(_transformation)
      self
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

  Face = Struct.new(:persistent_id, :outer_loop, :normal, :mesh_value) do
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
      Mesh.new(points, [[1, 2, 3], [1, 3, 4]])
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
    coordinates = buffer.byteslice(face_offset + 56, outer_count * 24).unpack('E*')

    assert_equal 1, solid_count
    assert_equal 0, role
    assert_equal 1, face_count
    assert_equal '10.20', buffer.byteslice(40, key_size)
    assert_equal 77, face_id
    assert_equal 4, outer_count
    assert_equal 2, triangle_count
    assert_equal [1.0, 0.0, 0.0], normal
    assert_equal points.flat_map { |point| [point.x.to_f, point.y.to_f, point.z.to_f] }, coordinates
    assert_equal face_size, 56 + outer_count * 24 + triangle_count * 72
    assert_equal record_size, 32 + key_padding + face_size
    assert_equal buffer.bytesize, 8 + record_size
  end
end
