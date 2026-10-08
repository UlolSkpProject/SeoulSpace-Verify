# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/bridges/orientation_native_bridge'

class OrientationNativeBridgeTest < Minitest::Test
  Point = Struct.new(:x, :y, :z)
  Vertex = Struct.new(:position)
  Loop = Struct.new(:vertices)

  class Mesh
    attr_reader :polygons

    def initialize(points, polygons)
      @points = points
      @polygons = polygons
    end

    def point_at(index)
      @points.fetch(index - 1)
    end
  end

  Face = Struct.new(:persistent_id, :loops, :mesh_value) do
    def typename
      'Face'
    end

    def valid?
      true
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

  def test_batch_preserves_vertex_identity_loops_and_sketchup_triangles
    first = Vertex.new(Point.new(0, 0, 0))
    same_coordinates = Vertex.new(Point.new(0, 0, 0))
    second = Vertex.new(Point.new(2, 0, 0))
    third = Vertex.new(Point.new(2, 2, 0))
    fourth = Vertex.new(Point.new(0, 2, 0))
    hole_a = Vertex.new(Point.new(0.5, 0.5, 0))
    hole_b = Vertex.new(Point.new(1.0, 0.5, 0))
    hole_c = Vertex.new(Point.new(0.5, 1.0, 0))
    loops = [Loop.new([first, second, third, fourth]), Loop.new([same_coordinates, hole_b, hole_c])]
    mesh_points = [first, second, third, first, third, fourth].map(&:position)
    face = Face.new(77, loops, Mesh.new(mesh_points, [[1, 2, 3], [4, 5, 6]]))
    stale_face = Face.new(88, loops, Mesh.new(mesh_points, [[1, 2, 3], [4, 5, 6]]))
    context = {
      persistent_id_path: '10.20',
      group: Group.new(Definition.new([face])),
      entities: [stale_face]
    }

    values = parse_batch(SeoulSpaceVerify::OrientationNativeBridge.batch([context]))

    assert_equal 1, values[:solid_count]
    assert_equal '10.20', values[:key]
    assert_equal 7, values[:topology_vertex_count]
    assert_equal [[0, 1, 2, 3], [4, 5, 6]], values[:loops]
    assert_equal 2, values[:triangle_count]
    assert_equal mesh_points.flat_map { |point| [point.x.to_f, point.y.to_f, point.z.to_f] }, values[:triangles]
  end

  def test_concave_face_uses_sketchup_mesh_triangulation
    vertices = [
      Vertex.new(Point.new(0, 0, 0)),
      Vertex.new(Point.new(2, 0, 0)),
      Vertex.new(Point.new(1, 1, 0)),
      Vertex.new(Point.new(2, 2, 0)),
      Vertex.new(Point.new(0, 2, 0))
    ]
    mesh_points = [vertices[0], vertices[1], vertices[2], vertices[0], vertices[2], vertices[4],
                   vertices[2], vertices[3], vertices[4]].map(&:position)
    face = Face.new(77, [Loop.new(vertices)], Mesh.new(mesh_points, [[1, 2, 3], [4, 5, 6], [7, 8, 9]]))

    values = parse_batch(
      SeoulSpaceVerify::OrientationNativeBridge.batch(
        [{ persistent_id_path: 'concave', group: Group.new(Definition.new([face])) }]
      )
    )

    assert_equal 5, values[:topology_vertex_count]
    assert_equal [[0, 1, 2, 3, 4]], values[:loops]
    assert_equal 3, values[:triangle_count]
    assert_equal mesh_points.flat_map { |point| [point.x.to_f, point.y.to_f, point.z.to_f] }, values[:triangles]
  end

  private

  def parse_batch(buffer)
    offset = 0
    read_u64 = lambda do
      value = buffer.byteslice(offset, 8).unpack1('Q<')
      offset += 8
      value
    end
    solid_count = read_u64.call
    record_size = read_u64.call
    key_length = read_u64.call
    topology_vertex_count = read_u64.call
    face_count = read_u64.call
    key = buffer.byteslice(offset, key_length)
    offset += (key_length + 7) & ~7
    topology_size = topology_vertex_count * 24
    offset += topology_size
    face_record_size = read_u64.call
    face_id = read_u64.call
    loop_count = read_u64.call
    triangle_count = read_u64.call
    loops = Array.new(loop_count) do
      count = read_u64.call
      Array.new(count) { read_u64.call }
    end
    triangles = buffer.byteslice(offset, triangle_count * 72).unpack('E*')
    offset += triangle_count * 72
    assert_equal 1, face_count
    assert_equal 77, face_id
    assert_equal 8 + record_size, buffer.bytesize
    assert_equal face_record_size, 32 + loops.sum { |loop| 8 + loop.length * 8 } + triangle_count * 72
    assert_equal buffer.bytesize, offset
    {
      solid_count: solid_count,
      key: key,
      topology_vertex_count: topology_vertex_count,
      loops: loops,
      triangle_count: triangle_count,
      triangles: triangles
    }
  end
end
